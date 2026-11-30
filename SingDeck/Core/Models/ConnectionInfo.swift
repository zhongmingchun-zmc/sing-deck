import Foundation

/// 单条活动连接的元数据。
struct ConnectionMetadata: Equatable, Sendable, Decodable {
    let network: String?
    let type: String?
    let sourceIP: String?
    let sourcePort: String?
    let destinationIP: String?
    let destinationPort: String?
    let host: String?
    let dnsMode: String?
    let processPath: String?

    enum CodingKeys: String, CodingKey {
        case network
        case type
        case sourceIP
        case sourcePort
        case destinationIP
        case destinationPort
        case host
        case dnsMode
        case processPath
    }
}

/// Clash API 返回的活动连接。
struct ClashConnection: Identifiable, Equatable, Sendable, Decodable {
    let id: String
    let metadata: ConnectionMetadata
    let upload: Int64
    let download: Int64
    let start: String?
    let chains: [String]
    let rule: String
    let rulePayload: String

    var domain: String {
        if let host = metadata.host, !host.isEmpty {
            return host
        }
        return metadata.destinationIP ?? "—"
    }

    var sourceAddress: String {
        formatAddress(ip: metadata.sourceIP, port: metadata.sourcePort)
    }

    var destinationAddress: String {
        let destinationIP = metadata.destinationIP.flatMap { $0.isEmpty ? nil : $0 }
        return formatAddress(
            ip: destinationIP ?? metadata.host,
            port: metadata.destinationPort
        )
    }

    var outbound: String {
        chains.first ?? "—"
    }

    /// Clash API 按「节点 → 策略组」返回，这里反转为更易读的完整出站链。
    var proxyChainDescription: String {
        let chain = chains.filter {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return chain.isEmpty
            ? "—"
            : chain.reversed().joined(separator: " → ")
    }

    var network: String {
        metadata.network ?? "—"
    }

    var connectionType: String {
        metadata.type ?? "—"
    }

    var totalBytes: Int64 {
        upload + download
    }

    var startedAt: Date? {
        guard let start else { return nil }
        return Self.isoFormatter.date(from: start)
    }

    var duration: TimeInterval? {
        startedAt.map { Date().timeIntervalSince($0) }
    }

    enum CodingKeys: String, CodingKey {
        case id
        case metadata
        case upload
        case download
        case start
        case chains
        case rule
        case rulePayload
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        metadata = (try? container.decode(ConnectionMetadata.self, forKey: .metadata)) ?? ConnectionMetadata(
            network: nil,
            type: nil,
            sourceIP: nil,
            sourcePort: nil,
            destinationIP: nil,
            destinationPort: nil,
            host: nil,
            dnsMode: nil,
            processPath: nil
        )
        upload = (try? container.decode(Int64.self, forKey: .upload)) ?? 0
        download = (try? container.decode(Int64.self, forKey: .download)) ?? 0
        start = try? container.decode(String.self, forKey: .start)
        chains = (try? container.decode([String].self, forKey: .chains)) ?? []
        rule = (try? container.decode(String.self, forKey: .rule)) ?? ""
        rulePayload = (try? container.decode(String.self, forKey: .rulePayload)) ?? ""
    }

    private func formatAddress(ip: String?, port: String?) -> String {
        guard let resolvedIP = ip, !resolvedIP.isEmpty else { return "—" }
        guard let port, !port.isEmpty else { return resolvedIP }
        if resolvedIP.contains(":") {
            return "[\(resolvedIP)]:\(port)"
        }
        return "\(resolvedIP):\(port)"
    }

    static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
}

/// `GET /connections` 与 WebSocket `/connections` 的响应快照。
struct ConnectionsSnapshot: Equatable, Sendable, Decodable {
    let connections: [ClashConnection]
    let uploadTotal: Int64
    let downloadTotal: Int64
    let memory: Int64

    init(connections: [ClashConnection], uploadTotal: Int64, downloadTotal: Int64, memory: Int64) {
        self.connections = connections
        self.uploadTotal = uploadTotal
        self.downloadTotal = downloadTotal
        self.memory = memory
    }

    enum CodingKeys: String, CodingKey {
        case connections
        case uploadTotal
        case downloadTotal
        case memory
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        connections = (try? container.decode([ClashConnection].self, forKey: .connections)) ?? []
        uploadTotal = (try? container.decode(Int64.self, forKey: .uploadTotal)) ?? 0
        downloadTotal = (try? container.decode(Int64.self, forKey: .downloadTotal)) ?? 0
        memory = (try? container.decode(Int64.self, forKey: .memory)) ?? 0
    }

    static let empty = ConnectionsSnapshot(connections: [], uploadTotal: 0, downloadTotal: 0, memory: 0)
}

/// `/traffic` 推送帧。
struct TrafficFrame: Equatable, Sendable, Decodable {
    let up: Int64
    let down: Int64

    init(up: Int64, down: Int64) {
        self.up = up
        self.down = down
    }

    enum CodingKeys: String, CodingKey {
        case up
        case down
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        up = (try? container.decode(Int64.self, forKey: .up)) ?? 0
        down = (try? container.decode(Int64.self, forKey: .down)) ?? 0
    }
}
