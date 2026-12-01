import Foundation
import XCTest

final class TerminationBoundaryTests: XCTestCase {
    @MainActor
    func testQueuedStopCannotRestoreDuringTerminationAndSyncRunsOnce() async throws {
        let fixture = try TerminationFixture()
        defer { fixture.remove() }
        fixture.service.beginTermination()
        fixture.manager.state = .stopped
        await fixture.service.waitForPendingOperations()
        await Task.yield()
        XCTAssertTrue(fixture.client.restoredBatches.isEmpty)
        XCTAssertFalse(fixture.service.canEnable)
        fixture.service.restoreSynchronouslyIfNeeded()
        fixture.service.restoreSynchronouslyIfNeeded()
        XCTAssertEqual(fixture.client.restoredBatches.count, 1)
        XCTAssertEqual(fixture.client.restoredBatches.first, [TerminationFixture.original])
        XCTAssertFalse(fixture.files.storage.fileExists(at: fixture.service.snapshotFileURL))
        await fixture.service.setEnabled(true)
        XCTAssertTrue(fixture.client.appliedEndpoints.isEmpty)
    }

    @MainActor
    func testTerminationWaitsForPendingReadAndPreventsItsAsyncRestore() async throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        let suite = "SingDeckTests.TerminationGate-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try TerminationFixture.writeSnapshot(to: files.storage)
        let manager = FakeSingBoxManager(storage: files.storage)
        manager.state = .running(pid: 42, startedAt: Date(timeIntervalSince1970: 1))
        let base = FakeSystemProxyClient(services: [TerminationFixture.managed])
        let enteredRead = expectation(description: "恢复正在读取系统状态")
        let gated = GatedProxyClient(base: base, enteredRead: enteredRead)
        let service = SystemProxyService(
            manager: manager, fileStorage: files.storage, client: gated,
            userDefaults: defaults, automaticallyBootstrap: false
        )
        let restore = Task { try await service.restoreOriginalSettings() }
        await fulfillment(of: [enteredRead], timeout: 2)
        service.beginTermination()
        var fenceCompleted = false
        let fence = Task {
            await service.waitForPendingOperations()
            fenceCompleted = true
        }
        await Task.yield()
        XCTAssertFalse(fenceCompleted)
        gated.releaseRead()
        try await restore.value
        await fence.value
        XCTAssertTrue(fenceCompleted)
        XCTAssertTrue(base.restoredBatches.isEmpty)
        service.restoreSynchronouslyIfNeeded()
        XCTAssertEqual(base.restoredBatches.count, 1)
    }

    @MainActor
    func testTerminatedManagerRejectsLateStartWithoutLaunchingProcess() async throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        let suite = "SingDeckTests.LateStart-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = SingBoxManager(fileStorage: files.storage, userDefaults: defaults)
        manager.terminateSynchronouslyIfNeeded()
        do {
            try await manager.start()
            XCTFail("退出开始后不允许新建内核进程")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("退出"))
        }
        XCTAssertEqual(manager.state, .stopped)
    }

    func testCommandRunnerReturnsOutputAndExitStatus() throws {
        let runner = SystemProxyCommandRunner(timeout: 2)
        let result = try runner.runSynchronously(
            URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "printf test-output; exit 7"]
        )
        XCTAssertEqual(result.exitCode, 7)
        XCTAssertEqual(result.output, "test-output")
    }

    func testCommandRunnerDoesNotDeadlockOnLargeOutput() throws {
        let runner = SystemProxyCommandRunner(timeout: 5)
        let result = try runner.runSynchronously(
            URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "i=0; while [ $i -lt 500 ]; do printf '%01000d\\n' 0; i=$((i+1)); done"]
        )
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertGreaterThan(result.output.utf8.count, 400_000)
    }

    func testCommandRunnerTimeoutTerminatesOwnedCommand() throws {
        let runner = SystemProxyCommandRunner(timeout: 0.1)
        let began = Date()
        // exec 替换 shell，避免测试留下未受控的 sleep 后代。
        XCTAssertThrowsError(try runner.runSynchronously(
            URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "exec /bin/sleep 5"]
        )) { error in
            XCTAssertTrue(error.localizedDescription.contains("超时"))
        }
        XCTAssertLessThan(Date().timeIntervalSince(began), 3)
    }
}

