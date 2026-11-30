import Foundation

private enum HarnessError: LocalizedError {
    case assertion(String)

    var errorDescription: String? {
        switch self {
        case .assertion(let message):
            return message
        }
    }
}

private struct ResourceDefinition {
    let tag: String
    let fileName: String
    let kind: GeoResourceKind
}

private let resourceDefinitions = [
    ResourceDefinition(
        tag: "geosite-cn",
        fileName: "geosite-cn.srs",
        kind: .geosite
    ),
    ResourceDefinition(
        tag: "geosite-geolocation-!cn",
        fileName: "geosite-geolocation-!cn.srs",
        kind: .geosite
    ),
    ResourceDefinition(
        tag: "geosite-category-ads-all",
        fileName: "geosite-category-ads-all.srs",
        kind: .geosite
    ),
    ResourceDefinition(
        tag: "geoip-cn",
        fileName: "geoip-cn.srs",
        kind: .geoip
    )
]

private func expect(
    _ condition: @autoclosure () -> Bool,
    _ message: String
) throws {
    guard condition() else {
        throw HarnessError.assertion(message)
    }
}

private func makeSnapshots(resourceDirectory: URL) throws -> [GeoResourceSnapshot] {
    try resourceDefinitions.map { definition in
        let fileURL = resourceDirectory.appendingPathComponent(definition.fileName)
        let data = try Data(contentsOf: fileURL)
        let resource = GeoResource(
            id: definition.tag,
            kind: definition.kind,
            tag: definition.tag,
            fileName: definition.fileName,
            url: URL(string: "https://example.com/\(definition.fileName)")!,
            sha256: String(repeating: "0", count: 64),
            size: Int64(data.count),
            etag: nil,
            lastModified: nil,
            updatedAt: nil,
            lastCheckedAt: nil,
            lastError: nil
        )
        return GeoResourceSnapshot(
            resource: resource,
            fileURL: fileURL,
            status: .ready,
            actualSize: Int64(data.count),
            actualSHA256: nil
        )
    }
}

private func loadObject(at url: URL) throws -> [String: Any] {
    let data = try Data(contentsOf: url)
    guard let object = try JSONSerialization.jsonObject(
        with: data
    ) as? [String: Any] else {
        throw HarnessError.assertion("fixture 根节点不是 JSON Object")
    }
    return object
}

private func routeRulesEqual(
    _ lhs: [String: Any],
    _ rhs: [String: Any]
) -> Bool {
    let left = (lhs["route"] as? [String: Any])?["rules"] as? [Any] ?? []
    let right = (rhs["route"] as? [String: Any])?["rules"] as? [Any] ?? []
    return NSArray(array: left).isEqual(to: right)
}

private func serverTags(in config: [String: Any]) -> [String] {
    let dns = config["dns"] as? [String: Any]
    let servers = dns?["servers"] as? [Any] ?? []
    return servers.compactMap {
        ($0 as? [String: Any])?["tag"] as? String
    }
}

private func dnsServer(
    tag: String,
    in config: [String: Any]
) -> [String: Any]? {
    let dns = config["dns"] as? [String: Any]
    let servers = dns?["servers"] as? [Any] ?? []
    return servers
        .compactMap { $0 as? [String: Any] }
        .first { $0["tag"] as? String == tag }
}

private func dnsRules(in config: [String: Any]) -> [[String: Any]] {
    let dns = config["dns"] as? [String: Any]
    let rules = dns?["rules"] as? [Any] ?? []
    return rules.compactMap { $0 as? [String: Any] }
}

private func buildConfiguration(
    fixtureURL: URL,
    resourceDirectory: URL,
    settings: DNSOverrideSettings
) throws -> (source: [String: Any], config: [String: Any], result: DNSBuildResult) {
    let source = try loadObject(at: fixtureURL)
    let snapshots = try makeSnapshots(resourceDirectory: resourceDirectory)

    let binder = GeoResourceBinder()
    let binding = try binder.bind(
        config: source,
        resources: snapshots,
        requiredTags: DNSConfigurationBuilder.requiredRuleSetTags
    )
    let dnsResult = try DNSConfigurationBuilder().build(
        config: binding.config,
        settings: settings,
        boundRuleSetTags: binding.boundTags
    )
    let result = dnsResult.config

    try expect(routeRulesEqual(source, result), "生成器不应修改 route.rules")
    try expect(
        dnsResult.didChange,
        "启用 DNS 覆写后必须标记配置变化"
    )
    return (source, result, dnsResult)
}

