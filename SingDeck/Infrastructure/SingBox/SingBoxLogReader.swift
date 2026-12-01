import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// 负责将捕获的内核日志持久化到 `logs/sing-box.log`，并维护内存日志缓冲。
final class SingBoxLogReader {
    private let fileStorage: FileStorage
    private let maxInMemoryEntries: Int
    private let maxLogFileBytes: UInt64
    private let queue: DispatchQueue
    private let dateFormatter: ISO8601DateFormatter

    private var entries: [SingBoxLogEntry] = []
    private var storageErrorMessageLocked: String?
    // 句柄、文件身份和诊断计数只在 queue 上访问。
    private var fileHandle: FileHandle?
    private var fileIdentity: FileIdentity?
    private var fileHandleOpenCountLocked = 0

    /// 内部诊断：实际成功打开句柄的次数，不参与 UI 或业务逻辑。
    var fileHandleOpenCount: Int {
        queue.sync { fileHandleOpenCountLocked }
    }

    private struct FileIdentity: Equatable {
        let device: UInt64
        let inode: UInt64
    }

    /// 最近一次日志持久化失败；一次完整写入成功后清除。所有访问都由日志队列串行化。
    var storageErrorMessage: String? {
        queue.sync { storageErrorMessageLocked }
    }

    var logFileURL: URL {
        fileStorage.singBoxLogFileURL
    }

    init(
        fileStorage: FileStorage,
        maxInMemoryEntries: Int = 500,
        maxLogFileBytes: UInt64 = 5 * 1024 * 1024
    ) {
        self.fileStorage = fileStorage
        self.maxInMemoryEntries = maxInMemoryEntries
        self.maxLogFileBytes = maxLogFileBytes
        self.queue = DispatchQueue(label: "com.zhongmingchun.SingDeck.SingBoxLogReader")

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        self.dateFormatter = formatter
    }

    deinit {
        // 同步 API 的调用结束后才会释放 self；此时没有仍访问 self 的队列任务。
        // 不使用 queue.sync，避免最后一个引用在日志队列上释放时自锁。
        try? closeFileHandleLocked()
    }

    /// 同步刷盘并释放句柄；后续 append 会重新打开，不清空内存日志。
    func flushAndClose() {
        queue.sync {
            do {
                try closeFileHandleLocked()
            } catch {
                recordStorageFailureLocked(error)
            }
        }
    }

    /// 追加日志到内存缓冲和磁盘文件，并返回更新后的内存快照。
    func append(stream: SingBoxLogStream, message: String) -> [SingBoxLogEntry] {
        let entry = SingBoxLogEntry(stream: stream, message: message)
        return queue.sync {
            appendToMemoryLocked(entry)
            writeToDiskLocked(entry)
            return entries
        }
    }

    func snapshot() -> [SingBoxLogEntry] {
        queue.sync { entries }
    }

    /// 清空内存缓冲（不删除磁盘历史日志，以免误删排查记录）。
    func clearInMemory() {
        queue.sync {
            entries.removeAll(keepingCapacity: true)
        }
    }

    /// 提取最近若干条关键错误日志（优先 FATAL/ERROR 级别，无则按需回退至最近 stderr）。
    func recentErrorSummary(limit: Int = 4, preferErrorKeywordsOnly: Bool = false) -> String {
        queue.sync {
            let criticalLines = entries
                .filter { $0.level == .fatal || $0.level == .error }
                .map(\.message)
            if !criticalLines.isEmpty {
                return criticalLines.suffix(limit).joined(separator: "\n")
            }
            if preferErrorKeywordsOnly {
                return ""
            }
            let stderrMessages = entries
                .filter { $0.stream == .stderr }
                .map(\.message)
            if !stderrMessages.isEmpty {
                return stderrMessages.suffix(limit).joined(separator: "\n")
            }
            return entries.suffix(limit).map(\.message).joined(separator: "\n")
        }
    }

    private func appendToMemoryLocked(_ entry: SingBoxLogEntry) {
        entries.append(entry)
        if entries.count > maxInMemoryEntries {
            entries.removeFirst(entries.count - maxInMemoryEntries)
        }
    }

    private struct StorageFailure: LocalizedError {
        let errorDescription: String?

        init(_ message: String) {
            errorDescription = message
        }
    }

    private func writeToDiskLocked(_ entry: SingBoxLogEntry) {
        do {
            try fileStorage.ensureDirectoriesExist()
            try rotateIfNeededLocked()
            let handle = try openFileHandleIfNeededLocked()
            let formattedLine = "[\(dateFormatter.string(from: entry.timestamp))] [\(entry.level.tag)] \(entry.message)\n"
            // 外部截断或追加后仍定位到当前末尾；复用句柄，不逐行 open/close。
            do {
                try handle.seekToEnd()
            } catch {
                throw StorageFailure("定位日志文件末尾失败：\(error.localizedDescription)")
            }
            do {
                try handle.write(contentsOf: Data(formattedLine.utf8))
            } catch {
                throw StorageFailure("写入日志文件失败：\(error.localizedDescription)")
            }
            storageErrorMessageLocked = nil
        } catch {
            // 路径堵塞、写入失败等情况下立即丢弃旧句柄，恢复后重新打开。
            var failure = error.localizedDescription
            do {
                try closeFileHandleLocked()
            } catch {
                failure += "；\(error.localizedDescription)"
            }
            recordStorageFailureLocked(StorageFailure(failure))
        }
    }

