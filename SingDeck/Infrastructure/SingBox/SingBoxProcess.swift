import Darwin
import Foundation

/// 单次短命令（如 `sing-box check` / `sing-box version`）的执行结果。
struct SingBoxCommandOutput: Equatable, Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String

    var combinedOutput: String {
        [stdout, stderr]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}

/// 进程退出事件。
struct SingBoxProcessExit: Equatable, Sendable {
    let exitCode: Int32
    let terminationReason: Process.TerminationReason
    let wasStopRequested: Bool
}

/// 封装单个 `Foundation.Process` 实例的启动、日志流捕获与回收。
final class SingBoxProcess: @unchecked Sendable {
    private let process: Process
    private let stdoutPipe: Pipe
    private let stderrPipe: Pipe
    private let stateQueue: DispatchQueue

    private var stdoutBuffer = Data()
    private var stderrBuffer = Data()
    private var isStopRequested = false
    private var hasTerminated = false
    private var terminationContinuations: [CheckedContinuation<SingBoxProcessExit, Never>] = []
    private var exitResult: SingBoxProcessExit?

    private let onOutput: (SingBoxLogStream, String) -> Void
    private let onExit: (SingBoxProcessExit) -> Void

    init(
        executableURL: URL,
        arguments: [String],
        workingDirectoryURL: URL,
        onOutput: @escaping (SingBoxLogStream, String) -> Void,
        onExit: @escaping (SingBoxProcessExit) -> Void
    ) {
        self.process = Process()
        self.stdoutPipe = Pipe()
        self.stderrPipe = Pipe()
        self.stateQueue = DispatchQueue(label: "com.zhongmingchun.SingDeck.SingBoxProcess")
        self.onOutput = onOutput
        self.onExit = onExit

        process.executableURL = executableURL
        process.arguments = arguments
        process.currentDirectoryURL = workingDirectoryURL
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
    }

    deinit {
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil
    }

    var processIdentifier: Int32 {
        process.processIdentifier
    }

    var isRunning: Bool {
        process.isRunning
    }

    /// 启动进程并开始异步读取标准输出与标准错误。
    func launch() throws -> Int32 {
        attachPipeReader(pipe: stdoutPipe, stream: .stdout)
        attachPipeReader(pipe: stderrPipe, stream: .stderr)

        process.terminationHandler = { [weak self] terminatedProcess in
            self?.handleProcessTermination(terminatedProcess)
        }

        do {
            try process.run()
            return process.processIdentifier
        } catch {
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            process.terminationHandler = nil
            throw SingBoxError.launchFailed(error.localizedDescription)
        }
    }

    /// 异步优雅停止进程：先发送 SIGTERM，超时后发送 SIGKILL 兜底并等待完全退出。
    func stop(gracefulTimeout: TimeInterval = 3.0) async -> SingBoxProcessExit {
        let alreadyExited: SingBoxProcessExit? = stateQueue.sync {
            isStopRequested = true
            return exitResult
        }
        if let alreadyExited {
            return alreadyExited
        }

        if process.isRunning {
            process.terminate()
        }

        let killWorkItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let stillRunning = self.stateQueue.sync { !self.hasTerminated }
            if stillRunning && self.process.isRunning {
                Darwin.kill(self.process.processIdentifier, SIGKILL)
            }
        }
        stateQueue.asyncAfter(deadline: .now() + gracefulTimeout, execute: killWorkItem)

