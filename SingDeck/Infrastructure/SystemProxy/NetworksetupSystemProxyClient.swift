import Foundation

protocol SystemProxyClientProtocol: Sendable {
    func networkServices() async throws -> [SystemProxyNetworkService]
    func readServiceState(named serviceName: String) async throws -> SystemProxyServiceState
    func readServiceStateSynchronously(named serviceName: String) throws -> SystemProxyServiceState
    func apply(_ endpoint: SystemProxyEndpoint, to serviceNames: [String]) async throws
    func restore(_ states: [SystemProxyServiceState]) async throws
    func networkServicesSynchronously() throws -> [SystemProxyNetworkService]
    func restoreSynchronously(_ states: [SystemProxyServiceState]) throws
}

/// 封装 macOS 原生 `/usr/sbin/networksetup`，负责读取、写入和恢复系统代理。
/// 仅持有不可变的 runner / executableURL，所有解析与命令数组均为调用栈局部值。
/// runner 契约要求 Sendable；实例不共享可变代理状态，无需 unchecked 承诺。
final class NetworksetupSystemProxyClient: SystemProxyClientProtocol {
    private let runner: SystemProxyCommandRunning
    private let executableURL: URL

    init(
        runner: SystemProxyCommandRunning = SystemProxyCommandRunner(),
        executableURL: URL = URL(fileURLWithPath: "/usr/sbin/networksetup")
    ) {
        self.runner = runner
        self.executableURL = executableURL
    }

    func networkServices() async throws -> [SystemProxyNetworkService] {
        let allServices = try await execute(["-listallnetworkservices"])
        let order = try await execute(["-listnetworkserviceorder"])
        return Self.parseNetworkServices(allServicesOutput: allServices, orderOutput: order)
    }

    func networkServicesSynchronously() throws -> [SystemProxyNetworkService] {
        let allServices = try executeSynchronously(["-listallnetworkservices"])
        let order = try executeSynchronously(["-listnetworkserviceorder"])
        return Self.parseNetworkServices(allServicesOutput: allServices, orderOutput: order)
    }

    func readServiceState(named serviceName: String) async throws -> SystemProxyServiceState {
        let web = try await execute(["-getwebproxy", serviceName])
        let secureWeb = try await execute(["-getsecurewebproxy", serviceName])
        let socks = try await execute(["-getsocksfirewallproxy", serviceName])
        let autoProxy = try await execute(["-getautoproxyurl", serviceName])
        let autoDiscovery = try await execute(["-getproxyautodiscovery", serviceName])

        return Self.makeServiceState(
            serviceName: serviceName,
            webOutput: web,
            secureWebOutput: secureWeb,
            socksOutput: socks,
            autoProxyOutput: autoProxy,
            autoDiscoveryOutput: autoDiscovery
        )
    }

    func readServiceStateSynchronously(named serviceName: String) throws -> SystemProxyServiceState {
        let web = try executeSynchronously(["-getwebproxy", serviceName])
        let secureWeb = try executeSynchronously(["-getsecurewebproxy", serviceName])
        let socks = try executeSynchronously(["-getsocksfirewallproxy", serviceName])
        let autoProxy = try executeSynchronously(["-getautoproxyurl", serviceName])
        let autoDiscovery = try executeSynchronously(["-getproxyautodiscovery", serviceName])

        return Self.makeServiceState(
            serviceName: serviceName,
            webOutput: web,
            secureWebOutput: secureWeb,
            socksOutput: socks,
            autoProxyOutput: autoProxy,
            autoDiscoveryOutput: autoDiscovery
        )
    }

