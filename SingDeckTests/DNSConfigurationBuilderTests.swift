import Foundation
import XCTest

final class DNSConfigurationBuilderTests: XCTestCase {
    func testDisabledOverrideReturnsOriginalConfigurationWithoutValidation() throws {
        let source: [String: Any] = ["dns": "invalid", "route": "invalid", "marker": 42]
        var settings = DNSOverrideSettings.defaults
        settings.defaultServer.address = ""
        settings.detourPolicy = .direct

        let result = try build(config: source, settings: settings, boundRuleSetTags: [])

        XCTAssertFalse(result.didChange)
        XCTAssertTrue(result.warnings.isEmpty)
        XCTAssertTrue(NSDictionary(dictionary: result.config).isEqual(to: source))
    }

    func testRealIPBuildPreservesExistingServersAndRoutingRules() throws {
        let source = baseConfig
        let result = try build(config: source)
        let dns = try XCTUnwrap(result.config["dns"] as? [String: Any])
        let servers = try XCTUnwrap(dns["servers"] as? [[String: Any]])
        let route = try XCTUnwrap(result.config["route"] as? [String: Any])
        let sourceRoute = try XCTUnwrap(source["route"] as? [String: Any])
        let resolver = try XCTUnwrap(route["default_domain_resolver"] as? [String: Any])
        let rules = try XCTUnwrap(dns["rules"] as? [[String: Any]])

        XCTAssertTrue(result.didChange)
        XCTAssertTrue(result.warnings.isEmpty)
        XCTAssertEqual(servers.compactMap { $0["tag"] as? String }, [
            "existing-dns",
            DNSConfigurationBuilder.localServerTag,
            DNSConfigurationBuilder.domesticServerTag,
            DNSConfigurationBuilder.foreignServerTag,
            DNSConfigurationBuilder.defaultServerTag
        ])
        XCTAssertEqual(servers.first?["server"] as? String, "9.9.9.9")
        XCTAssertEqual(dns["final"] as? String, DNSConfigurationBuilder.defaultServerTag)
        XCTAssertEqual(resolver["server"] as? String, DNSConfigurationBuilder.defaultServerTag)
        XCTAssertEqual(route["final"] as? String, "proxy")
        XCTAssertEqual(route["auto_detect_interface"] as? Bool, true)
        XCTAssertTrue(NSArray(array: route["rules"] as? [Any] ?? []).isEqual(
            to: sourceRoute["rules"] as? [Any] ?? []
        ))
        XCTAssertEqual(rules.count, 4)
        XCTAssertEqual(rules[0]["preferred_by"] as? [String], ["local"])
        XCTAssertEqual(rules[1]["domain_suffix"] as? [String], [".local", ".lan", ".home.arpa"])
        XCTAssertEqual(rules[2]["rule_set"] as? [String], ["geosite-cn"])
        XCTAssertEqual(rules[2]["server"] as? String, DNSConfigurationBuilder.domesticServerTag)
        XCTAssertEqual(rules[3]["rule_set"] as? [String], ["geosite-geolocation-!cn"])
        XCTAssertEqual(rules[3]["server"] as? String, DNSConfigurationBuilder.foreignServerTag)
        XCTAssertTrue(rules.allSatisfy { $0["action"] as? String == "route" })
        XCTAssertEqual(try server(DNSConfigurationBuilder.foreignServerTag, in: result)["detour"] as? String, "proxy")
        XCTAssertNil(try server(DNSConfigurationBuilder.domesticServerTag, in: result)["detour"])
        XCTAssertNil(try server(DNSConfigurationBuilder.defaultServerTag, in: result)["detour"])
        XCTAssertEqual((source["dns"] as? [String: Any])?["final"] as? String, "existing-dns")
    }

