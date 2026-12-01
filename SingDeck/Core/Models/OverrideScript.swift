import Foundation

/// 覆写脚本的原始来源，用于从文件或链接重新加载。
enum OverrideScriptSource: Codable, Equatable, Hashable, Sendable {
    case file(path: String, bookmark: Data?)
    case remote(url: String)

    var kindTitle: String {
        switch self {
        case .file:
            return "本地脚本"
        case .remote:
            return "链接脚本"
        }
    }
}

/// 受管理的 JavaScript 覆写脚本元数据。
struct OverrideScript: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var name: String
    var fileName: String
    var sourceFileName: String?
    let importedAt: Date
    var updatedAt: Date
    var fileSize: Int64
    var source: OverrideScriptSource?
    var lastTestedAt: Date?
    var lastTestError: String?

    init(
        id: UUID = UUID(),
        name: String,
        fileName: String,
        sourceFileName: String? = nil,
        importedAt: Date = Date(),
        updatedAt: Date = Date(),
        fileSize: Int64 = 0,
        source: OverrideScriptSource? = nil,
        lastTestedAt: Date? = nil,
        lastTestError: String? = nil
    ) {
        self.id = id
        self.name = name
        self.fileName = fileName
        self.sourceFileName = sourceFileName
        self.importedAt = importedAt
        self.updatedAt = updatedAt
        self.fileSize = fileSize
        self.source = source
        self.lastTestedAt = lastTestedAt
        self.lastTestError = lastTestError
    }
}

/// `overrides/backup/` 中的脚本备份记录。
struct OverrideBackupRecord: Identifiable, Equatable, Sendable {
    let id: String
    let fileName: String
    let fileURL: URL
    let createdAt: Date
    let fileSize: Int64

    init(fileURL: URL, createdAt: Date, fileSize: Int64) {
        self.id = fileURL.lastPathComponent
        self.fileName = fileURL.lastPathComponent
        self.fileURL = fileURL
        self.createdAt = createdAt
        self.fileSize = fileSize
    }
}

/// 一次覆写执行后的完整产物。
struct RuntimeConfigurationArtifact: Sendable {
    let sourceURL: URL
    let jsonData: Data
    let jsonText: String
    let didApplyOverride: Bool
    let didApplyGeoBinding: Bool
    let didApplyDNSOverride: Bool
    let didApplyRoutingNormalization: Bool
    let scriptName: String?
    let scriptID: UUID?
    let warnings: [String]

    var didTransformConfiguration: Bool {
        didApplyOverride
            || didApplyGeoBinding
            || didApplyDNSOverride
            || didApplyRoutingNormalization
    }
}
