import Foundation

/// sing-box Clash API 连接配置（来自当前生效配置的 `experimental.clash_api`）。
struct ClashAPIConfiguration: Equatable, Sendable {
    let host: String
    let port: Int
    let secret: String

    var address: String {
        "\(host):\(port)"
    }

    var baseURL: URL? {
        var components = URLComponents()
        components.scheme = "http"
        components.host = normalizedHost
        components.port = port
        guard let url = components.url else { return nil }
        return url
    }

    func url(forPath path: String, query: [URLQueryItem] = []) -> URL? {
        guard var components = URLComponents(url: baseURL ?? URL(string: "http://127.0.0.1")!, resolvingAgainstBaseURL: false) else {
            return nil
        }
        components.path = path.hasPrefix("/") ? path : "/" + path
        components.queryItems = query.isEmpty ? nil : query
        return components.url
    }

    func webSocketURL(forPath path: String) -> URL? {
        guard var components = URLComponents(url: baseURL ?? URL(string: "http://127.0.0.1")!, resolvingAgainstBaseURL: false) else {
            return nil
        }
        components.scheme = "ws"
        components.path = path.hasPrefix("/") ? path : "/" + path
        return components.url
    }

    private var normalizedHost: String {
        switch host {
        case "0.0.0.0", "*":
            return "127.0.0.1"
        case "::", "[::]":
            return "::1"
        default:
            return host
        }
    }
}

/// `GET /version` 的响应。
struct ClashVersionInfo: Equatable, Sendable, Decodable {
    let meta: Bool
    let premium: Bool
    let version: String

    enum CodingKeys: String, CodingKey {
        case meta
        case premium
        case version
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        meta = (try? container.decode(Bool.self, forKey: .meta)) ?? false
        premium = (try? container.decode(Bool.self, forKey: .premium)) ?? false
        version = (try? container.decode(String.self, forKey: .version)) ?? ""
    }

    init(meta: Bool, premium: Bool, version: String) {
        self.meta = meta
        self.premium = premium
        self.version = version
    }
}

/// `GET /configs` 的响应（仅建模本阶段需要的字段）。
struct ClashRuntimeConfig: Equatable, Sendable, Decodable {
    let mode: String?
    let modeList: [String]?
    let logLevel: String?
    let port: Int?
    let mixedPort: Int?
    let allowLan: Bool?

    enum CodingKeys: String, CodingKey {
        case mode
        case modeList = "mode-list"
        case logLevel = "log-level"
        case port
        case mixedPort = "mixed-port"
        case allowLan = "allow-lan"
    }
}

/// Clash API 返回的真实出站模式。不同内核或配置可能返回自定义名称。
struct ClashModeOption: Identifiable, Equatable, Hashable, Sendable {
    let rawValue: String

    var id: String {
        rawValue
    }

    var title: String {
        guard let canonicalMode else {
            return rawValue
        }
        switch canonicalMode {
        case .rule:
            return "规则"
        case .global:
            return "全局"
        case .direct:
            return "直连"
        }
    }

    var systemImage: String {
        guard let canonicalMode else {
            return "arrow.triangle.branch"
        }
        switch canonicalMode {
        case .rule:
            return "list.bullet.rectangle"
        case .global:
            return "globe"
        case .direct:
            return "arrow.right"
        }
    }

    private enum CanonicalMode {
        case rule
        case global
        case direct
    }

    private var canonicalMode: CanonicalMode? {
        if normalizedValue == "rule"
            || rawValue.contains("规则")
            || rawValue.contains("海外") {
            return .rule
        }
        if normalizedValue == "global"
            || rawValue.contains("全局") {
            return .global
        }
        if normalizedValue == "direct"
            || rawValue.contains("直连")
            || rawValue.contains("关闭") {
            return .direct
        }
        return nil
    }

    private var normalizedValue: String {
        rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

/// Clash API 客户端与服务层的连接状态。
enum ClashAPIStatus: Equatable, Sendable {
    case idle
    case connecting
    case connected
    case reconnecting(attempt: Int)
    case failed(String)

    var isConnected: Bool {
        self == .connected
    }

    var isTransitioning: Bool {
        switch self {
        case .connecting, .reconnecting:
            return true
        case .idle, .connected, .failed:
            return false
        }
    }

    var displayLabel: String {
        switch self {
        case .idle:
            return "未连接"
        case .connecting:
            return "连接中"
        case .connected:
            return "已连接"
        case .reconnecting(let attempt):
            return "重连中（第 \(attempt) 次）"
        case .failed:
            return "连接失败"
        }
    }
}