private func write(_ config: [String: Any], to outputURL: URL) throws {
    let data = try JSONSerialization.data(
        withJSONObject: config,
        options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    )
    try data.write(to: outputURL, options: .atomic)
}

private func verifyCommonDNS(
    source: [String: Any],
    config: [String: Any],
    resourceDirectory: URL
) throws {
    let dns = config["dns"] as? [String: Any]
    try expect(
        dns?["final"] as? String == "singdeck-dns-default",
        "dns.final 必须指向 singdeck-dns-default"
    )
    let route = config["route"] as? [String: Any]
    let resolver = route?["default_domain_resolver"] as? [String: Any]
    try expect(
        resolver?["server"] as? String == "singdeck-dns-default",
        "route.default_domain_resolver 未指向 SingDeck 默认 DNS"
    )

    let definitions = route?["rule_set"] as? [Any] ?? []
    for tag in ["geosite-cn", "geosite-geolocation-!cn"] {
        let definition = definitions
            .compactMap { $0 as? [String: Any] }
            .first { $0["tag"] as? String == tag }
        try expect(definition?["type"] as? String == "local", "\(tag) 未绑定为 local")
        try expect(definition?["format"] as? String == "binary", "\(tag) 未绑定为 binary")
        let path = definition?["path"] as? String ?? ""
        try expect(path.hasPrefix(resourceDirectory.path), "\(tag) 未指向本地 Geo 目录")
    }

    let tags = serverTags(in: config)
    for tag in [
        "singdeck-dns-local",
        "singdeck-dns-cn",
        "singdeck-dns-foreign",
        "singdeck-dns-default"
    ] {
        try expect(tags.contains(tag), "缺少 DNS 服务器 \(tag)")
    }

    let originalTags = serverTags(in: source)
    for tag in originalTags {
        try expect(tags.contains(tag), "原有 DNS 服务器 \(tag) 未被保留")
    }
}

private func verifyRealIPGeneration(
    fixtureURL: URL,
    outputURL: URL,
    resourceDirectory: URL
) throws {
    var settings = DNSOverrideSettings.defaults
    settings.enabled = true
    settings.mode = .realIP
    settings.detourPolicy = .automatic

    let generated = try buildConfiguration(
        fixtureURL: fixtureURL,
        resourceDirectory: resourceDirectory,
        settings: settings
    )
    try verifyCommonDNS(
        source: generated.source,
        config: generated.config,
        resourceDirectory: resourceDirectory
    )
    try expect(
        !serverTags(in: generated.config).contains("singdeck-dns-fakeip"),
        "真实 IP 模式不应生成 FakeIP server"
    )
    try write(generated.config, to: outputURL)
}

