import Foundation

/// 管理 SingDeck 在 `~/Library/Application Support/SingDeck/` 下的目录与文件访问。
final class FileStorage: FileStoring {
    let rootDirectoryURL: URL

    var coreDirectoryURL: URL {
        rootDirectoryURL.appendingPathComponent("core", isDirectory: true)
    }

    var singBoxExecutableURL: URL {
        coreDirectoryURL.appendingPathComponent("sing-box", isDirectory: false)
    }

    var configsDirectoryURL: URL {
        rootDirectoryURL.appendingPathComponent("configs", isDirectory: true)
    }

    var defaultActiveConfigURL: URL {
        configsDirectoryURL.appendingPathComponent("active.json", isDirectory: false)
    }

    var bootstrapConfigURL: URL {
        configsDirectoryURL.appendingPathComponent("bootstrap.json", isDirectory: false)
    }

    var configsBackupDirectoryURL: URL {
        configsDirectoryURL.appendingPathComponent("backup", isDirectory: true)
    }

    var profilesDirectoryURL: URL {
        rootDirectoryURL.appendingPathComponent("profiles", isDirectory: true)
    }

    var profilesIndexURL: URL {
        profilesDirectoryURL.appendingPathComponent("index.json", isDirectory: false)
    }

    var overridesDirectoryURL: URL {
        rootDirectoryURL.appendingPathComponent("overrides", isDirectory: true)
    }

    var overridesIndexURL: URL {
        overridesDirectoryURL.appendingPathComponent("index.json", isDirectory: false)
    }

    var overridesBackupDirectoryURL: URL {
        overridesDirectoryURL.appendingPathComponent("backup", isDirectory: true)
    }

    var runtimeConfigDirectoryURL: URL {
        configsDirectoryURL.appendingPathComponent("runtime", isDirectory: true)
    }

    var runtimeActiveConfigURL: URL {
        runtimeConfigDirectoryURL.appendingPathComponent(
            "active-runtime.json",
            isDirectory: false
        )
    }

    var geoDirectoryURL: URL {
        rootDirectoryURL.appendingPathComponent("geo", isDirectory: true)
    }

    var geoManifestURL: URL {
        geoDirectoryURL.appendingPathComponent("manifest.json", isDirectory: false)
    }

    var geoDownloadsDirectoryURL: URL {
        cacheDirectoryURL.appendingPathComponent("geo-downloads", isDirectory: true)
    }

    var logsDirectoryURL: URL {
        rootDirectoryURL.appendingPathComponent("logs", isDirectory: true)
    }

    var singBoxLogFileURL: URL {
        logsDirectoryURL.appendingPathComponent("sing-box.log", isDirectory: false)
    }

    var cacheDirectoryURL: URL {
        rootDirectoryURL.appendingPathComponent("cache", isDirectory: true)
    }

    var systemProxySnapshotURL: URL {
        cacheDirectoryURL.appendingPathComponent("system-proxy-snapshot.json", isDirectory: false)
    }

    init(rootDirectoryURL: URL? = nil) {
        if let customRoot = rootDirectoryURL {
            self.rootDirectoryURL = customRoot
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                    .appendingPathComponent("Library/Application Support", isDirectory: true)
            self.rootDirectoryURL = base.appendingPathComponent("SingDeck", isDirectory: true)
        }
    }

    func profileFileURL(fileName: String) -> URL {
        profilesDirectoryURL.appendingPathComponent(fileName, isDirectory: false)
    }

    func overrideFileURL(fileName: String) -> URL {
        overridesDirectoryURL.appendingPathComponent(fileName, isDirectory: false)
    }

    func geoResourceURL(fileName: String) -> URL {
        geoDirectoryURL.appendingPathComponent(fileName, isDirectory: false)
    }

    /// 确保 AGENTS.md 规定的全部运行子目录存在。
    func ensureDirectoriesExist() throws {
        let directories = [
            rootDirectoryURL,
            coreDirectoryURL,
            configsDirectoryURL,
            configsBackupDirectoryURL,
            profilesDirectoryURL,
            overridesDirectoryURL,
            overridesBackupDirectoryURL,
            runtimeConfigDirectoryURL,
            geoDirectoryURL,
            geoDownloadsDirectoryURL,
            logsDirectoryURL,
            cacheDirectoryURL
        ]

        let fileManager = FileManager.default
        do {
            for directory in directories {
                if !fileManager.fileExists(atPath: directory.path) {
                    try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
                }
            }
        } catch {
            throw SingBoxError.fileSystemError(error.localizedDescription)
        }
    }

    func fileExists(at url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        return exists && !isDirectory.boolValue
    }

    func isExecutable(at url: URL) -> Bool {
        fileExists(at: url) && FileManager.default.isExecutableFile(atPath: url.path)
    }

    func readData(at url: URL) throws -> Data {
        do {
            return try Data(contentsOf: url)
        } catch {
            throw SingBoxError.fileSystemError(error.localizedDescription)
        }
    }

    func writeDataAtomically(_ data: Data, to url: URL) throws {
        do {
            let parent = url.deletingLastPathComponent()
            if !FileManager.default.fileExists(atPath: parent.path) {
                try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            }
            try data.write(to: url, options: .atomic)
        } catch {
            throw SingBoxError.fileSystemError(error.localizedDescription)
        }
    }

    func fileSize(at url: URL) -> Int64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }

    func modificationDate(at url: URL) -> Date {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.modificationDate] as? Date) ?? Date()
    }

    func removeItemIfExists(at url: URL) throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: url.path) else {
            return
        }
        do {
            try fileManager.removeItem(at: url)
        } catch {
            throw SingBoxError.fileSystemError(error.localizedDescription)
        }
    }

    func listJSONFiles(in directoryURL: URL) -> [URL] {
        listFiles(in: directoryURL, extensions: ["json"])
    }

    func listJavaScriptFiles(in directoryURL: URL) -> [URL] {
        listFiles(in: directoryURL, extensions: ["js", "javascript"])
    }

    func listFiles(in directoryURL: URL, extensions: Set<String>) -> [URL] {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        return urls.filter { url in
            extensions.contains(url.pathExtension.lowercased()) && fileExists(at: url)
        }
    }
}
