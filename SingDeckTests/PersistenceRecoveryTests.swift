import Combine
import Foundation
import XCTest

final class PersistenceRecoveryTests: XCTestCase {
    private struct Index: Encodable {
        let activeProfileID: UUID?
        let profiles: [ConfigProfile]
    }

    private let configData = Data(#"{"outbounds":[{"type":"direct","tag":"direct"}]}"#.utf8)
    private let corruptData = Data("{broken-index".utf8)

    @MainActor
    func testCorruptProfileIndexIsBackedUpAndNeverBootstrappedOver() throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        let storage = files.storage
        try storage.writeDataAtomically(corruptData, to: storage.profilesIndexURL)
        try storage.writeDataAtomically(configData, to: storage.defaultActiveConfigURL)
        let service = ProfileService(fileStorage: storage, singBoxManager: FakeSingBoxManager(storage: storage))
        XCTAssertTrue(service.profiles.isEmpty)
        XCTAssertNil(service.activeProfileID)
        XCTAssertNotNil(service.lastIndexLoadError)
        XCTAssertEqual(try storage.readData(at: storage.profilesIndexURL), corruptData)
        XCTAssertEqual(try storage.readData(at: storage.defaultActiveConfigURL), configData)
        let backups = try corruptBackups(in: storage.profilesDirectoryURL)
        XCTAssertEqual(backups.count, 1)
        XCTAssertEqual(try storage.readData(at: XCTUnwrap(backups.first)), corruptData)
    }