    func apply(_ endpoint: SystemProxyEndpoint, to serviceNames: [String]) async throws {
        for serviceName in serviceNames {
            try await execute(["-setautoproxystate", serviceName, "off"])
            try await execute(["-setproxyautodiscovery", serviceName, "off"])

            if endpoint.supportsHTTP {
                try await execute(["-setwebproxy", serviceName, endpoint.host, String(endpoint.port)])
                try await execute(["-setsecurewebproxy", serviceName, endpoint.host, String(endpoint.port)])
                try await execute(["-setwebproxystate", serviceName, "on"])
                try await execute(["-setsecurewebproxystate", serviceName, "on"])
            }

            if endpoint.supportsSOCKS {
                try await execute(["-setsocksfirewallproxy", serviceName, endpoint.host, String(endpoint.port)])
                try await execute(["-setsocksfirewallproxystate", serviceName, "on"])
            }
        }
    }

    func restore(_ states: [SystemProxyServiceState]) async throws {
        for state in states {
            for arguments in Self.restorationCommands(for: state) {
                try await execute(arguments)
            }
        }
    }

    func restoreSynchronously(_ states: [SystemProxyServiceState]) throws {
        for state in states {
            for arguments in Self.restorationCommands(for: state) {
                try executeSynchronously(arguments)
            }
        }
    }

    static func parseProxyState(_ output: String) -> SystemProxyProtocolState {
        var isEnabled = false
        var server: String?
        var port: Int?
        var requiresAuthentication = false

        for line in output.components(separatedBy: .newlines) {
            let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else {
                continue
            }

            let key = parts[0].trimmingCharacters(in: .whitespaces)
            let value = parts[1].trimmingCharacters(in: .whitespaces)

            switch key {
            case "Enabled":
                isEnabled = value.caseInsensitiveCompare("Yes") == .orderedSame
            case "Server":
                server = value.isEmpty ? nil : value
            case "Port":
                port = Int(value)
            case "Authenticated Proxy Enabled":
                requiresAuthentication = value == "1" || value.caseInsensitiveCompare("Yes") == .orderedSame
            default:
                continue
            }
        }

        return SystemProxyProtocolState(
            isEnabled: isEnabled,
            server: server,
            port: port,
            requiresAuthentication: requiresAuthentication
        )
    }

    static func parseNetworkServices(
        allServicesOutput: String,
        orderOutput: String
    ) -> [SystemProxyNetworkService] {
        var enabledByName: [String: Bool] = [:]

        for rawLine in allServicesOutput.components(separatedBy: .newlines) {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty,
                  !line.hasPrefix("An asterisk") else {
                continue
            }

            let isEnabled = !line.hasPrefix("*")
            if !isEnabled {
                line.removeFirst()
                line = line.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !line.isEmpty else {
                continue
            }
            enabledByName[line] = isEnabled
        }

        var result: [SystemProxyNetworkService] = []
        var currentServiceName: String?

        for rawLine in orderOutput.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)

            if let serviceName = numberedServiceName(from: line) {
                currentServiceName = serviceName
                continue
            }

            guard let deviceRange = line.range(of: "Device:") else {
                continue
            }
            defer {
                currentServiceName = nil
            }

            guard let currentServiceName,
                  let isEnabled = enabledByName[currentServiceName] else {
                continue
            }

            let device = String(line[deviceRange.upperBound...])
                .split(separator: ")", maxSplits: 1, omittingEmptySubsequences: false)
                .first
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""

            guard !device.isEmpty else {
                continue
            }

            result.append(SystemProxyNetworkService(name: currentServiceName, isEnabled: isEnabled))
        }

