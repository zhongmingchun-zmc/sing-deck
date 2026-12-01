import Combine
import Foundation
import XCTest

/// ProfileService.switchProfile 事务行为：成功、回滚与回滚不完整。
///
/// 所有文件均使用每个用例独占的临时目录，不触碰真实用户配置。
final class ProfileServiceSwitchTests: XCTestCase {
    /// 切换前受管 active.json 的内容（配置 A）。
    fileprivate static let previousData = Data(
        #"{"outbounds":[{"type":"direct","tag":"old"}]}"#.utf8
    )
    /// 切换目标配置 B 的内容。
    fileprivate static let targetData = Data(
        #"{"outbounds":[{"type":"direct","tag":"new"}]}"#.utf8
    )

    @MainActor
    func testSwitchWhileStoppedWritesConfigWithoutRestart() async throws {
        let fixture = try SwitchFixture()
        defer { fixture.files.remove() }
        fixture.manager.state = .stopped

        let result = try await fixture.service.switchProfile(fixture.upcoming)
        guard case .switchedWithoutRestart(let profile, let backupURL) = result else {
            return XCTFail("expected switchedWithoutRestart, got \(result)")
        }
        XCTAssertEqual(profile.id, fixture.upcoming.id)
        XCTAssertNotNil(backupURL)
        XCTAssertEqual(try fixture.activeData(), Self.targetData)
        XCTAssertEqual(fixture.service.activeProfileID, fixture.upcoming.id)
        XCTAssertEqual(fixture.manager.startCount, 0)
        XCTAssertEqual(fixture.coordinator.beginCount, 0)
        XCTAssertEqual(fixture.coordinator.endCount, 0)
        XCTAssertEqual(fixture.manager.validatedURLs.last, fixture.upcomingFileURL())
        XCTAssertFalse(result.failureMessage.map { !$0.isEmpty } ?? false)
        XCTAssertNotNil(result.statusMessage)
    }

    @MainActor
    func testSwitchWhileRunningRestartsCoreAndKeepsProxyCoordinated() async throws {
        let fixture = try SwitchFixture()
        defer { fixture.files.remove() }
        fixture.manager.state = .running(pid: 42, startedAt: SwitchFixture.startedAt)

        let result = try await fixture.service.switchProfile(fixture.upcoming)
        guard case .switchedWithRestart(let profile, _) = result else {
            return XCTFail("expected switchedWithRestart, got \(result)")
        }
        XCTAssertEqual(profile.id, fixture.upcoming.id)
        XCTAssertEqual(try fixture.activeData(), Self.targetData)
        XCTAssertEqual(fixture.service.activeProfileID, fixture.upcoming.id)
        XCTAssertEqual(fixture.coordinator.beginCount, 1)
        XCTAssertEqual(fixture.coordinator.endCount, 1)
        XCTAssertEqual(fixture.manager.stopCount, 1)
        XCTAssertEqual(fixture.manager.startCount, 1)
        XCTAssertTrue(fixture.manager.state.isRunning)
        XCTAssertNil(result.failureMessage)
    }

    @MainActor
    func testFailedCoreStartRollsBackConfigAndRestoresOldCore() async throws {
        let fixture = try SwitchFixture()
        defer { fixture.files.remove() }
        fixture.manager.state = .running(pid: 42, startedAt: SwitchFixture.startedAt)
        // 新配置启动失败一次，回滚后旧内核重启成功。
        fixture.manager.startFailuresRemaining = 1

        let result = try await fixture.service.switchProfile(fixture.upcoming)
        guard case .rolledBack(let profile, let backupURL, let coreError, let oldCoreRunning) = result else {
            return XCTFail("expected rolledBack, got \(result)")
        }
        XCTAssertEqual(profile.id, fixture.upcoming.id)
        XCTAssertNotNil(backupURL)
        XCTAssertEqual(
            coreError,
            SingBoxError.launchFailed("模拟内核启动失败").localizedDescription
        )
        XCTAssertTrue(oldCoreRunning)
        XCTAssertEqual(
            result.failureMessage,
            "新配置启动失败，已回滚旧配置并恢复内核运行。\n原因：\(coreError)"
        )
        // 旧配置与旧索引必须恢复。
        XCTAssertEqual(try fixture.activeData(), Self.previousData)
        XCTAssertEqual(fixture.service.activeProfileID, fixture.previousProfileID)
        XCTAssertTrue(fixture.service.profiles.contains { $0.id == fixture.upcoming.id })
        XCTAssertEqual(fixture.manager.stopCount, 1)
        XCTAssertEqual(fixture.manager.startCount, 2)
        XCTAssertTrue(fixture.manager.state.isRunning)
        XCTAssertEqual(fixture.coordinator.beginCount, 1)
        XCTAssertEqual(fixture.coordinator.endCount, 1)
        XCTAssertFalse(fixture.service.backups.isEmpty)
    }