    func testFakeIPBuildLimitsFakeAnswersToForeignAddressQueriesAndEnablesCache() throws {
        var settings = enabledSettings
        settings.mode = .fakeIP
        let result = try build(settings: settings)
        let fakeIP = try server(DNSConfigurationBuilder.fakeIPServerTag, in: result)
        let dns = try XCTUnwrap(result.config["dns"] as? [String: Any])
        let rules = try XCTUnwrap(dns["rules"] as? [[String: Any]])
        let route = try XCTUnwrap(result.config["route"] as? [String: Any])
        let resolver = try XCTUnwrap(route["default_domain_resolver"] as? [String: Any])
        let experimental = try XCTUnwrap(result.config["experimental"] as? [String: Any])
        let cache = try XCTUnwrap(experimental["cache_file"] as? [String: Any])

        XCTAssertEqual(fakeIP["type"] as? String, "fakeip")
        XCTAssertEqual(fakeIP["inet4_range"] as? String, "198.18.0.0/15")
        XCTAssertNil(fakeIP["inet6_range"])
        XCTAssertEqual(rules.count, 5)
        XCTAssertEqual(rules[3]["query_type"] as? [String], ["A", "AAAA"])
        XCTAssertEqual(rules[3]["rule_set"] as? [String], ["geosite-geolocation-!cn"])
        XCTAssertEqual(rules[3]["server"] as? String, DNSConfigurationBuilder.fakeIPServerTag)
        XCTAssertEqual(rules[4]["server"] as? String, DNSConfigurationBuilder.foreignServerTag)
        XCTAssertEqual(dns["final"] as? String, DNSConfigurationBuilder.defaultServerTag)
        XCTAssertEqual(resolver["server"] as? String, DNSConfigurationBuilder.defaultServerTag)
        XCTAssertEqual(cache["enabled"] as? Bool, true)
        XCTAssertTrue(result.warnings.contains { $0.contains("已自动启用 experimental.cache_file") })
        XCTAssertFalse(result.warnings.contains { $0.contains("FakeIP 需要代理出口") })
    }

    func testFakeIPBuildPreservesCacheAndExperimentalFieldsWithIPv6() throws {
        var source = baseConfig
        source["experimental"] = [
            "cache_file": ["enabled": false, "path": "test-cache.db", "cache_id": "test"],
            "clash_api": ["external_controller": "127.0.0.1:9090"]
        ]
        var settings = enabledSettings
        settings.mode = .fakeIP
        settings.fakeIPv6Range = " 2001:2::/48 "
        let result = try build(config: source, settings: settings)
        let experimental = try XCTUnwrap(result.config["experimental"] as? [String: Any])
        let cache = try XCTUnwrap(experimental["cache_file"] as? [String: Any])

        XCTAssertEqual(try server(DNSConfigurationBuilder.fakeIPServerTag, in: result)["inet6_range"] as? String, "2001:2::/48")
        XCTAssertEqual(cache["enabled"] as? Bool, true)
        XCTAssertEqual(cache["path"] as? String, "test-cache.db")
        XCTAssertEqual(cache["cache_id"] as? String, "test")
        XCTAssertEqual(
            (experimental["clash_api"] as? [String: Any])?["external_controller"] as? String,
            "127.0.0.1:9090"
        )
        let originalExperimental = try XCTUnwrap(source["experimental"] as? [String: Any])
        XCTAssertEqual((originalExperimental["cache_file"] as? [String: Any])?["enabled"] as? Bool, false)
    }

    func testAlreadyEnabledFakeIPCacheDoesNotProduceEnableWarning() throws {
        var source = baseConfig
        source["experimental"] = ["cache_file": ["enabled": true, "path": "test-cache.db"]]
        var settings = enabledSettings
        settings.mode = .fakeIP

        let result = try build(config: source, settings: settings)

        XCTAssertTrue(result.warnings.isEmpty)
        let experimental = try XCTUnwrap(result.config["experimental"] as? [String: Any])
        XCTAssertEqual((experimental["cache_file"] as? [String: Any])?["path"] as? String, "test-cache.db")
    }

    func testRealIPModeLeavesExperimentalConfigurationUntouched() throws {
        var source = baseConfig
        source["experimental"] = ["cache_file": ["enabled": false, "path": "test-cache.db"]]
        let result = try build(config: source)
        let original = try XCTUnwrap(source["experimental"] as? [String: Any])
        let generated = try XCTUnwrap(result.config["experimental"] as? [String: Any])

        XCTAssertTrue(NSDictionary(dictionary: generated).isEqual(to: original))
        XCTAssertNil(try build().config["experimental"])
    }

    func testRealIPModeDoesNotValidateUnusedFakeIPRanges() throws {
        var settings = enabledSettings
        settings.fakeIPv4Range = "not a CIDR"
        settings.fakeIPv6Range = "fc00::/7"

        let result = try build(settings: settings)

        XCTAssertTrue(result.didChange)
        let dns = try XCTUnwrap(result.config["dns"] as? [String: Any])
        let servers = try XCTUnwrap(dns["servers"] as? [[String: Any]])
        XCTAssertFalse(servers.contains { $0["type"] as? String == "fakeip" })
    }

