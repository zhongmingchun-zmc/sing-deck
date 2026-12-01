import Foundation
import XCTest

final class ClashYAMLBoundaryTests: XCTestCase {
    // 仿常见 Clash / mihomo 导出结构；域名、UUID、凭据全部为脱敏测试值。
    func testRedactedBlockSubscriptionPreservesNestedWebSocketOptions() throws {
        let source = """
        # subscription export (redacted)
        mixed-port: 7890
        mode: rule
        proxies:
          - name: '测试 WS #1 & *'
            type: vmess
            server: edge.example.test
            port: 443
            uuid: 00000000-0000-0000-0000-000000000001
            alterId: 0
            cipher: auto
            tls: true
            network: ws
            ws-opts:
              path: '/gateway?token=redacted&mode=*#fragment'
              headers:
                Host: cdn.example.test
                X-Test: 'it''s # safe &literal *literal'
        proxy-groups:
          - name: 手动选择
            type: select
            proxies: ['测试 WS #1 & *', DIRECT]
        rules:
          - MATCH,手动选择
        """
        let root = try ClashYAMLParser.parse(source).mappingValue
        let nodes = try XCTUnwrap(root["proxies"]?.sequenceValue)
        let node = try XCTUnwrap(nodes.first).mappingValue
        let options = try XCTUnwrap(node["ws-opts"]).mappingValue
        XCTAssertEqual(options["path"]?.scalarValue, "/gateway?token=redacted&mode=*#fragment")
        XCTAssertEqual(options["headers"]?.mappingValue["X-Test"]?.scalarValue, "it's # safe &literal *literal")

        let config = try convert(source)
        let outbound = try findOutbound("测试 WS #1 & *", in: config)
        let transport = try XCTUnwrap(outbound["transport"] as? [String: Any])
        XCTAssertEqual(transport["path"] as? String, "/gateway?token=redacted&mode=*#fragment")
        XCTAssertEqual((transport["headers"] as? [String: String])?["Host"], "cdn.example.test")
    }

