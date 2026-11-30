import Foundation

enum ClashSubscriptionError: LocalizedError {
    case unrecognizedFormat
    case missingProxies
    case noSupportedNodes(skipped: [String])
    case invalidTemplate(String)

    var errorDescription: String? {
        switch self {
        case .unrecognizedFormat:
            return "无法识别订阅格式，仅支持 sing-box JSON 与 Clash / mihomo YAML。"
        case .missingProxies:
            return "Clash 订阅中没有找到 proxies 节点列表。"
        case .noSupportedNodes(let skipped):
            let detail = skipped.isEmpty
                ? ""
                : "（跳过：\(skipped.prefix(6).joined(separator: "、"))）"
            return "Clash 订阅中没有可转换的节点。\(detail)"
        case .invalidTemplate(let detail):
            return "sing-box 配置模板无效：\(detail)"
        }
    }
}

struct ClashSubscriptionConversionResult {
    let configData: Data
    let convertedNodeCount: Int
    let skippedNodeNames: [String]
}

/// Clash / mihomo 订阅到 sing-box 配置的转换入口。
enum ClashSubscriptionConverter {
    static let defaultUserAgent = "clash-verge/v2.4.5"
    static let selectorTag = "手动选择"
    static let urltestTag = "自动选择"
    static let allNodesToken = "{{ALL_NODES}}"

    static let userAgentPresets: [String] = [
        defaultUserAgent,
        "clash-verge/v1.7.7",
        "ClashMetaForAndroid/2.11.1.Meta",
        "ClashforWindows/0.20.39",
        "mihomo/1.19.4",
        "ClashX/1.118.0",
        "ClashX Meta/1.4.15",
        "Stash/2.7.0",
        "Shadowrocket/2.2.65",
        "sing-box/1.14.5"
    ]

    static func looksLikeClashSubscription(_ data: Data) -> Bool {
        guard let text = subscriptionText(from: data) else {
            return false
        }
        return containsProxies(text)
    }

    static func convert(
        data: Data,
        baseConfig: [String: Any]
    ) throws -> ClashSubscriptionConversionResult {
        guard let text = subscriptionText(from: data),
              containsProxies(text) else {
            throw ClashSubscriptionError.unrecognizedFormat
        }

        let root: ClashYAMLValue
        do {
            root = try ClashYAMLParser.parse(text)
        } catch {
            throw ClashSubscriptionError.unrecognizedFormat
        }

        let rootDictionary = root.mappingValue
        guard let proxies = rootDictionary["proxies"]?.sequenceValue else {
            throw ClashSubscriptionError.missingProxies
        }

        var usedTags: Set<String> = [
            selectorTag,
            urltestTag,
            "DIRECT",
            "direct",
            "block",
            "dns"
        ]
        if let baseOutbounds = baseConfig["outbounds"] as? [[String: Any]] {
            for outbound in baseOutbounds {
                let type = (outbound["type"] as? String)?.lowercased() ?? ""
                guard type == "direct" || type == "block" || type == "dns",
                      let tag = outbound["tag"] as? String else {
                    continue
                }
                usedTags.insert(tag)
            }
        }
        var outbounds: [[String: Any]] = []
        var nodeTags: [String] = []
        var skipped: [String] = []

        for (index, item) in proxies.enumerated() {
            let dictionary = item.mappingValue
            let rawName = dictionary.string("name") ?? "节点 \(index + 1)"
            guard let outbound = ClashOutboundFactory.makeOutbound(
                from: dictionary,
                tag: uniqueTag(rawName, used: &usedTags)
            ) else {
                skipped.append(rawName)
                continue
            }

            guard let tag = outbound["tag"] as? String else {
                skipped.append(rawName)
                continue
            }
            outbounds.append(outbound)
            nodeTags.append(tag)
        }

        guard !outbounds.isEmpty else {
            throw ClashSubscriptionError.noSupportedNodes(skipped: skipped)
        }

        let template = makeTemplate(
            baseConfig: baseConfig,
            nodeTags: nodeTags,
            nodeOutbounds: outbounds
        )
        let data = try JSONSerialization.data(
            withJSONObject: template,
            options: [.prettyPrinted, .sortedKeys]
        )

        return ClashSubscriptionConversionResult(
            configData: data,
            convertedNodeCount: outbounds.count,
            skippedNodeNames: skipped
        )
    }

