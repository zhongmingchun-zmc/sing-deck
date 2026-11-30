import Foundation

// Pure-logic smoke tests that can run in the Linux sandbox.
//
// These cover models and system-proxy parsing only. They intentionally do not
// touch AppKit, SwiftUI, Combine, Process execution, or the network.

var failures: [String] = []

func expect(_ condition: @autoclosure () -> Bool, _ name: String) {
    if condition() {
        print("PASS  \(name)")
    } else {
        failures.append(name)
        print("FAIL  \(name)")
    }
}

func testConnectionDecoding() throws {
    let json = """
    {
      "id": "conn-1",
      "metadata": {
        "network": "tcp",
        "type": "mixed/mixed-in",
        "sourceIP": "127.0.0.1",
        "sourcePort": "50000",
        "destinationIP": "1.1.1.1",
        "destinationPort": "443",
        "host": "example.com",
        "dnsMode": "normal",
        "processPath": "/usr/bin/curl"
      },
      "upload": 1024,
      "download": 2048,
      "start": "2026-11-28T11:40:02.123456789+08:00",
      "chains": ["Node-A", "Proxy"],
      "rule": "final",
      "rulePayload": ""
    }
    """
    let connection = try JSONDecoder().decode(
        ClashConnection.self,
        from: Data(json.utf8)
    )

    expect(connection.id == "conn-1", "connection id decodes")
    expect(connection.domain == "example.com", "connection domain uses host")
    expect(
        connection.destinationAddress == "1.1.1.1:443",
        "connection destination includes port"
    )
    expect(connection.outbound == "Node-A", "outbound uses the leaf chain item")
    expect(
        connection.proxyChainDescription == "Proxy → Node-A",
        "proxy chain displays strategy group before node"
    )
    expect(connection.totalBytes == 3072, "total bytes = upload + download")
    expect(connection.startedAt != nil, "RFC3339Nano start parses")
    expect(connection.duration != nil, "duration is available")
}

func testProxyNodeDecoding() throws {
    let groupJSON = """
    {
      "name": "Group",
      "type": "Selector",
      "udp": false,
      "history": [],
      "now": "Node-A",
      "all": ["Node-A", "Node-B"]
    }
    """
    let group = try JSONDecoder().decode(
        ProxyNode.self,
        from: Data(groupJSON.utf8)
    )
    expect(group.isGroup, "node with all[] is a group")
    expect(group.groupMembers == ["Node-A", "Node-B"], "group members decode")
    expect(group.selectedMember == "Node-A", "selected member decodes")

    let nodeJSON = """
    {
      "name": "Node-A",
      "type": "VLESS",
      "udp": true,
      "history": [{"time": "2026-11-28T11:40:02Z", "delay": 42}]
    }
    """
    let node = try JSONDecoder().decode(
        ProxyNode.self,
        from: Data(nodeJSON.utf8)
    )
    expect(!node.isGroup, "node without all[] is not a group")
    expect(node.lastDelayMilliseconds == 42, "last delay decodes")
}

func testProxyStateParsing() {
    let enabled = """
    Enabled: Yes
    Server: 127.0.0.1
    Port: 7890
    Authenticated Proxy Enabled: 0
    """
    let state = NetworksetupSystemProxyClient.parseProxyState(enabled)
    expect(state.isEnabled, "proxy Enabled: Yes")
    expect(state.server == "127.0.0.1", "proxy server parses")
    expect(state.port == 7890, "proxy port parses")
    expect(!state.requiresAuthentication, "auth flag 0 parses")

    let disabled = """
    Enabled: No
    Server:
    Port: 0
    Authenticated Proxy Enabled: 1
    """
    let off = NetworksetupSystemProxyClient.parseProxyState(disabled)
    expect(!off.isEnabled, "proxy Enabled: No")
    expect(off.server == nil, "empty server becomes nil")
    expect(off.port == 0, "port 0 parses")
    expect(off.requiresAuthentication, "auth flag 1 parses")
}

