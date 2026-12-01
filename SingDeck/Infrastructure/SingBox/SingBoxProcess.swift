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
    // stateQueue 保护全部生命周期/缓冲区状态及 Process 的启动、查询与发信号。
    // readerLock 单独串行化 FileHandle 读取、handler 设置及读取结果入队，防止退出 drain 与可读回调争抢字节。
    // 外部回调在独立串行 callbackQueue 执行，允许回调重入查询或停止而不死锁。
    private let readerLock = NSLock()
    private var pipeReadersFinished = false // 仅 readerLock 保护
    private let stateQueue: DispatchQueue
    private let callbackQueue = DispatchQueue(label: "com.zhongmingchun.SingDeck.SingBoxProcess.callbacks")
    private let callbackQueueKey = DispatchSpecificKey<Bool>()
    // 进程退出并完成最终输出入队之后才离开；同步 stop 在 stateQueue 外等待此门闩。
    private let terminationGroup = DispatchGroup()

    private var hasLaunched = false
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
        callbackQueue.setSpecific(key: callbackQueueKey, value: true)
        terminationGroup.enter()

        process.executableURL = executableURL
        process.arguments = arguments
        process.currentDirectoryURL = workingDirectoryURL
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
    }

    deinit {
        // 回调均弱引用 self；成功取得 self 的回调会延长生命周期，故不会与 deinit 并发访问状态。
        readerLock.lock()
        if !pipeReadersFinished {
            pipeReadersFinished = true
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
        }
        readerLock.unlock()
    }

    var processIdentifier: Int32 {
        stateQueue.sync { hasLaunched ? process.processIdentifier : 0 }
    }

    var isRunning: Bool {
        stateQueue.sync { hasLaunched && !hasTerminated && process.isRunning }
    }

    /// 启动进程并开始异步读取标准输出与标准错误；实例仅允许启动一次。
    func launch() throws -> Int32 {
        try stateQueue.sync {
            guard !hasLaunched, !hasTerminated else {
                throw SingBoxError.launchFailed("进程实例已经启动或停止")
            }
            attachPipeReader(pipe: stdoutPipe, stream: .stdout)
            attachPipeReader(pipe: stderrPipe, stream: .stderr)
            process.terminationHandler = { [weak self] terminatedProcess in
                self?.handleProcessTermination(terminatedProcess)
            }
            do {
                try process.run()
                hasLaunched = true
                return process.processIdentifier
            } catch {
                readerLock.lock()
                pipeReadersFinished = true
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil
                readerLock.unlock()
                process.terminationHandler = nil
                // 启动失败也进入终态，后续 stop 不会等待永远不会到来的 terminationHandler。
                completeTermination(SingBoxProcessExit(
                    exitCode: -1, terminationReason: .exit, wasStopRequested: isStopRequested
                ), notifyExit: false)
                throw SingBoxError.launchFailed(error.localizedDescription)
            }
        }
    }

    /// 异步优雅停止进程：先发送 SIGTERM，超时后发送 SIGKILL 兜底并等待完全退出。
    func stop(gracefulTimeout: TimeInterval = 3.0) async -> SingBoxProcessExit {
        let result = await withCheckedContinuation { (continuation: CheckedContinuation<SingBoxProcessExit, Never>) in
            stateQueue.async { [self] in
                self.isStopRequested = true
                if !self.hasLaunched && !self.hasTerminated {
                    self.completeTermination(SingBoxProcessExit(
                        exitCode: 0, terminationReason: .exit, wasStopRequested: true
                    ), notifyExit: false)
                }
                if let existing = self.exitResult {
                    continuation.resume(returning: existing)
                    return
                }
                self.terminationContinuations.append(continuation)
                if self.process.isRunning {
                    self.process.terminate()
                }
                self.stateQueue.asyncAfter(deadline: .now() + max(0, gracefulTimeout)) { [weak self] in
                    // 队列内完成身份检查与发信号；迟到回调看到终态就退出，不跨线程传递 WorkItem。
                    guard let self, self.hasLaunched, !self.hasTerminated, self.process.isRunning else { return }
                    Darwin.kill(self.process.processIdentifier, SIGKILL)
                }
            }
        }
        // 终态 waiter 只保证最终输出已入队；异步 fence 保证 onOutput 已执行，不能在 MainActor 同步等队列。
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            callbackQueue.async { continuation.resume() }
        }
        return result
    }

    /// 仅用于应用即将退出时的同步兜底回收，防止遗留孤儿进程。
    func stopSynchronouslyForAppTermination(gracefulTimeout: TimeInterval = 1.5) {
        stateQueue.sync {
            isStopRequested = true
            if !hasLaunched && !hasTerminated {
                completeTermination(SingBoxProcessExit(
                    exitCode: 0, terminationReason: .exit, wasStopRequested: true
                ), notifyExit: false)
            }
            if hasLaunched && !hasTerminated && process.isRunning {
                process.terminate()
            }
        }
        // 等待不能占用 stateQueue，否则退出回调和异步 stop 的 continuation 无法完成。
        let deadline = Date().addingTimeInterval(max(0, gracefulTimeout))
        while isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        stateQueue.sync {
            if hasLaunched && !hasTerminated && process.isRunning {
                Darwin.kill(process.processIdentifier, SIGKILL)
            }
        }
        let killDeadline = Date().addingTimeInterval(0.5)
        while isRunning && Date() < killDeadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        // isRunning 变 false 不代表 terminationHandler 的尾部读取/入队已完成；先等其完成门闩。
        // 两次等待都在 stateQueue 外，onOutput/onExit 可以安全重入状态查询。
        terminationGroup.wait()
        if DispatchQueue.getSpecific(key: callbackQueueKey) == nil {
            callbackQueue.sync {}
        }
        // onExit 在所有 onOutput 之后串行执行；它重入同步 stop 时无需也不能 sync 自己的队列。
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

                let commandState = OneShotCommandState()
                let readGroup = DispatchGroup()

                readGroup.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    let data = readOneShotPipe(outPipe.fileHandleForReading, state: commandState)
                    commandState.lock.lock()
                    commandState.stdout = data
                    commandState.readersRemaining -= 1
                    commandState.lock.unlock()
                    readGroup.leave()
                }

                readGroup.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    let data = readOneShotPipe(errPipe.fileHandleForReading, state: commandState)
                    commandState.lock.lock()
                    commandState.stderr = data
                    commandState.readersRemaining -= 1
                    commandState.lock.unlock()
                    readGroup.leave()
                }

                do {
                    try task.run()
                } catch {
                    commandState.lock.lock()
                    commandState.finished = true
                    commandState.lock.unlock()
                    try? outPipe.fileHandleForWriting.close()
                    try? errPipe.fileHandleForWriting.close()
                    readGroup.wait()
                    continuation.resume(throwing: SingBoxError.launchFailed(error.localizedDescription))
                    return
                }

                let timeoutTimer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
                timeoutTimer.schedule(deadline: .now() + max(0, timeout))
                timeoutTimer.setEventHandler {
                    commandState.lock.lock()
                    defer { commandState.lock.unlock() }
                    // 超时监视覆盖进程和两条 reader；进程退出但后代持写端时也必须释放 reader。
                    guard !commandState.finished, task.isRunning || commandState.readersRemaining > 0 else { return }
                    commandState.didTimeout = true
                    if task.isRunning {
                        task.terminate()
                    }
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) {
                        commandState.lock.lock()
                        defer { commandState.lock.unlock() }
                        guard !commandState.finished, task.isRunning else { return }
                        Darwin.kill(task.processIdentifier, SIGKILL)
                    }
                }
                timeoutTimer.resume()

                // Foundation 的 waitUntilExit 与终止信号并行等待；不能持锁等待，否则 timer 无法终止进程。
                task.waitUntilExit()
                let exitCode = task.terminationStatus
                // timer 保持有效直到 reader 完成；reader 用有界 poll 检查超时并关闭自己的读端。
                readGroup.wait()
                commandState.lock.lock()
                commandState.finished = true
                let timedOut = commandState.didTimeout
                commandState.lock.unlock()
                timeoutTimer.cancel()

                if timedOut {
                    let commandSummary = ([executableURL.lastPathComponent] + arguments).joined(separator: " ")
                    continuation.resume(throwing: SingBoxError.processTimedOut(commandSummary))
                    return
                }

                commandState.lock.lock()
                let stdout = String(data: commandState.stdout, encoding: .utf8) ?? ""
                let stderr = String(data: commandState.stderr, encoding: .utf8) ?? ""
                commandState.lock.unlock()
                continuation.resume(
                    returning: SingBoxCommandOutput(
                        exitCode: exitCode,
                        stdout: stdout,
                        stderr: stderr
                    )
                )
            }
        }
    }

    // 短命令跨队列共享的唯一可变容器；全部字段由 lock 保护，禁止并发捕获并修改局部 var。
    private final class OneShotCommandState: @unchecked Sendable {
        let lock = NSLock()
        var stdout = Data()
        var stderr = Data()
        var readersRemaining = 2
        var didTimeout = false
        var finished = false
    }

    /// 不在 Foundation 的 EOF 读取中阻塞；最多每 50 ms 检查共享超时状态。
    /// 只有此 reader 读取和关闭自己的 handle，避免 timer 跨线程 close 造成 fd 重用竞态。
    private static func readOneShotPipe(_ handle: FileHandle, state: OneShotCommandState) -> Data {
        defer { try? handle.close() }
        var result = Data()
        while true {
            state.lock.lock()
            let shouldStop = state.finished || state.didTimeout
            state.lock.unlock()
            if shouldStop { return result }
            let chunk = readCurrentlyAvailableBytes(from: handle, maximumBytes: 64 * 1024)
            result.append(chunk.data)
            if chunk.reachedEOF { return result }
            var descriptor = pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN | POLLHUP), revents: 0)
            let ready = Darwin.poll(&descriptor, 1, 50)
            if ready < 0 && errno != EINTR { return result }
        }
    }

    /// 调用方独占自有读端（managed 路径持 readerLock；短命令由对应 reader 独占）。
    /// O_NONBLOCK 不恢复：读端不借给外部，最终由本类关闭。EOF/EAGAIN/预算耗尽立即返回。
    private static func readCurrentlyAvailableBytes(
        from handle: FileHandle,
        maximumBytes: Int = 1024 * 1024
    ) -> (data: Data, reachedEOF: Bool) {
        let descriptor = handle.fileDescriptor
        let flags = fcntl(descriptor, F_GETFL)
        guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) >= 0 else {
            return (Data(), true)
        }
        let deadline = DispatchTime.now().uptimeNanoseconds + 50_000_000
        var data = Data()
        var bytes = [UInt8](repeating: 0, count: 16 * 1024)
        while data.count < maximumBytes && DispatchTime.now().uptimeNanoseconds < deadline {
            let count = bytes.withUnsafeMutableBytes { buffer in
                Darwin.read(descriptor, buffer.baseAddress!, min(buffer.count, maximumBytes - data.count))
            }
            if count > 0 {
                data.append(contentsOf: bytes.prefix(count))
            } else if count == 0 {
                return (data, true)
            } else if errno == EINTR {
                continue
            } else {
                return (data, errno != EAGAIN && errno != EWOULDBLOCK)
            }
        }
        return (data, false)
    }

    private func attachPipeReader(pipe: Pipe, stream: SingBoxLogStream) {
        readerLock.lock()
        defer { readerLock.unlock() }
        let handle = pipe.fileHandleForReading
        handle.readabilityHandler = { [weak self] readableHandle in
            guard let self else { return }
            self.readerLock.lock()
            defer { self.readerLock.unlock() }
            guard !self.pipeReadersFinished else { return }
            let tail = Self.readCurrentlyAvailableBytes(from: readableHandle, maximumBytes: 64 * 1024)
            if tail.reachedEOF {
                readableHandle.readabilityHandler = nil
            }
            // 非阻塞读取可能只有 EAGAIN 而没有 EOF，不能因此移除可读 handler。
            // 在 readerLock 内入队，保证退出时的最终 flush 不会超越已经读出的 chunk。
            self.stateQueue.async {
                if !tail.data.isEmpty {
                    self.consume(data: tail.data, for: stream)
                }
                if tail.reachedEOF {
                    self.flushRemainingBuffer(for: stream)
                }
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
            callbackQueue.async { self.onOutput(stream, line) }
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
            callbackQueue.async { self.onOutput(stream, trimmed) }
        }
    }

    private func handleProcessTermination(_ terminatedProcess: Process) {
        readerLock.lock()
        defer { readerLock.unlock() }
        guard !pipeReadersFinished else { return }
        pipeReadersFinished = true
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil
        // 只收取现在可用的尾部数据，不等后代关闭继承的写端，也不等后代未来输出。
        // 每条管道最多读取 1 MiB / 50 ms，持续写入也不能无限占用退出 drain。
        let trailingStdout = Self.readCurrentlyAvailableBytes(from: stdoutPipe.fileHandleForReading).data
        let trailingStderr = Self.readCurrentlyAvailableBytes(from: stderrPipe.fileHandleForReading).data
        try? stdoutPipe.fileHandleForReading.close()
        try? stderrPipe.fileHandleForReading.close()

        stateQueue.async {
            guard !self.hasTerminated else { return }
            if !trailingStdout.isEmpty {
                self.consume(data: trailingStdout, for: .stdout)
            }
            self.flushRemainingBuffer(for: .stdout)
            if !trailingStderr.isEmpty {
                self.consume(data: trailingStderr, for: .stderr)
            }
            self.flushRemainingBuffer(for: .stderr)
            self.completeTermination(SingBoxProcessExit(
                exitCode: terminatedProcess.terminationStatus,
                terminationReason: terminatedProcess.terminationReason,
                wasStopRequested: self.isStopRequested
            ), notifyExit: true)
        }
    }

    /// 仅在 stateQueue 调用；退出结果、所有 waiter 与 onExit 共享一次性完成门闩。
    private func completeTermination(_ exit: SingBoxProcessExit, notifyExit: Bool) {
        guard !hasTerminated else { return }
        hasTerminated = true
        exitResult = exit
        let waiters = terminationContinuations
        terminationContinuations.removeAll()
        for continuation in waiters {
            continuation.resume(returning: exit)
        }
        if notifyExit {
            callbackQueue.async { self.onExit(exit) }
        }
        terminationGroup.leave()
    }
}