    /// 供“查看配置模板”展示：节点和代理组被替换为占位符。
    static func templateJSON(baseConfig: [String: Any]) throws -> String {
        let template = makeTemplate(
            baseConfig: baseConfig,
            nodeTags: nil,
            nodeOutbounds: nil
        )
        let data = try JSONSerialization.data(
            withJSONObject: template,
            options: [.prettyPrinted, .sortedKeys]
        )
        guard let text = String(data: data, encoding: .utf8) else {
            throw ClashSubscriptionError.invalidTemplate("无法编码为 UTF-8。")
        }
        return text
    }

    static func fallbackBaseConfig() -> [String: Any] {
        [
            "log": ["level": "info"],
            "inbounds": [
                [
                    "type": "mixed",
                    "tag": "mixed-in",
                    "listen": "127.0.0.1",
                    "listen_port": 2080
                ]
            ],
            "outbounds": [
                [
                    "type": "direct",
                    "tag": "direct"
                ]
            ],
            "experimental": [
                "clash_api": [
                    "external_controller": "127.0.0.1:9090"
                ]
            ]
        ]
    }

    private static func makeTemplate(
        baseConfig: [String: Any],
        nodeTags: [String]?,
        nodeOutbounds: [[String: Any]]?
    ) -> [String: Any] {
        var config = baseConfig
        var keptOutbounds: [[String: Any]] = []

        if let outbounds = baseConfig["outbounds"] as? [[String: Any]] {
            for outbound in outbounds {
                let type = (outbound["type"] as? String)?.lowercased() ?? ""
                if type == "direct" || type == "block" || type == "dns" {
                    keptOutbounds.append(outbound)
                }
            }
        }

        if !keptOutbounds.contains(where: {
            ($0["type"] as? String)?.lowercased() == "direct"
        }) {
            keptOutbounds.append([
                "type": "direct",
                "tag": "direct"
            ])
        }

        let directTag = keptOutbounds.first {
            ($0["type"] as? String)?.lowercased() == "direct"
        }?["tag"] as? String ?? "direct"

        let expandedNodes: [Any] = nodeTags.map { tags in
            tags.map { $0 as Any }
        } ?? [allNodesToken as Any]

        let selector: [String: Any] = [
            "type": "selector",
            "tag": selectorTag,
            "outbounds": [urltestTag as Any] + expandedNodes
        ]
        let urltest: [String: Any] = [
            "type": "urltest",
            "tag": urltestTag,
            "outbounds": expandedNodes,
            "interval": "300s"
        ]

        var allOutbounds: [[String: Any]] = [selector, urltest]
        if let nodeOutbounds {
            allOutbounds.append(contentsOf: nodeOutbounds)
        }
        allOutbounds.append(contentsOf: keptOutbounds)
        config["outbounds"] = allOutbounds

        var validTags = Set<String>([
            selectorTag,
            urltestTag
        ])
        validTags.formUnion(nodeTags ?? [])
        for outbound in keptOutbounds {
            if let tag = outbound["tag"] as? String {
                validTags.insert(tag)
            }
        }

        if var route = config["route"] as? [String: Any] {
            route["final"] = selectorTag
            route["rules"] = sanitizedRules(
                route["rules"],
                validTags: validTags
            )
            route["rule_set"] = sanitizedRuleSets(
                route["rule_set"],
                fallbackTag: directTag,
                validTags: validTags
            )
            config["route"] = route
        } else {
            config["route"] = ["final": selectorTag]
        }

        if var dns = config["dns"] as? [String: Any] {
            if let servers = dns["servers"] as? [[String: Any]] {
                dns["servers"] = servers.map { server in
                    var server = server
                    if let detour = server["detour"] as? String,
                       !validTags.contains(detour) {
                        server["detour"] = directTag
                    }
                    return server
                }
            }
            config["dns"] = dns
        }

        return config
    }

