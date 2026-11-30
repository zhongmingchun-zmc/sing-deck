import Foundation
import XCTest

final class ClashSubscriptionConverterTests: XCTestCase {
    func testShadowsocksNodeAndObfsPluginConversion() throws {
        let converted = try convert("""
        proxies:
          - name: SS node
            type: ss
            server: ss.example.test
            port: 8388
            cipher: aes-128-gcm
            password: test-password
            plugin: obfs
            plugin-opts:
              mode: tls
              host: camouflage.example.test
        """)
        let node = try outbound("SS node", in: converted.config)

        XCTAssertEqual(converted.result.convertedNodeCount, 1)
        XCTAssertTrue(converted.result.skippedNodeNames.isEmpty)
        XCTAssertEqual(node["type"] as? String, "shadowsocks")
        XCTAssertEqual(node["server"] as? String, "ss.example.test")
        XCTAssertEqual(node["server_port"] as? Int, 8388)
        XCTAssertEqual(node["method"] as? String, "aes-128-gcm")
        XCTAssertEqual(node["password"] as? String, "test-password")
        XCTAssertEqual(node["plugin"] as? String, "obfs-local")
        XCTAssertEqual(node["plugin_opts"] as? String, "obfs=tls;obfs-host=camouflage.example.test")
        try assertGroupMembers(["SS node"], config: converted.config)
    }

    func testVMessTLSAndWebSocketOptionsAreConverted() throws {
        let converted = try convert("""
        proxies:
          - name: VMess node
            type: vmess
            server: vmess.example.test
            port: 443
            uuid: 00000000-0000-0000-0000-000000000001
            alterId: 7
            cipher: auto
            tls: true
            servername: tls.example.test
            skip-cert-verify: true
            alpn: [h2, http/1.1]
            client-fingerprint: chrome
            network: ws
            ws-opts:
              path: /websocket
              headers:
                Host: websocket.example.test
              max-early-data: 2048
              early-data-header-name: Sec-WebSocket-Protocol
        """)
        let node = try outbound("VMess node", in: converted.config)
        let tls = try XCTUnwrap(node["tls"] as? [String: Any])
        let transport = try XCTUnwrap(node["transport"] as? [String: Any])

        XCTAssertEqual(node["type"] as? String, "vmess")
        XCTAssertEqual(node["uuid"] as? String, "00000000-0000-0000-0000-000000000001")
        XCTAssertEqual(node["alter_id"] as? Int, 7)
        XCTAssertEqual(node["security"] as? String, "auto")
        XCTAssertEqual(tls["enabled"] as? Bool, true)
        XCTAssertEqual(tls["server_name"] as? String, "tls.example.test")
        XCTAssertEqual(tls["insecure"] as? Bool, true)
        XCTAssertEqual(tls["alpn"] as? [String], ["h2", "http/1.1"])
        XCTAssertEqual((tls["utls"] as? [String: Any])?["fingerprint"] as? String, "chrome")
        XCTAssertEqual(transport["type"] as? String, "ws")
        XCTAssertEqual(transport["path"] as? String, "/websocket")
        XCTAssertEqual((transport["headers"] as? [String: String])?["Host"], "websocket.example.test")
        XCTAssertEqual(transport["max_early_data"] as? Int, 2048)
        XCTAssertEqual(transport["early_data_header_name"] as? String, "Sec-WebSocket-Protocol")
    }

    func testVLESSRealityPublicKeyAndGRPCOptionsAreConverted() throws {
        let converted = try convert("""
        proxies:
          - name: VLESS node
            type: vless
            server: vless.example.test
            port: 443
            uuid: 00000000-0000-0000-0000-000000000002
            flow: xtls-rprx-vision
            tls: true
            reality-opts:
              public-key: " padded-public-key== "
              short-id: abcdef12
            network: grpc
            grpc-opts:
              grpc-service-name: test-service
        """)
        let node = try outbound("VLESS node", in: converted.config)
        let tls = try XCTUnwrap(node["tls"] as? [String: Any])
        let reality = try XCTUnwrap(tls["reality"] as? [String: Any])
        let transport = try XCTUnwrap(node["transport"] as? [String: Any])

        XCTAssertEqual(node["type"] as? String, "vless")
        XCTAssertEqual(node["flow"] as? String, "xtls-rprx-vision")
        XCTAssertEqual(reality["enabled"] as? Bool, true)
        XCTAssertEqual(reality["public_key"] as? String, "padded-public-key")
        XCTAssertEqual(reality["short_id"] as? String, "abcdef12")
        XCTAssertEqual(transport["type"] as? String, "grpc")
        XCTAssertEqual(transport["service_name"] as? String, "test-service")
    }

