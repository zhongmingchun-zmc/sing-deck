import Combine
import Foundation

/// 配置管理应用服务：负责 JSON 导入、sing-box 校验、列表持久化、安全切换（含内核重启处理）与备份。
@MainActor
final class ProfileService: ObservableObject, ProfileManaging {
    private struct ProfileIndexDocument: Codable {
        var activeProfileID: UUID?
        var profiles: [ConfigProfile]
    }

    private struct ImportMetadata {
        var expiry: Date?
        var usedBytes: Int64?
        var totalBytes: Int64?
    }

    private struct ImportPayload {
        let data: Data
        let sourceFileName: String
        let source: ConfigProfileSource
        let metadata: ImportMetadata
        let remoteUserAgent: String?
    }

    private struct RemoteProfilePayload {
        let data: Data
        let metadata: ImportMetadata
    }

    @Published private(set) var profiles: [ConfigProfile] = []
    @Published private(set) var activeProfileID: UUID?
    @Published private(set) var backups: [ConfigBackupRecord] = []
    @Published private(set) var lastRemoteConversionSummary: String?
    /// 「UserDefaults 活动路径 / 索引 activeProfileID / 内核 activeConfigURL」三处状态不一致时的提醒。
    @Published private(set) var activeConfigConsistencyWarning: String?
    @Published private(set) var lastIndexLoadError: String?
    @Published private(set) var lastErrorMessage: String?

    private var indexWriteBlocked = false
    private let fileStorage: any FileStoring
    private let singBoxManager: any SingBoxManaging
    private let systemProxyCoordinator: (any SystemProxyCoordinating)?

