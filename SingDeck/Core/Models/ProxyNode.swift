import Foundation

/// 单次延迟测试历史记录。
struct ProxyDelayHistory: Equatable, Hashable, Sendable, Decodable {
    let time: String?
    let delay: Int

    enum CodingKeys: String, CodingKey {
        case time
        case delay
    }
}

/// Clash API `GET /proxies` 返回的节点或策略组。
struct ProxyNode: Identifiable, Equatable, Hashable, Sendable, Decodable {
    let name: String
    let type: String
    let udp: Bool
    let history: [ProxyDelayHistory]
    let now: String?
    let all: [String]?
    let testURL: URL?

    var id: String { name }

    /// 含 `all` 字段的条目为策略组（Selector / URLTest / Fallback 等）。
    var isGroup: Bool { all != nil }

    var groupMembers: [String] { all ?? [] }

    /// 当前选中的成员（仅策略组有意义）。
    var selectedMember: String? { now }

    var lastDelayMilliseconds: Int? {
        history.last?.delay
    }

    init(
        name: String,
        type: String,
        udp: Bool = false,
        history: [ProxyDelayHistory] = [],
        now: String? = nil,
        all: [String]? = nil,
        testURL: URL? = nil
    ) {
        self.name = name
        self.type = type
        self.udp = udp
        self.history = history
        self.now = now
        self.all = all
        self.testURL = testURL
    }

    enum CodingKeys: String, CodingKey {
        case name
        case type
        case udp
        case history
        case now
        case all
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        type = (try? container.decode(String.self, forKey: .type)) ?? "Unknown"
        udp = (try? container.decode(Bool.self, forKey: .udp)) ?? false
        history = (try? container.decode([ProxyDelayHistory].self, forKey: .history)) ?? []
        now = try? container.decode(String.self, forKey: .now)
        all = try? container.decode([String].self, forKey: .all)
        testURL = nil
    }
}

/// `GET /proxies` 的响应。
struct ClashProxiesResponse: Sendable, Decodable {
    let proxies: [String: ProxyNode]
}

/// `GET /proxies/{name}/delay` 的响应。
struct ProxyDelayResponse: Sendable, Decodable {
    let delay: Int
}
