import Combine
import Foundation

/// 覆写脚本应用服务：导入、来源刷新、排序、备份、删除与测试结果持久化。
@MainActor
final class OverridesService: ObservableObject {
    private struct OverrideIndexDocument: Codable {
        var scripts: [OverrideScript]
    }

    private struct ScriptPayload {
        let data: Data
        let sourceFileName: String
        let source: OverrideScriptSource?
    }

    @Published private(set) var scripts: [OverrideScript] = []
    @Published private(set) var backups: [OverrideBackupRecord] = []
    @Published private(set) var lastErrorMessage: String?
    private var indexWriteBlocked = false

    /// 脚本被删除后通知配置服务清理失效关联。
    var onScriptDeleted: ((UUID) -> Void)?

    private let fileStorage: any FileStoring
    private let executionService: any OverrideExecuting

    private static let backupTimestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }()

    var overridesDirectoryURL: URL {
        fileStorage.overridesDirectoryURL
    }

    var backupsDirectoryURL: URL {
        fileStorage.overridesBackupDirectoryURL
    }

    init(
        fileStorage: any FileStoring,
        executionService: any OverrideExecuting = OverrideExecutionService()
    ) {
        self.fileStorage = fileStorage
        self.executionService = executionService
        reload()
    }

    func reload() {
        do {
            try fileStorage.ensureDirectoriesExist()
        } catch {
            lastErrorMessage = "创建覆写目录失败：\(error.localizedDescription)"
            return
        }
        loadScriptIndex()
        refreshBackups()
    }

    func script(id: UUID?) -> OverrideScript? {
        guard let id else { return nil }
        return scripts.first { $0.id == id }
    }

    func scriptFileURL(for script: OverrideScript) -> URL {
        fileStorage.overrideFileURL(fileName: script.fileName)
    }

    func importLocalScript(from sourceURL: URL) async throws -> OverrideScript {
        try ensureDirectories()
        guard fileStorage.fileExists(at: sourceURL) else {
            throw OverrideError.sourceFileNotFound(sourceURL.path)
        }

        let shouldStopAccessing = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if shouldStopAccessing {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        let data: Data
        do {
            data = try fileStorage.readData(at: sourceURL)
        } catch {
            throw OverrideError.storageError(error.localizedDescription)
        }

        let baseName = sourceURL.deletingPathExtension().lastPathComponent
        try await validateScript(data, name: baseName)

        let bookmark = try? sourceURL.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        return try persistNewScript(
            data: data,
            suggestedName: baseName,
            sourceFileName: sourceURL.lastPathComponent,
            source: .file(path: sourceURL.path, bookmark: bookmark)
        )
    }

    func importRemoteScript(
        from remoteURL: URL,
        customName: String? = nil
    ) async throws -> OverrideScript {
        try ensureDirectories()
        try validateRemoteURL(remoteURL)

        let downloaded = try await downloadRemoteScript(from: remoteURL)
        let fallbackName = remoteURL.deletingPathExtension().lastPathComponent
        let suggestedName = customName?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? (fallbackName.isEmpty ? (remoteURL.host ?? "远程脚本") : fallbackName)
        try await validateScript(downloaded.data, name: suggestedName)

        return try persistNewScript(
            data: downloaded.data,
            suggestedName: suggestedName,
            sourceFileName: downloaded.fileName,
            source: .remote(url: remoteURL.absoluteString)
        )
    }

    @discardableResult
    func refreshScript(_ script: OverrideScript) async throws -> OverrideScript {
        try ensureDirectories()
        guard scripts.contains(where: { $0.id == script.id }) else {
            throw OverrideError.scriptNotFound(script.name)
        }
        guard let source = script.source else {
            throw OverrideError.scriptNotFound("「\(script.name)」没有可刷新的原始来源")
        }

        let payload: ScriptPayload
        switch source {
        case .file(let path, let bookmark):
            let sourceURL = resolvedFileURL(path: path, bookmark: bookmark)
            let shouldStopAccessing = sourceURL.startAccessingSecurityScopedResource()
            defer {
                if shouldStopAccessing {
                    sourceURL.stopAccessingSecurityScopedResource()
                }
            }

            guard fileStorage.fileExists(at: sourceURL) else {
                throw OverrideError.sourceFileNotFound(sourceURL.path)
            }
            let data: Data
            do {
                data = try fileStorage.readData(at: sourceURL)
            } catch {
                throw OverrideError.storageError(error.localizedDescription)
            }
            try await validateScript(data, name: script.name)
            payload = ScriptPayload(
                data: data,
                sourceFileName: sourceURL.lastPathComponent,
                source: source
            )

        case .remote(let rawURL):
            guard let remoteURL = URL(string: rawURL) else {
                throw OverrideError.invalidRemoteURL
            }
            try validateRemoteURL(remoteURL)
            let downloaded = try await downloadRemoteScript(from: remoteURL)
            try await validateScript(downloaded.data, name: script.name)
            payload = ScriptPayload(
                data: downloaded.data,
                sourceFileName: downloaded.fileName,
                source: source
            )
        }

        let targetURL = scriptFileURL(for: script)
        do {
            try fileStorage.writeDataAtomically(payload.data, to: targetURL)
        } catch {
            throw OverrideError.storageError(error.localizedDescription)
        }

        guard let index = scripts.firstIndex(where: { $0.id == script.id }) else {
            throw OverrideError.scriptNotFound(script.name)
        }
        var updated = scripts[index]
        updated.sourceFileName = payload.sourceFileName
        updated.source = payload.source
        updated.updatedAt = Date()
        updated.fileSize = Int64(payload.data.count)
        scripts[index] = updated
        try saveScriptIndex()
        return updated
    }

    func reorderScripts(byIDs orderedIDs: [UUID]) throws {
        let scriptsByID = Dictionary(uniqueKeysWithValues: scripts.map { ($0.id, $0) })
        let reordered = orderedIDs.compactMap { scriptsByID[$0] }
        guard reordered.count == scripts.count,
              Set(orderedIDs) == Set(scriptsByID.keys) else {
            throw OverrideError.scriptNotFound("脚本列表顺序无效")
        }

        scripts = reordered
        try saveScriptIndex()
    }

    @discardableResult
    func deleteScript(_ script: OverrideScript) throws -> URL? {
        try ensureDirectories()
        guard let index = scripts.firstIndex(where: { $0.id == script.id }) else {
            throw OverrideError.scriptNotFound(script.name)
        }

        let scriptURL = scriptFileURL(for: script)
        var backupURL: URL?
        if fileStorage.fileExists(at: scriptURL) {
            let record = try createBackupCopy(
                of: scriptURL,
                prefix: "deleted-\(sanitizedFileToken(script.name))"
            )
            backupURL = record.fileURL
            do {
                try fileStorage.removeItemIfExists(at: scriptURL)
            } catch {
                throw OverrideError.storageError(error.localizedDescription)
            }
        }

        scripts.remove(at: index)
        try saveScriptIndex()
        refreshBackups()
        onScriptDeleted?(script.id)
        return backupURL
    }

    @discardableResult
    func backupScript(_ script: OverrideScript) throws -> OverrideBackupRecord {
        try ensureDirectories()
        let scriptURL = scriptFileURL(for: script)
        guard fileStorage.fileExists(at: scriptURL) else {
            throw OverrideError.scriptNotFound(script.name)
        }

        let record = try createBackupCopy(
            of: scriptURL,
            prefix: sanitizedFileToken(script.name)
        )
        refreshBackups()
        return record
    }

    @discardableResult
    func duplicateScript(_ script: OverrideScript) async throws -> OverrideScript {
        try ensureDirectories()
        let sourceURL = scriptFileURL(for: script)
        guard fileStorage.fileExists(at: sourceURL) else {
            throw OverrideError.scriptNotFound(script.name)
        }

        let data: Data
        do {
            data = try fileStorage.readData(at: sourceURL)
        } catch {
            throw OverrideError.storageError(error.localizedDescription)
        }
        try await validateScript(data, name: script.name)
        return try persistNewScript(
            data: data,
            suggestedName: "\(script.name) 副本",
            sourceFileName: script.sourceFileName,
            source: script.source
        )
    }

    @discardableResult
    func restoreBackupAsScript(_ backup: OverrideBackupRecord) async throws -> OverrideScript {
        try ensureDirectories()
        guard fileStorage.fileExists(at: backup.fileURL) else {
            throw OverrideError.sourceFileNotFound(backup.fileURL.path)
        }

        let data: Data
        do {
            data = try fileStorage.readData(at: backup.fileURL)
        } catch {
            throw OverrideError.storageError(error.localizedDescription)
        }
        let name = backup.fileURL.deletingPathExtension().lastPathComponent
        try await validateScript(data, name: name)
        return try persistNewScript(
            data: data,
            suggestedName: name,
            sourceFileName: backup.fileName,
            source: nil
        )
    }

    func recordTestResult(
        scriptID: UUID,
        errorMessage: String?
    ) {
        guard let index = scripts.firstIndex(where: { $0.id == scriptID }) else {
            return
        }
        scripts[index].lastTestedAt = Date()
        scripts[index].lastTestError = errorMessage
        do {
            try saveScriptIndex()
        } catch {
            lastErrorMessage = "保存覆写测试记录失败：\(error.localizedDescription)"
        }
    }

    func refreshBackups() {
        let scriptURLs: [URL]
        do {
            scriptURLs = try FileManager.default.contentsOfDirectory(
                at: fileStorage.overridesBackupDirectoryURL,
                includingPropertiesForKeys: nil
            ).filter {
                ["js", "javascript"].contains($0.pathExtension.lowercased()) && fileStorage.fileExists(at: $0)
            }
        } catch {
            lastErrorMessage = "读取覆写备份目录失败：\(error.localizedDescription)"
            return
        }
        backups = scriptURLs
            .map { url in
                OverrideBackupRecord(
                    fileURL: url,
                    createdAt: fileStorage.modificationDate(at: url),
                    fileSize: fileStorage.fileSize(at: url)
                )
            }
            .sorted { lhs, rhs in
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt > rhs.createdAt
                }
                return lhs.fileName > rhs.fileName
            }
    }

    // MARK: - Private Helpers

    private func ensureDirectories() throws {
        do {
            try fileStorage.ensureDirectoriesExist()
        } catch {
            throw OverrideError.storageError(error.localizedDescription)
        }
    }

    private func loadScriptIndex() {
        let indexURL = fileStorage.overridesIndexURL
        indexWriteBlocked = false
        guard FileManager.default.fileExists(atPath: indexURL.path) else {
            scripts = []
            return
        }

        do {
            let data = try fileStorage.readData(at: indexURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let document = try decoder.decode(OverrideIndexDocument.self, from: data)

            scripts = document.scripts.compactMap { item in
                let url = scriptFileURL(for: item)
                guard fileStorage.fileExists(at: url) else { return nil }
                var copy = item
                copy.fileSize = fileStorage.fileSize(at: url)
                return copy
            }
            lastErrorMessage = nil
        } catch {
            let cause = error.localizedDescription
            let backupURL = indexURL.deletingLastPathComponent().appendingPathComponent(
                "index.corrupt-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString).json"
            )
            do {
                let attributes = try FileManager.default.attributesOfItem(atPath: indexURL.path)
                guard attributes[.type] as? FileAttributeType == .typeRegular else {
                    throw OverrideError.storageError("索引路径不是普通文件，未覆盖该路径。")
                }
                try FileManager.default.copyItem(at: indexURL, to: backupURL)
                lastErrorMessage = "覆写索引读取失败，已备份：\(backupURL.path)。\n原因：\(cause)"
            } catch {
                indexWriteBlocked = true
                lastErrorMessage = "覆写索引读取失败且备份失败，已禁止覆盖原索引。\n读取失败：\(cause)\n备份失败：\(error.localizedDescription)"
            }
            scripts = []
        }
    }

    private func saveScriptIndex() throws {
        guard !indexWriteBlocked else {
            throw OverrideError.storageError(lastErrorMessage ?? "索引备份未成功，禁止覆盖。")
        }
        let document = OverrideIndexDocument(scripts: scripts)
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(document)
            try fileStorage.writeDataAtomically(data, to: fileStorage.overridesIndexURL)
        } catch {
            lastErrorMessage = "保存覆写索引失败：\(error.localizedDescription)"
            throw OverrideError.storageError(error.localizedDescription)
        }
    }

    private func persistNewScript(
        data: Data,
        suggestedName: String,
        sourceFileName: String?,
        source: OverrideScriptSource?
    ) throws -> OverrideScript {
        let baseName = normalizedName(suggestedName)
        guard !baseName.isEmpty else {
            throw OverrideError.invalidScript("脚本名称不能为空。")
        }

        let name = makeUniqueName(baseName: baseName)
        let scriptID = UUID()
        let fileName = "\(scriptID.uuidString).js"
        let destinationURL = fileStorage.overrideFileURL(fileName: fileName)

        do {
            try fileStorage.writeDataAtomically(data, to: destinationURL)
        } catch {
            throw OverrideError.storageError(error.localizedDescription)
        }

        let now = Date()
        let script = OverrideScript(
            id: scriptID,
            name: name,
            fileName: fileName,
            sourceFileName: sourceFileName,
            importedAt: now,
            updatedAt: now,
            fileSize: Int64(data.count),
            source: source
        )
        scripts.insert(script, at: 0)
        try saveScriptIndex()
        return script
    }

    private func validateScript(_ data: Data, name: String) async throws {
        let executionService = self.executionService
        do {
            try await Task.detached(priority: .userInitiated) {
                try executionService.validate(scriptData: data, scriptName: name)
            }.value
        } catch let error as OverrideError {
            throw error
        } catch {
            throw OverrideError.invalidScript(error.localizedDescription)
        }
    }

    private func validateRemoteURL(_ url: URL) throws {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            throw OverrideError.invalidRemoteURL
        }
    }

    private func downloadRemoteScript(
        from url: URL
    ) async throws -> (data: Data, fileName: String) {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("SingDeck/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue(
            "application/javascript, text/javascript, text/plain, */*",
            forHTTPHeaderField: "Accept"
        )

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                throw OverrideError.downloadFailed("服务器返回了无法识别的响应。")
            }
            guard (200..<300).contains(httpResponse.statusCode) else {
                throw OverrideError.downloadFailed(
                    "服务器返回 HTTP \(httpResponse.statusCode)。"
                )
            }
            guard data.count <= 8 * 1_024 * 1_024 else {
                throw OverrideError.downloadFailed("脚本超过 8 MB，已拒绝导入。")
            }

            let rawName = url.lastPathComponent
            let fileName = rawName.isEmpty ? (url.host ?? "remote.js") : rawName
            return (data, fileName)
        } catch let error as OverrideError {
            throw error
        } catch {
            throw OverrideError.downloadFailed(error.localizedDescription)
        }
    }

    private func resolvedFileURL(path: String, bookmark: Data?) -> URL {
        guard let bookmark else {
            return URL(fileURLWithPath: path)
        }

        var isStale = false
        if let resolved = try? URL(
            resolvingBookmarkData: bookmark,
            options: [.withSecurityScope],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) {
            return resolved
        }
        return URL(fileURLWithPath: path)
    }

    private func createBackupCopy(
        of sourceURL: URL,
        prefix: String
    ) throws -> OverrideBackupRecord {
        let data: Data
        do {
            data = try fileStorage.readData(at: sourceURL)
        } catch {
            throw OverrideError.storageError(error.localizedDescription)
        }

        let timestamp = Self.backupTimestampFormatter.string(from: Date())
        let safePrefix = sanitizedFileToken(prefix)
        var candidateName = "\(safePrefix)-\(timestamp).js"
        var candidateURL = fileStorage.overridesBackupDirectoryURL
            .appendingPathComponent(candidateName, isDirectory: false)
        var sequence = 1
        while fileStorage.fileExists(at: candidateURL) {
            candidateName = "\(safePrefix)-\(timestamp)-\(sequence).js"
            candidateURL = fileStorage.overridesBackupDirectoryURL
                .appendingPathComponent(candidateName, isDirectory: false)
            sequence += 1
        }

        do {
            try fileStorage.writeDataAtomically(data, to: candidateURL)
        } catch {
            throw OverrideError.storageError(error.localizedDescription)
        }
        return OverrideBackupRecord(
            fileURL: candidateURL,
            createdAt: fileStorage.modificationDate(at: candidateURL),
            fileSize: Int64(data.count)
        )
    }

    private func normalizedName(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func makeUniqueName(baseName: String) -> String {
        var index = 1
        while true {
            let candidate = index == 1 ? baseName : "\(baseName) (\(index))"
            let exists = scripts.contains {
                $0.name.localizedCaseInsensitiveCompare(candidate) == .orderedSame
            }
            if !exists {
                return candidate
            }
            index += 1
        }
    }

    private func sanitizedFileToken(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(
            CharacterSet(charactersIn: "-_")
        )
        let scalars = raw.unicodeScalars.map {
            allowed.contains($0) ? Character($0) : "-"
        }
        let collapsed = String(scalars)
            .replacingOccurrences(of: "--+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return collapsed.isEmpty ? "override" : String(collapsed.prefix(40))
    }
}
