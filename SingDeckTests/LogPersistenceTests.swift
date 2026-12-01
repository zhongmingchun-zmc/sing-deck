import Foundation
import XCTest

/// Hostless 测试：与生产源直接编入同一模块，不依赖应用宿主或 TestSupport。
final class LogPersistenceTests: XCTestCase {
    func testNormalCreationAndAppendPersistWithoutWarning() throws {
        let fixture = try LogPersistenceFixture()
        defer { fixture.remove() }

        let first = fixture.reader.append(stream: .stdout, message: "INFO first line")
        let second = fixture.reader.append(stream: .stderr, message: "ERROR second line")

        XCTAssertEqual(first.map(\.message), ["INFO first line"])
        XCTAssertEqual(second.map(\.message), ["INFO first line", "ERROR second line"])
        XCTAssertNil(fixture.reader.storageErrorMessage)
        XCTAssertTrue(fixture.warnings.isEmpty)
        let disk = try String(contentsOf: fixture.storage.singBoxLogFileURL, encoding: .utf8)
        XCTAssertTrue(disk.contains("[INFO] INFO first line\n"))
        XCTAssertTrue(disk.contains("[ERROR] ERROR second line\n"))
        XCTAssertEqual(disk.split(separator: "\n").count, 2)
    }

    func testBlockedLogPathPreservesEntryAndExposesSystemWarning() throws {
        let fixture = try LogPersistenceFixture()
        defer { fixture.remove() }
        try fixture.blockLogFilePath()

        let snapshot = fixture.reader.append(stream: .stdout, message: "内核仍在运行")

        XCTAssertEqual(snapshot.first?.message, "内核仍在运行")
        XCTAssertEqual(snapshot.count, 2)
        let warning = try XCTUnwrap(fixture.reader.storageErrorMessage)
        XCTAssertTrue(warning.contains("日志持久化失败"))
        XCTAssertTrue(warning.contains("内核继续运行"))
        XCTAssertEqual(snapshot.last?.stream, .system)
        XCTAssertEqual(snapshot.last?.message, warning)
        XCTAssertEqual(fixture.reader.snapshot(), snapshot)
    }

    func testConsecutiveFailuresOnlyAppendOneWarning() throws {
        let fixture = try LogPersistenceFixture()
        defer { fixture.remove() }
        try fixture.blockLogFilePath()

        for index in 0..<20 {
            _ = fixture.reader.append(stream: .stdout, message: "line \(index)")
        }

        XCTAssertNotNil(fixture.reader.storageErrorMessage)
        XCTAssertEqual(fixture.warnings.count, 1)
        XCTAssertEqual(
            fixture.reader.snapshot().filter { $0.stream == .stdout }.map(\.message),
            (0..<20).map { "line \($0)" }
        )
    }

    func testSuccessfulRecoveryClearsErrorAndRearmsWarning() throws {
        let fixture = try LogPersistenceFixture()
        defer { fixture.remove() }
        try fixture.blockLogFilePath()
        _ = fixture.reader.append(stream: .stdout, message: "first failure")
        XCTAssertNotNil(fixture.reader.storageErrorMessage)

        try FileManager.default.removeItem(at: fixture.storage.singBoxLogFileURL)
        _ = fixture.reader.append(stream: .stdout, message: "recovered creation")
        XCTAssertNil(fixture.reader.storageErrorMessage)
        _ = fixture.reader.append(stream: .stdout, message: "recovered append")
        XCTAssertNil(fixture.reader.storageErrorMessage)
        XCTAssertEqual(fixture.warnings.count, 1)
        let disk = try String(contentsOf: fixture.storage.singBoxLogFileURL, encoding: .utf8)
        XCTAssertTrue(disk.contains("recovered creation\n"))
        XCTAssertTrue(disk.contains("recovered append\n"))

        try FileManager.default.removeItem(at: fixture.storage.singBoxLogFileURL)
        try fixture.blockLogFilePath()
        _ = fixture.reader.append(stream: .stdout, message: "second failure")
        _ = fixture.reader.append(stream: .stdout, message: "still failing")

        XCTAssertNotNil(fixture.reader.storageErrorMessage)
        XCTAssertEqual(fixture.warnings.count, 2)
        XCTAssertEqual(
            fixture.reader.snapshot().filter { $0.stream == .stdout }.map(\.message),
            ["first failure", "recovered creation", "recovered append", "second failure", "still failing"]
        )
    }

