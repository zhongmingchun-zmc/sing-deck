import Foundation
import XCTest

final class RuntimeCatalogLoaderTests: XCTestCase {
    @MainActor
    func testMissingConfigurationReturnsEmptyWithoutKernel() async throws {
        let fixture = try CatalogFixture()
        defer { fixture.files.remove() }
        fixture.manager.state = .stopped
        let catalog = try await fixture.loader.catalog()
        XCTAssertEqual(catalog, .empty)
        XCTAssertEqual(fixture.manager.startCount, 0)
    }

    @MainActor
    func testUnchangedSignatureReusesCachedCatalog() async throws {
        let fixture = try CatalogFixture()
        defer { fixture.files.remove() }
        let initial = try await fixture.loader.catalog()
        try fixture.replaceRuntimePreservingDate(node: "second")
        let cached = try await fixture.loader.catalog()
        XCTAssertEqual(cached, initial)
        XCTAssertEqual(cached.nodes.map(\.name), ["first"])
    }

    @MainActor
    func testForceReloadBypassesCache() async throws {
        let fixture = try CatalogFixture()
        defer { fixture.files.remove() }
        _ = try await fixture.loader.catalog()
        try fixture.replaceRuntimePreservingDate(node: "second")
        let catalog = try await fixture.loader.catalog(force: true)
        XCTAssertEqual(catalog.nodes.map(\.name), ["second"])
    }

    @MainActor
    func testExplicitInvalidationReloadsCatalog() async throws {
        let fixture = try CatalogFixture()
        defer { fixture.files.remove() }
        _ = try await fixture.loader.catalog()
        try fixture.replaceRuntimePreservingDate(node: "second")
        fixture.loader.invalidateCache()
        let catalog = try await fixture.loader.catalog()
        XCTAssertEqual(catalog.nodes.map(\.name), ["second"])
    }

    @MainActor
    func testRuntimeModificationDateInvalidatesCache() async throws {
        let fixture = try CatalogFixture()
        defer { fixture.files.remove() }
        try await fixture.assertReload {
            try fixture.setDate(CatalogFixture.initialDate.addingTimeInterval(10), at: fixture.runtimeURL)
        }
    }

    @MainActor
    func testRuntimePathInvalidatesCache() async throws {
        let fixture = try CatalogFixture()
        defer { fixture.files.remove() }
        _ = try await fixture.loader.catalog()
        let otherURL = fixture.files.storage.runtimeConfigDirectoryURL.appendingPathComponent("other.json")
        try fixture.files.storage.writeDataAtomically(CatalogFixture.catalogData(node: "other"), to: otherURL)
        fixture.manager.runtimeConfigURL = otherURL
        fixture.manager.effectiveConfigURL = otherURL
        let catalog = try await fixture.loader.catalog()
        XCTAssertEqual(catalog.nodes.map(\.name), ["other"])
    }

    @MainActor
    func testDNSSettingsContentInvalidatesCache() async throws {
        let fixture = try CatalogFixture()
        defer { fixture.files.remove() }
        try await fixture.assertReload {
            var settings = DNSOverrideSettings.defaults
            settings.mode = .fakeIP
            try fixture.files.storage.writeDataAtomically(try JSONEncoder().encode(settings), to: fixture.dnsURL)
        }
    }

    @MainActor
    func testGeoContentInvalidatesCacheEvenWithSameDate() async throws {
        let fixture = try CatalogFixture()
        defer { fixture.files.remove() }
        try fixture.files.storage.writeDataAtomically(Data("first".utf8), to: fixture.files.storage.geoManifestURL)
        try fixture.setDate(CatalogFixture.initialDate, at: fixture.files.storage.geoManifestURL)
        try await fixture.assertReload {
            try fixture.files.storage.writeDataAtomically(Data("other".utf8), to: fixture.files.storage.geoManifestURL)
            try fixture.setDate(CatalogFixture.initialDate, at: fixture.files.storage.geoManifestURL)
        }
    }

    @MainActor
    func testGeoModificationDateInvalidatesCache() async throws {
        let fixture = try CatalogFixture()
        defer { fixture.files.remove() }
        try fixture.files.storage.writeDataAtomically(Data("first".utf8), to: fixture.files.storage.geoManifestURL)
        try fixture.setDate(CatalogFixture.initialDate, at: fixture.files.storage.geoManifestURL)
        try await fixture.assertReload {
            try fixture.setDate(CatalogFixture.initialDate.addingTimeInterval(10), at: fixture.files.storage.geoManifestURL)
        }
    }