    private static func sanitizedRules(
        _ raw: Any?,
        validTags: Set<String>
    ) -> Any? {
        guard let rules = raw as? [[String: Any]] else {
            return raw
        }

        return rules.map { rule in
            var rule = rule
            if let outbound = rule["outbound"] as? String {
                if !validTags.contains(outbound) {
                    rule["outbound"] = selectorTag
                }
            } else if let outbounds = rule["outbound"] as? [String] {
                rule["outbound"] = outbounds.map {
                    validTags.contains($0) ? $0 : selectorTag
                }
            }
            return rule
        }
    }

    private static func sanitizedRuleSets(
        _ raw: Any?,
        fallbackTag: String,
        validTags: Set<String>
    ) -> Any? {
        guard let ruleSets = raw as? [[String: Any]] else {
            return raw
        }

        return ruleSets.map { ruleSet in
            var ruleSet = ruleSet
            if let detour = ruleSet["download_detour"] as? String,
               !validTags.contains(detour) {
                ruleSet["download_detour"] = fallbackTag
            }
            return ruleSet
        }
    }

    private static func subscriptionText(from data: Data) -> String? {
        if var text = String(data: data, encoding: .utf8), !text.isEmpty {
            if text.hasPrefix("\u{FEFF}") {
                text.removeFirst()
            }

            if containsProxies(text) {
                return text
            }

            let compact = text.filter { !$0.isWhitespace }
            let normalized = compact
                .replacingOccurrences(of: "-", with: "+")
                .replacingOccurrences(of: "_", with: "/")
            if let decodedData = Data(
                base64Encoded: normalized,
                options: [.ignoreUnknownCharacters]
            ),
               var decoded = String(data: decodedData, encoding: .utf8) {
                if decoded.hasPrefix("\u{FEFF}") {
                    decoded.removeFirst()
                }
                if containsProxies(decoded) {
                    return decoded
                }
            }

            return text
        }

        return nil
    }

    private static func containsProxies(_ text: String) -> Bool {
        text.range(
            of: "(?m)^\\s*proxies\\s*:",
            options: .regularExpression
        ) != nil
    }

    private static func uniqueTag(
        _ raw: String,
        used: inout Set<String>
    ) -> String {
        var base = raw
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty {
            base = "节点"
        }
        base = String(base.prefix(96))

        var candidate = base
        var index = 2
        while used.contains(candidate) {
            candidate = "\(base) (\(index))"
            index += 1
        }
        used.insert(candidate)
        return candidate
    }
}

private enum ClashOutboundFactory {
    static func makeOutbound(
        from proxy: [String: ClashYAMLValue],
        tag: String
    ) -> [String: Any]? {
        guard let type = proxy.string("type")?.lowercased() else {
            return nil
        }

        switch type {
        case "ss":
            return shadowsocks(proxy, tag: tag)
        case "ssr":
            return shadowsocksR(proxy, tag: tag)
        case "vmess":
            return vmess(proxy, tag: tag)
        case "vless":
            return vless(proxy, tag: tag)
        case "trojan":
            return trojan(proxy, tag: tag)
        case "hysteria2", "hy2":
            return hysteria2(proxy, tag: tag)
        case "hysteria":
            return hysteria(proxy, tag: tag)
        case "tuic":
            return tuic(proxy, tag: tag)
        case "anytls":
            return anyTLS(proxy, tag: tag)
        case "socks5":
            return socks(proxy, tag: tag)
        case "http", "https":
            return http(proxy, tag: tag)
        case "wireguard":
            return wireguard(proxy, tag: tag)
        default:
            return nil
        }
    }