    private static let backupTimestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }()

    var activeProfile: ConfigProfile? {
        guard let activeProfileID else { return nil }
        return profiles.first { $0.id == activeProfileID }
    }

    var activeConfigURL: URL {
        singBoxManager.activeConfigURL
    }

    var defaultActiveConfigURL: URL {
        fileStorage.defaultActiveConfigURL
    }

    var backupsDirectoryURL: URL {
        fileStorage.configsBackupDirectoryURL
    }

    var profilesDirectoryURL: URL {
        fileStorage.profilesDirectoryURL
    }

    var isCoreRunning: Bool {
        (singBoxManager.state.isRunning || singBoxManager.state == .starting)
            && !singBoxManager.isBootstrapMode
    }

    init(
        fileStorage: any FileStoring,
        singBoxManager: any SingBoxManaging,
        systemProxyCoordinator: (any SystemProxyCoordinating)? = nil
    ) {
        self.fileStorage = fileStorage
        self.singBoxManager = singBoxManager
        self.systemProxyCoordinator = systemProxyCoordinator
        reload()
    }

    /// 重新加载配置列表与备份列表；若首次进入且已有 `configs/active.json`，会无损登记一份初始档案。
    func reload() {
        do {
            try fileStorage.ensureDirectoriesExist()
        } catch {
            reportError("创建配置目录失败：\(error.localizedDescription)")
            return
        }
        loadProfileIndex()
        bootstrapFromExistingActiveConfigIfNeeded()
        refreshBackups()
        reconcileActiveConfigState()
    }

    func profileFileURL(for profile: ConfigProfile) -> URL {
        fileStorage.profileFileURL(fileName: profile.fileName)
    }

    /// 导入本地 JSON 配置文件：
    /// 1. 仅读取源文件，绝不修改用户原始文件；
    /// 2. 执行 JSON 格式检查与真实 `sing-box check` 校验；
    /// 3. 遇到同名配置时默认拒绝覆盖并抛出冲突错误，需用户显式确认。
    @discardableResult
    func importProfile(
        from sourceURL: URL,
        customName: String? = nil,
        conflictResolution: ProfileImportConflictResolution = .askConfirmation
    ) async throws -> ConfigProfile {
        try ensureDirectories()

        guard fileStorage.fileExists(at: sourceURL) else {
            throw ProfileError.sourceFileNotFound(sourceURL.path)
        }

        let rawData: Data
        do {
            rawData = try fileStorage.readData(at: sourceURL)
        } catch {
            throw ProfileError.storageError(error.localizedDescription)
        }

        try validateJSONSyntax(rawData)
        _ = try await validateWithKernel(fileURL: sourceURL)

        let bookmark = try? sourceURL.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        let payload = ImportPayload(
            data: rawData,
            sourceFileName: sourceURL.lastPathComponent,
            source: .file(path: sourceURL.path, bookmark: bookmark),
            metadata: ImportMetadata(),
            remoteUserAgent: nil
        )

        return try importPayload(
            payload,
            suggestedName: sourceURL.deletingPathExtension().lastPathComponent,
            customName: customName,
            conflictResolution: conflictResolution
        )
    }

    /// 导入订阅链接：下载后执行与本地文件相同的 JSON 和内核校验。
    @discardableResult
    func importRemoteProfile(
        from remoteURL: URL,
        customName: String? = nil,
        userAgent: String? = nil,
        conflictResolution: ProfileImportConflictResolution = .askConfirmation
    ) async throws -> ConfigProfile {
        try ensureDirectories()
        try validateRemoteURL(remoteURL)
        lastRemoteConversionSummary = nil

        let normalizedUserAgent = normalizedUserAgent(userAgent)
        let remotePayload = try await downloadRemoteProfile(
            from: remoteURL,
            userAgent: normalizedUserAgent
        )
        let prepared = try prepareRemotePayload(remotePayload)
        try validateJSONSyntax(prepared.data)

        let temporaryURL = fileStorage.cacheDirectoryURL
            .appendingPathComponent("profile-import-\(UUID().uuidString).json")
        try writeProfileData(prepared.data, to: temporaryURL)
        defer { try? fileStorage.removeItemIfExists(at: temporaryURL) }

        _ = try await validateWithKernel(fileURL: temporaryURL)

        let payload = ImportPayload(
            data: prepared.data,
            sourceFileName: remoteURL.host ?? remoteURL.absoluteString,
            source: .remote(url: remoteURL.absoluteString),
            metadata: remotePayload.metadata,
            remoteUserAgent: normalizedUserAgent
        )

        lastRemoteConversionSummary = prepared.summary

        return try importPayload(
            payload,
            suggestedName: remoteURL.host ?? "新配置",
            customName: customName,
            conflictResolution: conflictResolution
        )
    }

    /// 按原始来源重新读取配置文件或下载订阅，校验通过后再更新托管副本。
    @discardableResult
    func refreshProfile(_ profile: ConfigProfile) async throws -> ConfigProfile {
        try ensureDirectories()
        guard let index = profiles.firstIndex(where: { $0.id == profile.id }) else {
            throw ProfileError.profileNotFound(profile.name)
        }
        let source = profile.source ?? .file(
            path: profileFileURL(for: profile).path,
            bookmark: nil
        )

        let payload: ImportPayload

        switch source {
        case .file(let path, let bookmark):
            let resolvedURL = resolvedFileURL(path: path, bookmark: bookmark)
            let shouldStopAccessing = resolvedURL.startAccessingSecurityScopedResource()
            defer {
                if shouldStopAccessing {
                    resolvedURL.stopAccessingSecurityScopedResource()
                }
            }

            guard fileStorage.fileExists(at: resolvedURL) else {
                throw ProfileError.sourceFileNotFound(resolvedURL.path)
            }

            let data: Data
            do {
                data = try fileStorage.readData(at: resolvedURL)
            } catch {
                throw ProfileError.storageError(error.localizedDescription)
            }

            try validateJSONSyntax(data)
            _ = try await validateWithKernel(fileURL: resolvedURL)
            payload = ImportPayload(
                data: data,
                sourceFileName: resolvedURL.lastPathComponent,
                source: source,
                metadata: ImportMetadata(),
                remoteUserAgent: nil
            )

        case .remote(let rawURL):
            guard let remoteURL = URL(string: rawURL) else {
                throw ProfileError.invalidRemoteURL
            }
            try validateRemoteURL(remoteURL)

            let remotePayload = try await downloadRemoteProfile(
                from: remoteURL,
                userAgent: profile.remoteUserAgent
            )
            let prepared = try prepareRemotePayload(remotePayload)
            try validateJSONSyntax(prepared.data)

            let temporaryURL = fileStorage.cacheDirectoryURL
                .appendingPathComponent("profile-refresh-\(UUID().uuidString).json")
            try writeProfileData(prepared.data, to: temporaryURL)
            defer { try? fileStorage.removeItemIfExists(at: temporaryURL) }

            _ = try await validateWithKernel(fileURL: temporaryURL)
            payload = ImportPayload(
                data: prepared.data,
                sourceFileName: remoteURL.host ?? remoteURL.absoluteString,
                source: source,
                metadata: remotePayload.metadata,
                remoteUserAgent: profile.remoteUserAgent
            )
            lastRemoteConversionSummary = prepared.summary
        }

        try writeProfileData(payload.data, to: profileFileURL(for: profile))

        let now = Date()
        var updated = profiles[index]
        updated.sourceFileName = payload.sourceFileName
        updated.source = source
        updated.updatedAt = now
        updated.fileSize = Int64(payload.data.count)
        updated.lastValidatedAt = now
        if case .remote = source {
            updated.expiry = payload.metadata.expiry
            updated.usedBytes = payload.metadata.usedBytes
            updated.totalBytes = payload.metadata.totalBytes
            updated.remoteUserAgent = payload.remoteUserAgent
        }
        profiles[index] = updated
        try saveProfileIndex()
        return updated
    }

    /// 按界面当前顺序持久化配置列表。
    func reorderProfiles(byIDs orderedIDs: [UUID]) throws {
        let profilesByID = Dictionary(uniqueKeysWithValues: profiles.map { ($0.id, $0) })
        let reordered = orderedIDs.compactMap { profilesByID[$0] }
        guard reordered.count == profiles.count,
              Set(orderedIDs) == Set(profilesByID.keys) else {
            throw ProfileError.profileNotFound("配置列表顺序无效")
        }

        profiles = reordered
        try saveProfileIndex()
    }

    /// 为一个配置关联覆写脚本；传入 nil 表示不使用覆写。
    func setOverrideScript(
        _ scriptID: UUID?,
        for profileID: UUID
    ) throws {
        guard let index = profiles.firstIndex(where: { $0.id == profileID }) else {
            throw ProfileError.profileNotFound(profileID.uuidString)
        }
        guard profiles[index].overrideScriptID != scriptID else {
            return
        }

        profiles[index].overrideScriptID = scriptID
        try saveProfileIndex()
    }

    /// 重命名配置档案的显示名称。
    /// 只修改档案元数据，不移动、不改名受管理副本，也不会触碰原始导入文件。
    @discardableResult
    func renameProfile(
        _ profileID: UUID,
        to rawName: String
    ) throws -> ConfigProfile {
        try ensureDirectories()

        guard let index = profiles.firstIndex(where: { $0.id == profileID }) else {
            throw ProfileError.profileNotFound(profileID.uuidString)
        }

        let current = profiles[index]
        let requested = normalizedName(rawName)
        guard !requested.isEmpty else {
            throw ProfileError.emptyProfileName
        }

        if requested == current.name {
            return current
        }

        if let conflicting = profiles.first(where: {
            guard $0.id != profileID else { return false }
            return $0.name.localizedCaseInsensitiveCompare(requested) == .orderedSame
        }) {
            throw ProfileError.duplicateProfileName(
                existing: conflicting,
                suggestedCopyName: makeUniqueCopyName(baseName: requested)
            )
        }

        var updated = current
        updated.name = requested
        updated.updatedAt = Date()
        profiles[index] = updated

        do {
            try saveProfileIndex()
        } catch {
            profiles[index] = current
            throw error
        }

        return updated
    }

    /// 脚本被删除后清理所有配置中的失效关联。
    func clearOverrideAssociations(scriptID: UUID) throws {
        var didChange = false
        for index in profiles.indices
        where profiles[index].overrideScriptID == scriptID {
            profiles[index].overrideScriptID = nil
            didChange = true
        }
        guard didChange else { return }
        try saveProfileIndex()
    }

    /// 清理索引中已不存在的脚本关联，避免启动时引用失效脚本。
    func sanitizeOverrideAssociations(validScriptIDs: Set<UUID>) throws {
        var didChange = false
        for index in profiles.indices {
            guard let scriptID = profiles[index].overrideScriptID,
                  !validScriptIDs.contains(scriptID) else {
                continue
            }
            profiles[index].overrideScriptID = nil
            didChange = true
        }
        guard didChange else { return }
        try saveProfileIndex()
    }

    /// 对配置列表中的指定档案执行 JSON 检查 + 真实 `sing-box check`。
    @discardableResult
    func validateProfile(_ profile: ConfigProfile) async throws -> SingBoxCheckResult {
        try ensureDirectories()
        let targetURL = profileFileURL(for: profile)
        guard fileStorage.fileExists(at: targetURL) else {
            throw ProfileError.profileNotFound(targetURL.path)
        }

        let data: Data
        do {
            data = try fileStorage.readData(at: targetURL)
        } catch {
            throw ProfileError.storageError(error.localizedDescription)
        }

        try validateJSONSyntax(data)
        let result = try await validateWithKernel(fileURL: targetURL)

        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[index].lastValidatedAt = result.checkedAt
            profiles[index].fileSize = Int64(data.count)
            do {
                try saveProfileIndex()
            } catch {
                reportError("配置校验通过，但保存校验记录失败：\(error.localizedDescription)")
                throw error
            }
        }

        return result
    }

    /// 切换生效配置（事务化）：
    /// 1. 切换前强制用 `sing-box check` 校验目标配置，校验失败不触碰任何状态；
    /// 2. 记录旧 `active.json` 内容、索引快照并自动备份，供失败后回滚；
    /// 3. 内核运行中时先停止内核，期间系统代理由 `SystemProxyCoordinating` 保持；
    /// 4. 覆盖 `configs/active.json`、更新索引并同步内核活动路径；
    /// 5. 重启内核失败时回滚旧配置与索引并尝试重启旧内核；回滚自身失败则显式报告回滚不完整。
    @discardableResult
    func switchProfile(_ profile: ConfigProfile) async throws -> ProfileSwitchResult {
        try ensureDirectories()
        let sourceProfileURL = profileFileURL(for: profile)
        guard fileStorage.fileExists(at: sourceProfileURL) else {
            throw ProfileError.profileNotFound(sourceProfileURL.path)
        }

        let targetData: Data
        do {
            targetData = try fileStorage.readData(at: sourceProfileURL)
        } catch {
            throw ProfileError.storageError(error.localizedDescription)
        }

        // 第一步：切换前必须通过完整校验（JSON + sing-box check），失败时什么都不修改。
        try validateJSONSyntax(targetData)
        let checkResult = try await validateWithKernel(fileURL: sourceProfileURL)

        let activeURL = fileStorage.defaultActiveConfigURL

        // 事务起点：记录旧 active.json 内容、索引快照与备份，供失败后回滚。
        let previousData: Data? = fileStorage.fileExists(at: activeURL)
            ? try fileStorage.readData(at: activeURL)
            : nil
        let previousProfileID = activeProfileID
        let previousProfiles = profiles
        let previousManagerConfigURL = singBoxManager.activeConfigURL
        var backupURL: URL?
        if fileStorage.fileExists(at: activeURL) {
            let record = try createBackupCopy(of: activeURL, prefix: "active-before-switch")
            backupURL = record.fileURL
        }

        let shouldRestart = singBoxManager.state.isRunning
            || singBoxManager.state == .starting
        if shouldRestart {
            systemProxyCoordinator?.beginCoreRestart()
        }

        // 标记“active.json 与索引已开始被修改”；此后任何失败都必须走完整回滚。
        var didMutateDeployment = false
        do {
            // 第二步：停止内核；切换期间系统代理保持受管状态，不会被自动恢复。
            if shouldRestart {
                try await singBoxManager.stop()
            }

            // 第三步：原子写入 active.json 并同步内核活动路径。
            try writeProfileData(targetData, to: activeURL)
            singBoxManager.setActiveConfigURL(activeURL)

            didMutateDeployment = true
            activeProfileID = profile.id
            if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
                profiles[index].lastValidatedAt = checkResult.checkedAt
                profiles[index].fileSize = Int64(targetData.count)
                profiles[index].updatedAt = Date()
            }
            try saveProfileIndex()
            refreshBackups()

            // 第四步：若内核原先在运行，重启以使新配置生效。
            if shouldRestart {
                do {
                    try await singBoxManager.start()
                } catch {
                    return await rollbackAfterCoreStartFailure(
                        attemptedProfile: profile,
                        previousData: previousData,
                        previousProfileID: previousProfileID,
                        previousProfiles: previousProfiles,
                        previousManagerConfigURL: previousManagerConfigURL,
                        activeURL: activeURL,
                        backupURL: backupURL,
                        coreError: error.localizedDescription
                    )
                }
                await systemProxyCoordinator?.endCoreRestartAndReapply()
            }

            let updatedProfile = profiles.first(where: { $0.id == profile.id }) ?? profile
            if shouldRestart {
                return .switchedWithRestart(profile: updatedProfile, backupURL: backupURL)
            }
            return .switchedWithoutRestart(profile: updatedProfile, backupURL: backupURL)
        } catch {
            if didMutateDeployment {
                // 索引保存或后续步骤失败：active.json 已被覆盖，必须完整回滚。
                return await rollbackAfterCoreStartFailure(
                    attemptedProfile: profile,
                    previousData: previousData,
                    previousProfileID: previousProfileID,
                    previousProfiles: previousProfiles,
                    previousManagerConfigURL: previousManagerConfigURL,
                    activeURL: activeURL,
                    backupURL: backupURL,
                    coreError: error.localizedDescription
                )
            }
            // 停止内核或首次写入失败：active.json / 索引未被修改，只需结束代理协调。
            if shouldRestart {
                await systemProxyCoordinator?.endCoreRestartAndReapply()
            }
            throw error
        }
    }

    /// 新内核启动或部署失败后的回滚：恢复 active.json、索引与内核活动路径，并尝试重启旧内核。
    private func rollbackAfterCoreStartFailure(
        attemptedProfile: ConfigProfile,
        previousData: Data?,
        previousProfileID: UUID?,
        previousProfiles: [ConfigProfile],
        previousManagerConfigURL: URL,
        activeURL: URL,
        backupURL: URL?,
        coreError: String
    ) async -> ProfileSwitchResult {
        // 恢复内核活动路径（含用户自定义 active.json 路径）与覆写/校验状态。
        singBoxManager.setActiveConfigURL(previousManagerConfigURL)

        profiles = previousProfiles
        activeProfileID = previousProfileID
        var rollbackMessages: [String] = []
        do {
            try saveProfileIndex()
        } catch {
            rollbackMessages.append("恢复配置索引失败：\(error.localizedDescription)")
        }

        if let previousData {
            do {
                try writeProfileData(previousData, to: activeURL)
            } catch {
                rollbackMessages.append("恢复 active.json 失败：\(error.localizedDescription)")
            }
        } else {
            do {
                try fileStorage.removeItemIfExists(at: activeURL)
            } catch {
                rollbackMessages.append("移除本次新增 active.json 失败：\(error.localizedDescription)")
            }
        }
        refreshBackups()

        var oldCoreRunning = false
        do {
            try await singBoxManager.start()
            oldCoreRunning = singBoxManager.state.isRunning
        } catch {
            reportError("已回滚配置但旧内核重启失败：\(error.localizedDescription)")
            if !fileStorage.fileExists(at: activeURL) {
                try? await singBoxManager.startBootstrap()
            }
        }

        await systemProxyCoordinator?.endCoreRestartAndReapply()

        let trimmedCoreError = coreError.isEmpty ? "未知错误" : coreError
        if rollbackMessages.isEmpty {
            return .rolledBack(
                profile: attemptedProfile,
                backupURL: backupURL,
                coreError: trimmedCoreError,
                oldCoreRunning: oldCoreRunning
            )
        }
        return .rollbackIncomplete(
            profile: attemptedProfile,
            backupURL: backupURL,
            rollbackError: rollbackMessages.joined(separator: "；"),
            coreError: trimmedCoreError
        )
    }

    /// 校正「UserDefaults 活动路径 / 索引 activeProfileID / 内核 activeConfigURL」三处状态。
    ///
    /// 以受管 `active.json` 与内核路径为事实；发现不一致时只在 UI 提醒，不静默覆盖任何一方。
    private func reconcileActiveConfigState() {
        let managedPath = singBoxManager.activeConfigURL
            .standardizedFileURL
            .path
        let defaultPath = fileStorage.defaultActiveConfigURL
            .standardizedFileURL
            .path

        if managedPath != defaultPath {
            activeConfigConsistencyWarning =
                "内核配置路径（\(managedPath)）与受管 active.json（\(defaultPath)）不一致；"
                + "切换配置时会写回受管 active.json。"
            return
        }

        if let activeProfileID {
            if !profiles.contains(where: { $0.id == activeProfileID }) {
                activeConfigConsistencyWarning =
                    "配置索引登记的当前生效配置已不存在，请重新选择配置。"
            } else {
                activeConfigConsistencyWarning = nil
            }
        } else if fileStorage.fileExists(at: fileStorage.defaultActiveConfigURL),
                  !profiles.isEmpty {
            activeConfigConsistencyWarning =
                "存在生效配置文件，但索引未登记当前配置；请在配置列表中重新选择。"
        } else {
            activeConfigConsistencyWarning = nil
        }
    }

    /// 删除指定配置档案（删除前先备份到 `configs/backup/`；禁止删除运行中的当前生效配置）。
    @discardableResult
    func deleteProfile(_ profile: ConfigProfile) throws -> URL? {
        try ensureDirectories()

        if activeProfileID == profile.id && isCoreRunning {
            throw ProfileError.cannotDeleteRunningActiveProfile
        }

        guard let index = profiles.firstIndex(where: { $0.id == profile.id }) else {
            throw ProfileError.profileNotFound(profile.name)
        }

        let fileURL = profileFileURL(for: profile)
        var backupURL: URL?
        if fileStorage.fileExists(at: fileURL) {
            let record = try createBackupCopy(
                of: fileURL,
                prefix: "deleted-\(sanitizedFileToken(profile.name))"
            )
            backupURL = record.fileURL
            do {
                try fileStorage.removeItemIfExists(at: fileURL)
            } catch {
                throw ProfileError.storageError(error.localizedDescription)
            }
        }

        profiles.remove(at: index)
        if activeProfileID == profile.id {
            activeProfileID = nil
        }

        try saveProfileIndex()
        refreshBackups()
        return backupURL
    }

    /// 手动为当前生效配置创建一份时间戳备份。
    @discardableResult
    func createBackupOfActiveConfig(prefix: String = "manual-active") throws -> ConfigBackupRecord {
        try ensureDirectories()
        let activeURL = singBoxManager.activeConfigURL
        guard fileStorage.fileExists(at: activeURL) else {
            throw ProfileError.activeConfigMissing(activeURL.path)
        }

        let record = try createBackupCopy(of: activeURL, prefix: prefix)
        refreshBackups()
        return record
    }

    /// 将指定备份文件经校验后另存为配置列表中的一份配置，不静默覆盖现有配置。
    @discardableResult
    func restoreBackupAsProfile(_ backup: ConfigBackupRecord) async throws -> ConfigProfile {
        let baseName = backup.fileURL.deletingPathExtension().lastPathComponent
        return try await importProfile(
            from: backup.fileURL,
            customName: baseName,
            conflictResolution: .keepBothAsCopy
        )
    }

    func refreshBackups() {
        let jsonURLs: [URL]
        do {
            jsonURLs = try FileManager.default.contentsOfDirectory(
                at: fileStorage.configsBackupDirectoryURL,
                includingPropertiesForKeys: nil
            ).filter { $0.pathExtension.lowercased() == "json" && fileStorage.fileExists(at: $0) }
        } catch {
            reportError("读取配置备份目录失败：\(error.localizedDescription)")
            return
        }
        backups = jsonURLs
            .map { url in
                ConfigBackupRecord(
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
            throw ProfileError.storageError(error.localizedDescription)
        }
    }

    /// 组合根等调用方可报告启动维护失败，页面直接读取服务错误。
    func reportError(_ message: String) {
        lastErrorMessage = message
    }

    private func loadProfileIndex() {
        let indexURL = fileStorage.profilesIndexURL
        indexWriteBlocked = false
        guard FileManager.default.fileExists(atPath: indexURL.path) else {
            profiles = []
            activeProfileID = nil
            lastIndexLoadError = nil
            return
        }

        do {
            let data = try fileStorage.readData(at: indexURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let document = try decoder.decode(ProfileIndexDocument.self, from: data)

            // 过滤掉底层文件已不存在的无效记录。
            let validProfiles = document.profiles.compactMap { item -> ConfigProfile? in
                let url = fileStorage.profileFileURL(fileName: item.fileName)
                guard fileStorage.fileExists(at: url) else { return nil }
                var copy = item
                copy.fileSize = fileStorage.fileSize(at: url)
                if copy.source == nil {
                    copy.source = .file(path: url.path, bookmark: nil)
                }
                return copy
            }

            profiles = validProfiles
            if let activeID = document.activeProfileID,
               validProfiles.contains(where: { $0.id == activeID }) {
                activeProfileID = activeID
            } else {
                activeProfileID = nil
            }
            lastIndexLoadError = nil
        } catch {
            let cause = error.localizedDescription
            // 保留原文件，备份成功后才允许下一次保存替换损坏索引。
            // UUID 防止同一秒多次加载覆盖已有取证文件。
            let backupURL = indexURL.deletingLastPathComponent().appendingPathComponent(
                "index.corrupt-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString).json"
            )
            do {
                let attributes = try FileManager.default.attributesOfItem(atPath: indexURL.path)
                guard attributes[.type] as? FileAttributeType == .typeRegular else {
                    throw ProfileError.storageError("索引路径不是普通文件，未覆盖该路径。")
                }
                try FileManager.default.copyItem(at: indexURL, to: backupURL)
                lastIndexLoadError =
                    "配置索引读取失败，已保留损坏文件备份：\(backupURL.path)。可重新导入配置。\n原因：\(cause)"
            } catch {
                indexWriteBlocked = true
                lastIndexLoadError =
                    "配置索引读取失败，且备份未成功；已禁止覆盖原索引。\n读取失败：\(cause)\n备份失败：\(error.localizedDescription)"
            }
            profiles = []
            activeProfileID = nil
        }
    }

    /// 首次进入 Phase 3 时，如果 `profiles/index.json` 尚不存在且 `configs/active.json` 已有真实配置，
    /// 复制一份无损快照登记为初始档案，不修改也不覆盖原有 `active.json`。
    private func bootstrapFromExistingActiveConfigIfNeeded() {
        guard !indexWriteBlocked,
              lastIndexLoadError == nil,
              !fileStorage.fileExists(at: fileStorage.profilesIndexURL),
              profiles.isEmpty,
              fileStorage.fileExists(at: fileStorage.defaultActiveConfigURL) else {
            return
        }

        let data: Data
        do {
            data = try fileStorage.readData(at: fileStorage.defaultActiveConfigURL)
            _ = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            reportError("登记已有生效配置失败：\(error.localizedDescription)")
            return
        }

        let now = Date()
        let profileID = UUID()
        let fileName = "\(profileID.uuidString).json"
        let destinationURL = fileStorage.profileFileURL(fileName: fileName)

        do {
            try fileStorage.writeDataAtomically(data, to: destinationURL)
            let profile = ConfigProfile(
                id: profileID,
                name: "当前生效配置",
                fileName: fileName,
                sourceFileName: "active.json",
                importedAt: now,
                updatedAt: now,
                fileSize: Int64(data.count),
                lastValidatedAt: nil,
                source: .file(path: destinationURL.path, bookmark: nil)
            )
            profiles = [profile]
            activeProfileID = profile.id
            try saveProfileIndex()
        } catch {
            reportError("登记已有生效配置失败：\(error.localizedDescription)")
        }
    }

    private func saveProfileIndex() throws {
        guard !indexWriteBlocked else {
            throw ProfileError.storageError(lastIndexLoadError ?? "索引备份未成功，禁止覆盖。")
        }
        let document = ProfileIndexDocument(
            activeProfileID: activeProfileID,
            profiles: profiles
        )
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(document)
            try fileStorage.writeDataAtomically(data, to: fileStorage.profilesIndexURL)
            lastErrorMessage = nil
        } catch {
            reportError("保存配置索引失败：\(error.localizedDescription)")
            throw ProfileError.storageError(error.localizedDescription)
        }
    }

    private func importPayload(
        _ payload: ImportPayload,
        suggestedName: String,
        customName: String?,
        conflictResolution: ProfileImportConflictResolution
    ) throws -> ConfigProfile {
        let baseName = normalizedName(customName ?? suggestedName)
        guard !baseName.isEmpty else {
            throw ProfileError.emptyProfileName
        }

        let existingIndex = profiles.firstIndex {
            $0.name.localizedCaseInsensitiveCompare(baseName) == .orderedSame
        }
        let now = Date()

        if let existingIndex {
            let existing = profiles[existingIndex]
            let suggestedCopyName = makeUniqueCopyName(baseName: baseName)

            switch conflictResolution {
            case .askConfirmation:
                throw ProfileError.duplicateProfileName(
                    existing: existing,
                    suggestedCopyName: suggestedCopyName
                )

            case .overwriteExisting:
                let existingURL = profileFileURL(for: existing)
                if fileStorage.fileExists(at: existingURL) {
                    _ = try createBackupCopy(
                        of: existingURL,
                        prefix: "profile-overwrite-\(sanitizedFileToken(existing.name))"
                    )
                }

                try writeProfileData(payload.data, to: existingURL)

                var updated = existing
                updated.sourceFileName = payload.sourceFileName
                updated.source = payload.source
                updated.updatedAt = now
                updated.fileSize = Int64(payload.data.count)
                updated.lastValidatedAt = now
                updated.expiry = payload.metadata.expiry
                updated.usedBytes = payload.metadata.usedBytes
                updated.totalBytes = payload.metadata.totalBytes
                updated.remoteUserAgent = payload.remoteUserAgent
                profiles[existingIndex] = updated

                try saveProfileIndex()
                refreshBackups()
                return updated

            case .keepBothAsCopy:
                return try persistNewProfile(
                    name: suggestedCopyName,
                    sourceFileName: payload.sourceFileName,
                    source: payload.source,
                    metadata: payload.metadata,
                    data: payload.data,
                    validatedAt: now,
                    remoteUserAgent: payload.remoteUserAgent
                )
            }
        }

        return try persistNewProfile(
            name: baseName,
            sourceFileName: payload.sourceFileName,
            source: payload.source,
            metadata: payload.metadata,
            data: payload.data,
            validatedAt: now,
            remoteUserAgent: payload.remoteUserAgent
        )
    }

    private func persistNewProfile(
        name: String,
        sourceFileName: String?,
        source: ConfigProfileSource?,
        metadata: ImportMetadata,
        data: Data,
        validatedAt: Date,
        remoteUserAgent: String?
    ) throws -> ConfigProfile {
        let profileID = UUID()
        let fileName = "\(profileID.uuidString).json"
        let destinationURL = fileStorage.profileFileURL(fileName: fileName)

        try writeProfileData(data, to: destinationURL)

        let profile = ConfigProfile(
            id: profileID,
            name: name,
            fileName: fileName,
            sourceFileName: sourceFileName,
            importedAt: validatedAt,
            updatedAt: validatedAt,
            fileSize: Int64(data.count),
            lastValidatedAt: validatedAt,
            source: source,
            expiry: metadata.expiry,
            usedBytes: metadata.usedBytes,
            totalBytes: metadata.totalBytes,
            remoteUserAgent: remoteUserAgent
        )
        profiles.insert(profile, at: 0)
        try saveProfileIndex()
        return profile
    }

    private func validateRemoteURL(_ url: URL) throws {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            throw ProfileError.invalidRemoteURL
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

    /// 生成“查看配置模板”展示用的 sing-box JSON。
    func clashTemplatePreviewText() throws -> String {
        try ClashSubscriptionConverter.templateJSON(
            baseConfig: clashTemplateBaseConfig()
        )
    }

    private func prepareRemotePayload(
        _ payload: RemoteProfilePayload
    ) throws -> (data: Data, summary: String?) {
        if (try? JSONSerialization.jsonObject(with: payload.data, options: [])) != nil {
            return (payload.data, nil)
        }

        guard ClashSubscriptionConverter.looksLikeClashSubscription(
            payload.data
        ) else {
            throw ProfileError.unsupportedSubscription(
                ClashSubscriptionError.unrecognizedFormat.localizedDescription
            )
        }

        do {
            let result = try ClashSubscriptionConverter.convert(
                data: payload.data,
                baseConfig: clashTemplateBaseConfig()
            )
            var summary = "已将 Clash 订阅转换为 sing-box（\(result.convertedNodeCount) 个节点）。"
            if !result.skippedNodeNames.isEmpty {
                let names = result.skippedNodeNames
                    .prefix(5)
                    .joined(separator: "、")
                summary += " 已跳过 \(result.skippedNodeNames.count) 个不支持的节点：\(names)。"
            }
            return (result.configData, summary)
        } catch {
            throw ProfileError.unsupportedSubscription(error.localizedDescription)
        }
    }

    private func clashTemplateBaseConfig() -> [String: Any] {
        var candidates: [URL] = [activeConfigURL]
        candidates.append(contentsOf: profiles.map { profileFileURL(for: $0) })

        for url in candidates {
            guard fileStorage.fileExists(at: url),
                  let data = try? fileStorage.readData(at: url),
                  let object = try? JSONSerialization.jsonObject(with: data),
                  let dictionary = object as? [String: Any] else {
                continue
            }
            return dictionary
        }

        return ClashSubscriptionConverter.fallbackBaseConfig()
    }

    private func normalizedUserAgent(_ raw: String?) -> String? {
        guard let raw else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func downloadRemoteProfile(
        from url: URL,
        userAgent: String?
    ) async throws -> RemoteProfilePayload {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(
            normalizedUserAgent(userAgent) ?? "SingDeck/1.0",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue("*/*", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                throw ProfileError.downloadFailed("服务器返回了无法识别的响应。")
            }
            guard (200..<300).contains(httpResponse.statusCode) else {
                throw ProfileError.downloadFailed("服务器返回 HTTP \(httpResponse.statusCode)。")
            }

            return RemoteProfilePayload(
                data: data,
                metadata: parseSubscriptionMetadata(from: httpResponse)
            )
        } catch let error as ProfileError {
            throw error
        } catch {
            throw ProfileError.downloadFailed(error.localizedDescription)
        }
    }

    private func parseSubscriptionMetadata(
        from response: HTTPURLResponse
    ) -> ImportMetadata {
        guard let rawValue = response.value(
            forHTTPHeaderField: "subscription-userinfo"
        ) else {
            return ImportMetadata()
        }

        var fields: [String: Int64] = [:]
        for component in rawValue.split(separator: ";") {
            let pair = component.split(separator: "=", maxSplits: 1)
            guard pair.count == 2 else { continue }
            let key = pair[0]
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let rawValue = pair[1]
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            if let value = Int64(rawValue) {
                fields[key] = value
            }
        }

        let upload = fields["upload"]
        let download = fields["download"]
        let usedBytes = (upload != nil || download != nil)
            ? (upload ?? 0) + (download ?? 0)
            : nil
        let expiry: Date?
        if let expire = fields["expire"], expire > 0 {
            expiry = Date(timeIntervalSince1970: TimeInterval(expire))
        } else {
            expiry = nil
        }

        return ImportMetadata(
            expiry: expiry,
            usedBytes: usedBytes,
            totalBytes: fields["total"]
        )
    }

    private func validateJSONSyntax(_ data: Data) throws {
        do {
            _ = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw ProfileError.invalidJSON(error.localizedDescription)
        }
    }

    private func validateWithKernel(fileURL: URL) async throws -> SingBoxCheckResult {
        do {
            return try await singBoxManager.validateConfiguration(at: fileURL)
        } catch let error as SingBoxError {
            switch error {
            case .validationFailed(let exitCode, let message):
                throw ProfileError.validationFailed(exitCode: exitCode, message: message)
            case .invalidJSON(let detail):
                throw ProfileError.invalidJSON(detail)
            default:
                throw ProfileError.validationFailed(exitCode: -1, message: error.localizedDescription)
            }
        } catch {
            throw ProfileError.validationFailed(exitCode: -1, message: error.localizedDescription)
        }
    }

    private func writeProfileData(_ data: Data, to url: URL) throws {
        do {
            try fileStorage.writeDataAtomically(data, to: url)
        } catch {
            throw ProfileError.storageError(error.localizedDescription)
        }
    }

    private func createBackupCopy(of sourceURL: URL, prefix: String) throws -> ConfigBackupRecord {
        let data: Data
        do {
            data = try fileStorage.readData(at: sourceURL)
        } catch {
            throw ProfileError.storageError(error.localizedDescription)
        }

        let timestamp = Self.backupTimestampFormatter.string(from: Date())
        let safePrefix = sanitizedFileToken(prefix)
        var candidateName = "\(safePrefix)-\(timestamp).json"
        var candidateURL = fileStorage.configsBackupDirectoryURL.appendingPathComponent(candidateName, isDirectory: false)
        var sequence = 1
        while fileStorage.fileExists(at: candidateURL) {
            candidateName = "\(safePrefix)-\(timestamp)-\(sequence).json"
            candidateURL = fileStorage.configsBackupDirectoryURL.appendingPathComponent(candidateName, isDirectory: false)
            sequence += 1
        }

        try writeProfileData(data, to: candidateURL)
        return ConfigBackupRecord(
            fileURL: candidateURL,
            createdAt: fileStorage.modificationDate(at: candidateURL),
            fileSize: Int64(data.count)
        )
    }

    private func normalizedName(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func makeUniqueCopyName(baseName: String) -> String {
        var index = 2
        while true {
            let candidate = "\(baseName) (\(index))"
            let exists = profiles.contains {
                $0.name.localizedCaseInsensitiveCompare(candidate) == .orderedSame
            }
            if !exists {
                return candidate
            }
            index += 1
        }
    }

    private func sanitizedFileToken(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let scalars = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let collapsed = String(scalars)
            .replacingOccurrences(of: "--+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return collapsed.isEmpty ? "config" : String(collapsed.prefix(40))
    }

}
