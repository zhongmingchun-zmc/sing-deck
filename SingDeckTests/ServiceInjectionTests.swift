import Combine
import Foundation
import XCTest

final class ServiceInjectionTests: XCTestCase {
    @MainActor
    func testProxyReadsManagerAndForwardsInvalidations() throws {
        let fixture = try TemporaryTestStorage()
        defer { fixture.remove() }
        let manager = FakeSingBoxManager(storage: fixture.storage)
        let service = ProxyService(manager: manager)
        var invalidations = 0
        var states: [SingBoxProcessState] = []
        var configURLs: [URL] = []
        var cancellables = Set<AnyCancellable>()
        service.objectWillChange.sink { invalidations += 1 }.store(in: &cancellables)
        service.statePublisher.sink { states.append($0) }.store(in: &cancellables)
        service.effectiveConfigURLPublisher.sink { configURLs.append($0) }.store(in: &cancellables)

        let running = SingBoxProcessState.running(pid: 42, startedAt: Date(timeIntervalSince1970: 1))
        manager.state = running
        XCTAssertEqual(service.processState, running)
        XCTAssertEqual(states, [.stopped, running])

        let url = fixture.storage.configsDirectoryURL.appendingPathComponent("other.json")
        manager.setActiveConfigURL(url)
        XCTAssertEqual(service.activeConfigURL, url)
        XCTAssertEqual(service.effectiveConfigURL, url)
        XCTAssertEqual(configURLs.last, url)
        XCTAssertGreaterThan(invalidations, 0)
        XCTAssertEqual(service.binaryInfo, manager.binaryInfo)
        XCTAssertEqual(service.logs, manager.logs)
        XCTAssertEqual(service.appSupportDirectoryURL, fixture.storage.rootDirectoryURL)
    }

    @MainActor
    func testProxyDelegatesLifecycleAndValidation() async throws {
        let fixture = try TemporaryTestStorage()
        defer { fixture.remove() }
        let manager = FakeSingBoxManager(storage: fixture.storage)
        let service = ProxyService(manager: manager)
        var states: [SingBoxProcessState] = []
        let subscription = service.statePublisher.sink { states.append($0) }
        defer { subscription.cancel() }

        await service.refreshCoreInfo()
        let result = try await service.validateCurrentConfiguration()
        try await service.startCore()
        try await service.stopCore()
        service.clearLogs()
        service.resetActiveConfigURLToDefault()
        service.terminateCoreSynchronouslyIfNeeded()

        XCTAssertEqual(manager.refreshCount, 1)
        XCTAssertEqual(manager.startCount, 1)
        XCTAssertEqual(manager.stopCount, 1)
        XCTAssertEqual(manager.terminateCount, 1)
        XCTAssertEqual(manager.validatedURLs.count, 1)
        XCTAssertNil(manager.validatedURLs[0])
        XCTAssertEqual(service.lastCheckResult, nil)
        XCTAssertTrue(result.isValid)
        XCTAssertEqual(service.activeConfigURL, manager.defaultConfigURL)
        XCTAssertEqual(Array(states.prefix(5)), [
            .stopped, .starting,
            .running(pid: 42, startedAt: Date(timeIntervalSince1970: 1)),
            .stopping, .stopped
        ])
    }

    @MainActor
    func testProxyPropagatesStartFailure() async throws {
        let fixture = try TemporaryTestStorage()
        defer { fixture.remove() }
        let manager = FakeSingBoxManager(storage: fixture.storage)
        manager.startError = .launchFailed("测试失败")
        let service = ProxyService(manager: manager)
        do {
            try await service.startCore()
            XCTFail("启动失败必须传递给调用方")
        } catch {
            XCTAssertEqual(error.localizedDescription, manager.startError?.localizedDescription)
        }
        XCTAssertEqual(manager.startCount, 1)
        XCTAssertEqual(service.processState, manager.state)
        XCTAssertFalse(service.processState.isRunning)
    }

