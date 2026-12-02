import Combine
import Foundation
import XCTest

final class DashboardModelsTests: XCTestCase {
    @MainActor
    func testDashboardLogsStartOnDemandAndCoalesceUpdates() async throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        let manager = FakeSingBoxManager(storage: files.storage)
        let proxyService = ProxyService(manager: manager)
        let clipboard = RecordingClipboardWriter()
        let model = DashboardLogsModel(
            proxyService: proxyService,
            clipboard: clipboard
        )

        model.start()
        manager.emitLog(
            SingBoxLogEntry(stream: .stdout, message: "INFO first")
        )
        manager.emitLog(
            SingBoxLogEntry(stream: .stderr, message: "ERROR second")
        )
        try await Task.sleep(nanoseconds: 350_000_000)
        XCTAssertEqual(
            model.entries.map(\.message),
            ["INFO first", "ERROR second"]
        )

        model.stop()
        manager.emitLog(
            SingBoxLogEntry(stream: .stdout, message: "INFO hidden")
        )
        try await Task.sleep(nanoseconds: 350_000_000)
        XCTAssertEqual(
            model.entries.map(\.message),
            ["INFO first", "ERROR second"]
        )

        model.start()
        XCTAssertEqual(
            model.entries.map(\.message),
            ["INFO first", "ERROR second", "INFO hidden"]
        )
        model.copyToPasteboard()
        XCTAssertTrue(clipboard.value.contains("[INFO] INFO first"))
        XCTAssertTrue(clipboard.value.contains("[ERROR] ERROR second"))

