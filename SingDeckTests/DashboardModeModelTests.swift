import Foundation
import XCTest

/// Hostless：生产源文件直接编入测试 target，不导入应用模块，也不连接真实 API。
final class DashboardModeModelTests: XCTestCase {
    private static let preferenceKey = "SingDeck.Dashboard.OutboundModePreference"
    private static let lastModeKey = "SingDeck.Dashboard.LastOutboundMode"
    private static let modeListKey = "SingDeck.Dashboard.LastOutboundModeList"

    @MainActor
    func testFreshDefaultsDisplayRuleWithoutCreatingExplicitPreference() throws {
        try withFixture { defaults, proxy, api in
            let model = DashboardModeModel(
                proxyService: proxy, clashAPIService: api, userDefaults: defaults
            )

            XCTAssertEqual(model.lastSelectedModeRawValue, "rule")
            XCTAssertNil(model.outboundModePreference)
            XCTAssertEqual(model.displayedModeRawValue, "rule")
            XCTAssertEqual(model.supportedModes.map(\.rawValue), ["rule", "global", "direct"])
            XCTAssertNil(model.runtimeConfig)
            XCTAssertNil(model.currentModeRawValue)
            XCTAssertEqual(model.currentModeDisplay, "未读取")
            XCTAssertFalse(model.canChangeMode)
            XCTAssertFalse(model.isUpdatingMode)
            XCTAssertNil(model.pendingModeRawValue)
            XCTAssertNil(model.modeErrorMessage)
            XCTAssertNil(defaults.object(forKey: Self.preferenceKey))
            XCTAssertNil(defaults.object(forKey: Self.lastModeKey))
        }
    }

    @MainActor
    func testStoppedSelectionPersistsPreferenceAndReadsItBack() throws {
        try withFixture { defaults, proxy, api in
            let model = DashboardModeModel(
                proxyService: proxy, clashAPIService: api, userDefaults: defaults
            )
            model.updateMode("global")

            XCTAssertEqual(model.outboundModePreference, "global")
            XCTAssertEqual(model.displayedModeRawValue, "global")
            // 静止态偏好不伪造内核已经应用过的模式。
            XCTAssertEqual(model.lastSelectedModeRawValue, "rule")
            XCTAssertEqual(defaults.string(forKey: Self.preferenceKey), "global")
            XCTAssertNil(defaults.object(forKey: Self.lastModeKey))
            XCTAssertNil(model.currentModeRawValue)
            XCTAssertFalse(model.isUpdatingMode)
            XCTAssertNil(model.pendingModeRawValue)
            XCTAssertNil(model.modeErrorMessage)

            let restored = DashboardModeModel(
                proxyService: proxy, clashAPIService: api, userDefaults: defaults
            )
            XCTAssertEqual(restored.outboundModePreference, "global")
            XCTAssertEqual(restored.lastSelectedModeRawValue, "global")
            XCTAssertEqual(restored.displayedModeRawValue, "global")
        }
    }

    @MainActor
    func testLastObservedModeAndExplicitPreferenceRemainDistinct() throws {
        try withFixture { defaults, proxy, api in
            defaults.set("direct", forKey: Self.lastModeKey)
            defaults.set("global", forKey: Self.preferenceKey)
            let model = DashboardModeModel(
                proxyService: proxy, clashAPIService: api, userDefaults: defaults
            )

            XCTAssertEqual(model.lastSelectedModeRawValue, "direct")
            XCTAssertEqual(model.outboundModePreference, "global")
            XCTAssertEqual(model.displayedModeRawValue, "global")
            model.updateMode("rule")
            XCTAssertEqual(defaults.string(forKey: Self.lastModeKey), "direct")
            XCTAssertEqual(defaults.string(forKey: Self.preferenceKey), "rule")
            XCTAssertEqual(model.displayedModeRawValue, "rule")
        }
    }

