import Darwin
import Foundation

/// SingDeck 应用与 sing-box 内核的真实物理内存占用快照。
struct ProcessMemorySnapshot: Equatable, Sendable {
    let applicationBytes: Int64?
    let coreBytes: Int64?
    let physicalMemoryBytes: Int64
    let capturedAt: Date

    var totalBytes: Int64 {
        (applicationBytes ?? 0) + (coreBytes ?? 0)
    }

    var systemUsageFraction: Double {
        guard physicalMemoryBytes > 0 else { return 0 }
        return min(1, Double(totalBytes) / Double(physicalMemoryBytes))
    }
}

/// 通过 `proc_pid_rusage` 读取当前用户可访问进程的物理足迹。
struct ProcessMemoryReader: Sendable {
    func read(corePID: Int32?) -> ProcessMemorySnapshot {
        ProcessMemorySnapshot(
            applicationBytes: footprint(for: getpid()),
            coreBytes: corePID.flatMap(footprint(for:)),
            physicalMemoryBytes: Int64(ProcessInfo.processInfo.physicalMemory),
            capturedAt: Date()
        )
    }

    private func footprint(for pid: Int32) -> Int64? {
        guard pid > 0 else { return nil }

        var info = rusage_info_current()
        let result = withUnsafeMutablePointer(to: &info) { pointer -> Int32 in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                proc_pid_rusage(pid, RUSAGE_INFO_CURRENT, rebound)
            }
        }
        guard result == 0 else { return nil }
        let footprint = info.ri_phys_footprint
        return footprint > UInt64(Int64.max) ? Int64.max : Int64(footprint)
    }
}