    func testTrojanEnablesTLSWithoutExplicitTLSFlag() throws {
        let converted = try convert("""
        proxies:
          - {name: Trojan node, type: trojan, server: trojan.example.test, port: 443, password: test-password, sni: tls.example.test}
        """)
        let node = try outbound("Trojan node", in: converted.config)
        let tls = try XCTUnwrap(node["tls"] as? [String: Any])

        XCTAssertEqual(node["type"] as? String, "trojan")
        XCTAssertEqual(node["password"] as? String, "test-password")
        XCTAssertEqual(tls["enabled"] as? Bool, true)
        XCTAssertEqual(tls["server_name"] as? String, "tls.example.test")
        XCTAssertNil(node["transport"])
    }

    func testHysteria2AliasBandwidthAndObfuscationAreConverted() throws {
        let converted = try convert("""
        proxies:
          - name: HY2 node
            type: hy2
            server: hy2.example.test
            port: 443
            auth: test-password
            up: 20 Mbps
            down: 40.5 Mbps
            obfs: salamander
            obfs-password: test-obfs-password
        """)
        let node = try outbound("HY2 node", in: converted.config)
        let obfs = try XCTUnwrap(node["obfs"] as? [String: Any])

        XCTAssertEqual(node["type"] as? String, "hysteria2")
        XCTAssertEqual(node["password"] as? String, "test-password")
        XCTAssertEqual(node["up_mbps"] as? Int, 20)
        XCTAssertEqual(node["down_mbps"] as? Int, 40)
        XCTAssertEqual(obfs["type"] as? String, "salamander")
        XCTAssertEqual(obfs["password"] as? String, "test-obfs-password")
        XCTAssertEqual((node["tls"] as? [String: Any])?["enabled"] as? Bool, true)
    }

    func testSocksAndHTTPAuthenticationAndPortAliasesAreConverted() throws {
        let converted = try convert("""
        proxies:
          - {name: SOCKS node, type: socks5, server: socks.example.test, server-port: 1080, username: test-user, password: test-password}
          - {name: HTTP node, type: http, server: http.example.test, server_port: 8080, username: http-user, password: http-password}
        """)
        let socks = try outbound("SOCKS node", in: converted.config)
        let http = try outbound("HTTP node", in: converted.config)

        XCTAssertEqual(converted.result.convertedNodeCount, 2)
        XCTAssertEqual(socks["type"] as? String, "socks")
        XCTAssertEqual(socks["version"] as? String, "5")
        XCTAssertEqual(socks["server_port"] as? Int, 1080)
        XCTAssertEqual(socks["username"] as? String, "test-user")
        XCTAssertEqual(socks["password"] as? String, "test-password")
        XCTAssertEqual(http["type"] as? String, "http")
        XCTAssertEqual(http["server_port"] as? Int, 8080)
        XCTAssertEqual(http["username"] as? String, "http-user")
        XCTAssertEqual(http["password"] as? String, "http-password")
        XCTAssertNil(http["tls"])
        try assertGroupMembers(["SOCKS node", "HTTP node"], config: converted.config)
    }

