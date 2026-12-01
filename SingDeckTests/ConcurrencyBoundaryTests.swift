import Darwin
import Foundation
import XCTest

/// 只覆盖离线并发边界：不运行真实内核、不 resume WebSocket、不接触标准 UserDefaults。
final class ConcurrencyBoundaryTests: XCTestCase {
    func testDNSStoreConcurrentReadsAndWritesKeepWholeSnapshots() async throws {
        let suiteName = "SingDeck.ConcurrencyBoundaryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = DNSOverrideSettingsStore(userDefaults: defaults)
        let otherStore = DNSOverrideSettingsStore(userDefaults: defaults)
        let original = DNSOverrideSettings.defaults
        var alternate = original
        alternate.enabled = !original.enabled
        alternate.defaultServer.address = "9.9.9.9"
        let second = alternate
        try store.save(original)

        let observations = await withTaskGroup(of: Bool.self, returning: [Bool].self) { group in
            for index in 0..<128 {
                group.addTask {
                    do {
                        // 两个 store 共享同一 defaults，检验的是 Foundation 单键快照而非某实例的锁。
                        try store.save(index.isMultiple(of: 2) ? original : second)
                        let loaded = try otherStore.load()
                        return loaded == original || loaded == second
                    } catch {
                        return false
                    }
                }
            }
            var results: [Bool] = []
            for await observation in group { results.append(observation) }
            return results
        }
        XCTAssertEqual(observations.count, 128)
        XCTAssertTrue(observations.allSatisfy { $0 })
        try otherStore.save(second)
        XCTAssertEqual(try store.load(), second)
    }

    func testConcurrentStopsBeforeLaunchCompleteWithoutWaitingForExitCallback() async {
        let process = makeUnlaunchableProcess()
        let exits = await withTaskGroup(of: SingBoxProcessExit.self, returning: [SingBoxProcessExit].self) { group in
            for _ in 0..<32 {
                group.addTask {
                    _ = process.isRunning
                    _ = process.processIdentifier
                    return await process.stop(gracefulTimeout: 0)
                }
                group.addTask {
                    process.stopSynchronouslyForAppTermination(gracefulTimeout: 0)
                    return await process.stop(gracefulTimeout: 0)
                }
            }
            var results: [SingBoxProcessExit] = []
            for await exit in group { results.append(exit) }
            return results
        }
        XCTAssertEqual(exits.count, 64)
        XCTAssertTrue(exits.allSatisfy {
            $0 == SingBoxProcessExit(exitCode: 0, terminationReason: .exit, wasStopRequested: true)
        })
        XCTAssertFalse(process.isRunning)
        XCTAssertEqual(process.processIdentifier, 0)
        XCTAssertThrowsError(try process.launch())
    }

    func testFailedLaunchHasStableTerminalResultAndCannotRelaunch() async {
        // 随机不存在的可执行文件：Process.run 只失败，不会实际启动任何子进程。
        let process = makeUnlaunchableProcess()
        XCTAssertThrowsError(try process.launch())
        XCTAssertThrowsError(try process.launch())
        let first = await process.stop(gracefulTimeout: 0)
        let second = await process.stop(gracefulTimeout: 0)
        XCTAssertEqual(first.exitCode, -1)
        XCTAssertEqual(first, second)
        XCTAssertFalse(process.isRunning)
        XCTAssertEqual(process.processIdentifier, 0)
    }