private func verifyFakeIPBasicGeneration(
    fixtureURL: URL,
    outputURL: URL,
    resourceDirectory: URL
) throws {
    var settings = DNSOverrideSettings.defaults
    settings.enabled = true
    settings.mode = .fakeIP
    settings.detourPolicy = .automatic
    settings.fakeIPv4Range = "198.18.0.0/15"
    settings.fakeIPv6Range = nil

    let generated = try buildConfiguration(
        fixtureURL: fixtureURL,
        resourceDirectory: resourceDirectory,
        settings: settings
    )
    let config = generated.config
    try verifyCommonDNS(
        source: generated.source,
        config: config,
        resourceDirectory: resourceDirectory
    )

    let fakeIP = dnsServer(tag: "singdeck-dns-fakeip", in: config)
    try expect(fakeIP?["type"] as? String == "fakeip", "FakeIP server 类型错误")
    try expect(
        fakeIP?["inet4_range"] as? String == "198.18.0.0/15",
        "FakeIP IPv4 范围未写入"
    )
    try expect(fakeIP?["inet6_range"] == nil, "未配置 IPv6 时不应写入 inet6_range")

    let rules = dnsRules(in: config)
    try expect(rules.count == 5, "FakeIP 模式必须生成 5 条 DNS 规则")
    let fakeIPRule = rules.first {
        $0["server"] as? String == "singdeck-dns-fakeip"
    }
    try expect(
        fakeIPRule?["rule_set"] as? [String] == ["geosite-geolocation-!cn"],
        "FakeIP 规则必须只命中 geosite-geolocation-!cn"
    )
    try expect(
        fakeIPRule?["query_type"] as? [String] == ["A", "AAAA"],
        "FakeIP 规则必须只匹配 A/AAAA"
    )

    let dns = config["dns"] as? [String: Any]
    try expect(
        dns?["final"] as? String != "singdeck-dns-fakeip",
        "dns.final 不能指向 FakeIP"
    )
    let resolver = (config["route"] as? [String: Any])?["default_domain_resolver"]
        as? [String: Any]
    try expect(
        resolver?["server"] as? String != "singdeck-dns-fakeip",
        "route.default_domain_resolver 不能指向 FakeIP"
    )

    let cacheFile = (config["experimental"] as? [String: Any])?["cache_file"]
        as? [String: Any]
    try expect(cacheFile?["enabled"] as? Bool == true, "FakeIP 必须启用 cache_file")
    try expect(
        generated.result.warnings.contains {
            $0.contains("已自动启用 experimental.cache_file")
        },
        "自动启用 cache_file 时应产生提示"
    )
    try expect(
        !generated.result.warnings.contains {
            $0.contains("FakeIP 需要代理出口")
        },
        "代理出口正常时不应产生 FakeIP 出口警告"
    )

    try write(config, to: outputURL)
}

private func verifyFakeIPIPv6AndCachePreservation(
    fixtureURL: URL,
    outputURL: URL,
    resourceDirectory: URL
) throws {
    var settings = DNSOverrideSettings.defaults
    settings.enabled = true
    settings.mode = .fakeIP
    settings.detourPolicy = .automatic
    settings.fakeIPv4Range = "198.18.0.0/15"
    settings.fakeIPv6Range = "2001:2::/48"

    let generated = try buildConfiguration(
        fixtureURL: fixtureURL,
        resourceDirectory: resourceDirectory,
        settings: settings
    )
    try verifyCommonDNS(
        source: generated.source,
        config: generated.config,
        resourceDirectory: resourceDirectory
    )

    let fakeIP = dnsServer(tag: "singdeck-dns-fakeip", in: generated.config)
    try expect(
        fakeIP?["inet6_range"] as? String == "2001:2::/48",
        "FakeIP IPv6 范围未写入"
    )
    let cacheFile = (generated.config["experimental"] as? [String: Any])?["cache_file"]
        as? [String: Any]
    try expect(cacheFile?["enabled"] as? Bool == true, "已有 cache_file 未启用")
    try expect(
        cacheFile?["path"] as? String == "fakeip-cache.db",
        "启用 cache_file 时必须保留已有 path"
    )
    try write(generated.config, to: outputURL)
}

private func verifyFakeIPRouteWarning(
    fixtureURL: URL,
    outputURL: URL,
    resourceDirectory: URL
) throws {
    let source = try loadObject(at: fixtureURL)
    var route = source["route"] as? [String: Any] ?? [:]
    route["final"] = "direct"
    var directSource = source
    directSource["route"] = route

    let temporaryInput = outputURL.deletingLastPathComponent()
        .appendingPathComponent("fakeip-direct-input.json")
    try write(directSource, to: temporaryInput)

    var settings = DNSOverrideSettings.defaults
    settings.enabled = true
    settings.mode = .fakeIP
    settings.detourPolicy = .automatic
    settings.fakeIPv4Range = "198.18.0.0/15"

    let generated = try buildConfiguration(
        fixtureURL: temporaryInput,
        resourceDirectory: resourceDirectory,
        settings: settings
    )
    try expect(
        generated.result.warnings.contains {
            $0.contains("FakeIP 需要代理出口")
        },
        "route.final 为 direct 时必须产生 FakeIP 警告"
    )
    try write(generated.config, to: outputURL)
}