        return result
    }

    private static func numberedServiceName(from line: String) -> String? {
        guard line.hasPrefix("("),
              let closingParenthesis = line.firstIndex(of: ")") else {
            return nil
        }

        let number = line[line.index(after: line.startIndex)..<closingParenthesis]
        guard !number.isEmpty, number.allSatisfy(\.isNumber) else {
            return nil
        }

        let serviceName = String(line[line.index(after: closingParenthesis)...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return serviceName.isEmpty ? nil : serviceName
    }

    private static func makeServiceState(
        serviceName: String,
        webOutput: String,
        secureWebOutput: String,
        socksOutput: String,
        autoProxyOutput: String,
        autoDiscoveryOutput: String
    ) -> SystemProxyServiceState {
        let autoProxy = parseAutoProxyURL(autoProxyOutput)

        return SystemProxyServiceState(
            serviceName: serviceName,
            web: parseProxyState(webOutput),
            secureWeb: parseProxyState(secureWebOutput),
            socks: parseProxyState(socksOutput),
            autoProxyURL: autoProxy.url,
            autoProxyEnabled: autoProxy.isEnabled,
            autoDiscoveryEnabled: parseAutoDiscovery(autoDiscoveryOutput)
        )
    }

    private static func parseAutoProxyURL(_ output: String) -> (url: String?, isEnabled: Bool) {
        var url: String?
        var isEnabled = false

        for line in output.components(separatedBy: .newlines) {
            let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else {
                continue
            }

            let key = parts[0].trimmingCharacters(in: .whitespaces)
            let value = parts[1].trimmingCharacters(in: .whitespaces)
            switch key {
            case "URL":
                url = value == "(null)" ? nil : value
            case "Enabled":
                isEnabled = value.caseInsensitiveCompare("Yes") == .orderedSame
            default:
                continue
            }
        }

        return (url, isEnabled)
    }

    private static func parseAutoDiscovery(_ output: String) -> Bool {
        for line in output.components(separatedBy: .newlines) {
            guard line.hasPrefix("Auto Proxy Discovery:") else {
                continue
            }
            let value = String(line.dropFirst("Auto Proxy Discovery:".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return value.caseInsensitiveCompare("On") == .orderedSame
        }
        return false
    }

    static func restorationCommands(for state: SystemProxyServiceState) -> [[String]] {
        var commands: [[String]] = []

        appendRestorationCommands(
            serviceName: state.serviceName,
            proxyState: state.web,
            setProxyCommand: "-setwebproxy",
            setStateCommand: "-setwebproxystate",
            to: &commands
        )
        appendRestorationCommands(
            serviceName: state.serviceName,
            proxyState: state.secureWeb,
            setProxyCommand: "-setsecurewebproxy",
            setStateCommand: "-setsecurewebproxystate",
            to: &commands
        )
        appendRestorationCommands(
            serviceName: state.serviceName,
            proxyState: state.socks,
            setProxyCommand: "-setsocksfirewallproxy",
            setStateCommand: "-setsocksfirewallproxystate",
            to: &commands
        )

        if state.autoProxyEnabled {
            commands.append(["-setautoproxystate", state.serviceName, "on"])
        } else {
            commands.append(["-setautoproxystate", state.serviceName, "off"])
        }

        commands.append([
            "-setproxyautodiscovery",
            state.serviceName,
            state.autoDiscoveryEnabled ? "on" : "off"
        ])
        return commands
    }

    private static func appendRestorationCommands(
        serviceName: String,
        proxyState: SystemProxyProtocolState,
        setProxyCommand: String,
        setStateCommand: String,
        to commands: inout [[String]]
    ) {
        let setServerCommands: [[String]] = {
            guard let server = proxyState.server, let port = proxyState.port else {
                return []
            }
            return [[setProxyCommand, serviceName, server, String(port)]]
        }()

        // `-set*proxy` may re-enable the proxy, so always write the final state last.
        commands.append(contentsOf: setServerCommands)
        commands.append([setStateCommand, serviceName, proxyState.isEnabled ? "on" : "off"])
    }

    @discardableResult
    private func execute(_ arguments: [String]) async throws -> String {
        let result = try await runner.run(executableURL, arguments: arguments)
        try validate(result, arguments: arguments)
        return result.output
    }

    @discardableResult
    private func executeSynchronously(_ arguments: [String]) throws -> String {
        let result = try runner.runSynchronously(executableURL, arguments: arguments)
        try validate(result, arguments: arguments)
        return result.output
    }

    private func validate(_ result: SystemProxyCommandResult, arguments: [String]) throws {
        guard result.exitCode == 0 else {
            throw SystemProxyError.commandFailed(
                command: ([executableURL.path] + arguments).joined(separator: " "),
                exitCode: result.exitCode,
                output: result.output
            )
        }
    }
}
