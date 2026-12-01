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

/// 切换配置的结果语义：区分成功、失败已回滚与回滚不完整。
enum ProfileSwitchResult: Equatable, Sendable {
    /// 切换成功且内核未重启（切换前内核本来就未运行）。
    case switchedWithoutRestart(profile: ConfigProfile, backupURL: URL?)
    /// 切换成功并重启了内核以加载新配置。
    case switchedWithRestart(profile: ConfigProfile, backupURL: URL?)
    /// 新配置启动失败，已回滚旧配置；`oldCoreRunning` 表示旧内核是否恢复运行。
    case rolledBack(
        profile: ConfigProfile,
        backupURL: URL?,
        coreError: String,
        oldCoreRunning: Bool
    )
    /// 切换失败且回滚自身也未完成：`active.json` 或索引可能未恢复到切换前状态。
    case rollbackIncomplete(
        profile: ConfigProfile,
        backupURL: URL?,
        rollbackError: String,
        coreError: String
    )
}

extension ProfileSwitchResult {
    /// 切换成功后展示的正面状态文案；失败与回滚场景为 nil。
    var statusMessage: String? {
        switch self {
        case .switchedWithoutRestart(let profile, _):
            return "已切换当前配置为「\(profile.name)」。"
        case .switchedWithRestart(let profile, _):
            return "已切换至「\(profile.name)」并重启 sing-box 内核。"
        case .rolledBack, .rollbackIncomplete:
            return nil
        }
    }

    /// 需要以警示形式展示给用户的内容；纯成功切换为 nil。
    ///
    /// 「已回滚但内核未恢复」与「回滚不完整」必须显式暴露两步错误，不允许静默。
    var failureMessage: String? {
        switch self {
        case .rolledBack(_, _, let coreError, let oldCoreRunning):
            if oldCoreRunning {
                return "新配置启动失败，已回滚旧配置并恢复内核运行。\n原因：\(coreError)"
            }
            return "已回滚配置但内核未能恢复。\n原因：\(coreError)"
        case .rollbackIncomplete(_, _, let rollbackError, let coreError):
            return "切换失败且回滚不完整，请人工检查 active.json 与内核状态。\n新配置失败：\(coreError)\n回滚失败：\(rollbackError)"
        case .switchedWithoutRestart, .switchedWithRestart:
            return nil
        }
    }
}
