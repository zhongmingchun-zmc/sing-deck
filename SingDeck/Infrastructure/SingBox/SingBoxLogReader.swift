import Foundation

/// 负责将捕获的内核日志持久化到 `logs/sing-box.log`，并维护内存日志缓冲。
final class SingBoxLogReader {
    private let fileStorage: FileStorage
    private let maxInMemoryEntries: Int
    private let maxLogFileBytes: UInt64
    private let queue: DispatchQueue
    private let dateFormatter: ISO8601DateFormatter

    private var entries: [SingBoxLogEntry] = []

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

    /// 追加日志到内存缓冲和磁盘文件，并返回更新后的内存快照。
    func append(stream: SingBoxLogStream, message: String) -> [SingBoxLogEntry] {
        let entry = SingBoxLogEntry(stream: stream, message: message)
        return queue.sync {
            entries.append(entry)
            if entries.count > maxInMemoryEntries {
                entries.removeFirst(entries.count - maxInMemoryEntries)
            }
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

    private func writeToDiskLocked(_ entry: SingBoxLogEntry) {
        do {
            try fileStorage.ensureDirectoriesExist()
            rotateIfNeededLocked()

            let formattedLine = "[\(dateFormatter.string(from: entry.timestamp))] [\(entry.level.tag)] \(entry.message)\n"
            guard let data = formattedLine.data(using: .utf8) else {
                return
            }

            let fileManager = FileManager.default
            if !fileManager.fileExists(atPath: logFileURL.path) {
                fileManager.createFile(atPath: logFileURL.path, contents: data)
            } else {
                let handle = try FileHandle(forWritingTo: logFileURL)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
            }
        } catch {
            // 磁盘日志写入失败不应中断内核运行。
        }
    }

    private func rotateIfNeededLocked() {
        let fileManager = FileManager.default
        guard let attributes = try? fileManager.attributesOfItem(atPath: logFileURL.path),
              let fileSize = attributes[.size] as? UInt64,
              fileSize >= maxLogFileBytes else {
            return
        }

        let rotatedURL = fileStorage.logsDirectoryURL.appendingPathComponent("sing-box.previous.log", isDirectory: false)
        try? fileManager.removeItem(at: rotatedURL)
        try? fileManager.moveItem(at: logFileURL, to: rotatedURL)
    }
}