    private func recordStorageFailureLocked(_ error: Error) {
        let shouldWarn = storageErrorMessageLocked == nil
        let warning = "日志持久化失败，内核继续运行，日志仍保留在内存缓冲中：\(error.localizedDescription)"
        storageErrorMessageLocked = warning
        if shouldWarn {
            // 只写内存，避免磁盘故障导致递归写盘；连续失败仅提示一次。
            appendToMemoryLocked(SingBoxLogEntry(stream: .system, message: warning))
        }
    }

    /// 即使 synchronize 失败也尝试 close；两种错误都可见，且不再复用失败句柄。
    private func closeFileHandleLocked() throws {
        guard let handle = fileHandle else { return }
        fileHandle = nil
        fileIdentity = nil
        var failure: String?
        do {
            try handle.synchronize()
        } catch {
            failure = "同步日志文件失败：\(error.localizedDescription)"
        }
        do {
            try handle.close()
        } catch {
            let closeFailure = "关闭日志文件失败：\(error.localizedDescription)"
            failure = failure.map { "\($0)；\(closeFailure)" } ?? closeFailure
        }
        if let failure {
            throw StorageFailure(failure)
        }
    }

    private func identityLocked(from attributes: [FileAttributeKey: Any]) throws -> FileIdentity {
        guard let device = attributes[.systemNumber] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber else {
            throw StorageFailure("无法读取日志文件身份：\(logFileURL.path)")
        }
        return FileIdentity(device: device.uint64Value, inode: inode.uint64Value)
    }

    private func openFileHandleIfNeededLocked() throws -> FileHandle {
        if let fileHandle { return fileHandle }
        let fileManager = FileManager.default
        if !fileManager.fileExists(atPath: logFileURL.path) {
            guard fileManager.createFile(atPath: logFileURL.path, contents: nil) else {
                throw StorageFailure("无法创建日志文件：\(logFileURL.path)")
            }
        }
        let handle = try FileHandle(forWritingTo: logFileURL)
        fileHandleOpenCountLocked += 1
        // 先纳入统一清理路径；即使身份检查失败，close 错误也不会被忽略。
        fileHandle = handle
        var descriptorAttributes = stat()
        guard fstat(handle.fileDescriptor, &descriptorAttributes) == 0 else {
            throw StorageFailure("无法读取日志句柄身份：\(logFileURL.path)")
        }
        let openedIdentity = FileIdentity(
            device: UInt64(descriptorAttributes.st_dev),
            inode: UInt64(descriptorAttributes.st_ino)
        )
        let pathAttributes = try fileManager.attributesOfItem(atPath: logFileURL.path)
        guard pathAttributes[.type] as? FileAttributeType == .typeRegular,
              try identityLocked(from: pathAttributes) == openedIdentity else {
            throw StorageFailure("打开期间日志文件路径已改变：\(logFileURL.path)")
        }
        fileIdentity = openedIdentity
        return handle
    }

    private func rotateIfNeededLocked() throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: logFileURL.path) else {
            // 外部删除：不能继续向已 unlink 的 inode 写入。
            try closeFileHandleLocked()
            return
        }
        let attributes = try fileManager.attributesOfItem(atPath: logFileURL.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            throw StorageFailure("日志文件路径不是普通文件：\(logFileURL.path)")
        }
        // 每次写入检查路径身份（仅 stat，无 open），检测外部替换和父目录替换。
        if fileHandle != nil, try identityLocked(from: attributes) != fileIdentity {
            try closeFileHandleLocked()
        }
        guard let fileSize = attributes[.size] as? UInt64 else {
            throw StorageFailure("无法读取日志文件大小：\(logFileURL.path)")
        }
        guard fileSize >= maxLogFileBytes else {
            return
        }

        let rotatedURL = fileStorage.logsDirectoryURL.appendingPathComponent("sing-box.previous.log", isDirectory: false)
        if fileManager.fileExists(atPath: rotatedURL.path) {
            let rotatedAttributes = try fileManager.attributesOfItem(atPath: rotatedURL.path)
            guard rotatedAttributes[.type] as? FileAttributeType == .typeRegular else {
                // 不为轮转递归删除意外占用该路径的目录。
                throw StorageFailure("日志轮转目标不是普通文件：\(rotatedURL.path)")
            }
        }
        // 移动前刷盘并关闭，避免后续日志写入 previous 文件。
        try closeFileHandleLocked()
        if fileManager.fileExists(atPath: rotatedURL.path) {
            try fileManager.removeItem(at: rotatedURL)
        }
        try fileManager.moveItem(at: logFileURL, to: rotatedURL)
    }
}
