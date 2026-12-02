import Foundation
import XCTest

/// SystemProxyService 的内核重启暂停机制：切换期间保持受管代理，显式停止仍恢复原始设置。
final class SystemProxyRestartGuardTests: XCTestCase {
    @MainActor
    func testUserStopStillRestoresOriginalSettings() async throws {
        let fixture = try RestartFixture()
        defer { fixture.finish() }

        await fixture.enableProxy()
        XCTAssertTrue(fixture.service.isManagedActive)
        XCTAssertTrue(fixture.files.storage.fileExists(at: fixture.service.snapshotFileURL))

        // 没有进入重启事务：内核停止即恢复原始设置（既有语义）。
        fixture.manager.state = .stopped
        let restored = await waitUntil { !fixture.client.restoredBatches.isEmpty }
        XCTAssertTrue(restored, "内核停止后应自动恢复原始设置")
        XCTAssertFalse(fixture.files.storage.fileExists(at: fixture.service.snapshotFileURL))
        XCTAssertFalse(fixture.service.isManagedActive)
        XCTAssertEqual(fixture.client.appliedEndpoints.count, 1)
        XCTAssertEqual(fixture.client.appliedEndpoints.first?.port, RestartFixture.portA)
    }

    @MainActor
    func testCoreRestartPausePreservesSnapshotAndReappliesNewEndpoint() async throws {
        let fixture = try RestartFixture()
        defer { fixture.finish() }

        await fixture.enableProxy()
        fixture.switchEffectiveConfig(toPort: RestartFixture.portB)

        // 事务开始：暂停「停止即恢复」。
        fixture.service.beginCoreRestart()
        fixture.manager.state = .stopped
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertTrue(fixture.client.restoredBatches.isEmpty, "事务期间的内核停止不应恢复原始设置")
        XCTAssertTrue(fixture.files.storage.fileExists(at: fixture.service.snapshotFileURL))

        // 回滚后旧内核恢复运行：重新应用当前生效配置的入站。
        fixture.manager.state = .running(pid: 42, startedAt: RestartFixture.startedAt)
        await fixture.service.endCoreRestartAndReapply()

        XCTAssertEqual(fixture.client.appliedEndpoints.count, 2)
        XCTAssertEqual(fixture.client.appliedEndpoints.last?.port, RestartFixture.portB)
        XCTAssertTrue(fixture.service.isManagedActive)
        XCTAssertTrue(fixture.client.restoredBatches.isEmpty)

        // 原始设置快照被保留，且受管端点更新为新的入站端口。
        let snapshot = try fixture.readSnapshotProbe()
        XCTAssertEqual(snapshot.managedPort, RestartFixture.portB)
    }

    @MainActor
    func testEndRestartWhileCoreUnavailableRestoresOriginalSettings() async throws {
        let fixture = try RestartFixture()
        defer { fixture.finish() }

        await fixture.enableProxy()
        fixture.service.beginCoreRestart()
        fixture.manager.state = .stopped

        // 回滚失败、内核未恢复：结束时按「内核已停止」语义恢复原始设置。
        await fixture.service.endCoreRestartAndReapply()
        let restored = await waitUntil { !fixture.client.restoredBatches.isEmpty }
        XCTAssertTrue(restored, "内核未恢复运行时应恢复原始设置")
        XCTAssertFalse(fixture.files.storage.fileExists(at: fixture.service.snapshotFileURL))
        XCTAssertFalse(fixture.service.isManagedActive)
    }

    @MainActor
    func testFailedReapplyFallsBackToOriginalSettings() async throws {
        let fixture = try RestartFixture()
        defer { fixture.finish() }

        await fixture.enableProxy()
        fixture.switchEffectiveConfig(toPort: RestartFixture.portB)
        fixture.client.applyShouldFail = true

        fixture.service.beginCoreRestart()
        fixture.manager.state = .stopped
        fixture.manager.state = .running(pid: 42, startedAt: RestartFixture.startedAt)
        await fixture.service.endCoreRestartAndReapply()

        // 重新应用失败：不能假装代理仍在，必须恢复原始设置并暴露错误。
        XCTAssertEqual(fixture.client.appliedEndpoints.count, 1)
        let restored = await waitUntil { !fixture.client.restoredBatches.isEmpty }
        XCTAssertTrue(restored)
        XCTAssertFalse(fixture.files.storage.fileExists(at: fixture.service.snapshotFileURL))
        XCTAssertFalse(fixture.service.isManagedActive)
        XCTAssertNotNil(fixture.service.errorMessage)
    }