    private static func base(
        type: String,
        tag: String,
        proxy: [String: ClashYAMLValue]
    ) -> [String: Any]? {
        guard let server = proxy.string("server"),
              let port = proxy.int("port", "server-port", "server_port"),
              (1...65535).contains(port) else {
            return nil
        }
        return [
            "type": type,
            "tag": tag,
            "server": server,
            "server_port": port
        ]
    }

    private static func shadowsocks(
        _ proxy: [String: ClashYAMLValue],
        tag: String
    ) -> [String: Any]? {
        guard var outbound = base(type: "shadowsocks", tag: tag, proxy: proxy),
              let method = proxy.string("cipher", "method"),
              let password = proxy.string("password") else {
            return nil
        }

        outbound["method"] = method
        outbound["password"] = password

        if let plugin = proxy.string("plugin") {
            let pluginName = plugin.lowercased()
            if pluginName == "obfs" || pluginName == "simple-obfs" {
                let optionsDictionary = proxy.dictionary("plugin-opts") ?? [:]
                var options = [
                    "obfs=\(optionsDictionary.string("mode") ?? "http")"
                ]
                if let host = optionsDictionary.string("host") {
                    options.append("obfs-host=\(host)")
                }
                outbound["plugin"] = "obfs-local"
                outbound["plugin_opts"] = options.joined(separator: ";")
            } else if pluginName == "v2ray-plugin" {
                outbound["plugin"] = "v2ray-plugin"
                if let options = pluginOptions(for: "v2ray-plugin", proxy: proxy) {
                    outbound["plugin_opts"] = options
                }
            } else {
                outbound["plugin"] = plugin
                if let pluginOpts = proxy.string("plugin-opts") {
                    outbound["plugin_opts"] = pluginOpts
                }
            }
        }

        return outbound
    }

    private static func shadowsocksR(
        _ proxy: [String: ClashYAMLValue],
        tag: String
    ) -> [String: Any]? {
        guard var outbound = base(type: "shadowsocksr", tag: tag, proxy: proxy),
              let method = proxy.string("cipher", "method"),
              let password = proxy.string("password") else {
            return nil
        }

        outbound["method"] = method
        outbound["password"] = password
        if let obfs = proxy.string("obfs") {
            outbound["obfs"] = obfs
        }
        if let obfsParam = proxy.string("obfs-param", "obfs_param") {
            outbound["obfs_param"] = obfsParam
        }
        if let protocolName = proxy.string("protocol") {
            outbound["protocol"] = protocolName
        }
        if let protocolParam = proxy.string("protocol-param", "protocol_param") {
            outbound["protocol_param"] = protocolParam
        }
        return outbound
    }

    private static func vmess(
        _ proxy: [String: ClashYAMLValue],
        tag: String
    ) -> [String: Any]? {
        guard var outbound = base(type: "vmess", tag: tag, proxy: proxy),
              let uuid = proxy.string("uuid") else {
            return nil
        }

        outbound["uuid"] = uuid
        outbound["security"] = proxy.string("cipher") ?? "auto"
        outbound["alter_id"] = proxy.int("alterId", "alter-id") ?? 0
        if let tls = tlsOptions(proxy) {
            outbound["tls"] = tls
        }
        if let transport = transportOptions(proxy) {
            outbound["transport"] = transport
        }
        return outbound
    }

    private static func vless(
        _ proxy: [String: ClashYAMLValue],
        tag: String
    ) -> [String: Any]? {
        guard var outbound = base(type: "vless", tag: tag, proxy: proxy),
              let uuid = proxy.string("uuid") else {
            return nil
        }

        outbound["uuid"] = uuid
        if let flow = proxy.string("flow") {
            outbound["flow"] = flow
        }
        if let tls = tlsOptions(proxy) {
            outbound["tls"] = tls
        }
        if let transport = transportOptions(proxy) {
            outbound["transport"] = transport
        }
        return outbound
    }

