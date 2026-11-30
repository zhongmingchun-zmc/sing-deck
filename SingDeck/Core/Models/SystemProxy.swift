import Foundation

/// 由当前 sing-box 配置解析出的系统代理入站端点。
struct SystemProxyEndpoint: Equatable, Sendable {
    let host: String
    let port: Int
    let supportsHTTP: Bool
    let supportsSOCKS: Bool

    var displayAddress: String {
        if host.contains(":") {
            return "[\(host)]:\(port)"
        }
        return "\(host):\(port)"
    }
}

/// 单个系统代理协议的配置，用于在修改前保存并在退出时恢复。
struct SystemProxyProtocolState: Codable, Equatable, Sendable {
    var isEnabled: Bool
    var server: String?
    var port: Int?
    var requiresAuthentication: Bool
}

/// 单个 macOS 网络服务上受 SingDeck 影响的全部代理设置。
struct SystemProxyServiceState: Codable, Equatable, Sendable, Identifiable {
    var id: String {
        serviceName
    }

    let serviceName: String
    var web: SystemProxyProtocolState
    var secureWeb: SystemProxyProtocolState
    var socks: SystemProxyProtocolState
    var autoProxyURL: String?
    var autoProxyEnabled: Bool
    var autoDiscoveryEnabled: Bool
}

/// 持久化到磁盘的原始系统代理快照。
struct SystemProxySnapshot: Codable, Equatable, Sendable {
    static let currentVersion = 1

    let version: Int
    let createdAt: Date
    let managedHost: String
    let managedPort: Int
    let supportsHTTP: Bool
    let supportsSOCKS: Bool
    let services: [SystemProxyServiceState]

    var managedEndpoint: SystemProxyEndpoint {
        SystemProxyEndpoint(
            host: managedHost,
            port: managedPort,
            supportsHTTP: supportsHTTP,
            supportsSOCKS: supportsSOCKS
        )
    }

    init(createdAt: Date = Date(), endpoint: SystemProxyEndpoint, services: [SystemProxyServiceState]) {
        self.version = Self.currentVersion
        self.createdAt = createdAt
        self.managedHost = endpoint.host
        self.managedPort = endpoint.port
        self.supportsHTTP = endpoint.supportsHTTP
        self.supportsSOCKS = endpoint.supportsSOCKS
        self.services = services
    }
}

/// 当前系统代理的实际读取结果，不依赖 SingDeck 自身的内存状态。
struct SystemProxyStatus: Equatable, Sendable {
    var isLoaded: Bool = true
    var isAvailable: Bool
    var isEnabled: Bool
    var host: String?
    var port: Int?
    var serviceNames: [String]

    static let unknown = SystemProxyStatus(
        isLoaded: false,
        isAvailable: false,
        isEnabled: false,
        host: nil,
        port: nil,
        serviceNames: []
    )

    static let unavailable = SystemProxyStatus(
        isLoaded: true,
        isAvailable: false,
        isEnabled: false,
        host: nil,
        port: nil,
        serviceNames: []
    )

    var displayAddress: String? {
        guard let host, let port else {
            return nil
        }
        if host.contains(":") {
            return "[\(host)]:\(port)"
        }
        return "\(host):\(port)"
    }
}

/// `networksetup -listnetworkserviceorder` 中的网络服务。
struct SystemProxyNetworkService: Equatable, Sendable, Identifiable {
    var id: String {
        name
    }

    let name: String
    let isEnabled: Bool
}