func testRestorationCommands() {
    let state = SystemProxyServiceState(
        serviceName: "Wi-Fi",
        web: SystemProxyProtocolState(
            isEnabled: false,
            server: "127.0.0.1",
            port: 8888,
            requiresAuthentication: false
        ),
        secureWeb: SystemProxyProtocolState(
            isEnabled: false,
            server: "127.0.0.1",
            port: 8888,
            requiresAuthentication: false
        ),
        socks: SystemProxyProtocolState(
            isEnabled: false,
            server: nil,
            port: nil,
            requiresAuthentication: false
        ),
        autoProxyURL: nil,
        autoProxyEnabled: true,
        autoDiscoveryEnabled: false
    )

    let commands = NetworksetupSystemProxyClient.restorationCommands(for: state)
    expect(
        commands.contains(["-setwebproxy", "Wi-Fi", "127.0.0.1", "8888"]),
        "restores web proxy server"
    )
    expect(
        commands.contains(["-setwebproxystate", "Wi-Fi", "off"]),
        "restores web proxy disabled state"
    )
    expect(
        commands.contains(["-setautoproxystate", "Wi-Fi", "on"]),
        "restores PAC enabled state"
    )
    expect(
        commands.contains(["-setproxyautodiscovery", "Wi-Fi", "off"]),
        "restores auto-discovery disabled state"
    )

    if let setIndex = commands.firstIndex(
        of: ["-setwebproxy", "Wi-Fi", "127.0.0.1", "8888"]
    ), let stateIndex = commands.firstIndex(
        of: ["-setwebproxystate", "Wi-Fi", "off"]
    ) {
        expect(setIndex < stateIndex, "proxy state is written after server")
    } else {
        expect(false, "web proxy restoration commands exist")
    }
}

func testSystemProxyConfigurationLoader() throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(
        at: directory,
        withIntermediateDirectories: true
    )
    defer { try? FileManager.default.removeItem(at: directory) }

    let mixedConfig = directory.appendingPathComponent("mixed.json")
    let mixedJSON = """
    {
      "inbounds": [
        {"type": "socks", "listen": "127.0.0.1", "listen_port": 7891},
        {"type": "mixed", "listen": "0.0.0.0", "listen_port": 7890}
      ]
    }
    """
    try Data(mixedJSON.utf8).write(to: mixedConfig)

    let endpoint = try SystemProxyConfigurationLoader().load(from: mixedConfig)
    expect(endpoint.port == 7890, "mixed inbound wins over socks")
    expect(endpoint.host == "127.0.0.1", "0.0.0.0 normalizes to loopback")
    expect(endpoint.supportsHTTP && endpoint.supportsSOCKS, "mixed supports both")

    let authConfig = directory.appendingPathComponent("auth.json")
    let authJSON = """
    {
      "inbounds": [
        {
          "type": "mixed",
          "tag": "mixed-auth",
          "listen_port": 7890,
          "users": [{"username": "u", "password": "p"}]
        }
      ]
    }
    """
    try Data(authJSON.utf8).write(to: authConfig)

    do {
        _ = try SystemProxyConfigurationLoader().load(from: authConfig)
        expect(false, "authenticated inbound is rejected")
    } catch let error as SystemProxyError {
        if case .inboundRequiresAuthentication(let tag) = error {
            expect(tag == "mixed-auth", "authenticated inbound reports the tag")
        } else {
            expect(false, "authenticated inbound throws the expected error")
        }
    } catch {
        expect(false, "authenticated inbound throws SystemProxyError")
    }
}

do {
    try testConnectionDecoding()
    try testProxyNodeDecoding()
    testProxyStateParsing()
    testRestorationCommands()
    try testSystemProxyConfigurationLoader()
} catch {
    failures.append("unexpected error: \(error)")
    print("FAIL  unexpected error: \(error)")
}

print()
if failures.isEmpty {
    print("All logic tests passed.")
} else {
    print("\(failures.count) logic test(s) failed.")
    fatalError("logic tests failed")
}