    @MainActor
    func testRepeatedCorruptLoadsDoNotOverwriteEarlierBackups() throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        let storage = files.storage
        try storage.writeDataAtomically(corruptData, to: storage.profilesIndexURL)
        let service = ProfileService(fileStorage: storage, singBoxManager: FakeSingBoxManager(storage: storage))
        service.reload()
        let backups = try corruptBackups(in: storage.profilesDirectoryURL)
        XCTAssertEqual(backups.count, 2)
        for url in backups {
            XCTAssertEqual(try storage.readData(at: url), corruptData)
        }
    }

    @MainActor
    func testReimportAfterCorruptionKeepsEvidenceAndCreatesValidIndex() async throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        let storage = files.storage
        try storage.writeDataAtomically(corruptData, to: storage.profilesIndexURL)
        let service = ProfileService(fileStorage: storage, singBoxManager: FakeSingBoxManager(storage: storage))
        let source = storage.rootDirectoryURL.appendingPathComponent("source.json")
        try storage.writeDataAtomically(configData, to: source)
        let imported = try await service.importProfile(from: source, customName: "重新导入")
        service.reload()
        XCTAssertNil(service.lastIndexLoadError)
        XCTAssertEqual(service.profiles.map(\.id), [imported.id])
        let backups = try corruptBackups(in: storage.profilesDirectoryURL)
        XCTAssertEqual(backups.count, 1)
        XCTAssertEqual(try storage.readData(at: XCTUnwrap(backups.first)), corruptData)
        XCTAssertEqual(try storage.readData(at: source), configData)
    }

    @MainActor
    func testUnbackupableIndexBlocksOverwriteAndPreservesDirectory() async throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        let storage = files.storage
        try FileManager.default.createDirectory(at: storage.profilesIndexURL, withIntermediateDirectories: false)
        let marker = storage.profilesIndexURL.appendingPathComponent("keep.txt")
        try storage.writeDataAtomically(corruptData, to: marker)
        let service = ProfileService(fileStorage: storage, singBoxManager: FakeSingBoxManager(storage: storage))
        XCTAssertTrue(service.lastIndexLoadError?.contains("禁止覆盖") ?? false)
        let source = storage.rootDirectoryURL.appendingPathComponent("source.json")
        try storage.writeDataAtomically(configData, to: source)
        do {
            _ = try await service.importProfile(from: source, customName: "新配置")
            XCTFail("未完成备份时不能覆盖索引")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("禁止覆盖"))
        }
        XCTAssertEqual(try storage.readData(at: marker), corruptData)
        XCTAssertTrue(try corruptBackups(in: storage.profilesDirectoryURL).isEmpty)
    }

    @MainActor
    func testFailedValidationRecordSaveIsVisibleAndThrows() async throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        let storage = files.storage
        let profile = ConfigProfile(name: "测试", fileName: "test.json")
        try storage.writeDataAtomically(configData, to: storage.profileFileURL(fileName: profile.fileName))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try storage.writeDataAtomically(try encoder.encode(Index(activeProfileID: nil, profiles: [profile])), to: storage.profilesIndexURL)
        let manager = FakeSingBoxManager(storage: storage)
        let service = ProfileService(fileStorage: storage, singBoxManager: manager)
        try storage.removeItemIfExists(at: storage.profilesIndexURL)
        try FileManager.default.createDirectory(at: storage.profilesIndexURL, withIntermediateDirectories: false)
        do {
            _ = try await service.validateProfile(profile)
            XCTFail("校验记录保存失败必须可见")
        } catch {
            XCTAssertNotNil(service.lastErrorMessage)
        }
        XCTAssertEqual(manager.validatedURLs.count, 1)
        XCTAssertTrue(service.lastErrorMessage?.contains("保存校验记录失败") ?? false)
    }

    @MainActor
    func testProfileDirectoryCreationFailureIsVisible() throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        let storage = files.storage
        try storage.removeItemIfExists(at: storage.rootDirectoryURL)
        try Data("blocked root".utf8).write(to: storage.rootDirectoryURL)
        let service = ProfileService(fileStorage: storage, singBoxManager: FakeSingBoxManager(storage: storage))
        XCTAssertTrue(service.lastErrorMessage?.contains("创建配置目录失败") ?? false)
    }

    @MainActor
    func testBackupDirectoryReadFailureIsVisible() throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        let storage = files.storage
        let service = ProfileService(fileStorage: storage, singBoxManager: FakeSingBoxManager(storage: storage))
        try storage.removeItemIfExists(at: storage.configsBackupDirectoryURL)
        try Data("blocked backup directory".utf8).write(to: storage.configsBackupDirectoryURL)
        service.refreshBackups()
        XCTAssertTrue(service.lastErrorMessage?.contains("读取配置备份目录失败") ?? false)
    }

    @MainActor
    func testCorruptOverrideIndexPreservesEvidence() throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        let storage = files.storage
        try storage.writeDataAtomically(corruptData, to: storage.overridesIndexURL)
        let service = OverridesService(fileStorage: storage)
        XCTAssertTrue(service.scripts.isEmpty)
        XCTAssertNotNil(service.lastErrorMessage)
        XCTAssertEqual(try storage.readData(at: storage.overridesIndexURL), corruptData)
        let backups = try corruptBackups(in: storage.overridesDirectoryURL)
        XCTAssertEqual(backups.count, 1)
        XCTAssertEqual(try storage.readData(at: XCTUnwrap(backups.first)), corruptData)
    }

    @MainActor
    func testOverrideTestRecordSaveFailureIsVisible() async throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        let storage = files.storage
        let service = OverridesService(fileStorage: storage)
        let source = storage.rootDirectoryURL.appendingPathComponent("source.js")
        try storage.writeDataAtomically(Data("function main(config) { return config; }".utf8), to: source)
        let script = try await service.importLocalScript(from: source)
        try storage.removeItemIfExists(at: storage.overridesIndexURL)
        try FileManager.default.createDirectory(at: storage.overridesIndexURL, withIntermediateDirectories: false)
        service.recordTestResult(scriptID: script.id, errorMessage: nil)
        XCTAssertTrue(service.lastErrorMessage?.contains("保存覆写测试记录失败") ?? false)
    }

    @MainActor
    func testLogPersistenceFailurePropagatesThroughManagerAndProxy() async throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        let storage = files.storage
        let suite = "SingDeckTests.LogPropagation-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try FileManager.default.createDirectory(at: storage.singBoxLogFileURL, withIntermediateDirectories: false)
        let manager = SingBoxManager(fileStorage: storage, userDefaults: defaults)
        let service = ProxyService(manager: manager)
        var invalidations = 0
        let subscription = service.objectWillChange.sink { invalidations += 1 }
        defer { subscription.cancel() }
        // 缺失内核直接校验失败，不启动任何进程；失败日志尝试写盘。
        do {
            _ = try await service.validateCurrentConfiguration()
            XCTFail("测试目录内没有内核")
        } catch {
            XCTAssertNotNil(service.logStorageErrorMessage)
        }
        XCTAssertEqual(service.logStorageErrorMessage, manager.logStorageErrorMessage)
        XCTAssertTrue(service.logs.contains { $0.message.contains("日志持久化失败") })
        XCTAssertGreaterThan(invalidations, 0)
    }

    @MainActor
    func testManagerLogUpdatesDoNotInvalidateCoreStateObservers() throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        let suite = "SingDeckTests.LogFeed-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = SingBoxManager(
            fileStorage: files.storage,
            userDefaults: defaults
        )
        var invalidations = 0
        var logUpdates = 0
        let invalidationsSubscription = manager.objectWillChange.sink {
            invalidations += 1
        }
        let logsSubscription = manager.logUpdatesPublisher.sink { _ in
            logUpdates += 1
        }
        defer {
            invalidationsSubscription.cancel()
            logsSubscription.cancel()
        }

        manager.recordTerminationRecovery("测试日志事件")

        XCTAssertEqual(invalidations, 0)
        XCTAssertGreaterThan(logUpdates, 0)
        XCTAssertTrue(
            manager.logs.contains {
                $0.message.contains("测试日志事件")
            }
        )
    }

    @MainActor
    func testCorruptSystemProxySnapshotIsNotDiscarded() async throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        let storage = files.storage
        let suite = "SingDeckTests.SnapshotRecovery-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try storage.writeDataAtomically(corruptData, to: storage.systemProxySnapshotURL)
        let service = SystemProxyService(
            manager: FakeSingBoxManager(storage: storage), fileStorage: storage,
            client: FakeSystemProxyClient(services: []), userDefaults: defaults
        )
        await service.refreshStatus()
        XCTAssertNotNil(service.errorMessage)
        XCTAssertTrue(service.hasPendingBackup)
        service.restoreSynchronouslyIfNeeded()
        XCTAssertNotNil(service.errorMessage)
        XCTAssertEqual(try storage.readData(at: storage.systemProxySnapshotURL), corruptData)
    }

    private func corruptBackups(in directory: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("index.corrupt-") }
    }
}