    func testRedactedFlowSubscriptionPreservesQuotedCredentials() throws {
        let source = #"""
        proxies:
          - {name: "Flow: # & *", type: trojan, server: edge.example.test, port: 443, password: "&not-an-anchor *not-an-alias # : , { } [ ] \"quoted\" \\path", network: ws, ws-opts: {path: '/ws?a=1&b=*#frag', headers: {Host: cdn.example.test}}} # &ignored *ignored
        proxy-groups: [{name: AUTO, type: url-test, proxies: ['Flow: # & *'], url: 'https://probe.example.test/generate_204?a=1&b=*'}]
        """#
        let config = try convert(source)
        let outbound = try findOutbound("Flow: # & *", in: config)
        XCTAssertEqual(outbound["password"] as? String, "&not-an-anchor *not-an-alias # : , { } [ ] \"quoted\" \\path")
        let transport = try XCTUnwrap(outbound["transport"] as? [String: Any])
        XCTAssertEqual(transport["path"] as? String, "/ws?a=1&b=*#frag")
    }

    func testQuotedAnchorAndAliasPrefixesAreLiteralScalars() throws {
        let root = try ClashYAMLParser.parse("""
        a: '&password'
        b: '*password'
        c: "&name {x: *alias} <<: value"
        d: '*it''s literal'
        """).mappingValue
        XCTAssertEqual(root["a"]?.scalarValue, "&password")
        XCTAssertEqual(root["b"]?.scalarValue, "*password")
        XCTAssertEqual(root["c"]?.scalarValue, "&name {x: *alias} <<: value")
        XCTAssertEqual(root["d"]?.scalarValue, "*it's literal")
    }

    func testOrdinaryEmbeddedIndicatorsURLsAndApostrophesAreNotAliases() throws {
        let root = try ClashYAMLParser.parse("""
        password: redacted&key*value
        phrase: ordinary &name *name text
        apostrophe: user's-redacted-secret # &ignored *ignored
        url: https://edge.example.test/path?one=1&two=*#fragment
        braces: plain{value[with'quotes # comment
        ipv6: 2001:db8::1
        """).mappingValue
        XCTAssertEqual(root["password"]?.scalarValue, "redacted&key*value")
        XCTAssertEqual(root["phrase"]?.scalarValue, "ordinary &name *name text")
        XCTAssertEqual(root["apostrophe"]?.scalarValue, "user's-redacted-secret")
        XCTAssertEqual(root["url"]?.scalarValue, "https://edge.example.test/path?one=1&two=*#fragment")
        XCTAssertEqual(root["braces"]?.scalarValue, "plain{value[with'quotes")
        XCTAssertEqual(root["ipv6"]?.scalarValue, "2001:db8::1")
    }

    func testCommentsDoNotActivateUnsupportedSyntax() throws {
        let root = try ClashYAMLParser.parse("""
        # &anchor *alias <<: !tag
        proxies: [] # &anchor *alias <<: !tag
        value: 'quoted # &anchor *alias' # &ignored
        """).mappingValue
        XCTAssertEqual(root["proxies"]?.sequenceValue?.count, 0)
        XCTAssertEqual(root["value"]?.scalarValue, "quoted # &anchor *alias")
    }

    func testBlockScalarsTreatIndicatorsAndCommentsAsContent() throws {
        let root = try ClashYAMLParser.parse("""
        literal: | # &ignored *ignored
          &anchor
          *alias
          <<: !tag # literal comment
          'unclosed literal quote
            indented
        folded: >
          &first
          *second
        after: safe
        """).mappingValue
        XCTAssertEqual(root["literal"]?.scalarValue, "&anchor\n*alias\n<<: !tag # literal comment\n'unclosed literal quote\n  indented")
        XCTAssertEqual(root["folded"]?.scalarValue, "&first *second")
        XCTAssertEqual(root["after"]?.scalarValue, "safe")
    }

    func testSequenceBlockScalarDoesNotConsumeFollowingMappingFields() throws {
        let root = try ClashYAMLParser.parse("""
        values:
          - description: |
              &literal *literal
            name: safe
          - >
            &second
            *second
        """).mappingValue
        let values = try XCTUnwrap(root["values"]?.sequenceValue)
        XCTAssertEqual(values.count, 2)
        XCTAssertEqual(values[0].mappingValue["description"]?.scalarValue, "&literal *literal")
        XCTAssertEqual(values[0].mappingValue["name"]?.scalarValue, "safe")
        XCTAssertEqual(values[1].scalarValue, "&second *second")
    }

    func testBlockAnchorsAreRejectedAtEveryNodePosition() {
        for source in [
            "&defaults\n  name: value",
            "defaults: &defaults\n  name: value",
            "defaults: &defaults {name: value}",
            "proxies:\n  - &node {name: value}",
            "proxies:\n  - name: &name value",
            "&key name: value"
        ] { assertYAMLError(source, containing: "锚点或别名") }
    }

    func testBlockAliasesAreRejectedAtEveryNodePosition() {
        for source in [
            "*defaults", "defaults: *defaults", "proxies:\n  - *node",
            "proxies:\n  - name: *name", "*key: value"
        ] { assertYAMLError(source, containing: "锚点或别名") }
    }

    func testFlowAnchorsAreRejectedAtEveryNodePosition() {
        for source in [
            "{defaults: &defaults {name: value}}", "[&node {name: value}]",
            "{proxies: [{name: &name value}]}", "{&key: value}",
            "{nested: [safe, &anchor value]}"
        ] { assertYAMLError(source, containing: "锚点或别名") }
    }

    func testFlowAliasesAreRejectedAtEveryNodePosition() {
        for source in [
            "{defaults: *defaults}", "[*node]", "{proxies: [{name: *name}]}",
            "{*key: value}", "{nested: [safe, *alias]}"
        ] { assertYAMLError(source, containing: "锚点或别名") }
    }

    func testBlockMergeKeysAreRejectedEvenWithoutAliases() {
        for source in [
            "<<: {name: value}", "proxies:\n  - <<: {name: value}",
            "proxies:\n  - name: safe\n    <<: {type: socks5}",
            "'<<': {name: value}"
        ] { assertYAMLError(source, containing: "合并键") }
    }

    func testFlowMergeKeysAreRejectedEvenWithoutAliases() {
        for source in ["{<<: {name: value}}", "[{name: safe, <<: {type: socks5}}]", "{\"<<\": {name: value}}"] {
            assertYAMLError(source, containing: "合并键")
        }
    }

    func testQuotedSpecialKeysAndFlowPlainValuesRemainLegal() throws {
        let root = try ClashYAMLParser.parse(#"{"&key": '*literal', '*key': "&literal", values: [abc&def*ghi, https://edge.example.test/?a=1&b=*#frag, "<<", '!tag', '? key']}"#).mappingValue
        XCTAssertEqual(root["&key"]?.scalarValue, "*literal")
        XCTAssertEqual(root["*key"]?.scalarValue, "&literal")
        XCTAssertEqual(root["values"]?.sequenceValue?.compactMap(\.scalarValue), [
            "abc&def*ghi", "https://edge.example.test/?a=1&b=*#frag", "<<", "!tag", "? key"
        ])
    }

    func testUnsupportedTagsAreRejected() {
        for source in ["value: !secret redacted", "value: !!str redacted", "[!tag value]", "{!tag key: value}"] {
            assertYAMLError(source, containing: "标签")
        }
    }

    func testUnsupportedComplexKeysAndCompactSequencesAreRejected() {
        for source in ["? [a, b]\n: value", "? key: value", "{[a, b]: value}", "[{? key: value}]", "values:\n  - - nested"] {
            assertYAMLError(source)
        }
    }

    func testDocumentMarkersDirectivesAndMultipleDocumentsAreRejected() {
        for source in ["%YAML 1.2\nvalue: safe", "---\nvalue: safe", "value: safe\n...", "value: safe\n---\nvalue: other"] {
            assertYAMLError(source)
        }
    }

    func testMalformedAndMultilineFlowStructuresCannotBePartiallyParsed() {
        for source in [
            "{name: value", "[one, two", "{name value}", "[one, two}",
            "{name: value]", "{name: value} extra", "[one,,two]", "{,name: value}",
            "{name: value other: value}", "{name: {inner: safe} extra: value}",
            "proxies: [\n  {name: safe}\n]", "value: {name: safe,\n  type: socks5}"
        ] { assertYAMLError(source) }
    }

    func testUnclosedAndMultilineQuotedValuesAreRejected() {
        for source in ["value: 'redacted", "value: \"redacted", "['redacted]", "{value: \"redacted}", "value: 'first\n  second'"] {
            assertYAMLError(source, containing: "引号")
        }
    }

    func testTrailingContentAfterQuotedValuesIsRejected() {
        for source in ["value: 'safe' trailing", "value: \"safe\" &anchor", "['safe' trailing]", "{value: 'safe' trailing}"] {
            assertYAMLError(source)
        }
    }

    func testInvalidEscapesAreRejectedAndSupportedEscapesAreDecoded() throws {
        for source in [#"value: "bad\q""#, #"value: "bad\u12""#, #"value: "bad\uZZZZ""#, #"["bad\U00110000"]"#] {
            assertYAMLError(source, containing: "转义")
        }
        let root = try ClashYAMLParser.parse(#"value: "\x26*\U00000023\n\t\"\\""#).mappingValue
        XCTAssertEqual(root["value"]?.scalarValue, "&*#\n\t\"\\")
    }

    func testUnexpectedIndentationAndTrailingBlockContentAreRejected() {
        for source in [
            "value: safe\n  hidden: *alias", "value: safe\nnot a mapping",
            "proxies:\n  - name: safe\n      password: redacted", "value: safe\n- unexpected",
            "value:\n\tchild: redacted", "value: unquoted: mapping"
        ] { assertYAMLError(source) }
    }

    func testDuplicateKeysCannotSilentlyOverwriteEarlierValues() {
        for source in ["name: first\nname: second", "{name: first, name: second}", "proxies:\n  - name: first\n    name: second", "'name': first\n\"name\": second"] {
            assertYAMLError(source, containing: "重复键")
        }
    }

    func testUnsupportedBlockScalarModifiersAreExplicitlyRejected() {
        for header in ["|-", "|+", "|2", ">-", ">2-", "|not-a-header"] {
            assertYAMLError("value: \(header)\n  &literal *literal", containing: "块标量")
        }
    }

    func testEmptyFirstSequenceMappingValueDoesNotSwallowSiblingFields() throws {
        let root = try ClashYAMLParser.parse("""
        proxies:
          - optional:
            name: safe
            ws-opts:
              headers: {Host: cdn.example.test}
        """).mappingValue
        let node = try XCTUnwrap(root["proxies"]?.sequenceValue?.first).mappingValue
        guard case .null? = node["optional"] else { return XCTFail("Expected null optional field") }
        XCTAssertEqual(node["name"]?.scalarValue, "safe")
        XCTAssertEqual(node["ws-opts"]?.mappingValue["headers"]?.mappingValue["Host"]?.scalarValue, "cdn.example.test")
    }

    func testConverterRejectsWholeSubscriptionInsteadOfReturningPartialNodes() {
        for unsupported in [
            "defaults: &defaults {type: socks5}",
            "defaults: *defaults", "defaults: {<<: {type: socks5}}",
            "defaults: {name: value", "defaults: !tag value"
        ] {
            let source = """
            proxies:
              - {name: Good node, type: socks5, server: edge.example.test, port: 1080}
            \(unsupported)
            """
            XCTAssertThrowsError(try ClashSubscriptionConverter.convert(
                data: Data(source.utf8), baseConfig: ClashSubscriptionConverter.fallbackBaseConfig()
            )) { error in
                guard case ClashYAMLError.invalidStructure = error else {
                    return XCTFail("Expected detailed YAML boundary error, got \(error)")
                }
                XCTAssertTrue(error.localizedDescription.contains("YAML"))
            }
        }
    }

    func testEmptyCollectionsNullFlowValuesAndTrailingCommasAreSupported() throws {
        let root = try ClashYAMLParser.parse("{empty: [], map: {}, null: , values: [one, two,],}").mappingValue
        XCTAssertEqual(root["empty"]?.sequenceValue?.count, 0)
        XCTAssertTrue(root["map"]?.mappingValue.isEmpty == true)
        guard case .null? = root["null"] else { return XCTFail("Expected null flow value") }
        XCTAssertEqual(root["values"]?.sequenceValue?.compactMap(\.scalarValue), ["one", "two"])
    }

    func testStructureErrorsDoNotExposeCredentials() {
        let credential = "REDACTED-sensitive-test-value"
        XCTAssertThrowsError(try ClashYAMLParser.parse("password: &anchor \(credential)")) { error in
            XCTAssertFalse(error.localizedDescription.contains(credential))
            XCTAssertTrue(error.localizedDescription.contains("锚点或别名"))
        }
    }

    private func assertYAMLError(
        _ source: String,
        containing detail: String? = nil,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertThrowsError(try ClashYAMLParser.parse(source), file: file, line: line) { error in
            guard case ClashYAMLError.invalidStructure = error else {
                return XCTFail("Expected invalidStructure, got \(error)", file: file, line: line)
            }
            if let detail {
                XCTAssertTrue(error.localizedDescription.contains(detail), "Unexpected error: \(error)", file: file, line: line)
            }
        }
    }

    private func convert(_ source: String) throws -> [String: Any] {
        let result = try ClashSubscriptionConverter.convert(
            data: Data(source.utf8), baseConfig: ClashSubscriptionConverter.fallbackBaseConfig()
        )
        return try XCTUnwrap(JSONSerialization.jsonObject(with: result.configData) as? [String: Any])
    }

    private func findOutbound(_ tag: String, in config: [String: Any]) throws -> [String: Any] {
        let outbounds = try XCTUnwrap(config["outbounds"] as? [[String: Any]])
        return try XCTUnwrap(outbounds.first { $0["tag"] as? String == tag })
    }
}