    @MainActor
    func testSelectingDisplayedModeIsCaseInsensitiveNoOp() throws {
        try withFixture { defaults, proxy, api in
            let model = DashboardModeModel(
                proxyService: proxy, clashAPIService: api, userDefaults: defaults
            )
            model.updateMode("RULE")

            XCTAssertNil(model.outboundModePreference)
            XCTAssertNil(defaults.object(forKey: Self.preferenceKey))
            XCTAssertEqual(model.displayedModeRawValue, "rule")
            XCTAssertFalse(model.isUpdatingMode)
            XCTAssertNil(model.modeErrorMessage)
        }
    }

    @MainActor
    func testPersistedModeListDeduplicatesTitlesAndPreservesFirstRawValues() throws {
        try withFixture { defaults, proxy, api in
            let savedModes = ["海外规则", "RULE", "全局代理", "global", "关闭代理", "direct", "Custom", "custom", ""]
            defaults.set(savedModes, forKey: Self.modeListKey)
            defaults.set("global", forKey: Self.preferenceKey)
            defaults.set("direct", forKey: Self.lastModeKey)
            let model = DashboardModeModel(
                proxyService: proxy, clashAPIService: api, userDefaults: defaults
            )

            XCTAssertEqual(model.supportedModes.map(\.rawValue), ["海外规则", "全局代理", "关闭代理", "Custom"])
            XCTAssertEqual(model.supportedModes.map(\.title), ["规则", "全局", "直连", "Custom"])
            XCTAssertEqual(model.displayedModeRawValue, "全局代理")
            // 读回去重仅用于展示，不重写已持久化的列表。
            XCTAssertEqual(defaults.stringArray(forKey: Self.modeListKey), savedModes)
        }
    }

    @MainActor
    func testCustomPreferenceAndLastModeAppendToPersistedOptions() throws {
        try withFixture { defaults, proxy, api in
            defaults.set(["global", "GLOBAL"], forKey: Self.modeListKey)
            defaults.set("custom-outbound", forKey: Self.preferenceKey)
            defaults.set("direct", forKey: Self.lastModeKey)
            let model = DashboardModeModel(
                proxyService: proxy, clashAPIService: api, userDefaults: defaults
            )

            XCTAssertEqual(model.supportedModes.map(\.rawValue), ["global", "custom-outbound", "direct"])
            XCTAssertEqual(model.displayedModeRawValue, "custom-outbound")
            XCTAssertEqual(model.currentModeDisplay, "未读取")
        }
    }

    @MainActor
    func testEmptyPersistedModeListFallsBackToBuiltInModes() throws {
        try withFixture { defaults, proxy, api in
            defaults.set([String](), forKey: Self.modeListKey)
            let model = DashboardModeModel(
                proxyService: proxy, clashAPIService: api, userDefaults: defaults
            )

            XCTAssertEqual(model.supportedModes.map(\.rawValue), ["rule", "global", "direct"])
            XCTAssertEqual(model.displayedModeRawValue, "rule")
        }
    }

    @MainActor
    private func withFixture(
        _ body: (UserDefaults, ProxyService, ClashAPIService) throws -> Void
    ) throws {
        let fixture = try TemporaryTestStorage()
        defer { fixture.remove() }
        let suiteName = "SingDeckTests.DashboardModeModel.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let manager = FakeSingBoxManager(storage: fixture.storage)
        let proxy = ProxyService(manager: manager)
        let client = FakeClashAPIClient()
        var clientFactoryCalls = 0
        let api = ClashAPIService(
            manager: manager,
            fileStorage: fixture.storage,
            clientFactory: { _ in
                clientFactoryCalls += 1
                return client
            }
        )

        try body(defaults, proxy, api)
        XCTAssertEqual(manager.state, .stopped)
        XCTAssertEqual(manager.startCount, 0)
        XCTAssertEqual(manager.stopCount, 0)
        XCTAssertEqual(clientFactoryCalls, 0, "静止态测试不得连接 API")
    }
}