@MainActor
private final class TerminationFixture {
    static let original = state(enabled: false)
    static let managed = state(enabled: true)
    let files: TemporaryTestStorage
    let manager: FakeSingBoxManager
    let client: FakeSystemProxyClient
    let service: SystemProxyService
    private let defaults: UserDefaults
    private let suite: String

    init() throws {
        files = try TemporaryTestStorage()
        suite = "SingDeckTests.Termination-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        manager = FakeSingBoxManager(storage: files.storage)
        manager.state = .running(pid: 42, startedAt: Date(timeIntervalSince1970: 1))
        client = FakeSystemProxyClient(services: [Self.managed])
        try Self.writeSnapshot(to: files.storage)
        service = SystemProxyService(
            manager: manager, fileStorage: files.storage, client: client,
            userDefaults: defaults, automaticallyBootstrap: false
        )
    }

    func remove() {
        defaults.removePersistentDomain(forName: suite)
        files.remove()
    }

    static func writeSnapshot(to storage: FileStorage) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let snapshot = SystemProxySnapshot(
            endpoint: SystemProxyEndpoint(host: "127.0.0.1", port: 20080, supportsHTTP: true, supportsSOCKS: true),
            services: [original]
        )
        try storage.writeDataAtomically(try encoder.encode(snapshot), to: storage.systemProxySnapshotURL)
    }

    private static func state(enabled: Bool) -> SystemProxyServiceState {
        let proxy = SystemProxyProtocolState(
            isEnabled: enabled, server: enabled ? "127.0.0.1" : nil,
            port: enabled ? 20080 : nil, requiresAuthentication: false
        )
        return SystemProxyServiceState(
            serviceName: "测试网络", web: proxy, secureWeb: proxy, socks: proxy,
            autoProxyURL: nil, autoProxyEnabled: false, autoDiscoveryEnabled: false
        )
    }
}

/// 只阻塞异步读取，验证终止标志在 await 之后仍阻止旧恢复任务写入。
private final class GatedProxyClient: SystemProxyClientProtocol, @unchecked Sendable {
    private let base: FakeSystemProxyClient
    private let enteredRead: XCTestExpectation
    private let lock = NSLock() // 仅保护 waitingRead；其余字段不可变。
    private var waitingRead: CheckedContinuation<Void, Never>?

    init(base: FakeSystemProxyClient, enteredRead: XCTestExpectation) {
        self.base = base
        self.enteredRead = enteredRead
    }

    func releaseRead() {
        lock.lock()
        let continuation = waitingRead
        waitingRead = nil
        lock.unlock()
        continuation?.resume()
    }

    func networkServices() async throws -> [SystemProxyNetworkService] { try await base.networkServices() }
    func readServiceState(named serviceName: String) async throws -> SystemProxyServiceState {
        await withCheckedContinuation { continuation in
            lock.lock()
            waitingRead = continuation
            lock.unlock()
            enteredRead.fulfill()
        }
        return try base.readServiceStateSynchronously(named: serviceName)
    }
    func readServiceStateSynchronously(named serviceName: String) throws -> SystemProxyServiceState {
        try base.readServiceStateSynchronously(named: serviceName)
    }
    func apply(_ endpoint: SystemProxyEndpoint, to serviceNames: [String]) async throws { try await base.apply(endpoint, to: serviceNames) }
    func restore(_ states: [SystemProxyServiceState]) async throws { try await base.restore(states) }
    func networkServicesSynchronously() throws -> [SystemProxyNetworkService] { try base.networkServicesSynchronously() }
    func restoreSynchronously(_ states: [SystemProxyServiceState]) throws { try base.restoreSynchronously(states) }
}