    func testCreateFileReturningFalseIsVisibleAndRecoverable() throws {
        let fixture = try LogPersistenceFixture()
        defer { fixture.remove() }
        // ensureDirectoriesExist 会跳过已存在的路径；父目录被普通文件占用，
        // 日志路径本身不存在，使 createFile 返回 false，而非权限相关的偶发错误。
        try FileManager.default.removeItem(at: fixture.storage.logsDirectoryURL)
        try Data("blocked parent".utf8).write(to: fixture.storage.logsDirectoryURL)

        _ = fixture.reader.append(stream: .stdout, message: "creation failed")
        _ = fixture.reader.append(stream: .stdout, message: "creation still failed")

        let warning = try XCTUnwrap(fixture.reader.storageErrorMessage)
        XCTAssertTrue(warning.contains("无法创建日志文件"))
        XCTAssertEqual(fixture.warnings.count, 1)
        XCTAssertEqual(fixture.reader.snapshot().filter { $0.stream == .stdout }.count, 2)

        try FileManager.default.removeItem(at: fixture.storage.logsDirectoryURL)
        _ = fixture.reader.append(stream: .stdout, message: "creation recovered")
        XCTAssertNil(fixture.reader.storageErrorMessage)
        XCTAssertTrue(try String(contentsOf: fixture.storage.singBoxLogFileURL, encoding: .utf8)
            .contains("creation recovered\n"))
    }

    func testNormalRotationReplacesPreviousLogAndWritesNewLine() throws {
        let fixture = try LogPersistenceFixture(maxLogFileBytes: 1)
        defer { fixture.remove() }
        try Data("older history".utf8).write(to: fixture.previousLogURL)
        _ = fixture.reader.append(stream: .stdout, message: "first log")
        let firstDisk = try Data(contentsOf: fixture.storage.singBoxLogFileURL)

        _ = fixture.reader.append(stream: .stdout, message: "next log")

        XCTAssertNil(fixture.reader.storageErrorMessage)
        XCTAssertTrue(fixture.warnings.isEmpty)
        XCTAssertEqual(try Data(contentsOf: fixture.previousLogURL), firstDisk)
        let current = try String(contentsOf: fixture.storage.singBoxLogFileURL, encoding: .utf8)
        XCTAssertTrue(current.contains("next log\n"))
        XCTAssertFalse(current.contains("first log"))
    }

