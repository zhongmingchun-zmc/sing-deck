import Foundation

/// 系统代理读取、修改与恢复过程中可展示给用户的错误。
enum SystemProxyError: LocalizedError {
    case coreNotRunning
    case bootstrapConfigurationActive
    case configurationUnreadable(String)
    case unsupportedInbound
    case inboundRequiresAuthentication(String)
    case noEnabledNetworkServices
    case originalProxyRequiresAuthentication(String)
    case commandFailed(command: String, exitCode: Int32, output: String)
    case verificationFailed(String)
    case snapshotConflict
    case snapshotReadFailed(String)
    case snapshotWriteFailed(String)
    case restoreFailed(String)
    case operationInProgress

    var errorDescription: String? {
        switch self {
        case .coreNotRunning:
            return "sing-box 内核未运行，无法开启系统代理。"
        case .bootstrapConfigurationActive:
            return "内核当前以空配置运行，请先在仪表盘应用当前配置，再开启系统代理。"
        case .configurationUnreadable(let message):
            return "无法读取当前配置以确定系统代理入站：\(message)"
        case .unsupportedInbound:
            return "当前配置没有可用的 mixed、http 或 socks 入站，无法开启系统代理。"
        case .inboundRequiresAuthentication(let tag):
            return "入站 \(tag) 配置了认证用户，macOS 系统代理无法安全保存认证信息，已取消操作。"
        case .noEnabledNetworkServices:
            return "没有找到已启用的 macOS 网络服务，无法修改系统代理。"
        case .originalProxyRequiresAuthentication(let serviceName):
            return "网络服务“\(serviceName)”的原代理使用账号密码认证。macOS 不提供读取密码的接口，无法保证原样恢复，已取消操作。"
        case .commandFailed(let command, let exitCode, let output):
            let detail = output.isEmpty ? "无输出" : output
            return "\(command) 执行失败（退出码 \(exitCode)）：\(detail)"
        case .verificationFailed(let message):
            return "系统代理写入后校验失败：\(message)"
        case .snapshotConflict:
            return "检测到尚未恢复的原始系统代理备份。请先恢复原始设置，再重新开启系统代理。"
        case .snapshotReadFailed(let message):
            return "无法读取系统代理备份：\(message)"
        case .snapshotWriteFailed(let message):
            return "无法保存系统代理备份：\(message)"
        case .restoreFailed(let message):
            return "恢复原始系统代理失败：\(message)"
        case .operationInProgress:
            return "系统代理操作正在进行，请稍候。"
        }
    }
}