    func testNonProxyOrMissingFinalProducesWarningsWithoutInventingDetour() throws {
        var settings = enabledSettings
        settings.mode = .fakeIP
        let finalTags: [String?] = [nil, "missing", "direct", "block", "dns-out"]

        for finalTag in finalTags {
            var source = baseConfig
            var route = source["route"] as? [String: Any] ?? [:]
            route["final"] = finalTag
            source["route"] = route
            let result = try build(config: source, settings: settings)

            XCTAssertNil(try server(DNSConfigurationBuilder.foreignServerTag, in: result)["detour"])
            XCTAssertTrue(result.warnings.contains { $0.contains("国外 DNS 未设置 detour") })
            XCTAssertTrue(result.warnings.contains { $0.contains("FakeIP 需要代理出口") })
        }
    }

    func testMissingRequiredRuleSetsReportsSortedMissingTags() {
        assertDNSOverrideError(try build(boundRuleSetTags: [])) {
            guard case .requiredRuleSetNotBound(let tags) = $0 else { return false }
            return tags == ["geosite-cn", "geosite-geolocation-!cn"]
        }
        assertDNSOverrideError(try build(boundRuleSetTags: ["geosite-cn"])) {
            guard case .requiredRuleSetNotBound(let tags) = $0 else { return false }
            return tags == ["geosite-geolocation-!cn"]
        }
    }

    func testUnsupportedDetourPoliciesAreRejected() {
        for policy in [DNSDetourPolicy.direct, .outbound("proxy")] {
            var settings = enabledSettings
            settings.detourPolicy = policy
            assertDNSOverrideError(try build(settings: settings)) {
                if case .unsupportedDetourPolicy = $0 { return true }
                return false
            }
        }
    }

    func testMalformedDNSAndRouteContainersAreRejected() {
        var invalidRoute = baseConfig
        invalidRoute["route"] = "not an object"
        assertDNSOverrideError(try build(config: invalidRoute)) {
            if case .invalidRouteObject = $0 { return true }
            return false
        }

        for invalidDNS in ["not an object" as Any, ["servers": "not an array"] as Any] {
            var source = baseConfig
            source["dns"] = invalidDNS
            assertDNSOverrideError(try build(config: source)) {
                if case .invalidDNSObject = $0 { return true }
                return false
            }
        }
    }

    func testEveryManagedServerTagConflictIsRejected() {
        let managedTags = [
            DNSConfigurationBuilder.localServerTag,
            DNSConfigurationBuilder.domesticServerTag,
            DNSConfigurationBuilder.foreignServerTag,
            DNSConfigurationBuilder.defaultServerTag,
            DNSConfigurationBuilder.fakeIPServerTag
        ]
        for tag in managedTags {
            var source = baseConfig
            source["dns"] = ["servers": [["type": "udp", "tag": tag, "server": "9.9.9.9"]]]
            assertDNSOverrideError(try build(config: source)) {
                guard case .managedServerTagConflict(let conflictingTag) = $0 else { return false }
                return conflictingTag == tag
            }
        }
    }

    func testInvalidServerAddressesAreRejectedForEachManagedSetting() {
        for invalidAddress in ["", " ", " 1.1.1.1", "https://dns.example", "dns.example/path", "dns example"] {
            for settingIndex in 0..<3 {
                var settings = enabledSettings
                switch settingIndex {
                case 0:
                    settings.defaultServer.address = invalidAddress
                case 1:
                    settings.domestic.address = invalidAddress
                default:
                    settings.foreign.address = invalidAddress
                }
                assertDNSOverrideError(try build(settings: settings)) {
                    if case .invalidServer = $0 { return true }
                    return false
                }
            }
        }
    }

    func testInvalidServerPortsAreRejected() {
        for port in [-1, 0, 65536] {
            var settings = enabledSettings
            settings.defaultServer.port = port
            assertDNSOverrideError(try build(settings: settings)) {
                guard case .invalidPort(let invalidPort) = $0 else { return false }
                return invalidPort == port
            }
        }
    }

    func testPathsAreValidatedAgainstTransport() {
        var settings = enabledSettings
        settings.foreign.path = "dns-query"
        assertDNSOverrideError(try build(settings: settings)) {
            if case .invalidServer = $0 { return true }
            return false
        }

        settings = enabledSettings
        settings.domestic.path = "/dns-query"
        assertDNSOverrideError(try build(settings: settings)) {
            if case .invalidServer = $0 { return true }
            return false
        }
    }

