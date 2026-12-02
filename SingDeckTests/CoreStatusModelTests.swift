import Combine
import Foundation
import XCTest

final class CoreStatusModelTests: XCTestCase {
    @MainActor
    func testStateLabelsHeadlinesAndIconsReadCurrentManagerState() throws {
        let fixture = try TemporaryTestStorage()
        defer { fixture.remove() }
        let manager = FakeSingBoxManager(storage: fixture.storage)
        let proxyService = ProxyService(manager: manager)
        let apiService = ClashAPIService(
            manager: manager,
            fileStorage: fixture.storage,
            clientFactory: { _ in FakeClashAPIClient() }
        )
        let model = CoreStatusModel(proxyService: proxyService, clashAPIService: apiService)
        let startedAt = Date(timeIntervalSince1970: 123)
        let cases: [(SingBoxProcessState, String, String, String)] = [
            (.stopped, "已停止", "内核已停止", "power.circle"),
            (.starting, "启动中", "正在启动内核", "arrow.triangle.2.circlepath"),
            (.running(pid: 42, startedAt: startedAt), "运行中", "内核运行中", "bolt.horizontal.circle.fill"),
            (.stopping, "停止中", "正在停止内核", "arrow.triangle.2.circlepath"),
            (.failed("测试启动失败"), "启动失败", "内核启动失败", "exclamationmark.triangle.fill"),
            (.unexpectedExit(exitCode: 7, reason: "测试退出"), "异常退出", "内核异常退出", "exclamationmark.triangle.fill")
        ]

        for (state, label, headline, icon) in cases {
            manager.state = state
            XCTAssertEqual(model.processState, state)
            XCTAssertEqual(model.statusLabel, label)
            XCTAssertEqual(model.coreHeadline, headline)
            XCTAssertEqual(model.coreStatusIcon, icon)
            XCTAssertEqual(model.statusDetail, state.detailMessage)
            XCTAssertEqual(model.coreStartedAt, state.isRunning ? startedAt : nil)
        }
        manager.state = .stopped
    }

    @MainActor
    func testFakeStartAndStopRemainVisibleWithoutMirroredState() async throws {
        let fixture = try TemporaryTestStorage()
        defer { fixture.remove() }
        let manager = FakeSingBoxManager(storage: fixture.storage)
        let proxyService = ProxyService(manager: manager)
        let apiService = ClashAPIService(
            manager: manager,
            fileStorage: fixture.storage,
            clientFactory: { _ in FakeClashAPIClient() }
        )
        let model = CoreStatusModel(proxyService: proxyService, clashAPIService: apiService)

        XCTAssertEqual(model.statusLabel, "已停止")
        try await proxyService.startCore()
        XCTAssertEqual(model.statusLabel, "运行中")
        XCTAssertEqual(model.coreStatusIcon, "bolt.horizontal.circle.fill")
        XCTAssertEqual(model.coreStartedAt, Date(timeIntervalSince1970: 1))
        try await proxyService.stopCore()
        XCTAssertEqual(model.statusLabel, "已停止")
        XCTAssertEqual(model.coreStatusIcon, "power.circle")
        XCTAssertNil(model.coreStartedAt)
        XCTAssertEqual(manager.startCount, 1)
        XCTAssertEqual(manager.stopCount, 1)
    }

    @MainActor
    func testBinaryConfigLogsAndValidationDelegateToServiceFacts() throws {
        let fixture = try TemporaryTestStorage()
        defer { fixture.remove() }
        let manager = FakeSingBoxManager(storage: fixture.storage)
        let proxyService = ProxyService(manager: manager)
        let apiService = ClashAPIService(
            manager: manager,
            fileStorage: fixture.storage,
            clientFactory: { _ in FakeClashAPIClient() }
        )
        let model = CoreStatusModel(proxyService: proxyService, clashAPIService: apiService)
        let binaryCases: [(Bool, Bool, String?, String)] = [
            (false, false, nil, "未检测到内核文件"),
            (true, false, nil, "内核文件不可执行"),
            (true, true, nil, "版本未知"),
            (true, true, "1.12.0", "sing-box 1.12.0")
        ]
        for (exists, executable, version, display) in binaryCases {
            manager.binaryInfo = SingBoxBinaryInfo(
                executableURL: fixture.storage.singBoxExecutableURL,
                exists: exists,
                isExecutable: executable,
                version: version,
                rawVersionOutput: version,
                errorMessage: nil
            )
            XCTAssertEqual(model.binaryInfo, proxyService.binaryInfo)
            XCTAssertEqual(model.binaryVersionDisplay, display)
        }

        let url = fixture.storage.configsDirectoryURL.appendingPathComponent("status-test.json")
        manager.setActiveConfigURL(url)
        XCTAssertEqual(model.activeConfigURL, url)
        XCTAssertEqual(model.activeConfigName, "status-test.json")
        manager.logs = [SingBoxLogEntry(stream: .system, message: "测试日志")]
        XCTAssertEqual(model.logs, proxyService.logs)
        XCTAssertNil(model.lastCheckResult)
        manager.lastCheckResult = SingBoxCheckResult(
            isValid: true, exitCode: 0, configPath: url.path, output: "测试校验通过"
        )
        XCTAssertEqual(model.lastCheckResult, proxyService.lastCheckResult)
        manager.setActiveConfigURL(manager.defaultConfigURL)
        manager.clearLogs()
        XCTAssertEqual(model.activeConfigURL, manager.defaultConfigURL)
        XCTAssertTrue(model.logs.isEmpty)
        XCTAssertNil(model.lastCheckResult)
        XCTAssertEqual(model.uploadRateText, apiService.traffic.uploadBytesPerSecond.formattedRate())
        XCTAssertEqual(model.downloadRateText, apiService.traffic.downloadBytesPerSecond.formattedRate())
    }

    @MainActor
    func testForwardsInvalidationsFromBothServicesAndReleasesSubscriptions() throws {
        let fixture = try TemporaryTestStorage()
        defer { fixture.remove() }
        let manager = FakeSingBoxManager(storage: fixture.storage)
        let proxyService = ProxyService(manager: manager)
        let apiService = ClashAPIService(
            manager: manager,
            fileStorage: fixture.storage,
            clientFactory: { _ in FakeClashAPIClient() }
        )
        var model: CoreStatusModel? = CoreStatusModel(
            proxyService: proxyService, clashAPIService: apiService
        )
        weak var weakModel = model
        var invalidations = 0
        let subscription = model!.objectWillChange.sink { invalidations += 1 }
        defer { subscription.cancel() }

        // 单独触发各服务发布器，避免把管理器驱动的多服务事件误计为某一路转发。
        proxyService.objectWillChange.send()
        XCTAssertEqual(invalidations, 1)
        apiService.objectWillChange.send()
        XCTAssertEqual(invalidations, 2)
        manager.logs = [SingBoxLogEntry(stream: .system, message: "真实发布属性变更")]
        // 日志是独立事件源，不再通过 Manager 的全量 objectWillChange 传播。
        XCTAssertEqual(invalidations, 2)
        XCTAssertEqual(model?.logs, manager.logs)

        model = nil
        XCTAssertNil(weakModel)
        proxyService.objectWillChange.send()
        apiService.objectWillChange.send()
        XCTAssertEqual(invalidations, 2)
    }
}
