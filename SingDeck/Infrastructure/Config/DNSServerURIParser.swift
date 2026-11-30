import Darwin
import Foundation

enum DNSServerURIParser {
    static func format(_ setting: DNSServerSetting) -> String {
        let host = isIPv6Address(setting.address)
            ? "[\(setting.address)]"
            : setting.address
        let port = setting.port ?? setting.transport.defaultPort
        let explicitPort = port == setting.transport.defaultPort
            ? ""
            : ":\(port)"

        switch setting.transport {
        case .udp:
            if port == DNSProtocol.udp.defaultPort {
                return setting.address
            }
            return "\(host)\(explicitPort)"
        case .tcp:
            return "tcp://\(host)\(explicitPort)"
        case .tls:
            return "tls://\(host)\(explicitPort)"
        case .https:
            return "https://\(host)\(explicitPort)\(setting.path ?? "/dns-query")"
        case .quic:
            return "quic://\(host)\(explicitPort)"
        case .h3:
            return "h3://\(host)\(explicitPort)\(setting.path ?? "/dns-query")"
        }
    }

    static func parse(_ rawValue: String) throws -> DNSServerSetting {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else {
            throw DNSOverrideError.invalidServer("地址为空")
        }

        if value.contains("://") {
            return try parseURL(value)
        }

        let endpoint = try parseEndpoint(value)
        let isHostname = !isIPAddress(endpoint.host)
        return DNSServerSetting(
            address: endpoint.host,
            transport: .udp,
            port: endpoint.port ?? DNSProtocol.udp.defaultPort,
            domainResolver: isHostname ? "singdeck-dns-local" : nil
        )
    }

    private static func parseURL(_ value: String) throws -> DNSServerSetting {
        guard let components = URLComponents(string: value),
              let scheme = components.scheme?.lowercased(),
              let transport = DNSProtocol(rawValue: scheme) else {
            throw DNSOverrideError.invalidServer("不支持的 URL：\(value)")
        }
        guard components.user == nil, components.password == nil else {
            throw DNSOverrideError.invalidServer("DNS URL 不允许包含账号或密码")
        }
        guard components.query == nil, components.fragment == nil else {
            throw DNSOverrideError.invalidServer("DNS URL 不允许包含 query 或 fragment")
        }
        guard let host = components.host, !host.isEmpty else {
            throw DNSOverrideError.invalidServer("URL 缺少主机名")
        }

        let port = components.port ?? transport.defaultPort
        guard (1...65535).contains(port) else {
            throw DNSOverrideError.invalidPort(port)
        }

        let rawPath = components.path
        let path: String?
        switch transport {
        case .https, .h3:
            path = rawPath.isEmpty ? "/dns-query" : rawPath
        case .udp, .tcp, .tls, .quic:
            guard rawPath.isEmpty else {
                throw DNSOverrideError.invalidServer("\(transport.rawValue) URL 不允许包含 path")
            }
            path = nil
        }

        let isHostname = !isIPAddress(host)
        return DNSServerSetting(
            address: host,
            transport: transport,
            port: port,
            path: path,
            domainResolver: isHostname ? "singdeck-dns-local" : nil
        )
    }

    private static func parseEndpoint(_ value: String) throws -> (host: String, port: Int?) {
        var host = value
        var port: Int?

        if value.hasPrefix("[") {
            guard let closing = value.firstIndex(of: "]") else {
                throw DNSOverrideError.invalidServer("IPv6 地址缺少右方括号")
            }
            host = String(value[value.index(after: value.startIndex)..<closing])
            let remainder = value[value.index(after: closing)...]
            if !remainder.isEmpty {
                guard remainder.hasPrefix(":") else {
                    throw DNSOverrideError.invalidServer("地址格式无效")
                }
                port = try parsePort(String(remainder.dropFirst()))
            }
        } else {
            let colonCount = value.filter { $0 == ":" }.count
            if colonCount == 1 {
                let parts = value.split(separator: ":", omittingEmptySubsequences: false)
                guard parts.count == 2, !parts[0].isEmpty else {
                    throw DNSOverrideError.invalidServer("地址格式无效")
                }
                host = String(parts[0])
                port = try parsePort(String(parts[1]))
            } else if colonCount > 1, !isIPAddress(value) {
                throw DNSOverrideError.invalidServer("IPv6 地址含端口时必须使用 [addr]:port 格式")
            }
        }

        host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty,
              !host.contains("/"),
              !host.contains(where: \.isWhitespace) else {
            throw DNSOverrideError.invalidServer("主机名为空或包含非法字符")
        }
        if host.allSatisfy({ $0.isNumber || $0 == "." }),
           !isIPv4Address(host) {
            throw DNSOverrideError.invalidServer("IPv4 地址无效：\(host)")
        }

        if let port, !(1...65535).contains(port) {
            throw DNSOverrideError.invalidPort(port)
        }
        return (host, port)
    }

    private static func parsePort(_ value: String) throws -> Int {
        guard let port = Int(value) else {
            throw DNSOverrideError.invalidServer("端口不是数字")
        }
        guard (1...65535).contains(port) else {
            throw DNSOverrideError.invalidPort(port)
        }
        return port
    }

    static func isIPAddress(_ value: String) -> Bool {
        isIPv4Address(value) || isIPv6Address(value)
    }

    private static func isIPv4Address(_ value: String) -> Bool {
        var address = in_addr()
        return value.withCString {
            inet_pton(AF_INET, $0, &address) == 1
        }
    }

    private static func isIPv6Address(_ value: String) -> Bool {
        var address = in6_addr()
        return value.withCString {
            inet_pton(AF_INET6, $0, &address) == 1
        }
    }
}