    func testHostnameRequiresNonemptyDomainResolver() {
        for resolver in [nil, "", " "] as [String?] {
            var settings = enabledSettings
            settings.foreign.domainResolver = resolver
            assertDNSOverrideError(try build(settings: settings)) {
                guard case .missingDomainResolver(let host) = $0 else { return false }
                return host == "dns.google"
            }
        }
    }

    func testDomainResolverMustReferenceKnownServer() throws {
        var settings = enabledSettings
        settings.foreign.domainResolver = "missing-resolver"
        assertDNSOverrideError(try build(settings: settings)) {
            guard case .invalidServer(let detail) = $0 else { return false }
            return detail.contains("missing-resolver")
        }

        settings.foreign.domainResolver = "existing-dns"
        let result = try build(settings: settings)
        let foreign = try server(DNSConfigurationBuilder.foreignServerTag, in: result)
        XCTAssertEqual((foreign["domain_resolver"] as? [String: Any])?["server"] as? String, "existing-dns")
    }

    func testExplicitDetourOverridesAutomaticDetourAndMustExist() throws {
        var settings = enabledSettings
        settings.foreign.detour = "direct"
        let result = try build(settings: settings)
        XCTAssertEqual(try server(DNSConfigurationBuilder.foreignServerTag, in: result)["detour"] as? String, "direct")

        settings.foreign.detour = "missing-outbound"
        assertDNSOverrideError(try build(settings: settings)) {
            guard case .unknownDetourTag(let tag) = $0 else { return false }
            return tag == "missing-outbound"
        }
    }

    func testTransportDefaultsAndStrategyAreWrittenToManagedServers() throws {
        let cases: [(DNSProtocol, Int)] = [
            (.udp, 53), (.tcp, 53), (.tls, 853), (.quic, 853), (.https, 443), (.h3, 443)
        ]
        for (transport, port) in cases {
            var settings = enabledSettings
            settings.defaultServer = DNSServerSetting(address: "2001:db8::1", transport: transport)
            settings.strategy = .preferIPv6
            let result = try build(settings: settings)
            let generated = try server(DNSConfigurationBuilder.defaultServerTag, in: result)

            XCTAssertEqual(generated["type"] as? String, transport.rawValue)
            XCTAssertEqual(generated["server_port"] as? Int, port)
            XCTAssertEqual(generated["server"] as? String, "2001:db8::1")
            if transport == .https || transport == .h3 {
                XCTAssertEqual(generated["path"] as? String, "/dns-query")
            } else {
                XCTAssertNil(generated["path"])
            }
            for tag in [
                DNSConfigurationBuilder.domesticServerTag,
                DNSConfigurationBuilder.foreignServerTag,
                DNSConfigurationBuilder.defaultServerTag
            ] {
                XCTAssertEqual(try server(tag, in: result)["strategy"] as? String, "prefer_ipv6")
            }
        }
    }

    func testFakeIPRangeFailuresPropagateAndSmallRangeWarningIsPreserved() throws {
        var settings = enabledSettings
        settings.mode = .fakeIP
        settings.fakeIPv4Range = "198.18.0.0/33"
        assertDNSOverrideError(try build(settings: settings)) {
            if case .invalidFakeIPRange = $0 { return true }
            return false
        }

        settings.fakeIPv4Range = "192.168.0.0/16"
        assertDNSOverrideError(try build(settings: settings)) {
            if case .privateFakeIPRange = $0 { return true }
            return false
        }

        settings.fakeIPv4Range = "198.18.0.1/32"
        let result = try build(settings: settings)
        XCTAssertTrue(result.warnings.contains { $0.contains("小于 /24") })
    }

    func testFakeIPRejectsMalformedExperimentalAndCacheContainers() {
        var settings = enabledSettings
        settings.mode = .fakeIP
        var source = baseConfig
        source["experimental"] = "not an object"
        assertDNSOverrideError(try build(config: source, settings: settings)) {
            if case .invalidExperimentalObject = $0 { return true }
            return false
        }

        source["experimental"] = ["cache_file": "not an object"]
        assertDNSOverrideError(try build(config: source, settings: settings)) {
            if case .invalidCacheFileObject = $0 { return true }
            return false
        }
    }