    func testAdditionalSupportedProtocolsMapRequiredAndOptionalFields() throws {
        let converted = try convert("""
        proxies:
          - {name: SSR node, type: ssr, server: ssr.example.test, port: 8388, cipher: aes-128-cfb, password: ssr-password, obfs: tls1.2_ticket_auth}
          - {name: Hysteria node, type: hysteria, server: hy.example.test, port: 443, auth-str: hy-password, up: 10, down: 20}
          - {name: TUIC node, type: tuic, server: tuic.example.test, port: 443, uuid: test-uuid, password: tuic-password, congestion-controller: bbr, udp-relay-mode: native}
          - {name: AnyTLS node, type: anytls, server: anytls.example.test, port: 443, password: anytls-password}
          - name: WireGuard node
            type: wireguard
            server: wg.example.test
            port: 51820
            private-key: private-test-key
            public-key: public-test-key
            ip: [10.0.0.1/32, "2001:db8::1/128"]
            preshared-key: shared-test-key
            reserved: [1, 2, 3]
            mtu: 1420
        """)
        XCTAssertEqual(converted.result.convertedNodeCount, 5)
        XCTAssertTrue(converted.result.skippedNodeNames.isEmpty)
        XCTAssertEqual(try outbound("SSR node", in: converted.config)["type"] as? String, "shadowsocksr")
        XCTAssertEqual(try outbound("SSR node", in: converted.config)["obfs"] as? String, "tls1.2_ticket_auth")
        let hysteria = try outbound("Hysteria node", in: converted.config)
        XCTAssertEqual(hysteria["type"] as? String, "hysteria")
        XCTAssertEqual(hysteria["auth_str"] as? String, "hy-password")
        XCTAssertEqual(hysteria["up_mbps"] as? Int, 10)
        let tuic = try outbound("TUIC node", in: converted.config)
        XCTAssertEqual(tuic["type"] as? String, "tuic")
        XCTAssertEqual(tuic["congestion_control"] as? String, "bbr")
        XCTAssertEqual(tuic["udp_relay_mode"] as? String, "native")
        let anyTLS = try outbound("AnyTLS node", in: converted.config)
        XCTAssertEqual(anyTLS["type"] as? String, "anytls")
        XCTAssertEqual((anyTLS["tls"] as? [String: Any])?["enabled"] as? Bool, true)
        let wireguard = try outbound("WireGuard node", in: converted.config)
        XCTAssertEqual(wireguard["type"] as? String, "wireguard")
        XCTAssertEqual(wireguard["private_key"] as? String, "private-test-key")
        XCTAssertEqual(wireguard["peer_public_key"] as? String, "public-test-key")
        XCTAssertEqual(wireguard["pre_shared_key"] as? String, "shared-test-key")
        XCTAssertEqual(wireguard["local_address"] as? [String], ["10.0.0.1/32", "2001:db8::1/128"])
        XCTAssertEqual(wireguard["reserved"] as? [Int], [1, 2, 3])
        XCTAssertEqual(wireguard["mtu"] as? Int, 1420)
    }

    func testUnsupportedAndIncompleteNodesAreSkippedInSourceOrder() throws {
        let converted = try convert("""
        proxies:
          - {name: Good node, type: socks5, server: valid.example.test, port: 1080}
          - {name: Unsupported node, type: unsupported, server: invalid.example.test, port: 443}
          - {name: Missing password, type: ss, server: invalid.example.test, port: 8388, cipher: aes-128-gcm}
          - {name: Invalid port, type: trojan, server: invalid.example.test, port: 65536, password: test}
          - {name: Missing server, type: socks5, port: 1080}
          - {name: Zero port, type: socks5, server: invalid.example.test, port: 0}
          - {name: Missing type, server: invalid.example.test, port: 1080}
          - {name: Second good node, type: socks5, server: valid.example.test, port: 1081}
        """)

        XCTAssertEqual(converted.result.convertedNodeCount, 2)
        XCTAssertEqual(converted.result.skippedNodeNames, [
            "Unsupported node", "Missing password", "Invalid port", "Missing server", "Zero port", "Missing type"
        ])
        try assertGroupMembers(["Good node", "Second good node"], config: converted.config)
        let outbounds = try XCTUnwrap(converted.config["outbounds"] as? [[String: Any]])
        XCTAssertFalse(outbounds.contains { $0["tag"] as? String == "Unsupported node" })
    }

    func testAllUnsupportedNodesThrowWithSkippedNames() {
        assertConversionError("""
        proxies:
          - {name: Unsupported node, type: unknown}
          - {name: Incomplete node, type: vmess, server: invalid.example.test, port: 443}
        """) {
            guard case .noSupportedNodes(let skipped) = $0 else { return false }
            return skipped == ["Unsupported node", "Incomplete node"]
        }
    }

    func testEmptyProxySequenceThrowsWithoutInventingNodes() {
        assertConversionError("proxies: []") {
            guard case .noSupportedNodes(let skipped) = $0 else { return false }
            return skipped.isEmpty
        }
    }

    func testUnrecognizedInputsAreRejected() {
        for text in ["", "not a subscription", "{\"outbounds\": []}", "proxy-groups: []"] {
            XCTAssertFalse(ClashSubscriptionConverter.looksLikeClashSubscription(Data(text.utf8)))
            assertConversionError(text) {
                if case .unrecognizedFormat = $0 { return true }
                return false
            }
        }
        XCTAssertFalse(ClashSubscriptionConverter.looksLikeClashSubscription(Data([0xFF, 0xFE])))
        XCTAssertThrowsError(try ClashSubscriptionConverter.convert(
            data: Data([0xFF, 0xFE]),
            baseConfig: ClashSubscriptionConverter.fallbackBaseConfig()
        )) { error in
            guard case ClashSubscriptionError.unrecognizedFormat = error else {
                XCTFail("Expected unrecognizedFormat, got \(error)")
                return
            }
        }
    }

    func testNonSequenceProxyFieldThrowsMissingProxies() {
        for text in ["proxies: null", "proxies: not-a-list", "proxies: {name: node}"] {
            assertConversionError(text) {
                if case .missingProxies = $0 { return true }
                return false
            }
        }
    }