    private static func trojan(
        _ proxy: [String: ClashYAMLValue],
        tag: String
    ) -> [String: Any]? {
        guard var outbound = base(type: "trojan", tag: tag, proxy: proxy),
              let password = proxy.string("password") else {
            return nil
        }

        outbound["password"] = password
        if let tls = tlsOptions(proxy, forceEnabled: true) {
            outbound["tls"] = tls
        }
        if let transport = transportOptions(proxy) {
            outbound["transport"] = transport
        }
        return outbound
    }

    private static func hysteria2(
        _ proxy: [String: ClashYAMLValue],
        tag: String
    ) -> [String: Any]? {
        guard var outbound = base(type: "hysteria2", tag: tag, proxy: proxy),
              let password = proxy.string("password", "auth", "auth-str") else {
            return nil
        }

        outbound["password"] = password
        if let up = mbpsValue(proxy.string("up")) {
            outbound["up_mbps"] = up
        }
        if let down = mbpsValue(proxy.string("down")) {
            outbound["down_mbps"] = down
        }
        if let obfs = proxy.string("obfs"), !obfs.isEmpty {
            var options: [String: Any] = ["type": obfs]
            if let password = proxy.string("obfs-password", "obfs_password") {
                options["password"] = password
            }
            outbound["obfs"] = options
        }
        if let tls = tlsOptions(proxy, forceEnabled: true) {
            outbound["tls"] = tls
        }
        return outbound
    }

    private static func hysteria(
        _ proxy: [String: ClashYAMLValue],
        tag: String
    ) -> [String: Any]? {
        guard var outbound = base(type: "hysteria", tag: tag, proxy: proxy),
              let auth = proxy.string("auth-str", "auth_str", "auth") else {
            return nil
        }

        outbound["auth_str"] = auth
        if let up = mbpsValue(proxy.string("up")) {
            outbound["up_mbps"] = up
        }
        if let down = mbpsValue(proxy.string("down")) {
            outbound["down_mbps"] = down
        }
        if let obfs = proxy.string("obfs") {
            outbound["obfs"] = obfs
        }
        if let tls = tlsOptions(proxy, forceEnabled: true) {
            outbound["tls"] = tls
        }
        return outbound
    }

    private static func tuic(
        _ proxy: [String: ClashYAMLValue],
        tag: String
    ) -> [String: Any]? {
        guard var outbound = base(type: "tuic", tag: tag, proxy: proxy),
              let uuid = proxy.string("uuid", "token"),
              let password = proxy.string("password") else {
            return nil
        }

        outbound["uuid"] = uuid
        outbound["password"] = password
        if let congestion = proxy.string(
            "congestion-controller",
            "congestion_control"
        ) {
            outbound["congestion_control"] = congestion
        }
        if let relayMode = proxy.string("udp-relay-mode", "udp_relay_mode") {
            outbound["udp_relay_mode"] = relayMode
        }
        if let tls = tlsOptions(proxy, forceEnabled: true) {
            outbound["tls"] = tls
        }
        return outbound
    }

    private static func anyTLS(
        _ proxy: [String: ClashYAMLValue],
        tag: String
    ) -> [String: Any]? {
        guard var outbound = base(type: "anytls", tag: tag, proxy: proxy),
              let password = proxy.string("password") else {
            return nil
        }

        outbound["password"] = password
        if let tls = tlsOptions(proxy, forceEnabled: true) {
            outbound["tls"] = tls
        }
        return outbound
    }

    private static func socks(
        _ proxy: [String: ClashYAMLValue],
        tag: String
    ) -> [String: Any]? {
        guard var outbound = base(type: "socks", tag: tag, proxy: proxy) else {
            return nil
        }

        outbound["version"] = "5"
        if let username = proxy.string("username") {
            outbound["username"] = username
        }
        if let password = proxy.string("password") {
            outbound["password"] = password
        }
        return outbound
    }