    private var enabledSettings: DNSOverrideSettings {
        var settings = DNSOverrideSettings.defaults
        settings.enabled = true
        return settings
    }

    private var baseConfig: [String: Any] {
        [
            "outbounds": [
                ["type": "selector", "tag": "proxy", "outbounds": ["node"]],
                ["type": "socks", "tag": "node", "server": "192.0.2.1", "server_port": 1080],
                ["type": "direct", "tag": "direct"],
                ["type": "block", "tag": "block"],
                ["type": "dns", "tag": "dns-out"]
            ],
            "route": [
                "final": "proxy",
                "auto_detect_interface": true,
                "rules": [["domain_suffix": ["example.test"], "outbound": "proxy"]]
            ],
            "dns": [
                "servers": [["type": "udp", "tag": "existing-dns", "server": "9.9.9.9"]],
                "final": "existing-dns",
                "rules": [["domain_suffix": ["old.test"], "server": "existing-dns"]]
            ]
        ]
    }

    private func build(
        config: [String: Any]? = nil,
        settings: DNSOverrideSettings? = nil,
        boundRuleSetTags: Set<String> = DNSConfigurationBuilder.requiredRuleSetTags
    ) throws -> DNSBuildResult {
        try DNSConfigurationBuilder().build(
            config: config ?? baseConfig,
            settings: settings ?? enabledSettings,
            boundRuleSetTags: boundRuleSetTags
        )
    }

    private func server(_ tag: String, in result: DNSBuildResult) throws -> [String: Any] {
        let dns = try XCTUnwrap(result.config["dns"] as? [String: Any])
        let servers = try XCTUnwrap(dns["servers"] as? [[String: Any]])
        return try XCTUnwrap(servers.first { $0["tag"] as? String == tag })
    }
}

final class IPCIDRValidatorTests: XCTestCase {
    func testCIDRParsingAcceptsIPv4IPv6AndSurroundingWhitespace() throws {
        let ipv4 = try IPCIDR(" 198.18.0.1/15\n", family: .ipv4)
        XCTAssertEqual(ipv4.family, .ipv4)
        XCTAssertEqual(ipv4.prefixLength, 15)
        XCTAssertEqual(ipv4.bytes, [198, 18, 0, 1])

        let ipv6 = try IPCIDR("2001:2::/48", family: .ipv6)
        XCTAssertEqual(ipv6.family, .ipv6)
        XCTAssertEqual(ipv6.prefixLength, 48)
        XCTAssertEqual(ipv6.bytes.count, 16)
        XCTAssertEqual(Array(ipv6.bytes.prefix(4)), [0x20, 0x01, 0x00, 0x02])
    }

    func testOverlapUsesSharedPrefixIncludingPartialBytesAndHostBits() throws {
        let range = try IPCIDR("198.18.99.1/15", family: .ipv4)
        let inside = try IPCIDR("198.19.255.255/32", family: .ipv4)
        let outside = try IPCIDR("198.20.0.0/16", family: .ipv4)
        XCTAssertTrue(range.overlaps(inside))
        XCTAssertTrue(inside.overlaps(range))
        XCTAssertFalse(range.overlaps(outside))
        XCTAssertFalse(outside.overlaps(range))

        let ipv6 = try IPCIDR("fc00::/7", family: .ipv6)
        XCTAssertTrue(ipv6.overlaps(try IPCIDR("fdff::/16", family: .ipv6)))
        XCTAssertFalse(ipv6.overlaps(try IPCIDR("fe00::/16", family: .ipv6)))
    }

    func testDifferentAddressFamiliesNeverOverlap() throws {
        let ipv4 = try IPCIDR("0.0.0.0/0", family: .ipv4)
        let ipv6 = try IPCIDR("::/0", family: .ipv6)
        XCTAssertFalse(ipv4.overlaps(ipv6))
        XCTAssertFalse(ipv6.overlaps(ipv4))
    }

    func testDefaultRoutesOverlapAnyRangeOfTheirOwnFamily() throws {
        let ipv4 = try IPCIDR("0.0.0.0/0", family: .ipv4)
        let ipv6 = try IPCIDR("::/0", family: .ipv6)
        XCTAssertTrue(ipv4.isDefaultRoute)
        XCTAssertTrue(ipv6.isDefaultRoute)
        XCTAssertTrue(ipv4.overlaps(try IPCIDR("198.18.0.1/32", family: .ipv4)))
        XCTAssertTrue(ipv6.overlaps(try IPCIDR("2001:2::1/128", family: .ipv6)))
        XCTAssertFalse(try IPCIDR("198.18.0.1/32", family: .ipv4).isDefaultRoute)
    }

