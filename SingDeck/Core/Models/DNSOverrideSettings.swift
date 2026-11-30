import Foundation

enum DNSMode: String, Codable, Equatable, Sendable {
    case realIP = "real_ip"
    case fakeIP = "fake_ip"
}

enum DNSProtocol: String, Codable, CaseIterable, Sendable {
    case udp
    case tcp
    case tls
    case https
    case quic
    case h3

    var defaultPort: Int {
        switch self {
        case .udp, .tcp:
            return 53
        case .tls, .quic:
            return 853
        case .https, .h3:
            return 443
        }
    }
}

enum DNSStrategy: String, Codable, Equatable, Sendable {
    case preferIPv4 = "prefer_ipv4"
    case preferIPv6 = "prefer_ipv6"
    case ipv4Only = "ipv4_only"
    case ipv6Only = "ipv6_only"
}

enum DNSDetourPolicy: Codable, Equatable, Sendable {
    case automatic
    case direct
    case outbound(String)

    private enum CodingKeys: String, CodingKey {
        case type
        case tag
    }

    private enum Kind: String, Codable {
        case automatic
        case direct
        case outbound
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .type) {
        case .automatic:
            self = .automatic
        case .direct:
            self = .direct
        case .outbound:
            self = .outbound(try container.decode(String.self, forKey: .tag))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .automatic:
            try container.encode(Kind.automatic, forKey: .type)
        case .direct:
            try container.encode(Kind.direct, forKey: .type)
        case .outbound(let tag):
            try container.encode(Kind.outbound, forKey: .type)
            try container.encode(tag, forKey: .tag)
        }
    }
}

struct DNSServerSetting: Codable, Equatable, Sendable {
    var address: String
    var transport: DNSProtocol
    var port: Int?
    var path: String?
    var detour: String?
    var domainResolver: String?

    private enum CodingKeys: String, CodingKey {
        case address
        case transport = "protocol"
        case port
        case path
        case detour
        case domainResolver = "domain_resolver"
    }

    init(
        address: String,
        transport: DNSProtocol = .udp,
        port: Int? = nil,
        path: String? = nil,
        detour: String? = nil,
        domainResolver: String? = nil
    ) {
        self.address = address
        self.transport = transport
        self.port = port
        self.path = path
        self.detour = detour
        self.domainResolver = domainResolver
    }
}

struct DNSOverrideSettings: Codable, Equatable, Sendable {
    var enabled: Bool
    var mode: DNSMode
    var fakeIPv4Range: String
    var fakeIPv6Range: String?
    var domestic: DNSServerSetting
    var foreign: DNSServerSetting
    var defaultServer: DNSServerSetting
    var detourPolicy: DNSDetourPolicy
    var strategy: DNSStrategy?

    static let defaults = DNSOverrideSettings(
        enabled: false,
        mode: .realIP,
        fakeIPv4Range: "198.18.0.0/15",
        fakeIPv6Range: nil,
        domestic: DNSServerSetting(
            address: "223.5.5.5",
            transport: .udp,
            port: 53
        ),
        foreign: DNSServerSetting(
            address: "dns.google",
            transport: .https,
            port: 443,
            path: "/dns-query",
            domainResolver: "singdeck-dns-local"
        ),
        defaultServer: DNSServerSetting(
            address: "1.1.1.1",
            transport: .udp,
            port: 53
        ),
        detourPolicy: .automatic,
        strategy: nil
    )
}