private func verifyFailurePaths(
    fixtureURL: URL,
    resourceDirectory: URL
) throws {
    let source = try loadObject(at: fixtureURL)
    let snapshots = try makeSnapshots(resourceDirectory: resourceDirectory)
    let binder = GeoResourceBinder()

    do {
        _ = try binder.bind(
            config: source,
            resources: snapshots.filter { $0.id != "geosite-cn" },
            requiredTags: DNSConfigurationBuilder.requiredRuleSetTags
        )
        throw HarnessError.assertion("缺少必需 Geo 资源时应当失败")
    } catch is GeoResourceError {
        // Expected.
    }

    var settings = DNSOverrideSettings.defaults
    settings.enabled = true
    var conflicting = source
    conflicting["dns"] = [
        "servers": [
            [
                "type": "udp",
                "tag": "singdeck-dns-cn",
                "server": "9.9.9.9",
                "server_port": 53
            ]
        ]
    ]
    do {
        _ = try DNSConfigurationBuilder().build(
            config: conflicting,
            settings: settings,
            boundRuleSetTags: DNSConfigurationBuilder.requiredRuleSetTags
        )
        throw HarnessError.assertion("保留 DNS tag 冲突时应当失败")
    } catch is DNSOverrideError {
        // Expected.
    }

    do {
        _ = try IPCIDRValidator.validateFakeIPRanges(
            ipv4: "198.18.0.0/33",
            ipv6: nil
        )
        throw HarnessError.assertion("非法 IPv4 CIDR 应当失败")
    } catch DNSOverrideError.invalidFakeIPRange(_) {
        // Expected.
    }

    do {
        _ = try IPCIDRValidator.validateFakeIPRanges(
            ipv4: "0.0.0.0/0",
            ipv6: nil
        )
        throw HarnessError.assertion("FakeIP 默认路由范围应当失败")
    } catch DNSOverrideError.invalidFakeIPRange(_) {
        // Expected.
    }

    do {
        _ = try IPCIDRValidator.validateFakeIPRanges(
            ipv4: "198.18.0.0/15",
            ipv6: "::/0"
        )
        throw HarnessError.assertion("FakeIP IPv6 默认路由范围应当失败")
    } catch DNSOverrideError.invalidFakeIPRange(_) {
        // Expected.
    }

    do {
        _ = try IPCIDRValidator.validateFakeIPRanges(
            ipv4: "192.168.0.0/16",
            ipv6: nil
        )
        throw HarnessError.assertion("FakeIP 与 IPv4 私网重叠应当失败")
    } catch DNSOverrideError.privateFakeIPRange(_) {
        // Expected.
    }

    do {
        _ = try IPCIDRValidator.validateFakeIPRanges(
            ipv4: "198.18.0.0/15",
            ipv6: "fc00::/7"
        )
        throw HarnessError.assertion("FakeIP 与 IPv6 私网重叠应当失败")
    } catch DNSOverrideError.privateFakeIPRange(_) {
        // Expected.
    }

    let smallRange = try IPCIDRValidator.validateFakeIPRanges(
        ipv4: "198.18.0.0/32",
        ipv6: nil
    )
    try expect(!smallRange.warnings.isEmpty, "小于 /24 的 FakeIP 范围应产生警告")

    var invalidCacheSource = source
    invalidCacheSource["experimental"] = [
        "cache_file": []
    ]
    var fakeIPSettings = DNSOverrideSettings.defaults
    fakeIPSettings.enabled = true
    fakeIPSettings.mode = .fakeIP
    do {
        _ = try DNSConfigurationBuilder().build(
            config: invalidCacheSource,
            settings: fakeIPSettings,
            boundRuleSetTags: DNSConfigurationBuilder.requiredRuleSetTags
        )
        throw HarnessError.assertion("cache_file 类型错误时应当失败")
    } catch DNSOverrideError.invalidCacheFileObject {
        // Expected.
    }
}