    private static func http(
        _ proxy: [String: ClashYAMLValue],
        tag: String
    ) -> [String: Any]? {
        guard var outbound = base(type: "http", tag: tag, proxy: proxy) else {
            return nil
        }

        if let username = proxy.string("username") {
            outbound["username"] = username
        }
        if let password = proxy.string("password") {
            outbound["password"] = password
        }
        if let tls = tlsOptions(proxy) {
            outbound["tls"] = tls
        }
        return outbound
    }

    private static func wireguard(
        _ proxy: [String: ClashYAMLValue],
        tag: String
    ) -> [String: Any]? {
        guard var outbound = base(type: "wireguard", tag: tag, proxy: proxy),
              let privateKey = proxy.string("private-key", "private_key"),
              let peerPublicKey = proxy.string(
                "public-key",
                "peer-public-key",
                "peer_public_key"
              ) else {
            return nil
        }

        outbound["private_key"] = privateKey
        outbound["peer_public_key"] = peerPublicKey
        if let addresses = proxy.stringArray("ip", "ipv6", "local-address") {
            outbound["local_address"] = addresses
        }
        if let preSharedKey = proxy.string("preshared-key", "pre-shared-key") {
            outbound["pre_shared_key"] = preSharedKey
        }
        if let reserved = proxy.intArray("reserved") {
            outbound["reserved"] = reserved
        }
        if let mtu = proxy.int("mtu") {
            outbound["mtu"] = mtu
        }
        return outbound
    }

    private static func tlsOptions(
        _ proxy: [String: ClashYAMLValue],
        forceEnabled: Bool = false
    ) -> [String: Any]? {
        let enabled = forceEnabled || (proxy.bool("tls") ?? false)
        guard enabled else {
            return nil
        }

        var tls: [String: Any] = ["enabled": true]
        if let serverName = proxy.string("servername", "sni", "server-name") {
            tls["server_name"] = serverName
        }
        if let insecure = proxy.bool("skip-cert-verify", "insecure") {
            tls["insecure"] = insecure
        }
        if let alpn = proxy.stringArray("alpn") {
            tls["alpn"] = alpn
        }
        if let fingerprint = proxy.string("client-fingerprint") {
            tls["utls"] = [
                "enabled": true,
                "fingerprint": fingerprint
            ]
        }
        if let reality = proxy.dictionary("reality-opts") {
            var realityOptions: [String: Any] = ["enabled": true]
            if let publicKey = reality.string("public-key") {
                realityOptions["public_key"] = normalizedRealityPublicKey(publicKey)
            }
            if let shortID = reality.string("short-id") {
                realityOptions["short_id"] = shortID
            }
            tls["reality"] = realityOptions
        }
        return tls
    }

    /// Clash 订阅常把 Reality 公钥保留为带 padding 的 Base64；
    /// sing-box 的 public_key 需要无 padding 的 Base64URL 形式。
    private static func normalizedRealityPublicKey(_ raw: String) -> String {
        var key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while key.hasSuffix("=") {
            key.removeLast()
        }
        return key
    }