    func testBlockedRotationPreservesFilesAndRecovers() throws {
        let fixture = try LogPersistenceFixture(maxLogFileBytes: 1)
        defer { fixture.remove() }
        _ = fixture.reader.append(stream: .stdout, message: "before rotation")
        let original = try Data(contentsOf: fixture.storage.singBoxLogFileURL)
        try FileManager.default.createDirectory(at: fixture.previousLogURL, withIntermediateDirectories: false)
        let marker = fixture.previousLogURL.appendingPathComponent("keep.txt")
        try Data("do not delete".utf8).write(to: marker)

        _ = fixture.reader.append(stream: .stdout, message: "rotation failed")
        _ = fixture.reader.append(stream: .stdout, message: "rotation still failed")

        XCTAssertTrue(try XCTUnwrap(fixture.reader.storageErrorMessage).contains("日志轮转"))
        XCTAssertEqual(fixture.warnings.count, 1)
        XCTAssertEqual(try Data(contentsOf: fixture.storage.singBoxLogFileURL), original)
        XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), "do not delete")
        XCTAssertEqual(fixture.reader.snapshot().filter { $0.stream == .stdout }.count, 3)

        try FileManager.default.removeItem(at: fixture.previousLogURL)
        _ = fixture.reader.append(stream: .stdout, message: "rotation recovered")
        XCTAssertNil(fixture.reader.storageErrorMessage)
        XCTAssertEqual(try Data(contentsOf: fixture.previousLogURL), original)
        XCTAssertTrue(try String(contentsOf: fixture.storage.singBoxLogFileURL, encoding: .utf8)
            .contains("rotation recovered\n"))
    }
    func testOneThousandLinesReuseOneHandleAndKeepDefaultMemoryLimit() throws {
        let fixture = try LogPersistenceFixture()
        defer { fixture.remove() }

        for index in 0..<1_000 {
            _ = fixture.reader.append(stream: .stdout, message: "reuse \(index)")
        }
        fixture.reader.flushAndClose()

        XCTAssertEqual(fixture.reader.fileHandleOpenCount, 1)
        XCTAssertNil(fixture.reader.storageErrorMessage)
        XCTAssertTrue(fixture.warnings.isEmpty)
        let disk = try String(contentsOf: fixture.storage.singBoxLogFileURL, encoding: .utf8)
        XCTAssertEqual(disk.split(separator: "\n").count, 1_000)
        XCTAssertTrue(disk.contains("reuse 0\n"))
        XCTAssertTrue(disk.contains("reuse 999\n"))
        XCTAssertEqual(fixture.reader.snapshot().map(\.message), (500..<1_000).map { "reuse \($0)" })
    }

    func testFlushAndCloseIsIdempotentAndAppendReopensWithoutLosingHistory() throws {
        let fixture = try LogPersistenceFixture()
        defer { fixture.remove() }
        fixture.reader.flushAndClose()
        XCTAssertEqual(fixture.reader.fileHandleOpenCount, 0)
        _ = fixture.reader.append(stream: .stdout, message: "before close")
        let snapshot = fixture.reader.snapshot()

        fixture.reader.flushAndClose()
        fixture.reader.flushAndClose()
        XCTAssertEqual(fixture.reader.snapshot(), snapshot)
        XCTAssertEqual(fixture.reader.fileHandleOpenCount, 1)
        _ = fixture.reader.append(stream: .stderr, message: "ERROR after close")
        fixture.reader.flushAndClose()

        XCTAssertEqual(fixture.reader.fileHandleOpenCount, 2)
        XCTAssertNil(fixture.reader.storageErrorMessage)
        XCTAssertEqual(fixture.reader.recentErrorSummary(), "ERROR after close")
        let disk = try String(contentsOf: fixture.storage.singBoxLogFileURL, encoding: .utf8)
        XCTAssertEqual(disk.split(separator: "\n").count, 2)
        XCTAssertTrue(disk.contains("before close\n"))
        XCTAssertTrue(disk.contains("ERROR after close\n"))
    }

    func testRepeatedRotationAlwaysWritesToCurrentFile() throws {
        let fixture = try LogPersistenceFixture(maxLogFileBytes: 1)
        defer { fixture.remove() }
        for index in 0..<50 {
            _ = fixture.reader.append(stream: .stdout, message: "rotation \(index)")
        }
        fixture.reader.flushAndClose()

        XCTAssertEqual(fixture.reader.fileHandleOpenCount, 50)
        XCTAssertNil(fixture.reader.storageErrorMessage)
        XCTAssertEqual(fixture.reader.snapshot().count, 50)
        let previous = try String(contentsOf: fixture.previousLogURL, encoding: .utf8)
        let current = try String(contentsOf: fixture.storage.singBoxLogFileURL, encoding: .utf8)
        XCTAssertEqual(previous.split(separator: "\n").count, 1)
        XCTAssertEqual(current.split(separator: "\n").count, 1)
        XCTAssertTrue(previous.contains("rotation 48\n"))
        XCTAssertTrue(current.contains("rotation 49\n"))
    }

    func testExternalDeletionRecreatesLogInsteadOfWritingToUnlinkedHandle() throws {
        let fixture = try LogPersistenceFixture()
        defer { fixture.remove() }
        _ = fixture.reader.append(stream: .stdout, message: "before deletion")
        try FileManager.default.removeItem(at: fixture.storage.singBoxLogFileURL)

        _ = fixture.reader.append(stream: .stdout, message: "after deletion")
        fixture.reader.flushAndClose()

        XCTAssertEqual(fixture.reader.fileHandleOpenCount, 2)
        XCTAssertNil(fixture.reader.storageErrorMessage)
        let disk = try String(contentsOf: fixture.storage.singBoxLogFileURL, encoding: .utf8)
        XCTAssertEqual(disk.split(separator: "\n").count, 1)
        XCTAssertTrue(disk.contains("after deletion\n"))
        XCTAssertFalse(disk.contains("before deletion"))
        XCTAssertEqual(fixture.reader.snapshot().count, 2)
    }

    func testExternalReplacementReopensAndDoesNotWriteToRetiredFile() throws {
        let fixture = try LogPersistenceFixture()
        defer { fixture.remove() }
        _ = fixture.reader.append(stream: .stdout, message: "retired history")
        let original = try Data(contentsOf: fixture.storage.singBoxLogFileURL)
        let retiredURL = fixture.storage.logsDirectoryURL.appendingPathComponent("retired.log")
        try FileManager.default.moveItem(at: fixture.storage.singBoxLogFileURL, to: retiredURL)
        try Data("replacement history\n".utf8).write(to: fixture.storage.singBoxLogFileURL, options: .atomic)

        _ = fixture.reader.append(stream: .stdout, message: "replacement append")
        fixture.reader.flushAndClose()

        XCTAssertEqual(fixture.reader.fileHandleOpenCount, 2)
        XCTAssertNil(fixture.reader.storageErrorMessage)
        XCTAssertEqual(try Data(contentsOf: retiredURL), original)
        let disk = try String(contentsOf: fixture.storage.singBoxLogFileURL, encoding: .utf8)
        XCTAssertTrue(disk.hasPrefix("replacement history\n"))
        XCTAssertTrue(disk.contains("replacement append\n"))
        XCTAssertEqual(disk.split(separator: "\n").count, 2)
    }

    func testBlockingLogPathAfterNormalWriteClosesStaleHandleAndRecovers() throws {
        let fixture = try LogPersistenceFixture()
        defer { fixture.remove() }
        _ = fixture.reader.append(stream: .stdout, message: "normal write")
        let retiredURL = fixture.storage.logsDirectoryURL.appendingPathComponent("retired.log")
        let original = try Data(contentsOf: fixture.storage.singBoxLogFileURL)
        try FileManager.default.moveItem(at: fixture.storage.singBoxLogFileURL, to: retiredURL)
        try fixture.blockLogFilePath()

        _ = fixture.reader.append(stream: .stdout, message: "blocked write")
        fixture.reader.flushAndClose()
        _ = fixture.reader.append(stream: .stdout, message: "still blocked")

        XCTAssertNotNil(fixture.reader.storageErrorMessage)
        XCTAssertEqual(fixture.warnings.count, 1)
        XCTAssertEqual(try Data(contentsOf: retiredURL), original)
        XCTAssertEqual(fixture.reader.fileHandleOpenCount, 1)
        try FileManager.default.removeItem(at: fixture.storage.singBoxLogFileURL)
        _ = fixture.reader.append(stream: .stdout, message: "recovered write")
        XCTAssertNil(fixture.reader.storageErrorMessage)
        XCTAssertEqual(fixture.reader.fileHandleOpenCount, 2)
        XCTAssertTrue(try String(contentsOf: fixture.storage.singBoxLogFileURL, encoding: .utf8)
            .contains("recovered write\n"))
    }

    func testBlockingParentDirectoryAfterNormalWriteDoesNotWriteToDetachedFile() throws {
        let fixture = try LogPersistenceFixture()
        defer { fixture.remove() }
        _ = fixture.reader.append(stream: .stdout, message: "normal parent")
        let original = try Data(contentsOf: fixture.storage.singBoxLogFileURL)
        let retiredDirectory = fixture.storage.rootDirectoryURL.appendingPathComponent("retired-logs")
        try FileManager.default.moveItem(at: fixture.storage.logsDirectoryURL, to: retiredDirectory)
        try Data("blocked parent".utf8).write(to: fixture.storage.logsDirectoryURL)

        _ = fixture.reader.append(stream: .stdout, message: "parent blocked")
        _ = fixture.reader.append(stream: .stdout, message: "parent still blocked")

        XCTAssertTrue(try XCTUnwrap(fixture.reader.storageErrorMessage).contains("无法创建日志文件"))
        XCTAssertEqual(fixture.warnings.count, 1)
        XCTAssertEqual(try Data(contentsOf: retiredDirectory.appendingPathComponent("sing-box.log")), original)
        XCTAssertEqual(fixture.reader.fileHandleOpenCount, 1)
        try FileManager.default.removeItem(at: fixture.storage.logsDirectoryURL)
        _ = fixture.reader.append(stream: .stdout, message: "parent recovered")
        XCTAssertNil(fixture.reader.storageErrorMessage)
        XCTAssertEqual(fixture.reader.fileHandleOpenCount, 2)
        XCTAssertTrue(try String(contentsOf: fixture.storage.singBoxLogFileURL, encoding: .utf8)
            .contains("parent recovered\n"))
    }

    func testConcurrentAppendPersistsEveryLineWithOneHandle() throws {
        let fixture = try LogPersistenceFixture()
        defer { fixture.remove() }
        let concurrent = ConcurrentLogReader(reader: fixture.reader)

        DispatchQueue.concurrentPerform(iterations: 8) { worker in
            for index in 0..<250 {
                _ = concurrent.reader.append(stream: .stdout, message: "worker \(worker) line \(index)")
            }
        }
        fixture.reader.flushAndClose()

        XCTAssertEqual(fixture.reader.fileHandleOpenCount, 1)
        XCTAssertNil(fixture.reader.storageErrorMessage)
        XCTAssertTrue(fixture.warnings.isEmpty)
        XCTAssertEqual(fixture.reader.snapshot().count, 500)
        let disk = try String(contentsOf: fixture.storage.singBoxLogFileURL, encoding: .utf8)
        let messages = disk.split(separator: "\n").compactMap { line -> String? in
            guard let range = line.range(of: "] [INFO] ") else { return nil }
            return String(line[range.upperBound...])
        }
        XCTAssertEqual(disk.split(separator: "\n").count, 2_000)
        XCTAssertEqual(Set(messages), Set((0..<8).flatMap { worker in
            (0..<250).map { "worker \(worker) line \($0)" }
        }))
    }

    func testConcurrentFlushSnapshotAndClearRemainSerializedWithAppend() throws {
        let fixture = try LogPersistenceFixture()
        defer { fixture.remove() }
        let concurrent = ConcurrentLogReader(reader: fixture.reader)

        DispatchQueue.concurrentPerform(iterations: 8) { worker in
            for index in 0..<100 {
                _ = concurrent.reader.append(stream: .stdout, message: "lifecycle \(worker)-\(index)")
                if index.isMultiple(of: 10) { concurrent.reader.flushAndClose() }
                if index.isMultiple(of: 7) { _ = concurrent.reader.snapshot() }
                if index.isMultiple(of: 13) { concurrent.reader.clearInMemory() }
                if index.isMultiple(of: 17) { _ = concurrent.reader.recentErrorSummary() }
                _ = concurrent.reader.storageErrorMessage
            }
        }
        fixture.reader.flushAndClose()

        XCTAssertNil(fixture.reader.storageErrorMessage)
        XCTAssertLessThanOrEqual(fixture.reader.snapshot().count, 500)
        XCTAssertGreaterThan(fixture.reader.fileHandleOpenCount, 1)
        let disk = try String(contentsOf: fixture.storage.singBoxLogFileURL, encoding: .utf8)
        XCTAssertEqual(disk.split(separator: "\n").count, 800)
        for worker in 0..<8 {
            for index in 0..<100 {
                XCTAssertTrue(disk.contains("lifecycle \(worker)-\(index)\n"))
            }
        }
        fixture.reader.clearInMemory()
        XCTAssertTrue(fixture.reader.snapshot().isEmpty)
        _ = fixture.reader.append(stream: .stdout, message: "final append")
        XCTAssertEqual(fixture.reader.snapshot().map(\.message), ["final append"])
        XCTAssertNil(fixture.reader.storageErrorMessage)
    }

    func testCustomMemoryLimitAlsoBoundsFailureWarnings() throws {
        let fixture = try LogPersistenceFixture(maxInMemoryEntries: 3)
        defer { fixture.remove() }
        try fixture.blockLogFilePath()
        _ = fixture.reader.append(stream: .stdout, message: "first failure")
        XCTAssertEqual(fixture.warnings.count, 1)
        for index in 0..<20 {
            _ = fixture.reader.append(stream: .stdout, message: "bounded \(index)")
        }
        XCTAssertEqual(fixture.reader.snapshot().map(\.message), ["bounded 17", "bounded 18", "bounded 19"])
        XCTAssertNotNil(fixture.reader.storageErrorMessage)
        XCTAssertEqual(fixture.reader.fileHandleOpenCount, 0)
        fixture.reader.clearInMemory()
        XCTAssertTrue(fixture.reader.snapshot().isEmpty)
        _ = fixture.reader.append(stream: .stdout, message: "still failing after clear")
        XCTAssertEqual(fixture.reader.snapshot().map(\.message), ["still failing after clear"])
    }
}