    @MainActor
    func testStatusRefreshIsCachedCoalescedAndCanBeForced() async throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        let suite = "SingDeckTests.SystemProxyCache-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = FakeSingBoxManager(storage: files.storage)
        let client = FakeSystemProxyClient(services: [
            RestartFixture.state("以太网")
        ])
        let service = SystemProxyService(
            manager: manager,
            fileStorage: files.storage,
            client: client,
            userDefaults: defaults,
            automaticallyBootstrap: false
        )

        async let first: Void = service.refreshStatusIfNeeded()
        async let second: Void = service.refreshStatusIfNeeded()
        _ = await (first, second)
        XCTAssertEqual(client.networkServicesCalls, 1)

        await service.refreshStatusIfNeeded()
        XCTAssertEqual(client.networkServicesCalls, 1)

        await service.refreshStatusIfNeeded(force: true)
        XCTAssertEqual(client.networkServicesCalls, 2)
    }
}

@MainActor
private final class RestartFixture {
    static let startedAt = Date(timeIntervalSince1970: 1_700_000_000)
    static let portA = 20_080
    static let portB = 20_081

    struct SnapshotProbe: Decodable {
        let managedHost: String
        let managedPort: Int
    }

    let files: TemporaryTestStorage
    let manager: FakeSingBoxManager
    let client: FakeSystemProxyClient
    let service: SystemProxyService
    private let defaultsSuiteName = "SingDeckTests.SystemProxyRestart-\(UUID().uuidString)"
    private let defaults: UserDefaults
    private let configURL: URL

    init() throws {
        files = try TemporaryTestStorage()
        let storage = files.storage
        manager = FakeSingBoxManager(storage: storage)
        configURL = storage.defaultActiveConfigURL
        try storage.writeDataAtomically(
            Self.configData(port: Self.portA),
            to: configURL
        )
        manager.state = .stopped
        manager.activeConfigURL = configURL
        manager.effectiveConfigURL = configURL

        defaults = UserDefaults(suiteName: defaultsSuiteName) ?? .standard
        client = FakeSystemProxyClient(services: [
            Self.state("以太网"),
            Self.state("Wi-Fi")
        ])
        service = SystemProxyService(
            manager: manager,
            fileStorage: storage,
            client: client,
            userDefaults: defaults
        )
        manager.state = .running(pid: 42, startedAt: Self.startedAt)
    }

    func finish() {
        defaults.removePersistentDomain(forName: defaultsSuiteName)
        files.remove()
    }

    func enableProxy() async {
        await service.setEnabled(true)
        if let error = service.errorMessage {
            XCTFail("启用系统代理失败：\(error)")
        }
    }

    func switchEffectiveConfig(toPort port: Int) {
        let url = files.storage.rootDirectoryURL
            .appendingPathComponent("config-\(port).json")
        try! files.storage.writeDataAtomically(
            RestartFixture.configData(port: port),
            to: url
        )
        manager.setActiveConfigURL(url)
    }

    func readSnapshotProbe() throws -> SnapshotProbe {
        let data = try files.storage.readData(at: service.snapshotFileURL)
        return try JSONDecoder().decode(SnapshotProbe.self, from: data)
    }

    static func configData(port: Int) -> Data {
        Data(
            """
            {"inbounds":[{"type":"mixed","tag":"mixed-in","listen":"127.0.0.1","listen_port":\(port)}]}
            """.utf8
        )
    }

    static func state(_ name: String) -> SystemProxyServiceState {
        SystemProxyServiceState(
            serviceName: name,
            web: SystemProxyProtocolState(
                isEnabled: false,
                server: nil,
                port: nil,
                requiresAuthentication: false
            ),
            secureWeb: SystemProxyProtocolState(
                isEnabled: false,
                server: nil,
                port: nil,
                requiresAuthentication: false
            ),
            socks: SystemProxyProtocolState(
                isEnabled: false,
                server: nil,
                port: nil,
                requiresAuthentication: false
            ),
            autoProxyURL: nil,
            autoProxyEnabled: false,
            autoDiscoveryEnabled: false
        )
    }
}
