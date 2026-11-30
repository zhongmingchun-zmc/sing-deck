import Foundation

/// Clash API 相关错误。
enum ClashAPIError: LocalizedError, Equatable, Sendable {
    case notConfigured(String)
    case invalidConfiguration(String)
    case unauthorized
    case httpStatus(code: Int, message: String)
    case resourceNotFound(String)
    case invalidResponse(String)
    case decodingFailed(String)
    case network(String)
    case timeout(String)
    case proxySelectionFailed(String)
    case delayTestFailed(String)
    case modeUpdateFailed(String)
    case webSocketClosed(String)
    case notConnected

    var errorDescription: String? {
        switch self {
        case .notConfigured(let detail):
            return "当前配置未启用 Clash API：\(detail)"
        case .invalidConfiguration(let detail):
            return "Clash API 配置无效：\(detail)"
        case .unauthorized:
            return "Clash API 认证失败，请检查配置中的 secret。"
        case .httpStatus(let code, let message):
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "Clash API 请求失败（HTTP \(code)）。"
            }
            return "Clash API 请求失败（HTTP \(code)）：\(trimmed)"
        case .resourceNotFound(let detail):
            return "Clash API 资源不存在：\(detail)"
        case .invalidResponse(let detail):
            return "Clash API 返回了无法识别的响应：\(detail)"
        case .decodingFailed(let detail):
            return "Clash API 响应解析失败：\(detail)"
        case .network(let detail):
            return "无法连接 Clash API：\(detail)"
        case .timeout(let detail):
            return "Clash API 请求超时：\(detail)"
        case .proxySelectionFailed(let detail):
            return "切换节点失败：\(detail)"
        case .delayTestFailed(let detail):
            return "延迟测试失败：\(detail)"
        case .modeUpdateFailed(let detail):
            return "切换出站模式失败：\(detail)"
        case .webSocketClosed(let detail):
            return "Clash API 实时通道已断开：\(detail)"
        case .notConnected:
            return "Clash API 尚未连接。"
        }
    }
}