private func verifyDNSParser() throws {
    let bareIP = try DNSServerURIParser.parse("223.5.5.5")
    try expect(bareIP.transport == .udp && bareIP.port == 53, "裸 IP 应解析为 UDP 53")
    try expect(bareIP.domainResolver == nil, "裸 IP 不应需要 domain_resolver")

    let hostname = try DNSServerURIParser.parse("dns.example.com")
    try expect(
        hostname.domainResolver == "singdeck-dns-local",
        "裸主机名应设置本地 domain_resolver"
    )

    let doh = try DNSServerURIParser.parse("https://dns.alidns.com")
    try expect(
        doh.transport == .https
            && doh.port == 443
            && doh.path == "/dns-query",
        "DoH 应默认使用 443 与 /dns-query"
    )

    let ipv6 = try DNSServerURIParser.parse("[2001:db8::1]:5353")
    try expect(
        ipv6.address == "2001:db8::1" && ipv6.port == 5353,
        "IPv6 带端口应解析为方括号格式"
    )

    do {
        _ = try DNSServerURIParser.parse("http://dns.example.com")
        throw HarnessError.assertion("http:// 应被拒绝")
    } catch is DNSOverrideError {
        // Expected.
    }
}

do {
    guard CommandLine.arguments.count == 3 else {
        throw HarnessError.assertion(
            "用法：dns-geo-harness <repo-root> <output-directory>"
        )
    }
    let repoRoot = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let outputDirectory = URL(
        fileURLWithPath: CommandLine.arguments[2],
        isDirectory: true
    )
    let resourceDirectory = repoRoot
        .appendingPathComponent("SingDeck/Resources/Geo", isDirectory: true)
    let fixtureDirectory = repoRoot
        .appendingPathComponent("Scripts/macos/dns-geo-tests/fixtures", isDirectory: true)

    try FileManager.default.createDirectory(
        at: outputDirectory,
        withIntermediateDirectories: true
    )

    try verifyDNSParser()
    print("PASS  dns-uri-parser")

    for name in ["no-dns", "existing-dns", "legacy-resolve"] {
        try verifyRealIPGeneration(
            fixtureURL: fixtureDirectory.appendingPathComponent("\(name).json"),
            outputURL: outputDirectory.appendingPathComponent("\(name).generated.json"),
            resourceDirectory: resourceDirectory
        )
        print("PASS  real-ip-\(name)")
    }

    try verifyFakeIPBasicGeneration(
        fixtureURL: fixtureDirectory.appendingPathComponent("fakeip-basic.json"),
        outputURL: outputDirectory.appendingPathComponent(
            "fakeip-basic.generated.json"
        ),
        resourceDirectory: resourceDirectory
    )
    print("PASS  fakeip-ipv4-only-cache-auto-enable")

    try verifyFakeIPIPv6AndCachePreservation(
        fixtureURL: fixtureDirectory.appendingPathComponent(
            "fakeip-existing-cache.json"
        ),
        outputURL: outputDirectory.appendingPathComponent(
            "fakeip-existing-cache.generated.json"
        ),
        resourceDirectory: resourceDirectory
    )
    print("PASS  fakeip-ipv6-cache-path-preserved")

    try verifyFakeIPRouteWarning(
        fixtureURL: fixtureDirectory.appendingPathComponent("fakeip-basic.json"),
        outputURL: outputDirectory.appendingPathComponent(
            "fakeip-direct-final.generated.json"
        ),
        resourceDirectory: resourceDirectory
    )
    print("PASS  fakeip-direct-final-warning")

    try verifyFailurePaths(
        fixtureURL: fixtureDirectory.appendingPathComponent("no-dns.json"),
        resourceDirectory: resourceDirectory
    )
    print("PASS  missing-geo-and-managed-tag-conflict")
} catch {
    fputs("FAIL  \(error.localizedDescription)\n", stderr)
    exit(1)
}
