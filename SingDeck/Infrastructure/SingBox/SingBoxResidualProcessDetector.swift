import Darwin
import Foundation

struct ManagedSingBoxProcess: Equatable, Sendable {
    let pid: Int32
    let command: String
}

struct SingBoxResidualCleanupResult: Equatable, Sendable {
    let terminatedPIDs: [Int32]
    let remainingPIDs: [Int32]
    let errorMessage: String?
}

/// 只识别由 SingDeck 受管路径启动的 sing-box，避免影响用户自己的进程。
enum SingBoxResidualProcessDetector {
    static func cleanUp(
        executableURL: URL,
        gracefulTimeout: TimeInterval = 1.5
    ) async -> SingBoxResidualCleanupResult {
        await Task.detached(priority: .utility) {
            do {
                let processes = try managedProcesses(executableURL: executableURL)
                guard !processes.isEmpty else {
                    return SingBoxResidualCleanupResult(
                        terminatedPIDs: [],
                        remainingPIDs: [],
                        errorMessage: nil
                    )
                }

                let remainingPIDs = terminate(
                    processes,
                    gracefulTimeout: gracefulTimeout
                )
                let remaining = Set(remainingPIDs)
                return SingBoxResidualCleanupResult(
                    terminatedPIDs: processes
                        .map(\.pid)
                        .filter { !remaining.contains($0) },
                    remainingPIDs: remainingPIDs,
                    errorMessage: nil
                )
            } catch {
                return SingBoxResidualCleanupResult(
                    terminatedPIDs: [],
                    remainingPIDs: [],
                    errorMessage: error.localizedDescription
                )
            }
        }.value
    }

    static func managedProcesses(
        executableURL: URL,
        excludingPID: Int32 = ProcessInfo.processInfo.processIdentifier
    ) throws -> [ManagedSingBoxProcess] {
        let output = try processListOutput()
        return parse(
            output,
            managedExecutablePath: executableURL.standardizedFileURL.path,
            excludingPID: excludingPID
        )
    }

    static func parse(
        _ output: String,
        managedExecutablePath: String,
        excludingPID: Int32 = ProcessInfo.processInfo.processIdentifier
    ) -> [ManagedSingBoxProcess] {
        let managedPath = URL(fileURLWithPath: managedExecutablePath)
            .standardizedFileURL
            .path

        return output
            .components(separatedBy: .newlines)
            .compactMap { rawLine in
                let line = rawLine.drop { $0 == " " || $0 == "\t" }
                guard let separator = line.firstIndex(where: {
                    $0 == " " || $0 == "\t"
                }) else {
                    return nil
                }

                let pidText = line[..<separator]
                guard let pid = Int32(pidText),
                      pid > 0,
                      pid != excludingPID else {
                    return nil
                }

                let command = line[separator...]
                    .drop { $0 == " " || $0 == "\t" }
                guard isManagedCommand(String(command), managedPath: managedPath) else {
                    return nil
                }

                return ManagedSingBoxProcess(
                    pid: pid,
                    command: String(command)
                )
            }
    }

    static func isManagedCommand(
        _ command: String,
        managedPath: String
    ) -> Bool {
        command == managedPath || command.hasPrefix(managedPath + " ")
    }

    static func terminate(
        _ processes: [ManagedSingBoxProcess],
        gracefulTimeout: TimeInterval
    ) -> [Int32] {
        let pids = Array(Set(processes.map(\.pid))).sorted()
        for pid in pids {
            _ = Darwin.kill(pid, SIGTERM)
        }

        let gracefulDeadline = Date().addingTimeInterval(gracefulTimeout)
        while Date() < gracefulDeadline {
            if !pids.contains(where: isProcessAlive) {
                return []
            }
            Thread.sleep(forTimeInterval: 0.05)
        }

        let survivors = pids.filter(isProcessAlive)
        for pid in survivors {
            _ = Darwin.kill(pid, SIGKILL)
        }

        let killDeadline = Date().addingTimeInterval(0.5)
        while Date() < killDeadline {
            let remaining = survivors.filter(isProcessAlive)
            if remaining.isEmpty {
                return []
            }
            Thread.sleep(forTimeInterval: 0.02)
        }

        return pids.filter(isProcessAlive)
    }

    private static func processListOutput() throws -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-ww", "-axo", "pid=,command="]
        process.standardOutput = pipe
        process.standardError = pipe

        do {
            try process.run()
        } catch {
            throw ResidualProcessDetectionError.commandFailed(
                exitCode: -1,
                output: error.localizedDescription
            )
        }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let output = String(data: data, encoding: .utf8) ?? ""
        guard process.terminationStatus == 0 else {
            throw ResidualProcessDetectionError.commandFailed(
                exitCode: process.terminationStatus,
                output: output
            )
        }
        return output
    }

    private static func isProcessAlive(_ pid: Int32) -> Bool {
        if Darwin.kill(pid, 0) == 0 {
            return true
        }
        return errno == EPERM
    }
}

private enum ResidualProcessDetectionError: LocalizedError {
    case commandFailed(exitCode: Int32, output: String)

    var errorDescription: String? {
        switch self {
        case .commandFailed(let exitCode, let output):
            let detail = output.trimmingCharacters(in: .whitespacesAndNewlines)
            return "无法读取系统进程列表（退出码 \(exitCode)）：\(detail.isEmpty ? "无输出" : detail)"
        }
    }
}