        model.clear()
        XCTAssertTrue(model.entries.isEmpty)
        XCTAssertTrue(manager.logs.isEmpty)
    }

    @MainActor
    func testTrafficIgnoresStoppedStateAndKeepsNewestSamplesAndPeaks() throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        let manager = FakeSingBoxManager(storage: files.storage)
        let api = ClashAPIService(manager: manager, fileStorage: files.storage, clientFactory: { _ in FakeClashAPIClient() })
        let model = DashboardTrafficSampler(proxyService: ProxyService(manager: manager), clashAPIService: api, maximumSampleCount: 3)
        model.recordTraffic(TrafficSnapshot(uploadBytesPerSecond: 100, downloadBytesPerSecond: 200))
        XCTAssertTrue(model.trafficSamples.isEmpty)
        manager.state = .running(pid: 42, startedAt: Date(timeIntervalSince1970: 1))
        let values: [(Int64, Int64)] = [(10, 20), (50, 100), (5, 40), (30, 10)]
        for (index, value) in values.enumerated() {
            model.recordTraffic(TrafficSnapshot(
                uploadBytesPerSecond: value.0, downloadBytesPerSecond: value.1,
                receivedAt: Date(timeIntervalSince1970: Double(index))
            ))
        }
        XCTAssertEqual(model.trafficSamples.map(\.uploadBytesPerSecond), [50, 5, 30])
        XCTAssertEqual(model.trafficSamples.map(\.receivedAt), [1, 2, 3].map { Date(timeIntervalSince1970: Double($0)) })
        XCTAssertEqual(model.peakUploadBytesPerSecond, 50)
        XCTAssertEqual(model.peakDownloadBytesPerSecond, 100)
        XCTAssertEqual(model.peakUploadRateText, Int64(50).formattedRate())
        XCTAssertEqual(model.traffic, api.traffic)
        XCTAssertEqual(model.totals, api.totals)
        manager.state = .stopped
    }

    @MainActor
    func testTrafficTransitionsKeepHistoryUntilTerminalState() throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        let manager = FakeSingBoxManager(storage: files.storage)
        let api = ClashAPIService(manager: manager, fileStorage: files.storage, clientFactory: { _ in FakeClashAPIClient() })
        let model = DashboardTrafficSampler(proxyService: ProxyService(manager: manager), clashAPIService: api)
        manager.state = .running(pid: 42, startedAt: Date(timeIntervalSince1970: 1))
        model.recordTraffic(TrafficSnapshot(uploadBytesPerSecond: 10, downloadBytesPerSecond: 20))
        manager.state = .stopping
        // API 关闭流时也会发布零速率，不能假定样本数量保持不变。
        XCTAssertFalse(model.trafficSamples.isEmpty)
        XCTAssertEqual(model.peakUploadBytesPerSecond, 10)
        manager.state = .stopped
        XCTAssertTrue(model.trafficSamples.isEmpty)
        XCTAssertEqual(model.peakUploadBytesPerSecond, 0)
        XCTAssertEqual(model.peakDownloadBytesPerSecond, 0)
        manager.state = .running(pid: 42, startedAt: Date(timeIntervalSince1970: 1))
        model.recordTraffic(TrafficSnapshot(uploadBytesPerSecond: 1, downloadBytesPerSecond: 2))
        manager.state = .unexpectedExit(exitCode: 1, reason: "测试退出")
        XCTAssertTrue(model.trafficSamples.isEmpty)
        XCTAssertEqual(model.peakDownloadBytesPerSecond, 0)
    }

    @MainActor
    func testMemoryUsesPublishedNewPIDAndPreservesFormatting() throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        let manager = FakeSingBoxManager(storage: files.storage)
        var pids: [Int32?] = []
        let sample = ProcessMemorySnapshot(
            applicationBytes: 1024, coreBytes: 2048, physicalMemoryBytes: 8192,
            capturedAt: Date(timeIntervalSince1970: 1)
        )
        let model = DashboardMemoryModel(
            proxyService: ProxyService(manager: manager), samplingEnabled: false,
            snapshotProvider: { pid in pids.append(pid); return sample }
        )
        XCTAssertEqual(pids.count, 1)
        XCTAssertNil(pids[0])
        manager.state = .running(pid: 42, startedAt: Date(timeIntervalSince1970: 1))
        XCTAssertEqual(pids.last!, 42)
        XCTAssertEqual(model.memorySnapshot, sample)
        XCTAssertEqual(model.applicationMemoryText, Int64(1024).formattedByteCount())
        XCTAssertEqual(model.coreMemoryText, Int64(2048).formattedByteCount())
        XCTAssertEqual(model.totalMemoryText, Int64(3072).formattedByteCount())
        XCTAssertEqual(model.memoryUsageFraction, 0.375)
        XCTAssertEqual(model.memoryUsageText, "占系统物理内存 37.5%")
        manager.state = .stopped
        XCTAssertNil(pids.last!)
    }

    @MainActor
    func testUnavailableMemoryKeepsUnknownFieldsAndZeroFraction() throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        let manager = FakeSingBoxManager(storage: files.storage)
        let model = DashboardMemoryModel(
            proxyService: ProxyService(manager: manager), samplingEnabled: false,
            snapshotProvider: { _ in
                ProcessMemorySnapshot(applicationBytes: nil, coreBytes: nil, physicalMemoryBytes: 0, capturedAt: Date())
            }
        )
        XCTAssertEqual(model.applicationMemoryText, "—")
        XCTAssertEqual(model.coreMemoryText, "—")
        XCTAssertEqual(model.totalMemoryText, Int64(0).formattedByteCount())
        XCTAssertEqual(model.memoryUsageFraction, 0)
    }

    @MainActor
    func testMemoryReleasesItsSubscriptions() throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        let manager = FakeSingBoxManager(storage: files.storage)
        var model: DashboardMemoryModel? = DashboardMemoryModel(
            proxyService: ProxyService(manager: manager), samplingEnabled: false
        )
        weak var weakModel = model
        model = nil
        XCTAssertNil(weakModel)
    }

    @MainActor
    func testRuntimeCatalogKeepsStructureAndOrderWhileMergingLiveState() async throws {
        let fixture = try DashboardCatalogFixture()
        defer { fixture.files.remove() }
        await fixture.model.refresh()
        XCTAssertEqual(fixture.model.proxyGroups.map(\.name), ["second", "first"])
        fixture.model.applyLiveState(apiNodes: [
            ProxyNode(name: "first", type: "WrongAPIType", now: "direct", all: ["invented"]),
            ProxyNode(name: "second", type: "WrongAPIType", now: "direct", all: ["invented"])
        ])
        XCTAssertEqual(fixture.model.proxyGroups.map(\.name), ["second", "first"])
        XCTAssertEqual(fixture.model.proxyGroups.first?.type, "Selector")
        XCTAssertEqual(fixture.model.proxyGroups.first?.all, ["direct"])
        XCTAssertEqual(fixture.model.proxyGroups.first?.now, "direct")
        XCTAssertNil(fixture.model.runtimeCatalogError)
        fixture.manager.state = .stopped
    }

    @MainActor
    func testRuntimeCatalogFailureIsVisibleAndRecoveryClearsIt() async throws {
        let fixture = try DashboardCatalogFixture()
        defer { fixture.files.remove() }
        await fixture.model.refresh()
        let previousGroups = fixture.model.runtimeProxyGroups
        try fixture.files.storage.writeDataAtomically(Data("[]".utf8), to: fixture.files.storage.runtimeActiveConfigURL)
        await fixture.model.refresh(force: true)
        XCTAssertTrue(fixture.model.runtimeCatalogError?.contains("刷新失败") ?? false)
        XCTAssertEqual(fixture.model.runtimeProxyGroups, previousGroups)
        try fixture.files.storage.writeDataAtomically(DashboardCatalogFixture.data, to: fixture.files.storage.runtimeActiveConfigURL)
        await fixture.model.refresh(force: true)
        XCTAssertNil(fixture.model.runtimeCatalogError)
        XCTAssertEqual(fixture.model.runtimeProxyGroups, previousGroups)
        fixture.manager.state = .stopped
    }
}

