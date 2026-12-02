import Foundation

struct DNSBuildResult {
    let config: [String: Any]
    let didChange: Bool
    let warnings: [String]
}

/// 在 Geo 绑定之后生成 SingDeck 管理的真实 IP / FakeIP DNS 配置。
struct DNSConfigurationBuilder: DNSBuilding {
    static let localServerTag = "singdeck-dns-local"
    static let domesticServerTag = "singdeck-dns-cn"
    static let foreignServerTag = "singdeck-dns-foreign"
    static let defaultServerTag = "singdeck-dns-default"
    static let fakeIPServerTag = "singdeck-dns-fakeip"
    static let requiredRuleSetTags: Set<String> = [
        "geosite-cn",
        "geosite-geolocation-!cn"
    ]

    private static let managedServerTags: Set<String> = [
        localServerTag,
        domesticServerTag,
        foreignServerTag,
        defaultServerTag,
        fakeIPServerTag
    ]

    func build(
        config: [String: Any],
        settings: DNSOverrideSettings,
        boundRuleSetTags: Set<String>
    ) throws -> DNSBuildResult {
        guard settings.enabled else {
            return DNSBuildResult(config: config, didChange: false, warnings: [])
        }
        guard settings.detourPolicy == .automatic else {
            throw DNSOverrideError.unsupportedDetourPolicy
        }

        let missingRuleSets = Self.requiredRuleSetTags.subtracting(boundRuleSetTags)
        guard missingRuleSets.isEmpty else {
            throw DNSOverrideError.requiredRuleSetNotBound(
                missingRuleSets.sorted()
            )
        }

        try validate(settings.defaultServer, name: "默认 DNS")
        try validate(settings.domestic, name: "国内 DNS")
        try validate(settings.foreign, name: "国外 DNS")
        guard !settings.defaultServer.address
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty else {
            throw DNSOverrideError.emptyDefaultServer
        }

        var result = config
        var route: [String: Any]
        if let existingRoute = config["route"] {
            guard let dictionary = existingRoute as? [String: Any] else {
                throw DNSOverrideError.invalidRouteObject
            }
            route = dictionary
        } else {
            route = [:]
        }

        var dns: [String: Any]
        if let existingDNS = config["dns"] {
            guard let dictionary = existingDNS as? [String: Any] else {
                throw DNSOverrideError.invalidDNSObject
            }
            dns = dictionary
        } else {
            dns = [:]
        }

        var servers: [Any]
        if let existingServers = dns["servers"] {
            guard let array = existingServers as? [Any] else {
                throw DNSOverrideError.invalidDNSObject
            }
            servers = array
        } else {
            servers = []
        }

        for server in servers {
            guard let dictionary = server as? [String: Any],
                  let tag = dictionary["tag"] as? String,
                  Self.managedServerTags.contains(tag) else {
                continue
            }
            throw DNSOverrideError.managedServerTagConflict(tag)
        }

        let outboundTags = outboundTags(in: config)
        var warnings: [String] = []
        let fakeIPRanges: FakeIPRangeValidation?
        if settings.mode == .fakeIP {
            fakeIPRanges = try IPCIDRValidator.validateFakeIPRanges(
                ipv4: settings.fakeIPv4Range,
                ipv6: settings.fakeIPv6Range
            )
            warnings.append(contentsOf: fakeIPRanges?.warnings ?? [])
            warnings.append(
                contentsOf: fakeIPRouteWarnings(
                    route: route,
                    config: config
                )
            )
        } else {
            fakeIPRanges = nil
        }

        let automaticForeignDetour = try automaticForeignDetour(
            route: route,
            config: config,
            warnings: &warnings
        )

        var managedServers: [[String: Any]] = [
            [
                "type": "local",
                "tag": Self.localServerTag
            ]
        ]
        managedServers.append(
            try serverObject(
                tag: Self.domesticServerTag,
                setting: settings.domestic,
                strategy: settings.strategy
            )
        )
        managedServers.append(
            try serverObject(
                tag: Self.foreignServerTag,
                setting: settings.foreign,
                automaticDetour: automaticForeignDetour,
                strategy: settings.strategy
            )
        )
        managedServers.append(
            try serverObject(
                tag: Self.defaultServerTag,
                setting: settings.defaultServer,
                strategy: settings.strategy
            )
        )
        if let fakeIPRanges {
            var fakeIPServer: [String: Any] = [
                "type": "fakeip",
                "tag": Self.fakeIPServerTag,
                "inet4_range": fakeIPRanges.ipv4Range
            ]
            if let ipv6Range = fakeIPRanges.ipv6Range {
                fakeIPServer["inet6_range"] = ipv6Range
            }
            managedServers.insert(fakeIPServer, at: managedServers.count - 1)
        }

        let knownServerTags = Set(
            servers.compactMap { ($0 as? [String: Any])?["tag"] as? String }
        ).union(Self.managedServerTags)
        for server in managedServers {
            try validateResolverAndDetour(
                in: server,
                knownServerTags: knownServerTags,
                outboundTags: outboundTags
            )
        }

        servers.append(contentsOf: managedServers)
        dns["servers"] = servers
        dns["rules"] = settings.mode == .fakeIP
            ? Self.fakeIPRules
            : Self.realIPRules
        dns["final"] = Self.defaultServerTag
        route["default_domain_resolver"] = [
            "server": Self.defaultServerTag
        ]
        result["dns"] = dns
        result["route"] = route

        if settings.mode == .fakeIP {
            try enableCacheFile(in: &result, warnings: &warnings)
        }

        return DNSBuildResult(
            config: result,
            didChange: true,
            warnings: warnings
        )
    }