    func testStaleWebSocketDelegatesAndConcurrentCancellationAreIgnoredOffline() async {
        let pair = AsyncStream<ClashAPIStreamEvent>.makeStream()
        let connection = ClashAPIWebSocketConnection(
            path: "/traffic",
            configuration: ClashAPIConfiguration(host: "127.0.0.1", port: 9090, secret: ""),
            continuation: pair.continuation
        )
        pair.continuation.onTermination = { _ in connection.cancel() }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let staleTask = session.webSocketTask(with: URL(string: "ws://127.0.0.1:9090/traffic")!)
        // task 从未 resume；模拟旧 delegate 的回调必须不产生 connected/disconnected 或启动重连。
        connection.urlSession(session, webSocketTask: staleTask, didOpenWithProtocol: nil)
        connection.urlSession(session, webSocketTask: staleTask, didCloseWith: .normalClosure, reason: nil)
        connection.urlSession(session, task: staleTask, didCompleteWithError: nil)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<32 { group.addTask { connection.cancel() } }
        }
        connection.start() // cancel 后的 start 必须不创建或 resume 网络任务。
        connection.urlSession(session, webSocketTask: staleTask, didOpenWithProtocol: nil)
        var events: [ClashAPIStreamEvent] = []
        for await event in pair.stream { events.append(event) }
        XCTAssertTrue(events.isEmpty)
    }

    func testManagedExitPreservesAvailableTailWithoutWaitingForDescendantEOF() async throws {
        let pidFile = FileManager.default.temporaryDirectory.appendingPathComponent("SingDeck-child-\(UUID().uuidString)")
        defer { cleanUpTestChild(pidFile: pidFile) }
        let ready = expectation(description: "shell emitted initial output")
        let output = OutputRecorder()
        let process = SingBoxProcess(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", inheritedPipeScript, "SingDeck-test", pidFile.path],
            workingDirectoryURL: FileManager.default.temporaryDirectory,
            onOutput: { _, line in
                output.append(line)
                if line == "ready" { ready.fulfill() }
            },
            onExit: { _ in }
        )
        try process.launch()
        await fulfillment(of: [ready], timeout: 2)
        let started = DispatchTime.now().uptimeNanoseconds
        _ = await process.stop(gracefulTimeout: 0.1)
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000_000
        XCTAssertLessThan(elapsed, 2, "退出不能等待测试后代的 5 秒 sleep / pipe EOF")
        XCTAssertEqual(output.snapshot, ["ready", "trailing-bytes"])
        // 重复同步停止也必须完成 callback fence，不能在关闭日志后继续收到尾部输出。
        process.stopSynchronouslyForAppTermination(gracefulTimeout: 0)
        XCTAssertEqual(output.snapshot, ["ready", "trailing-bytes"])
    }

    func testOneShotTimeoutAlsoReleasesReadersWhenDescendantKeepsPipeOpen() async {
        let pidFile = FileManager.default.temporaryDirectory.appendingPathComponent("SingDeck-child-\(UUID().uuidString)")
        defer { cleanUpTestChild(pidFile: pidFile) }
        let started = DispatchTime.now().uptimeNanoseconds
        do {
            _ = try await SingBoxProcess.runOneShot(
                executableURL: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", inheritedPipeScript, "SingDeck-test", pidFile.path],
                workingDirectoryURL: FileManager.default.temporaryDirectory,
                timeout: 0.3
            )
            XCTFail("继承写端导致 reader 未完成时应触发短命令超时")
        } catch let error as SingBoxError {
            if case .processTimedOut = error {
                // 预期：主 shell 已退出，超时负责释放自有 reader，而不是终止后代。
            } else {
                XCTFail("Unexpected error: \(error)")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000_000
        XCTAssertLessThan(elapsed, 2)
    }

    // 只启动测试自有 sleep，不执行内核或联网；PID 通过独立临时文件传递，测试退出时清理。
    private var inheritedPipeScript: String {
        "sleep 5 & child=$!; printf '%s' \"$child\" > \"$1\"; printf 'ready\\ntrailing-bytes'; exit 0"
    }

    private func cleanUpTestChild(pidFile: URL) {
        if let text = try? String(contentsOf: pidFile, encoding: .utf8), let pid = Int32(text), pid > 0 {
            Darwin.kill(pid, SIGTERM)
        }
        try? FileManager.default.removeItem(at: pidFile)
    }

    private final class OutputRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func append(_ line: String) {
            lock.lock()
            lines.append(line)
            lock.unlock()
        }
        var snapshot: [String] {
            lock.lock()
            defer { lock.unlock() }
            return lines
        }
    }

    private func makeUnlaunchableProcess() -> SingBoxProcess {
        SingBoxProcess(
            executableURL: URL(fileURLWithPath: "/nonexistent-sing-deck-test-\(UUID().uuidString)"),
            arguments: [],
            workingDirectoryURL: FileManager.default.temporaryDirectory,
            onOutput: { _, _ in },
            onExit: { _ in }
        )
    }
}
