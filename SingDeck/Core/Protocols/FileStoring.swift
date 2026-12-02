import Foundation

/// 文件与目录能力的抽象。实现方负责真实的文件系统读写。
protocol FileStoring: Sendable {
    var rootDirectoryURL: URL { get }

    var coreDirectoryURL: URL { get }
    var singBoxExecutableURL: URL { get }

    var configsDirectoryURL: URL { get }
    var defaultActiveConfigURL: URL { get }
    var bootstrapConfigURL: URL { get }
    var configsBackupDirectoryURL: URL { get }

    var profilesDirectoryURL: URL { get }
    var profilesIndexURL: URL { get }

    var overridesDirectoryURL: URL { get }
    var overridesIndexURL: URL { get }
    var overridesBackupDirectoryURL: URL { get }

    var runtimeConfigDirectoryURL: URL { get }
    var runtimeActiveConfigURL: URL { get }

    var geoDirectoryURL: URL { get }
    var geoManifestURL: URL { get }
    var geoDownloadsDirectoryURL: URL { get }

    var logsDirectoryURL: URL { get }
    var singBoxLogFileURL: URL { get }

    var cacheDirectoryURL: URL { get }
    var systemProxySnapshotURL: URL { get }

    func profileFileURL(fileName: String) -> URL
    func overrideFileURL(fileName: String) -> URL
    func geoResourceURL(fileName: String) -> URL

    func ensureDirectoriesExist() throws

    func fileExists(at url: URL) -> Bool
    func isExecutable(at url: URL) -> Bool

    func readData(at url: URL) throws -> Data
    func writeDataAtomically(_ data: Data, to url: URL) throws

    func fileSize(at url: URL) -> Int64
    func modificationDate(at url: URL) -> Date

    func removeItemIfExists(at url: URL) throws

    func listJSONFiles(in directoryURL: URL) -> [URL]
    func listJavaScriptFiles(in directoryURL: URL) -> [URL]
    func listFiles(in directoryURL: URL, extensions: Set<String>) -> [URL]
}
