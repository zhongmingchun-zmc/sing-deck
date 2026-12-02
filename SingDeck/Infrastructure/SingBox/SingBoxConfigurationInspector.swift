import Foundation

/// 当前配置中可安全展示的静态摘要；不代表运行时 TUN 已成功接管流量。
struct SingBoxConfigurationSummary: Equatable, Sendable {
    let isReadable: Bool
    let hasTunInbound: Bool?
    let tunTag: String?

    static let unavailable = SingBoxConfigurationSummary(
        isReadable: false,
        hasTunInbound: nil,
        tunTag: nil
    )
}

/// 只读解析 sing-box 配置，用于 Dashboard 展示配置声明状态。
struct SingBoxConfigurationInspector: Sendable {
    func inspect(configURL: URL) -> SingBoxConfigurationSummary {
        guard let data = try? Data(contentsOf: configURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let inbounds = root["inbounds"] as? [[String: Any]] else {
            return .unavailable
        }

        let tunInbound = inbounds.first {
            ($0["type"] as? String)?.caseInsensitiveCompare("tun") == .orderedSame
        }

        return SingBoxConfigurationSummary(
            isReadable: true,
            hasTunInbound: tunInbound != nil,
            tunTag: tunInbound?["tag"] as? String
        )
    }
}

/// 配置检查与文件属性的只读快照；由后台任务生成后一次性更新页面。
struct ConfigurationFileSnapshot: Sendable {
    let summary: SingBoxConfigurationSummary
    let sizeBytes: Int64?
    let modifiedAt: Date?

    static func read(
        at url: URL, storage: FileStorage,
        inspector: SingBoxConfigurationInspector = SingBoxConfigurationInspector()
    ) -> ConfigurationFileSnapshot {
        guard storage.fileExists(at: url) else {
            return ConfigurationFileSnapshot(summary: .unavailable, sizeBytes: nil, modifiedAt: nil)
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return ConfigurationFileSnapshot(
            summary: inspector.inspect(configURL: url),
            sizeBytes: storage.fileSize(at: url),
            modifiedAt: attributes?[.modificationDate] as? Date
        )
    }
}

/// 从当前实际运行的配置中读取代理组声明顺序，供 Clash API 数据重新排列。
struct SingBoxProxyGroupOrderInspector: ProxyGroupOrderInspecting {
    private static let groupTypes: Set<String> = [
        "selector",
        "urltest",
        "fallback",
        "loadbalance"
    ]

    func groupTags(configURL: URL) -> [String] {
        guard let data = try? Data(contentsOf: configURL),
              let root = try? JSONSerialization.jsonObject(
                  with: data
              ) as? [String: Any],
              let outbounds = root["outbounds"] as? [[String: Any]] else {
            return []
        }

        var seenTags = Set<String>()
        return outbounds.compactMap { outbound in
            guard let type = outbound["type"] as? String,
                  Self.groupTypes.contains(type.lowercased()),
                  let tag = outbound["tag"] as? String,
                  !tag.isEmpty,
                  seenTags.insert(tag).inserted else {
                return nil
            }
            return tag
        }
    }
}

/// 运行时可展示的代理目录：组名、组成员和配置顺序全部来自最终配置。
struct RuntimeProxyCatalog: Equatable, Sendable {
    let groups: [ProxyNode]
    let nodes: [ProxyNode]

    static let empty = RuntimeProxyCatalog(groups: [], nodes: [])
}

enum RuntimeProxyCatalogError: LocalizedError {
    case unreadable(String)
    case invalidStructure(String)

    var errorDescription: String? {
        switch self {
        case .unreadable(let message):
            return "无法读取运行时配置：\(message)"
        case .invalidStructure(let message):
            return "无法解析运行时配置：\(message)"
        }
    }
}

/// 从最终交给内核的配置中解析代理组与节点，不依赖 Clash API 的组列表。
struct SingBoxRuntimeProxyCatalogInspector: RuntimeProxyCatalogInspecting {
    private static let groupTypes: Set<String> = [
        "selector",
        "urltest",
        "fallback",
        "loadbalance"
    ]

    func catalog(configURL: URL) throws -> RuntimeProxyCatalog {
        let data: Data
        do {
            data = try Data(contentsOf: configURL)
        } catch {
            throw RuntimeProxyCatalogError.unreadable(error.localizedDescription)
        }

        return try catalog(data: data)
    }

    func catalog(data: Data) throws -> RuntimeProxyCatalog {
        let root: [String: Any]
        do {
            guard let object = try JSONSerialization.jsonObject(
                with: data
            ) as? [String: Any] else {
                throw RuntimeProxyCatalogError.invalidStructure(
                    "配置根节点不是 JSON Object。"
                )
            }
            root = object
        } catch let error as RuntimeProxyCatalogError {
            throw error
        } catch {
            throw RuntimeProxyCatalogError.invalidStructure(
                error.localizedDescription
            )
        }

        guard let outbounds = root["outbounds"] as? [[String: Any]] else {
            throw RuntimeProxyCatalogError.invalidStructure(
                "缺少 outbounds 数组。"
            )
        }

        var seenTags = Set<String>()
        var groups: [ProxyNode] = []
        var nodes: [ProxyNode] = []

        for outbound in outbounds {
            guard let tag = (outbound["tag"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                !tag.isEmpty,
                seenTags.insert(tag).inserted else {
                continue
            }

            let rawType = (outbound["type"] as? String) ?? "unknown"
            let normalizedType = rawType.lowercased()

            if Self.groupTypes.contains(normalizedType) {
                let members = (outbound["outbounds"] as? [String]) ?? []
                let testURL: URL?
                if let rawTestURL = outbound["url"] as? String {
                    let trimmedTestURL = rawTestURL.trimmingCharacters(
                        in: .whitespacesAndNewlines
                    )
                    testURL = URL(string: trimmedTestURL)
                } else {
                    testURL = nil
                }
                groups.append(
                    ProxyNode(
                        name: tag,
                        type: Self.displayType(for: normalizedType),
                        now: (outbound["default"] as? String) ?? members.first,
                        all: members,
                        testURL: testURL
                    )
                )
            } else {
                nodes.append(
                    ProxyNode(
                        name: tag,
                        type: Self.displayType(for: normalizedType)
                    )
                )
            }
        }

        return RuntimeProxyCatalog(groups: groups, nodes: nodes)
    }

    private static func displayType(for rawType: String) -> String {
        switch rawType {
        case "selector":
            return "Selector"
        case "urltest":
            return "URLTest"
        case "fallback":
            return "Fallback"
        case "loadbalance":
            return "LoadBalance"
        case "vless":
            return "VLESS"
        case "vmess":
            return "VMess"
        case "hysteria2":
            return "Hysteria2"
        case "shadowsocks":
            return "Shadowsocks"
        case "wireguard":
            return "WireGuard"
        case "anytls":
            return "AnyTLS"
        case "tuic":
            return "TUIC"
        case "direct":
            return "Direct"
        case "reject":
            return "Reject"
        case "block":
            return "Block"
        case "socks":
            return "SOCKS"
        case "http":
            return "HTTP"
        case "dns":
            return "DNS"
        default:
            return rawType
        }
    }
}