    func testMalformedCIDRsAndFamilyMismatchesAreRejected() {
        let cases: [(String, IPCIDRFamily)] = [
            ("", .ipv4), ("198.18.0.0", .ipv4), ("/15", .ipv4),
            ("198.18.0.0/", .ipv4), ("198.18.0.0/-1", .ipv4),
            ("198.18.0.0/33", .ipv4), ("198.18.0.0/15/1", .ipv4),
            ("999.18.0.0/15", .ipv4), ("2001:2::/48", .ipv4),
            ("2001:2::/129", .ipv6), ("2001:zz::/48", .ipv6), ("198.18.0.0/15", .ipv6)
        ]
        for (value, family) in cases {
            assertDNSOverrideError(try IPCIDR(value, family: family)) {
                if case .invalidFakeIPRange = $0 { return true }
                return false
            }
        }
    }

    func testFakeIPValidationTrimsRangesAndTreatsBlankIPv6AsAbsent() throws {
        let dualStack = try IPCIDRValidator.validateFakeIPRanges(
            ipv4: " 198.18.0.0/15\n",
            ipv6: " 2001:2::/48 "
        )
        XCTAssertEqual(dualStack.ipv4Range, "198.18.0.0/15")
        XCTAssertEqual(dualStack.ipv6Range, "2001:2::/48")
        XCTAssertTrue(dualStack.warnings.isEmpty)

        for ipv6 in [nil, "", " \n "] as [String?] {
            let result = try IPCIDRValidator.validateFakeIPRanges(ipv4: "198.18.0.0/15", ipv6: ipv6)
            XCTAssertNil(result.ipv6Range)
        }
    }

    func testFakeIPRejectsEmptyIPv4AndBothDefaultRoutes() {
        for ipv4 in ["", " \n", "0.0.0.0/0"] {
            assertDNSOverrideError(try IPCIDRValidator.validateFakeIPRanges(ipv4: ipv4, ipv6: nil)) {
                if case .invalidFakeIPRange = $0 { return true }
                return false
            }
        }
        assertDNSOverrideError(try IPCIDRValidator.validateFakeIPRanges(ipv4: "198.18.0.0/15", ipv6: "::/0")) {
            if case .invalidFakeIPRange = $0 { return true }
            return false
        }
    }

    func testFakeIPRejectsPrivateNetworksAndRangesThatContainThem() {
        for ipv4 in ["10.1.0.0/16", "172.16.0.0/12", "192.168.0.0/16", "192.0.0.0/8"] {
            assertDNSOverrideError(try IPCIDRValidator.validateFakeIPRanges(ipv4: ipv4, ipv6: nil)) {
                if case .privateFakeIPRange = $0 { return true }
                return false
            }
        }
        for ipv6 in ["fc00::/7", "fd00::/8", "fe80::/10"] {
            assertDNSOverrideError(try IPCIDRValidator.validateFakeIPRanges(ipv4: "198.18.0.0/15", ipv6: ipv6)) {
                if case .privateFakeIPRange = $0 { return true }
                return false
            }
        }
    }

    func testSmallFakeIPRangesWarnOnlyBelowSlash24Capacity() throws {
        for prefix in [15, 24, 25, 32] {
            let result = try IPCIDRValidator.validateFakeIPRanges(
                ipv4: "198.18.0.0/\(prefix)",
                ipv6: nil
            )
            XCTAssertEqual(result.warnings.isEmpty, prefix <= 24)
            if prefix > 24 {
                XCTAssertTrue(result.warnings.contains { $0.contains("小于 /24") })
            }
        }
    }
}

private func assertDNSOverrideError<T>(
    _ expression: @autoclosure () throws -> T,
    file: StaticString = #filePath,
    line: UInt = #line,
    matching predicate: (DNSOverrideError) -> Bool
) {
    XCTAssertThrowsError(try expression(), file: file, line: line) { error in
        guard let dnsError = error as? DNSOverrideError else {
            XCTFail("Expected DNSOverrideError, got \(error)", file: file, line: line)
            return
        }
        XCTAssertTrue(predicate(dnsError), "Unexpected DNSOverrideError: \(dnsError)", file: file, line: line)
    }
}