    @MainActor
    func testFailedRollbackRestartReportsUnrecoveredCore() async throws {
        let fixture = try SwitchFixture()
        defer { fixture.files.remove() }
        fixture.manager.state = .running(pid: 42, startedAt: SwitchFixture.startedAt)
        // 新配置启动失败，且回滚后旧内核重启也失败。
        fixture.manager.startFailuresRemaining = 2

        let result = try await fixture.service.switchProfile(fixture.upcoming)
        guard case .rolledBack(_, _, let coreError, let oldCoreRunning) = result else {
            return XCTFail("expected rolledBack, got \(result)")
        }
        XCTAssertFalse(oldCoreRunning)
        XCTAssertEqual(
            result.failureMessage,
            "已回滚配置但内核未能恢复。\n原因：\(coreError)"
        )
        XCTAssertEqual(try fixture.activeData(), Self.previousData)
        XCTAssertEqual(fixture.service.activeProfileID, fixture.previousProfileID)
        XCTAssertFalse(fixture.manager.state.isRunning)
        XCTAssertEqual(fixture.coordinator.endCount, 1)
    }

    @MainActor
    func testFailedIndexSaveRollsBackAndReportsIncomplete() async throws {
        let fixture = try SwitchFixture()
        defer { fixture.files.remove() }
        fixture.manager.state = .running(pid: 42, startedAt: SwitchFixture.startedAt)
        fixture.manager.startFailuresRemaining = 1
        // 让索引恢复必然失败：把 index 文件替换为同名目录。
        try fixture.replaceIndexFileWithDirectory()

        let result = try await fixture.service.switchProfile(fixture.upcoming)
        guard case .rollbackIncomplete(_, _, let rollbackError, _) = result else {
            return XCTFail("expected rollbackIncomplete, got \(result)")
        }
        XCTAssertTrue(rollbackError.contains("恢复配置索引失败"))
        XCTAssertNotNil(result.failureMessage)
        // active.json 的恢复不依赖索引，仍应回到旧内容。
        XCTAssertEqual(try fixture.activeData(), Self.previousData)
        XCTAssertEqual(fixture.coordinator.endCount, 1)
    }

    @MainActor
    func testValidationFailureLeavesEverythingUntouched() async throws {
        let fixture = try SwitchFixture()
        defer { fixture.files.remove() }
        fixture.manager.state = .running(pid: 42, startedAt: SwitchFixture.startedAt)

        let badProfile = ConfigProfile(name: "坏配置", fileName: "bad.json")
        try fixture.files.storage.writeDataAtomically(
            Data("not json".utf8),
            to: fixture.service.profileFileURL(for: badProfile)
        )
        do {
            _ = try await fixture.service.switchProfile(badProfile)
            XCTFail("非法 JSON 必须在校验阶段失败")
        } catch let error as ProfileError {
            guard case .invalidJSON = error else {
                return XCTFail("expected invalidJSON, got \(error)")
            }
        } catch {
            XCTFail("expected ProfileError, got \(error)")
        }
        XCTAssertEqual(try fixture.activeData(), Self.previousData)
        XCTAssertEqual(fixture.service.activeProfileID, fixture.previousProfileID)
        XCTAssertEqual(fixture.manager.stopCount, 0)
        XCTAssertEqual(fixture.coordinator.beginCount, 0)
        XCTAssertEqual(fixture.coordinator.endCount, 0)
    }

