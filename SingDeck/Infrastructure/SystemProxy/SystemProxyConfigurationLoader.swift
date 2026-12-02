import Foundation

/// 从 sing-box JSON 配置中解析可供 macOS 系统代理使用的本地入站。
struct SystemProxyConfigurationLoader: SystemProxyConfigurationLoading {
    func load(from configURL: URL) throws -> SystemProxyEndpoint {
        let data: Data
        do {
            data = try Data(contentsOf: configURL)
        } catch {
            throw SystemProxyError.configurationUnreadable(error.localizedDescription)
        }

        let root: Any
        do {
            root = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw SystemProxyError.configurationUnreadable(error.localizedDescription)
        }

        guard let dictionary = root as? [String: Any],
              let inbounds = dictionary["inbounds"] as? [[String: Any]] else {
            throw SystemProxyError.unsupportedInbound
        }

        var bestCandidate: (priority: Int, endpoint: SystemProxyEndpoint)?
        var authenticatedInboundTag: String?

        for inbound in inbounds {
            guard let type = (inbound["type"] as? String)?.lowercased() else {
                continue
            }

            let supportsHTTP: Bool
            let supportsSOCKS: Bool
            let priority: Int

            switch type {
            case "mixed":
                supportsHTTP = true
                supportsSOCKS = true
                priority = 3
            case "http":
                supportsHTTP = true
                supportsSOCKS = false
                priority = 2
            case "socks":
                supportsHTTP = false
                supportsSOCKS = true
                priority = 1
            default:
                continue
            }

            if let users = inbound["users"] as? [[String: Any]], !users.isEmpty {
                authenticatedInboundTag = inbound["tag"] as? String ?? type
                continue
            }

            guard let rawPort = inbound["listen_port"] as? NSNumber,
                  (1...65_535).contains(rawPort.intValue) else {
                continue
            }

            let endpoint = SystemProxyEndpoint(
                host: normalizedHost(inbound["listen"] as? String),
                port: rawPort.intValue,
                supportsHTTP: supportsHTTP,
                supportsSOCKS: supportsSOCKS
            )

            if bestCandidate == nil || priority > bestCandidate!.priority {
                bestCandidate = (priority, endpoint)
            }
        }

        guard let bestCandidate else {
            if let authenticatedInboundTag {
                throw SystemProxyError.inboundRequiresAuthentication(authenticatedInboundTag)
            }
            throw SystemProxyError.unsupportedInbound
        }
        return bestCandidate.endpoint
    }

    private func normalizedHost(_ rawHost: String?) -> String {
        guard let rawHost else {
            return "127.0.0.1"
        }

        let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        switch host {
        case "", "0.0.0.0":
            return "127.0.0.1"
        case "::":
            return "::1"
        default:
            return host
        }
    }
}
