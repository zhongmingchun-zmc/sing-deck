import Foundation

/// sing-box 内核管理相关错误。
enum SingBoxError: LocalizedError, Equatable, Sendable {
    case binaryNotFound(String)
    case binaryNotExecutable(String)
    case configNotFound(String)
    case invalidJSON(String)
    case validationFailed(exitCode: Int32, message: String)
    case alreadyRunning
    case invalidStateTransition(current: String, action: String)
    case launchFailed(String)
    case terminationFailed(String)
    case versionCheckFailed(String)
    case processTimedOut(String)
    case fileSystemError(String)

    var errorDescription: String? {
        switch self {
        case .binaryNotFound(let path):
            return "未找到 sing-box 内核文件：\(path)"
        case .binaryNotExecutable(let path):
            return "sing-box 文件缺少可执行权限：\(path)"
        case .configNotFound(let path):
            return "配置文件不存在：\(path)"
        case .invalidJSON(let detail):
            return "配置文件 JSON 格式无效：\(detail)"
        case .validationFailed(let exitCode, let message):
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "配置校验失败（退出码: \(exitCode)）"
            }
            return "配置校验失败（退出码: \(exitCode)）：\n\(trimmed)"
        case .alreadyRunning:
            return "sing-box 内核已经在运行，不能重复启动多个实例。"
        case .invalidStateTransition(let current, let action):
            return "当前状态（\(current)）不允许执行「\(action)」。"
        case .launchFailed(let detail):
            return "启动 sing-box 进程失败：\(detail)"
        case .terminationFailed(let detail):
            return "停止 sing-box 进程失败：\(detail)"
        case .versionCheckFailed(let detail):
            return "获取 sing-box 版本信息失败：\(detail)"
        case .processTimedOut(let detail):
            return "执行 sing-box 命令超时：\(detail)"
        case .fileSystemError(let detail):
            return "读写应用数据目录失败：\(detail)"
        }
    }
}