    @MainActor
    func testCustomActivePathIsReportedNotOverwritten() throws {
        let fixture = try SwitchFixture()
        defer { fixture.files.remove() }
        let customURL = fixture.files.storage.rootDirectoryURL
            .appendingPathComponent("custom-active.json")
        fixture.manager.setActiveConfigURL(customURL)
        fixture.service.reload()

        XCTAssertNotNil(fixture.service.activeConfigConsistencyWarning)
        XCTAssertTrue(
            fixture.service.activeConfigConsistencyWarning?.contains("不一致") ?? false
        )
    }
}

@MainActor
private final class SwitchFixture {
    static let startedAt = Date(timeIntervalSince1970: 1_700_000_000)

    /// 与 ProfileService 内部索引文档同形的编码结构（ISO8601 日期）。
    private struct IndexDocument: Encodable {
        let activeProfileID: UUID?
        let profiles: [ConfigProfile]
    }

    let files: TemporaryTestStorage
    let manager: FakeSingBoxManager
    let coordinator: FakeSystemProxyCoordinator
    let service: ProfileService
    /// 旧配置档案（当前生效）。
    let establishedProfile: ConfigProfile
    /// 切换目标档案。
    let upcoming: ConfigProfile
    /// 加载索引后记录的 activeProfileID。
    let previousProfileID: UUID?

    init() throws {
        files = try TemporaryTestStorage()
        let storage = files.storage
        manager = FakeSingBoxManager(storage: storage)
        coordinator = FakeSystemProxyCoordinator()
        establishedProfile = ConfigProfile(
            id: UUID(),
            name: "旧配置",
            fileName: "old.json",
            importedAt: Self.startedAt,
            updatedAt: Self.startedAt
        )
        upcoming = ConfigProfile(
            id: UUID(),
            name: "新配置",
            fileName: "new.json",
            importedAt: Self.startedAt,
            updatedAt: Self.startedAt
        )

        try storage.writeDataAtomically(
            ProfileServiceSwitchTests.previousData,
            to: storage.defaultActiveConfigURL
        )
        try storage.writeDataAtomically(
            ProfileServiceSwitchTests.previousData,
            to: storage.profileFileURL(fileName: establishedProfile.fileName)
        )
        try storage.writeDataAtomically(
            ProfileServiceSwitchTests.targetData,
            to: storage.profileFileURL(fileName: upcoming.fileName)
        )
        try Self.setIndex(
            storage: storage,
            profiles: [establishedProfile, upcoming],
            activeID: establishedProfile.id
        )

        service = ProfileService(
            fileStorage: storage,
            singBoxManager: manager,
            systemProxyCoordinator: coordinator
        )
        previousProfileID = service.activeProfileID
        XCTAssertEqual(previousProfileID, establishedProfile.id)
        manager.activeConfigURL = storage.defaultActiveConfigURL
        manager.effectiveConfigURL = storage.defaultActiveConfigURL
    }

    func upcomingFileURL() -> URL {
        service.profileFileURL(for: upcoming)
    }

    func activeData() throws -> Data {
        try files.storage.readData(at: files.storage.defaultActiveConfigURL)
    }

    static func setIndex(storage: FileStorage, profiles: [ConfigProfile], activeID: UUID) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let document = IndexDocument(
            activeProfileID: activeID,
            profiles: profiles
        )
        try storage.writeDataAtomically(
            try encoder.encode(document),
            to: storage.profilesIndexURL
        )
    }

    func replaceIndexFileWithDirectory() throws {
        let indexURL = files.storage.profilesIndexURL
        try files.storage.removeItemIfExists(at: indexURL)
        try FileManager.default.createDirectory(
            at: indexURL,
            withIntermediateDirectories: false
        )
    }
}