    func testDuplicateReservedAndUnnamedNodesReceiveUniqueTags() throws {
        var base = ClashSubscriptionConverter.fallbackBaseConfig()
        base["outbounds"] = [["type": "direct", "tag": "custom-direct"]]
        let converted = try convert("""
        proxies:
          - {name: direct, type: socks5, server: node.example.test, port: 1080}
          - {name: 手动选择, type: socks5, server: node.example.test, port: 1080}
          - {name: Duplicate, type: socks5, server: node.example.test, port: 1080}
          - {name: Duplicate, type: socks5, server: node.example.test, port: 1080}
          - {name: custom-direct, type: socks5, server: node.example.test, port: 1080}
          - {type: socks5, server: node.example.test, port: 1080}
        """, baseConfig: base)
        let tags = ["direct (2)", "手动选择 (2)", "Duplicate", "Duplicate (2)", "custom-direct (2)", "节点 6"]

        XCTAssertEqual(converted.result.convertedNodeCount, 6)
        try assertGroupMembers(tags, config: converted.config)
        let outbounds = try XCTUnwrap(converted.config["outbounds"] as? [[String: Any]])
        let allTags = outbounds.compactMap { $0["tag"] as? String }
        XCTAssertEqual(Set(allTags).count, allTags.count)
        XCTAssertEqual(try outbound("custom-direct", in: converted.config)["type"] as? String, "direct")
    }

    func testBaseTemplatePreservesNonProxyFieldsAndRepairsRemovedReferences() throws {
        let base: [String: Any] = [
            "log": ["level": "warn"],
            "inbounds": [["type": "mixed", "tag": "test-in", "listen_port": 2080]],
            "outbounds": [
                ["type": "direct", "tag": "custom-direct"],
                ["type": "block", "tag": "custom-block"],
                ["type": "dns", "tag": "dns-out"],
                ["type": "socks", "tag": "old-node", "server": "old.example.test", "server_port": 1080]
            ],
            "route": [
                "final": "old-node",
                "rules": [
                    ["domain_suffix": ["one.test"], "outbound": "old-node"],
                    ["domain_suffix": ["two.test"], "outbound": "custom-direct"],
                    ["domain_suffix": ["three.test"], "outbound": ["old-node", "custom-block"]]
                ],
                "rule_set": [["tag": "remote-set", "type": "remote", "download_detour": "old-node"]]
            ],
            "dns": ["servers": [
                ["tag": "dns-one", "detour": "old-node"],
                ["tag": "dns-two", "detour": "custom-direct"]
            ]],
            "experimental": ["clash_api": ["external_controller": "127.0.0.1:9090"]]
        ]
        let converted = try convert("""
        proxies:
          - {name: New node, type: socks5, server: new.example.test, port: 1080}
        """, baseConfig: base)
        let config = converted.config
        let outbounds = try XCTUnwrap(config["outbounds"] as? [[String: Any]])
        let route = try XCTUnwrap(config["route"] as? [String: Any])
        let rules = try XCTUnwrap(route["rules"] as? [[String: Any]])
        let ruleSets = try XCTUnwrap(route["rule_set"] as? [[String: Any]])
        let dns = try XCTUnwrap(config["dns"] as? [String: Any])
        let servers = try XCTUnwrap(dns["servers"] as? [[String: Any]])

        XCTAssertEqual(outbounds.compactMap { $0["tag"] as? String }, [
            ClashSubscriptionConverter.selectorTag, ClashSubscriptionConverter.urltestTag,
            "New node", "custom-direct", "custom-block", "dns-out"
        ])
        XCTAssertEqual(route["final"] as? String, ClashSubscriptionConverter.selectorTag)
        XCTAssertEqual(rules[0]["outbound"] as? String, ClashSubscriptionConverter.selectorTag)
        XCTAssertEqual(rules[1]["outbound"] as? String, "custom-direct")
        XCTAssertEqual(rules[2]["outbound"] as? [String], [ClashSubscriptionConverter.selectorTag, "custom-block"])
        XCTAssertEqual(ruleSets.first?["download_detour"] as? String, "custom-direct")
        XCTAssertEqual(servers.compactMap { $0["detour"] as? String }, ["custom-direct", "custom-direct"])
        XCTAssertEqual((config["log"] as? [String: Any])?["level"] as? String, "warn")
        let inbounds = try XCTUnwrap(config["inbounds"] as? [[String: Any]])
        XCTAssertEqual(inbounds.first?["tag"] as? String, "test-in")
        let experimental = try XCTUnwrap(config["experimental"] as? [String: Any])
        XCTAssertEqual((experimental["clash_api"] as? [String: Any])?["external_controller"] as? String, "127.0.0.1:9090")
        XCTAssertEqual((base["route"] as? [String: Any])?["final"] as? String, "old-node")
    }