    private static let realIPRules: [[String: Any]] = [
        [
            "preferred_by": ["local"],
            "action": "route",
            "server": localServerTag
        ],
        [
            "domain_suffix": [".local", ".lan", ".home.arpa"],
            "action": "route",
            "server": localServerTag
        ],
        [
            "rule_set": ["geosite-cn"],
            "action": "route",
            "server": domesticServerTag
        ],
        [
            "rule_set": ["geosite-geolocation-!cn"],
            "action": "route",
            "server": foreignServerTag
        ]
    ]

    private static let fakeIPRules: [[String: Any]] = [
        [
            "preferred_by": ["local"],
            "action": "route",
            "server": localServerTag
        ],
        [
            "domain_suffix": [".local", ".lan", ".home.arpa"],
            "action": "route",
            "server": localServerTag
        ],
        [
            "rule_set": ["geosite-cn"],
            "action": "route",
            "server": domesticServerTag
        ],
        [
            "query_type": ["A", "AAAA"],
            "rule_set": ["geosite-geolocation-!cn"],
            "action": "route",
            "server": fakeIPServerTag
        ],
        [
            "rule_set": ["geosite-geolocation-!cn"],
            "action": "route",
            "server": foreignServerTag
        ]
    ]

    private func validate(_ setting: DNSServerSetting, name: String) throws {
        let address = setting.address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else {
            throw DNSOverrideError.invalidServer("\(name)地址为空")
        }
        guard address == setting.address,
              !address.contains("://"),
              !address.contains("/"),
              !address.contains(where: \.isWhitespace) else {
            throw DNSOverrideError.invalidServer("\(name)地址格式无效：\(setting.address)")
        }

        let port = setting.port ?? setting.transport.defaultPort
        guard (1...65535).contains(port) else {
            throw DNSOverrideError.invalidPort(port)
        }
        if setting.transport == .https || setting.transport == .h3 {
            let path = setting.path ?? "/dns-query"
            guard path.hasPrefix("/") else {
                throw DNSOverrideError.invalidServer("\(name)的 DoH path 必须以 / 开头")
            }
        } else if setting.path != nil {
            throw DNSOverrideError.invalidServer(
                "\(name)使用 \(setting.transport.rawValue) 时不能设置 path"
            )
        }

        if !DNSServerURIParser.isIPAddress(address) {
            guard let resolver = setting.domainResolver,
                  !resolver.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw DNSOverrideError.missingDomainResolver(address)
            }
        }
    }

    private func serverObject(
        tag: String,
        setting: DNSServerSetting,
        automaticDetour: String? = nil,
        strategy: DNSStrategy?
    ) throws -> [String: Any] {
        let port = setting.port ?? setting.transport.defaultPort
        var server: [String: Any] = [
            "type": setting.transport.rawValue,
            "tag": tag,
            "server": setting.address,
            "server_port": port
        ]

        if setting.transport == .https || setting.transport == .h3 {
            server["path"] = setting.path ?? "/dns-query"
        }
        if let resolver = setting.domainResolver,
           !resolver.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            server["domain_resolver"] = ["server": resolver]
        }
        if let detour = setting.detour ?? automaticDetour,
           !detour.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            server["detour"] = detour
        }
        if let strategy {
            server["strategy"] = strategy.rawValue
        }
        return server
    }

    private func validateResolverAndDetour(
        in server: [String: Any],
        knownServerTags: Set<String>,
        outboundTags: Set<String>
    ) throws {
        if let resolver = server["domain_resolver"] as? [String: Any],
           let tag = resolver["server"] as? String,
           !knownServerTags.contains(tag) {
            throw DNSOverrideError.invalidServer(
                "domain_resolver 指向不存在的 DNS 服务器「\(tag)」"
            )
        }
        if let detour = server["detour"] as? String,
           !outboundTags.contains(detour) {
            throw DNSOverrideError.unknownDetourTag(detour)
        }
    }

    private func automaticForeignDetour(
        route: [String: Any],
        config: [String: Any],
        warnings: inout [String]
    ) throws -> String? {
        guard let finalTag = route["final"] as? String,
              let outbounds = config["outbounds"] as? [Any] else {
            warnings.append("route.final 未指向出站，国外 DNS 未设置 detour。")
            return nil
        }

        guard let outbound = outbounds
            .compactMap({ $0 as? [String: Any] })
            .first(where: { $0["tag"] as? String == finalTag }),
              let type = outbound["type"] as? String else {
            warnings.append("route.final「\(finalTag)」不存在，国外 DNS 未设置 detour。")
            return nil
        }

        guard type != "direct", type != "block", type != "dns" else {
            warnings.append(
                "route.final「\(finalTag)」不是代理出站，国外 DNS 未设置 detour。"
            )
            return nil
        }
        return finalTag
    }

    private func fakeIPRouteWarnings(
        route: [String: Any],
        config: [String: Any]
    ) -> [String] {
        guard let finalTag = route["final"] as? String else {
            return [
                "FakeIP 需要代理出口，但 route.final 未指向出站；域名可能无法正常代理。"
            ]
        }
        guard let outbounds = config["outbounds"] as? [Any],
              let outbound = outbounds
                .compactMap({ $0 as? [String: Any] })
                .first(where: { $0["tag"] as? String == finalTag }),
              let type = outbound["type"] as? String else {
            return [
                "FakeIP 需要代理出口，但 route.final「\(finalTag)」不存在。"
            ]
        }
        guard type != "direct", type != "block", type != "dns" else {
            return [
                "FakeIP 需要代理出口，但 route.final 指向「\(finalTag)」（\(type)），部分连接可能绕过代理。"
            ]
        }
        return []
    }

    private func enableCacheFile(
        in config: inout [String: Any],
        warnings: inout [String]
    ) throws {
        var experimental: [String: Any]
        if let existing = config["experimental"] {
            guard let dictionary = existing as? [String: Any] else {
                throw DNSOverrideError.invalidExperimentalObject
            }
            experimental = dictionary
        } else {
            experimental = [:]
        }

        var cacheFile: [String: Any]
        if let existing = experimental["cache_file"] {
            guard let dictionary = existing as? [String: Any] else {
                throw DNSOverrideError.invalidCacheFileObject
            }
            cacheFile = dictionary
        } else {
            cacheFile = [:]
        }

        let wasEnabled = cacheFile["enabled"] as? Bool == true
        cacheFile["enabled"] = true
        experimental["cache_file"] = cacheFile
        config["experimental"] = experimental

        if !wasEnabled {
            warnings.append(
                "已自动启用 experimental.cache_file，FakeIP 映射需要持久化缓存；已有缓存路径和其他字段会保留。"
            )
        }
    }

    private func outboundTags(in config: [String: Any]) -> Set<String> {
        guard let outbounds = config["outbounds"] as? [Any] else {
            return []
        }
        return Set(
            outbounds.compactMap { ($0 as? [String: Any])?["tag"] as? String }
        )
    }
}
