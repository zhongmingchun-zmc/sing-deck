import Foundation

/// 配置管理（Phase 3）相关错误。
enum ProfileError: LocalizedError, Equatable, Sendable {
    case sourceFileNotFound(String)
    case emptyProfileName
    case invalidJSON(String)
    case validationFailed(exitCode: Int32, message: String)
    case duplicateProfileName(existing: ConfigProfile, suggestedCopyName: String)
    case profileNotFound(String)
    case cannotDeleteRunningActiveProfile
    case activeConfigMissing(String)
    case coreRestartFailed(String)
    case invalidRemoteURL
    case downloadFailed(String)
    case profileSourceMissing
    case profileSourceUnavailable(String)
    case unsupportedSubscription(String)
    case storageError(String)

    var errorDescription: String? {
        switch self {
        case .sourceFileNotFound(let path):
            return "未找到要导入的配置文件：\(path)"
        case .emptyProfileName:
            return "配置名称不能为空。"
        case .invalidJSON(let detail):
            return "JSON 格式无效：\(detail)"
        case .validationFailed(let exitCode, let message):
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "sing-box 配置校验未通过（退出码: \(exitCode)）。"
            }
            return "sing-box 配置校验未通过（退出码: \(exitCode)）：\n\(trimmed)"
        case .duplicateProfileName(let existing, _):
            return "已存在同名配置「\(existing.name)」，未经确认不会覆盖原配置。"
        case .profileNotFound(let detail):
            return "未找到指定配置：\(detail)"
        case .cannotDeleteRunningActiveProfile:
            return "当前配置正在被运行中的 sing-box 使用，请先停止内核或切换到其他配置后再删除。"
        case .activeConfigMissing(let path):
            return "当前生效配置文件不存在，无法备份：\(path)"
        case .coreRestartFailed(let detail):
            return "配置已切换并写入 active.json，但重启内核失败：\n\(detail)"
        case .invalidRemoteURL:
            return "订阅链接格式无效，仅支持 http 或 https。"
        case .downloadFailed(let detail):
            return "下载订阅配置失败：\n\(detail)"
        case .profileSourceMissing:
            return "该配置没有记录原始来源，无法重新加载。"
        case .profileSourceUnavailable(let detail):
            return "无法访问配置来源：\n\(detail)"
        case .unsupportedSubscription(let detail):
            return detail
        case .storageError(let detail):
            return "配置存储操作失败：\(detail)"
        }
    }
}