@MainActor
private final class RecordingClipboardWriter: ClipboardWriting {
    private(set) var value = ""

    func writeString(_ text: String) {
        value = text
    }
}

@MainActor
private final class DashboardCatalogFixture {
    static let data = Data(#"{"outbounds":[{"type":"selector","tag":"second","outbounds":["direct"]},{"type":"selector","tag":"first","outbounds":["direct"]},{"type":"selector","tag":"GLOBAL","outbounds":["direct"]},{"type":"direct","tag":"direct"}]}"#.utf8)
    let files: TemporaryTestStorage
    let manager: FakeSingBoxManager
    let model: DashboardRuntimeCatalogModel

    init() throws {
        files = try TemporaryTestStorage()
        let storage = files.storage
        manager = FakeSingBoxManager(storage: storage)
        let proxy = ProxyService(manager: manager)
        let api = ClashAPIService(manager: manager, fileStorage: storage, clientFactory: { _ in FakeClashAPIClient() })
        let profiles = ProfileService(fileStorage: storage, singBoxManager: manager)
        let overrides = OverridesService(fileStorage: storage)
        let provider: DNSOverrideSettingsProvider = { .defaults }
        let resolver = RuntimeConfigurationResolver(
            fileStorage: storage, profileService: profiles, overridesService: overrides,
            runtimeConfigurationService: RuntimeConfigurationService(fileStorage: storage, dnsSettingsProvider: provider)
        )
        let loader = RuntimeCatalogLoader(
            proxyService: proxy, profileService: profiles, overridesService: overrides,
            runtimeConfigurationResolver: resolver, dnsSettingsProvider: provider,
            geoManifestURL: storage.geoManifestURL
        )
        try storage.writeDataAtomically(Self.data, to: storage.runtimeActiveConfigURL)
        manager.runtimeConfigURL = storage.runtimeActiveConfigURL
        manager.effectiveConfigURL = storage.runtimeActiveConfigURL
        manager.state = .running(pid: 42, startedAt: Date(timeIntervalSince1970: 1))
        model = DashboardRuntimeCatalogModel(
            loader: loader, proxyService: proxy, clashAPIService: api,
            profileService: profiles, overridesService: overrides
        )
    }
}