    private static func transportOptions(
        _ proxy: [String: ClashYAMLValue]
    ) -> [String: Any]? {
        let network = (proxy.string("network") ?? "tcp").lowercased()

        switch network {
        case "ws":
            let options = proxy.dictionary("ws-opts") ?? [:]
            var transport: [String: Any] = ["type": "ws"]
            if let path = options.string("path"), !path.isEmpty {
                transport["path"] = path
            }
            if let headers = options.dictionary("headers") {
                var mapped: [String: String] = [:]
                for (key, value) in headers {
                    if let value = value.scalarValue {
                        mapped[key] = value
                    }
                }
                if !mapped.isEmpty {
                    transport["headers"] = mapped
                }
            }
            if let maxEarlyData = options.int("max-early-data") {
                transport["max_early_data"] = maxEarlyData
            }
            if let headerName = options.string("early-data-header-name") {
                transport["early_data_header_name"] = headerName
            }
            return transport

        case "grpc":
            let options = proxy.dictionary("grpc-opts") ?? [:]
            var transport: [String: Any] = ["type": "grpc"]
            if let serviceName = options.string("grpc-service-name") {
                transport["service_name"] = serviceName
            }
            return transport

        case "h2", "http":
            let options = proxy.dictionary("h2-opts", "http-opts") ?? [:]
            var transport: [String: Any] = ["type": "http"]
            if let hosts = options.stringArray("host", "hosts") {
                transport["host"] = hosts
            }
            if let path = options.string("path"), !path.isEmpty {
                transport["path"] = path
            }
            return transport

        default:
            return nil
        }
    }

    private static func pluginOptions(
        for plugin: String,
        proxy: [String: ClashYAMLValue]
    ) -> String? {
        guard let options = proxy.dictionary("plugin-opts") else {
            return nil
        }

        if plugin == "v2ray-plugin" {
            var parts: [String] = []
            if let mode = options.string("mode") {
                parts.append("mode=\(mode)")
            }
            if let host = options.string("host") {
                parts.append("host=\(host)")
            }
            if let path = options.string("path") {
                parts.append("path=\(path)")
            }
            if options.bool("tls") == true {
                parts.append("tls")
            }
            return parts.isEmpty ? nil : parts.joined(separator: ";")
        }

        return nil
    }

    private static func mbpsValue(_ raw: String?) -> Int? {
        guard let raw else {
            return nil
        }
        let number = raw
            .split(separator: " ")
            .first
            .map(String.init) ?? raw
        if let value = Int(number) {
            return value
        }
        if let value = Double(number) {
            return Int(value)
        }
        return nil
    }
}

private extension Dictionary where Key == String, Value == ClashYAMLValue {
    func string(_ keys: String...) -> String? {
        for key in keys {
            if let value = self[key]?.scalarValue {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return trimmed
                }
            }
        }
        return nil
    }

    func int(_ keys: String...) -> Int? {
        for key in keys {
            guard let raw = self[key]?.scalarValue else {
                continue
            }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let value = Int(trimmed) {
                return value
            }
            if let value = Double(trimmed) {
                return Int(value)
            }
        }
        return nil
    }

    func bool(_ keys: String...) -> Bool? {
        for key in keys {
            guard let raw = self[key]?.scalarValue else {
                continue
            }
            switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "yes", "on", "1":
                return true
            case "false", "no", "off", "0":
                return false
            default:
                continue
            }
        }
        return nil
    }

    func dictionary(
        _ keys: String...
    ) -> [String: ClashYAMLValue]? {
        for key in keys {
            if let value = self[key] {
                let dictionary = value.mappingValue
                if !dictionary.isEmpty {
                    return dictionary
                }
            }
        }
        return nil
    }

    func stringArray(_ keys: String...) -> [String]? {
        for key in keys {
            if let values = self[key]?.sequenceValue {
                let strings = values.compactMap { $0.scalarValue }
                if !strings.isEmpty {
                    return strings
                }
            }
            if let raw = self[key]?.scalarValue {
                let parts = raw
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                if !parts.isEmpty {
                    return parts
                }
            }
        }
        return nil
    }

    func intArray(_ keys: String...) -> [Int]? {
        for key in keys {
            guard let values = self[key]?.sequenceValue else {
                continue
            }
            let ints = values.compactMap { value -> Int? in
                guard let raw = value.scalarValue else {
                    return nil
                }
                return Int(raw.trimmingCharacters(in: .whitespaces))
            }
            if !ints.isEmpty {
                return ints
            }
        }
        return nil
    }
}
