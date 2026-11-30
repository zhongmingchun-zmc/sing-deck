import Foundation

/// 实时速率快照（单位：字节/秒），来自 `/traffic` 或 WebSocket 推送。
struct TrafficSnapshot: Equatable, Sendable {
    let uploadBytesPerSecond: Int64
    let downloadBytesPerSecond: Int64
    let receivedAt: Date

    init(uploadBytesPerSecond: Int64, downloadBytesPerSecond: Int64, receivedAt: Date = Date()) {
        self.uploadBytesPerSecond = uploadBytesPerSecond
        self.downloadBytesPerSecond = downloadBytesPerSecond
        self.receivedAt = receivedAt
    }

    static let zero = TrafficSnapshot(uploadBytesPerSecond: 0, downloadBytesPerSecond: 0)
}

/// 累计流量与内存占用，来自 `/connections` 顶层字段。
struct TrafficTotals: Equatable, Sendable {
    let uploadTotal: Int64
    let downloadTotal: Int64
    let memoryBytes: Int64

    static let zero = TrafficTotals(uploadTotal: 0, downloadTotal: 0, memoryBytes: 0)
}

extension Int64 {
    /// 以 KB/MB/GB 形式展示字节数。
    func formattedByteCount() -> String {
        guard self != 0 else { return "0 KB" }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .binary
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        return formatter.string(fromByteCount: self)
    }

    /// 以 KB/s、MB/s 形式展示速率。
    func formattedRate() -> String {
        guard self != 0 else { return "0 KB/s" }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .binary
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        return formatter.string(fromByteCount: self) + "/s"
    }
}