// 测试跨线程传递的只有由其内部串行队列保护的 reader，不共享 fixture 的清理操作。
private struct ConcurrentLogReader: @unchecked Sendable {
    let reader: SingBoxLogReader
}

private final class LogPersistenceFixture {
    let storage: FileStorage
    let reader: SingBoxLogReader

    var previousLogURL: URL {
        storage.logsDirectoryURL.appendingPathComponent("sing-box.previous.log")
    }

    var warnings: [SingBoxLogEntry] {
        reader.snapshot().filter { $0.stream == .system }
    }

    init(maxLogFileBytes: UInt64 = 5 * 1024 * 1024, maxInMemoryEntries: Int = 500) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SingDeck-LogPersistenceTests-\(UUID().uuidString)", isDirectory: true)
        storage = FileStorage(rootDirectoryURL: root)
        reader = SingBoxLogReader(
            fileStorage: storage,
            maxInMemoryEntries: maxInMemoryEntries,
            maxLogFileBytes: maxLogFileBytes
        )
        do {
            try storage.ensureDirectoriesExist()
        } catch {
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }

    func blockLogFilePath() throws {
        try FileManager.default.createDirectory(
            at: storage.singBoxLogFileURL,
            withIntermediateDirectories: false
        )
    }

    func remove() {
        reader.flushAndClose()
        // 唯一 UUID 临时根目录；绝不使用默认 FileStorage 或真实应用数据。
        try? FileManager.default.removeItem(at: storage.rootDirectoryURL)
    }
}
