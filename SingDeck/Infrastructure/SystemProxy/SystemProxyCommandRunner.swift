import Darwin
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

/// 每次调用拥有独立的 Process、句柄与退出信号；共享对象只保存不可变的超时值。
/// 同步命令默认最多等待 5 秒，超时后 TERM/KILL 各等待最多 1 秒，避免退出流程无限阻塞。
final class SystemProxyCommandRunner: SystemProxyCommandRunning {
    private let timeout: TimeInterval

    init(timeout: TimeInterval = 5) {
        self.timeout = max(0.01, timeout)
    }

    func run(_ executableURL: URL, arguments: [String]) async throws -> SystemProxyCommandResult {
        try await Task.detached(priority: .userInitiated) { [self] in
            try runSynchronously(executableURL, arguments: arguments)
        }.value
    }

    func runSynchronously(_ executableURL: URL, arguments: [String]) throws -> SystemProxyCommandResult {
        let description = ([executableURL.path] + arguments).joined(separator: " ")
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SingDeck-command-\(UUID().uuidString)", isDirectory: true)
        let outputURL = directory.appendingPathComponent("output")
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            )
            guard FileManager.default.createFile(
                atPath: outputURL.path, contents: nil, attributes: [.posixPermissions: 0o600]
            ) else {
                throw SystemProxyError.commandFailed(command: description, exitCode: -1, output: "无法创建命令输出文件。")
            }
            let output = try FileHandle(forWritingTo: outputURL)
            defer { try? output.close() }
            let process = Process()
            let exited = DispatchSemaphore(value: 0)
            process.executableURL = executableURL
            process.arguments = arguments
            // 使用独占临时文件而非 Pipe，输出超过管道容量时也不会与 waitUntilExit 相互阻塞。
            process.standardOutput = output
            process.standardError = output
            process.terminationHandler = { _ in exited.signal() }
            try process.run()
            if exited.wait(timeout: .now() + timeout) == .timedOut {
                if process.isRunning { process.terminate() }
                if exited.wait(timeout: .now() + 1) == .timedOut, process.isRunning {
                    _ = kill(process.processIdentifier, SIGKILL)
                    _ = exited.wait(timeout: .now() + 1)
                }
                throw SystemProxyError.commandFailed(
                    command: description, exitCode: -2,
                    output: "命令执行超时（\(timeout) 秒），已请求终止；原始系统代理备份不会因此被删除。"
                )
            }
            try output.close()
            let data = try Data(contentsOf: outputURL)
            let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return SystemProxyCommandResult(exitCode: process.terminationStatus, output: text)
        } catch let error as SystemProxyError {
            throw error
        } catch {
            throw SystemProxyError.commandFailed(command: description, exitCode: -1, output: error.localizedDescription)
        }
    }
}
