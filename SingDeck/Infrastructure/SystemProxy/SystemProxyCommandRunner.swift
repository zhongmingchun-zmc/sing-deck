import Foundation

struct SystemProxyCommandResult: Equatable, Sendable {
    let exitCode: Int32
    let output: String
}

/// 抽象外部命令执行，便于在不触碰真实系统代理的情况下测试解析与恢复逻辑。
protocol SystemProxyCommandRunning: Sendable {
    func run(_ executableURL: URL, arguments: [String]) async throws -> SystemProxyCommandResult
    func runSynchronously(_ executableURL: URL, arguments: [String]) throws -> SystemProxyCommandResult
}

/// 基于 Foundation.Process 的命令执行器；异步调用不会阻塞主线程。
final class SystemProxyCommandRunner: SystemProxyCommandRunning, @unchecked Sendable {
    func run(_ executableURL: URL, arguments: [String]) async throws -> SystemProxyCommandResult {
        try await Task.detached(priority: .userInitiated) { [self] in
            try runSynchronously(executableURL, arguments: arguments)
        }.value
    }

    func runSynchronously(
        _ executableURL: URL,
        arguments: [String]
    ) throws -> SystemProxyCommandResult {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = executableURL
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe

        do {
            try process.run()
        } catch {
            throw SystemProxyError.commandFailed(
                command: commandDescription(executableURL, arguments: arguments),
                exitCode: -1,
                output: error.localizedDescription
            )
        }

        process.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        return SystemProxyCommandResult(exitCode: process.terminationStatus, output: output)
    }

    private func commandDescription(_ executableURL: URL, arguments: [String]) -> String {
        ([executableURL.path] + arguments).joined(separator: " ")
    }
}