    func testTemplateJSONUsesPlaceholdersAndAddsMissingDirectOutbound() throws {
        let text = try ClashSubscriptionConverter.templateJSON(baseConfig: ["log": ["level": "info"]])
        let config = try decode(Data(text.utf8))
        let selector = try outbound(ClashSubscriptionConverter.selectorTag, in: config)
        let urltest = try outbound(ClashSubscriptionConverter.urltestTag, in: config)
        let direct = try outbound("direct", in: config)

        XCTAssertEqual(selector["outbounds"] as? [String], [
            ClashSubscriptionConverter.urltestTag, ClashSubscriptionConverter.allNodesToken
        ])
        XCTAssertEqual(urltest["outbounds"] as? [String], [ClashSubscriptionConverter.allNodesToken])
        XCTAssertEqual(urltest["interval"] as? String, "300s")
        XCTAssertEqual(direct["type"] as? String, "direct")
        XCTAssertEqual((config["route"] as? [String: Any])?["final"] as? String, ClashSubscriptionConverter.selectorTag)
        XCTAssertEqual((config["outbounds"] as? [[String: Any]])?.count, 3)
    }

    func testPlainBOMAndBase64SubscriptionsProduceEquivalentConfigurations() throws {
        let yaml = """
        proxies:
          - {name: Encoded node, type: socks5, server: node.example.test, port: 1080}
        """
        let expected = try convert(yaml)
        let encoded = Data(yaml.utf8).base64EncodedString()
        let wrapped = encoded.enumerated().map { index, character in
            index > 0 && index % 20 == 0 ? "\n\(character)" : String(character)
        }.joined()
        let inputs = ["\u{FEFF}" + yaml, encoded, wrapped, Data(("\u{FEFF}" + yaml).utf8).base64EncodedString()]

        for input in inputs {
            let data = Data(input.utf8)
            XCTAssertTrue(ClashSubscriptionConverter.looksLikeClashSubscription(data))
            let result = try ClashSubscriptionConverter.convert(
                data: data,
                baseConfig: ClashSubscriptionConverter.fallbackBaseConfig()
            )
            XCTAssertEqual(result.convertedNodeCount, 1)
            XCTAssertTrue(result.skippedNodeNames.isEmpty)
            XCTAssertTrue(NSDictionary(dictionary: try decode(result.configData)).isEqual(to: expected.config))
        }
    }

    private func convert(
        _ text: String,
        baseConfig: [String: Any]? = nil
    ) throws -> (result: ClashSubscriptionConversionResult, config: [String: Any]) {
        let result = try ClashSubscriptionConverter.convert(
            data: Data(text.utf8),
            baseConfig: baseConfig ?? ClashSubscriptionConverter.fallbackBaseConfig()
        )
        return (result, try decode(result.configData))
    }

    private func decode(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func outbound(_ tag: String, in config: [String: Any]) throws -> [String: Any] {
        let outbounds = try XCTUnwrap(config["outbounds"] as? [[String: Any]])
        return try XCTUnwrap(outbounds.first { $0["tag"] as? String == tag })
    }

    private func assertGroupMembers(
        _ nodeTags: [String],
        config: [String: Any],
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let selector = try outbound(ClashSubscriptionConverter.selectorTag, in: config)
        let urltest = try outbound(ClashSubscriptionConverter.urltestTag, in: config)
        XCTAssertEqual(selector["type"] as? String, "selector", file: file, line: line)
        XCTAssertEqual(urltest["type"] as? String, "urltest", file: file, line: line)
        XCTAssertEqual(
            selector["outbounds"] as? [String],
            [ClashSubscriptionConverter.urltestTag] + nodeTags,
            file: file,
            line: line
        )
        XCTAssertEqual(urltest["outbounds"] as? [String], nodeTags, file: file, line: line)
    }

    private func assertConversionError(
        _ text: String,
        file: StaticString = #filePath,
        line: UInt = #line,
        matching predicate: (ClashSubscriptionError) -> Bool
    ) {
        XCTAssertThrowsError(try convert(text), file: file, line: line) { error in
            guard let conversionError = error as? ClashSubscriptionError else {
                XCTFail("Expected ClashSubscriptionError, got \(error)", file: file, line: line)
                return
            }
            XCTAssertTrue(predicate(conversionError), "Unexpected conversion error: \(conversionError)", file: file, line: line)
        }
    }
}