    @MainActor
    func testGeoManifestCreationInvalidatesCache() async throws {
        let fixture = try CatalogFixture()
        defer { fixture.files.remove() }
        try await fixture.assertReload {
            try fixture.files.storage.writeDataAtomically(Data("new".utf8), to: fixture.files.storage.geoManifestURL)
        }
    }

    @MainActor
    func testActiveProfileIDInvalidatesCache() async throws {
        let fixture = try CatalogFixture()
        defer { fixture.files.remove() }
        let first = ConfigProfile(name: "first", fileName: "first.json")
        let second = ConfigProfile(name: "second", fileName: "second.json")
        try fixture.setProfiles([first, second], activeID: first.id)
        try await fixture.assertReload {
            try fixture.setProfiles([first, second], activeID: second.id)
        }
    }

    @MainActor
    func testAssociatedScriptIDInvalidatesCache() async throws {
        let fixture = try CatalogFixture()
        defer { fixture.files.remove() }
        let first = OverrideScript(name: "first", fileName: "first.js")
        let second = OverrideScript(name: "second", fileName: "second.js")
        try fixture.setScripts([first, second])
        var profile = ConfigProfile(name: "profile", fileName: "profile.json", overrideScriptID: first.id)
        try fixture.setProfiles([profile], activeID: profile.id)
        try await fixture.assertReload {
            profile.overrideScriptID = second.id
            try fixture.setProfiles([profile], activeID: profile.id)
        }
    }

    @MainActor
    func testAssociatedScriptModificationDateInvalidatesCache() async throws {
        let fixture = try CatalogFixture()
        defer { fixture.files.remove() }
        let script = OverrideScript(name: "script", fileName: "script.js")
        try fixture.setScripts([script])
        let profile = ConfigProfile(name: "profile", fileName: "profile.json", overrideScriptID: script.id)
        try fixture.setProfiles([profile], activeID: profile.id)
        let scriptURL = fixture.files.storage.overrideFileURL(fileName: script.fileName)
        try fixture.setDate(CatalogFixture.initialDate, at: scriptURL)
        try await fixture.assertReload {
            try fixture.setDate(CatalogFixture.initialDate.addingTimeInterval(10), at: scriptURL)
        }
    }

    @MainActor
    func testFailedLoadDoesNotPoisonNextRead() async throws {
        let fixture = try CatalogFixture()
        defer { fixture.files.remove() }
        try fixture.files.storage.writeDataAtomically(Data("[]".utf8), to: fixture.runtimeURL)
        do {
            _ = try await fixture.loader.catalog()
            XCTFail("非法目录必须抛出错误")
        } catch RuntimeProxyCatalogError.invalidStructure {
            // 预期错误。
        }
        try fixture.replaceRuntimePreservingDate(node: "recovered")
        let catalog = try await fixture.loader.catalog()
        XCTAssertEqual(catalog.nodes.map(\.name), ["recovered"])
    }

    @MainActor
    func testConcurrentReadersReceiveSameOrderedCatalog() async throws {
        let fixture = try CatalogFixture()
        defer { fixture.files.remove() }
        async let first = fixture.loader.catalog()
        async let second = fixture.loader.catalog()
        let catalogs = try await (first, second)
        XCTAssertEqual(catalogs.0, catalogs.1)
        XCTAssertEqual(catalogs.0.groups.map(\.name), ["second-group", "first-group"])
        XCTAssertEqual(catalogs.0.groups.first?.groupMembers, ["first"])
    }

    @MainActor
    func testRuntimeCatalogFingerprintRunsOutsideMainThread() async throws {
        let probe = MainThreadProbe()
        let fixture = try CatalogFixture(dnsSettingsProvider: {
            probe.record(isMainThread: Thread.isMainThread)
            return .defaults
        })
        defer { fixture.files.remove() }

        _ = try await fixture.loader.catalog()
        XCTAssertFalse(probe.sawMainThread)
    }
}

private final class MainThreadProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var observedMainThread = false
    private var didObserve = false

    var sawMainThread: Bool {
        lock.lock(); defer { lock.unlock() }
        return didObserve && observedMainThread
    }

    func record(isMainThread: Bool) {
        lock.lock()
        observedMainThread = isMainThread
        didObserve = true
        lock.unlock()
    }
}

