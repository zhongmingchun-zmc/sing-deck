import Foundation

/// 配置档案的原始来源，用于按来源刷新。
enum ConfigProfileSource: Codable, Equatable, Hashable, Sendable {
    case file(path: String, bookmark: Data?)
    case remote(url: String)

    var kindTitle: String {
        switch self {
        case .file:
            return "文件"
        case .remote:
            return "链接"
        }
    }
}

/// 受管理的 sing-box 配置档案元数据。
struct ConfigProfile: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var name: String
    var fileName: String
    var sourceFileName: String?
    let importedAt: Date
    var updatedAt: Date
    var fileSize: Int64
    var lastValidatedAt: Date?
    var source: ConfigProfileSource?
    var expiry: Date?
    var usedBytes: Int64?
    var totalBytes: Int64?
    var overrideScriptID: UUID?
    var remoteUserAgent: String?

    init(
        id: UUID = UUID(),
        name: String,
        fileName: String,
        sourceFileName: String? = nil,
        importedAt: Date = Date(),
        updatedAt: Date = Date(),
        fileSize: Int64 = 0,
        lastValidatedAt: Date? = nil,
        source: ConfigProfileSource? = nil,
        expiry: Date? = nil,
        usedBytes: Int64? = nil,
        totalBytes: Int64? = nil,
        overrideScriptID: UUID? = nil,
        remoteUserAgent: String? = nil
    ) {
        self.id = id
        self.name = name
        self.fileName = fileName
        self.sourceFileName = sourceFileName
        self.importedAt = importedAt
        self.updatedAt = updatedAt
        self.fileSize = fileSize
        self.lastValidatedAt = lastValidatedAt
        self.source = source
        self.expiry = expiry
        self.usedBytes = usedBytes
        self.totalBytes = totalBytes
        self.overrideScriptID = overrideScriptID
        self.remoteUserAgent = remoteUserAgent
    }
}

extension ConfigProfile {
    /// 配置卡展示名就是用户设置的显示名称；内部文件名始终隐藏。
    var displayName: String {
        name
    }
}

/// 存储在 `configs/backup/` 中的配置备份记录。
struct ConfigBackupRecord: Identifiable, Equatable, Sendable {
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

/// 导入配置遇到同名档案时的覆盖策略。
enum ProfileImportConflictResolution: Equatable, Sendable {
    /// 不允许静默覆盖，若存在同名配置则抛出冲突错误等待用户确认。
    case askConfirmation
    /// 经用户明确确认后，先备份原有档案再覆盖。
    case overwriteExisting
    /// 保留原有档案，自动生成不冲突的新名称导入。
    case keepBothAsCopy
}

/// 切换配置后的执行结果。
struct ProfileSwitchResult: Equatable, Sendable {
    let profile: ConfigProfile
    let backupURL: URL?
    let didRestartCore: Bool
}