    @MainActor
    func testClashFactoryAndHTTPActionsUseInjectedClient() async throws {
        let fixture = try TemporaryTestStorage()
        defer { fixture.remove() }
        let manager = FakeSingBoxManager(storage: fixture.storage)
        try fixture.storage.writeDataAtomically(Data(#"{"experimental":{"clash_api":{"external_controller":"127.0.0.1:65534","secret":"test-only"}}}"#.utf8), to: manager.activeConfigURL)
        let client = FakeClashAPIClient()
        var configurations: [ClashAPIConfiguration] = []
        let service = ClashAPIService(
            manager: manager,
            fileStorage: fixture.storage,
            clientFactory: { configuration in
                configurations.append(configuration)
                return client
            }
        )
        let handshakeFailed = expectation(description: "fake 认证失败阻止 WebSocket 启动")
        let subscription = service.$status.sink { status in
            if case .failed = status {
                handshakeFailed.fulfill()
            }
        }
        manager.state = .running(pid: 42, startedAt: Date(timeIntervalSince1970: 1))
        await fulfillment(of: [handshakeFailed], timeout: 3)
        subscription.cancel()

        XCTAssertEqual(configurations, [ClashAPIConfiguration(host: "127.0.0.1", port: 65534, secret: "test-only")])
        let versionFetchCount = await client.versionFetchCount
        XCTAssertEqual(versionFetchCount, 1)
        XCTAssertEqual(service.lastErrorMessage, ClashAPIError.unauthorized.localizedDescription)

        try await service.refreshProxies()
        XCTAssertEqual(service.proxies.map(\.name), ["测试组", "测试节点"])
        let updated = try await service.selectProxy(group: "测试组", member: "测试节点")
        XCTAssertEqual(updated.first?.now, "测试节点")
        let selectedMembers = await client.selectedMembers
        XCTAssertEqual(selectedMembers["测试组"], "测试节点")
        let config = try await service.updateMode("global")
        XCTAssertEqual(config.mode, "global")
        XCTAssertEqual(service.runtimeConfig, config)
        let delay = try await service.measureDelay(proxyName: "测试节点")
        XCTAssertEqual(delay, 123)
        XCTAssertEqual(service.delayResults["测试节点"], 123)
        let proxyFetchCountBeforeGroupDelay = await client.proxyFetchCount
        let groupDelays = try await service.measureGroupDelay(
            groupName: "测试组",
            memberNames: ["测试节点"]
        )
        XCTAssertEqual(groupDelays["测试节点"], 123)
        XCTAssertEqual(service.delayResults["测试节点"], 123)
        let proxyFetchCountAfterGroupDelay = await client.proxyFetchCount
        XCTAssertEqual(
            proxyFetchCountAfterGroupDelay,
            proxyFetchCountBeforeGroupDelay + 1
        )
        let groupDelayRequests = await client.groupDelayRequests
        XCTAssertEqual(groupDelayRequests.first?.0, "测试组")
        XCTAssertEqual(groupDelayRequests.first?.1, 1_000)

        await client.setDelayShouldFail(true)
        do {
            _ = try await service.measureDelay(proxyName: "测试节点")
            XCTFail("延迟测试失败必须传递给调用方")
        } catch {
            XCTAssertEqual(error.localizedDescription, ClashAPIError.unauthorized.localizedDescription)
        }
        XCTAssertNil(service.delayResults["测试节点"])
        XCTAssertTrue(service.failedDelayProxies.contains("测试节点"))
        try await service.refreshConnections()
        XCTAssertEqual(service.totals.uploadTotal, 10)
        XCTAssertEqual(service.totals.downloadTotal, 20)
        try await service.closeConnection(id: "test-connection")
        try await service.closeAllConnections()
        let closedIDs = await client.closedConnectionIDs
        let closeAllCount = await client.closeAllCount
        XCTAssertEqual(closedIDs, ["test-connection"])
        XCTAssertEqual(closeAllCount, 1)

        manager.state = .stopped
        XCTAssertEqual(service.status, .idle)
        XCTAssertTrue(service.proxies.isEmpty)
        XCTAssertTrue(service.delayResults.isEmpty)
        do {
            try await service.refreshProxies()
            XCTFail("停止后应清除客户端")
        } catch {
            XCTAssertEqual(error.localizedDescription, ClashAPIError.notConnected.localizedDescription)
        }
    }

    @MainActor
    func testProfileServiceValidationUsesInjectedManager() async throws {
        let fixture = try TemporaryTestStorage()
        defer { fixture.remove() }
        let manager = FakeSingBoxManager(storage: fixture.storage)
        let service = ProfileService(fileStorage: fixture.storage, singBoxManager: manager)
        let sourceURL = fixture.storage.rootDirectoryURL.appendingPathComponent("source.json")
        let sourceData = Data(#"{"outbounds":[{"type":"direct","tag":"direct"}]}"#.utf8)
        try fixture.storage.writeDataAtomically(sourceData, to: sourceURL)
        let profile = try await service.importProfile(from: sourceURL, customName: "测试配置")
        let result = try await service.validateProfile(profile)
        XCTAssertTrue(result.isValid)
        XCTAssertTrue(manager.validatedURLs.contains { $0 == sourceURL })
        XCTAssertTrue(manager.validatedURLs.contains { $0 == service.profileFileURL(for: profile) })
        XCTAssertEqual(try fixture.storage.readData(at: sourceURL), sourceData)
        XCTAssertEqual(service.profiles.count, 1)
    }
}