        let result = await withCheckedContinuation { (continuation: CheckedContinuation<SingBoxProcessExit, Never>) in
            stateQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(
                        returning: SingBoxProcessExit(
                            exitCode: 0,
                            terminationReason: .exit,
                            wasStopRequested: true
                        )
                    )
                    return
                }
                if let existing = self.exitResult {
                    continuation.resume(returning: existing)
                } else {
                    self.terminationContinuations.append(continuation)
                }
            }
        }

        killWorkItem.cancel()
        return result
    }

    /// 仅用于应用即将退出时的同步兜底回收，防止遗留孤儿进程。
    func stopSynchronouslyForAppTermination(gracefulTimeout: TimeInterval = 1.5) {
        let shouldTerminate = stateQueue.sync { () -> Bool in
            isStopRequested = true
            return !hasTerminated
        }
        guard shouldTerminate, process.isRunning else {
            return
        }

        process.terminate()

        let deadline = Date().addingTimeInterval(gracefulTimeout)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }

        if process.isRunning {
            Darwin.kill(process.processIdentifier, SIGKILL)
            let killDeadline = Date().addingTimeInterval(0.5)
            while process.isRunning && Date() < killDeadline {
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
    }

    /// 在后台线程执行一次性的短命令（如 `check` / `version`），避免阻塞主线程。
    static func runOneShot(
        executableURL: URL,
        arguments: [String],
        workingDirectoryURL: URL,
        timeout: TimeInterval = 15.0
    ) async throws -> SingBoxCommandOutput {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let task = Process()
                let outPipe = Pipe()
                let errPipe = Pipe()

                task.executableURL = executableURL
                task.arguments = arguments
                task.currentDirectoryURL = workingDirectoryURL
                task.standardOutput = outPipe
                task.standardError = errPipe

                var outData = Data()
                var errData = Data()
                let readGroup = DispatchGroup()

                readGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    readGroup.leave()
                }

                readGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    readGroup.leave()
                }

                do {
                    try task.run()
                } catch {
                    try? outPipe.fileHandleForWriting.close()
                    try? errPipe.fileHandleForWriting.close()
                    continuation.resume(throwing: SingBoxError.launchFailed(error.localizedDescription))
                    return
                }

                let timeoutFlagLock = NSLock()
                var didTimeout = false

                let timeoutTimer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
                timeoutTimer.schedule(deadline: .now() + timeout)
                timeoutTimer.setEventHandler {
                    timeoutFlagLock.lock()
                    didTimeout = true
                    timeoutFlagLock.unlock()

                    if task.isRunning {
                        task.terminate()
                        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) {
                            if task.isRunning {
                                Darwin.kill(task.processIdentifier, SIGKILL)
                            }
                        }
                    }
                }
                timeoutTimer.resume()

                task.waitUntilExit()
                timeoutTimer.cancel()
                readGroup.wait()

                timeoutFlagLock.lock()
                let timedOut = didTimeout
                timeoutFlagLock.unlock()

                if timedOut {
                    let commandSummary = ([executableURL.lastPathComponent] + arguments).joined(separator: " ")
                    continuation.resume(throwing: SingBoxError.processTimedOut(commandSummary))
                    return
                }

                let stdout = String(data: outData, encoding: .utf8) ?? ""
                let stderr = String(data: errData, encoding: .utf8) ?? ""
                continuation.resume(
                    returning: SingBoxCommandOutput(
                        exitCode: task.terminationStatus,
                        stdout: stdout,
                        stderr: stderr
                    )
                )
            }
        }
    }

    private func attachPipeReader(pipe: Pipe, stream: SingBoxLogStream) {
        let handle = pipe.fileHandleForReading
        handle.readabilityHandler = { [weak self] readableHandle in
            let chunk = readableHandle.availableData
            guard let self else {
                readableHandle.readabilityHandler = nil
                return
            }

            if chunk.isEmpty {
                readableHandle.readabilityHandler = nil
                self.stateQueue.async {
                    self.flushRemainingBuffer(for: stream)
                }
                return
            }

            self.stateQueue.async {
                self.consume(data: chunk, for: stream)
            }
        }
    }

    private func consume(data: Data, for stream: SingBoxLogStream) {
        var buffer = (stream == .stdout) ? stdoutBuffer : stderrBuffer
        buffer.append(data)

        let newlineByte: UInt8 = 0x0A
        var lines: [String] = []

        while let newlineIndex = buffer.firstIndex(of: newlineByte) {
            let lineData = buffer.subdata(in: buffer.startIndex..<newlineIndex)
            buffer.removeSubrange(buffer.startIndex...newlineIndex)

            if var line = String(data: lineData, encoding: .utf8) {
                if line.hasSuffix("\r") {
                    line.removeLast()
                }
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    lines.append(trimmed)
                }
            }
        }

        if stream == .stdout {
            stdoutBuffer = buffer
        } else {
            stderrBuffer = buffer
        }

        for line in lines {
            onOutput(stream, line)
        }
    }

    private func flushRemainingBuffer(for stream: SingBoxLogStream) {
        let remaining = (stream == .stdout) ? stdoutBuffer : stderrBuffer
        if stream == .stdout {
            stdoutBuffer.removeAll(keepingCapacity: false)
        } else {
            stderrBuffer.removeAll(keepingCapacity: false)
        }

        guard !remaining.isEmpty, let text = String(data: remaining, encoding: .utf8) else {
            return
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            onOutput(stream, trimmed)
        }
    }

    private func handleProcessTermination(_ terminatedProcess: Process) {
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil

        let trailingStdout = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let trailingStderr = stderrPipe.fileHandleForReading.readDataToEndOfFile()

        stateQueue.async { [weak self] in
            guard let self else { return }

            if !trailingStdout.isEmpty {
                self.consume(data: trailingStdout, for: .stdout)
            }
            self.flushRemainingBuffer(for: .stdout)

            if !trailingStderr.isEmpty {
                self.consume(data: trailingStderr, for: .stderr)
            }
            self.flushRemainingBuffer(for: .stderr)

            let exit = SingBoxProcessExit(
                exitCode: terminatedProcess.terminationStatus,
                terminationReason: terminatedProcess.terminationReason,
                wasStopRequested: self.isStopRequested
            )
            self.hasTerminated = true
            self.exitResult = exit

            let waiters = self.terminationContinuations
            self.terminationContinuations.removeAll()

            for continuation in waiters {
                continuation.resume(returning: exit)
            }
            self.onExit(exit)
        }
    }
}
