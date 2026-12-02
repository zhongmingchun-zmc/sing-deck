import Foundation
import XCTest

final class BootstrapLifecycleTests: XCTestCase {
    @MainActor
    func testStartBootstrapSetsBootstrapModeAndRunningState() async throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        let manager = FakeSingBoxManager(storage: files.storage)

        try await manager.startBootstrap()

        XCTAssertTrue(manager.isBootstrapMode)
        XCTAssertTrue(manager.state.isRunning)
        XCTAssertEqual(manager.effectiveConfigURL, files.storage.bootstrapConfigURL)
        XCTAssertNil(manager.runtimeConfigURL)
    }

    @MainActor
    func testClashAPIIsIdleWithoutClientInBootstrapMode() async throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        let manager = FakeSingBoxManager(storage: files.storage)
        var clientFactoryCalls = 0
        let service = ClashAPIService(
            manager: manager,
            fileStorage: files.storage,
            clientFactory: { _ in
                clientFactoryCalls += 1
                return FakeClashAPIClient()
            }
        )

        try await manager.startBootstrap()

        XCTAssertEqual(clientFactoryCalls, 0)
        XCTAssertEqual(service.status, .idle)
        XCTAssertNil(service.lastErrorMessage)
    }

    @MainActor
    func testSystemProxyCannotEnableInBootstrapMode() async throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        let manager = FakeSingBoxManager(storage: files.storage)
        let client = FakeSystemProxyClient(services: [])
        let service = SystemProxyService(
            manager: manager,
            fileStorage: files.storage,
            client: client,
            automaticallyBootstrap: false
        )

        try await manager.startBootstrap()

        XCTAssertFalse(service.canEnable)
    }

    @MainActor
    func testRuntimeCatalogUsesRuntimeServiceInBootstrapMode() async throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        let manager = FakeSingBoxManager(storage: files.storage)
        try files.storage.writeDataAtomically(
            Data(
                #"{"outbounds":[{"type":"selector","tag":"group","outbounds":["node"]},{"type":"direct","tag":"node"}]}"#.utf8
            ),
            to: files.storage.defaultActiveConfigURL
        )
        try FileManager.default.copyItem(
            at: URL(fileURLWithPath: "/usr/bin/true"),
            to: files.storage.singBoxExecutableURL
        )
        let profileService = ProfileService(
            fileStorage: files.storage,
            singBoxManager: manager
        )
        let overridesService = OverridesService(fileStorage: files.storage)
        let provider: DNSOverrideSettingsProvider = { .defaults }
        let resolver = RuntimeConfigurationResolver(
            fileStorage: files.storage,
            profileService: profileService,
            overridesService: overridesService,
            runtimeConfigurationService: RuntimeConfigurationService(
                fileStorage: files.storage,
                dnsSettingsProvider: provider
            )
        )
        let loader = RuntimeCatalogLoader(
            proxyService: ProxyService(manager: manager),
            profileService: profileService,
            overridesService: overridesService,
            runtimeConfigurationResolver: resolver,
            dnsSettingsProvider: provider,
            geoManifestURL: files.storage.geoManifestURL
        )

        try await manager.startBootstrap()

        let catalog = try await loader.catalog()
        XCTAssertEqual(catalog.groups.map(\.name), ["group"])
        XCTAssertEqual(catalog.nodes.map(\.name), ["node"])
    }

    @MainActor
    func testCoreStatusRemainsStoppedDuringBootstrap() async throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        let manager = FakeSingBoxManager(storage: files.storage)
        try await manager.startBootstrap()
        let proxyService = ProxyService(manager: manager)
        let clashAPIService = ClashAPIService(
            manager: manager,
            fileStorage: files.storage,
            clientFactory: { _ in FakeClashAPIClient() }
        )
        let status = CoreStatusModel(
            proxyService: proxyService,
            clashAPIService: clashAPIService
        )

        XCTAssertEqual(status.statusProcessState, .stopped)
        XCTAssertEqual(status.statusLabel, "已停止")
        XCTAssertEqual(status.coreHeadline, "内核已停止")
        XCTAssertEqual(status.statusDetail, "内核未运行")
        XCTAssertNil(status.coreStartedAt)
    }

    @MainActor
    func testDeleteActiveProfileIsAllowedInBootstrapMode() async throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        let manager = FakeSingBoxManager(storage: files.storage)
        let service = ProfileService(
            fileStorage: files.storage,
            singBoxManager: manager
        )
        let sourceURL = files.storage.rootDirectoryURL
            .appendingPathComponent("source.json")
        try files.storage.writeDataAtomically(
            Data(#"{"outbounds":[{"type":"direct","tag":"direct"}]}"#.utf8),
            to: sourceURL
        )
        let profile = try await service.importProfile(
            from: sourceURL,
            customName: "当前配置"
        )
        _ = try await service.switchProfile(profile)

        try await manager.startBootstrap()
        XCTAssertNoThrow(try service.deleteProfile(profile))
        XCTAssertNil(service.activeProfileID)
    }

    @MainActor
    func testSwitchProfileFromBootstrapStartsNormalConfiguration() async throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        let manager = FakeSingBoxManager(storage: files.storage)
        let service = ProfileService(
            fileStorage: files.storage,
            singBoxManager: manager
        )
        let firstURL = files.storage.rootDirectoryURL
            .appendingPathComponent("first.json")
        let secondURL = files.storage.rootDirectoryURL
            .appendingPathComponent("second.json")
        try files.storage.writeDataAtomically(
            Data(#"{"outbounds":[{"type":"direct","tag":"first"}]}"#.utf8),
            to: firstURL
        )
        try files.storage.writeDataAtomically(
            Data(#"{"outbounds":[{"type":"direct","tag":"second"}]}"#.utf8),
            to: secondURL
        )
        let first = try await service.importProfile(from: firstURL, customName: "第一份")
        let second = try await service.importProfile(from: secondURL, customName: "第二份")
        _ = try await service.switchProfile(first)
        try await manager.startBootstrap()

        let result = try await service.switchProfile(second)

        guard case .switchedWithRestart = result else {
            return XCTFail("引导内核下切换配置应停止并重启内核")
        }
        XCTAssertFalse(manager.isBootstrapMode)
        XCTAssertTrue(manager.state.isRunning)
        XCTAssertEqual(service.activeProfileID, second.id)
        XCTAssertEqual(manager.stopCount, 1)
        XCTAssertEqual(manager.startCount, 2)
    }

    @MainActor
    func testApplyConfigurationFailureFallsBackToBootstrap() async throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        let manager = FakeSingBoxManager(storage: files.storage)
        let service = ProxyService(manager: manager)
        try await manager.startBootstrap()
        manager.startError = .launchFailed("模拟正常配置启动失败")

        do {
            try await service.restartWithActiveRuntimeConfiguration()
            XCTFail("正常配置启动失败必须传递给调用方")
        } catch {
            XCTAssertEqual(
                error.localizedDescription,
                manager.startError?.localizedDescription
            )
        }

        XCTAssertTrue(manager.isBootstrapMode)
        XCTAssertTrue(manager.state.isRunning)
    }

    @MainActor
    func testStoppingRuntimeConfigurationRestartsBootstrapConfiguration() async throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        let manager = FakeSingBoxManager(storage: files.storage)
        let service = ProxyService(manager: manager)
        try await manager.start()

        try await service.restartWithBootstrapConfiguration()

        XCTAssertTrue(manager.isBootstrapMode)
        XCTAssertTrue(manager.state.isRunning)
        XCTAssertEqual(manager.stopCount, 1)
        XCTAssertEqual(manager.startCount, 2)
    }

    @MainActor
    func testRestartWithCurrentConfigurationKeepsBootstrapMode() async throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        let manager = FakeSingBoxManager(storage: files.storage)
        let service = ProxyService(manager: manager)
        try await manager.startBootstrap()

        try await service.restartWithCurrentConfiguration()

        XCTAssertTrue(manager.isBootstrapMode)
        XCTAssertTrue(manager.state.isRunning)
        XCTAssertEqual(manager.stopCount, 1)
        XCTAssertEqual(manager.startCount, 2)
    }

    @MainActor
    func testRestartWithCurrentConfigurationKeepsRuntimeMode() async throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        let manager = FakeSingBoxManager(storage: files.storage)
        let service = ProxyService(manager: manager)
        try await manager.start()

        try await service.restartWithCurrentConfiguration()

        XCTAssertFalse(manager.isBootstrapMode)
        XCTAssertTrue(manager.state.isRunning)
        XCTAssertEqual(manager.stopCount, 1)
        XCTAssertEqual(manager.startCount, 2)
    }

    @MainActor
    func testBootstrapToNormalConfigurationAppliesDesiredSystemProxy() async throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        let suite = "SingDeckTests.SystemProxyBootstrap-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "SingDeck.SystemProxy.DesiredEnabled")

        let manager = FakeSingBoxManager(storage: files.storage)
        try files.storage.writeDataAtomically(
            Data(
                #"{"inbounds":[{"type":"mixed","tag":"mixed-in","listen":"127.0.0.1","listen_port":20080}]}"#.utf8
            ),
            to: files.storage.defaultActiveConfigURL
        )
        let client = FakeSystemProxyClient(services: [
            Self.disabledProxyState("Wi-Fi")
        ])
        let service = SystemProxyService(
            manager: manager,
            fileStorage: files.storage,
            client: client,
            userDefaults: defaults,
            automaticallyBootstrap: false
        )
        try await manager.startBootstrap()

        service.beginCoreRestart()
        manager.state = .stopped
        manager.isBootstrapMode = false
        manager.effectiveConfigURL = files.storage.defaultActiveConfigURL
        manager.state = .running(pid: 42, startedAt: Date(timeIntervalSince1970: 1))
        await service.endCoreRestartAndReapply()

        XCTAssertTrue(service.desiredEnabled)
        XCTAssertTrue(service.isManagedActive)
        XCTAssertEqual(client.appliedEndpoints.first?.port, 20_080)
    }

    private static func disabledProxyState(
        _ serviceName: String
    ) -> SystemProxyServiceState {
        SystemProxyServiceState(
            serviceName: serviceName,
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