@MainActor
private final class CatalogFixture {
    private struct ProfileIndex: Encodable {
        let activeProfileID: UUID?
        let profiles: [ConfigProfile]
    }

    private struct ScriptIndex: Encodable {
        let scripts: [OverrideScript]
    }

    static let initialDate = Date(timeIntervalSince1970: 1_600_000_000)
    let files: TemporaryTestStorage
    let manager: FakeSingBoxManager
    let profileService: ProfileService
    let overridesService: OverridesService
    let loader: RuntimeCatalogLoader
    let dnsURL: URL
    let runtimeURL: URL

    init(
        dnsSettingsProvider overrideProvider: DNSOverrideSettingsProvider? = nil
    ) throws {
        files = try TemporaryTestStorage()
        let storage = files.storage
        manager = FakeSingBoxManager(storage: storage)
        profileService = ProfileService(fileStorage: storage, singBoxManager: manager)
        overridesService = OverridesService(fileStorage: storage)
        runtimeURL = storage.runtimeActiveConfigURL
        dnsURL = storage.rootDirectoryURL.appendingPathComponent("dns-test-settings.json")
        try storage.writeDataAtomically(try JSONEncoder().encode(DNSOverrideSettings.defaults), to: dnsURL)
        let settingsURL = dnsURL
        let provider: DNSOverrideSettingsProvider = overrideProvider ?? {
            try JSONDecoder().decode(DNSOverrideSettings.self, from: Data(contentsOf: settingsURL))
        }
        let resolver = RuntimeConfigurationResolver(
            fileStorage: storage,
            profileService: profileService,
            overridesService: overridesService,
            runtimeConfigurationService: RuntimeConfigurationService(
                fileStorage: storage,
                dnsSettingsProvider: provider
            )
        )
        loader = RuntimeCatalogLoader(
            proxyService: ProxyService(manager: manager),
            profileService: profileService,
            overridesService: overridesService,
            runtimeConfigurationResolver: resolver,
            dnsSettingsProvider: provider,
            geoManifestURL: storage.geoManifestURL
        )
        try storage.writeDataAtomically(Self.catalogData(node: "first"), to: runtimeURL)
        try setDate(Self.initialDate, at: runtimeURL)
        manager.runtimeConfigURL = runtimeURL
        manager.effectiveConfigURL = runtimeURL
        manager.state = .running(pid: 42, startedAt: Self.initialDate)
    }

    static func catalogData(node: String) -> Data {
        Data("""
        {"outbounds":[
            {"type":"selector","tag":"second-group","outbounds":["\(node)"]},
            {"type":"selector","tag":"first-group","outbounds":["\(node)"]},
            {"type":"direct","tag":"\(node)"}
        ]}
        """.utf8)
    }

    func setDate(_ date: Date, at url: URL) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    func replaceRuntimePreservingDate(node: String) throws {
        let date = files.storage.modificationDate(at: runtimeURL)
        try files.storage.writeDataAtomically(Self.catalogData(node: node), to: runtimeURL)
        try setDate(date, at: runtimeURL)
    }

    func assertReload(after change: () throws -> Void) async throws {
        let first = try await loader.catalog()
        XCTAssertEqual(first.nodes.map(\.name), ["first"])
        try replaceRuntimePreservingDate(node: "second")
        try change()
        let reloaded = try await loader.catalog()
        XCTAssertEqual(reloaded.nodes.map(\.name), ["second"])
    }

    func setProfiles(_ profiles: [ConfigProfile], activeID: UUID?) throws {
        for profile in profiles {
            try files.storage.writeDataAtomically(Self.catalogData(node: "first"), to: profileService.profileFileURL(for: profile))
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try files.storage.writeDataAtomically(
            try encoder.encode(ProfileIndex(activeProfileID: activeID, profiles: profiles)),
            to: files.storage.profilesIndexURL
        )
        profileService.reload()
        XCTAssertEqual(profileService.activeProfileID, activeID)
    }

    func setScripts(_ scripts: [OverrideScript]) throws {
        for script in scripts {
            try files.storage.writeDataAtomically(Data("function main(config) { return config; }".utf8), to: overridesService.scriptFileURL(for: script))
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try files.storage.writeDataAtomically(try encoder.encode(ScriptIndex(scripts: scripts)), to: files.storage.overridesIndexURL)
        overridesService.reload()
        XCTAssertEqual(overridesService.scripts.count, scripts.count)
    }
}
