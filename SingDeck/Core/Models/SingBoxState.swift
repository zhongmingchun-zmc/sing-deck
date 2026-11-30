import Foundation

/// sing-box 内核进程生命周期状态。
enum SingBoxProcessState: Equatable, Sendable {
    case stopped
    case starting
    case running(pid: Int32, startedAt: Date)
    case stopping
    case failed(String)
    case unexpectedExit(exitCode: Int32, reason: String)

    var isRunning: Bool {
        if case .running = self {
            return true
        }
        return false
    }

    var isTransitioning: Bool {
        switch self {
        case .starting, .stopping:
            return true
        default:
            return false
        }
    }

    var canStart: Bool {
        switch self {
        case .stopped, .failed, .unexpectedExit:
            return true
        case .starting, .running, .stopping:
            return false
        }
    }

    var canStop: Bool {
        switch self {
        case .starting, .running:
            return true
        case .stopped, .stopping, .failed, .unexpectedExit:
            return false
        }
    }

    var displayLabel: String {
        switch self {
        case .stopped:
            return "已停止"
        case .starting:
            return "启动中"
        case .running:
            return "运行中"
        case .stopping:
            return "停止中"
        case .failed:
            return "启动失败"
        case .unexpectedExit:
            return "异常退出"
        }
    }

    var detailMessage: String {
        switch self {
        case .stopped:
            return "内核未运行"
        case .starting:
            return "正在启动 sing-box 内核进程…"
        case .running(let pid, _):
            return "进程运行正常（PID: \(pid)）"
        case .stopping:
            return "正在停止 sing-box 内核进程…"
        case .failed(let message):
            return message
        case .unexpectedExit(let exitCode, let reason):
            if reason.isEmpty {
                return "进程异常退出（退出码: \(exitCode)）"
            }
            return "进程异常退出（退出码: \(exitCode)）：\(reason)"
        }
    }

    var processIdentifier: Int32? {
        if case .running(let pid, _) = self {
            return pid
        }
        return nil
    }
}

/// 日志来源流。
enum SingBoxLogStream: String, Equatable, Sendable {
    case stdout
    case stderr
    case system

    var tag: String {
        switch self {
        case .stdout:
            return "OUT"
        case .stderr:
            return "ERR"
        case .system:
            return "SYS"
        }
    }
}

/// 内核日志真实级别（从 sing-box 输出文本解析，避免把 stderr 中的 INFO/DEBUG 误标为错误）。
enum SingBoxLogLevel: String, Equatable, Sendable, CaseIterable {
    case trace
    case debug
    case info
    case warn
    case error
    case fatal
    case system

    var tag: String {
        switch self {
        case .trace:
            return "TRACE"
        case .debug:
            return "DEBUG"
        case .info:
            return "INFO"
        case .warn:
            return "WARN"
        case .error:
            return "ERROR"
        case .fatal:
            return "FATAL"
        case .system:
            return "SYS"
        }
    }

    /// 解析 sing-box 常见日志前缀（如 `INFO[0000] ...`、`+0800 2026-11-27 21:05:59 WARN ...`）。
    static func parse(from message: String, stream: SingBoxLogStream) -> SingBoxLogLevel {
        if stream == .system {
            return .system
        }

        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = trimmed.split(whereSeparator: \.isWhitespace)

        // 优先检查行首 token（如 `INFO[0000]`、`FATAL[0001]`）及带时间前缀后的级别 token（最多前 4 个词）。
        for token in tokens.prefix(4) {
            let normalized = token.uppercased()
            if normalized == "FATAL" || normalized.hasPrefix("FATAL[") || normalized == "PANIC" || normalized.hasPrefix("PANIC[") {
                return .fatal
            }
            if normalized == "ERROR" || normalized.hasPrefix("ERROR[") {
                return .error
            }
            if normalized == "WARN" || normalized.hasPrefix("WARN[") || normalized == "WARNING" || normalized.hasPrefix("WARNING[") {
                return .warn
            }
            if normalized == "INFO" || normalized.hasPrefix("INFO[") {
                return .info
            }
            if normalized == "DEBUG" || normalized.hasPrefix("DEBUG[") {
                return .debug
            }
            if normalized == "TRACE" || normalized.hasPrefix("TRACE[") {
                return .trace
            }
        }

        return stream == .stderr ? .error : .info
    }
}

/// 单条内核日志记录。
struct SingBoxLogEntry: Identifiable, Equatable, Sendable {
    let id: UUID
    let timestamp: Date
    let stream: SingBoxLogStream
    let level: SingBoxLogLevel
    let message: String

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        stream: SingBoxLogStream,
        level: SingBoxLogLevel? = nil,
        message: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.stream = stream
        self.level = level ?? SingBoxLogLevel.parse(from: message, stream: stream)
        self.message = message
    }
}

/// 配置校验结果。
struct SingBoxCheckResult: Equatable, Sendable {
    let isValid: Bool
    let exitCode: Int32
    let configPath: String
    let output: String
    let checkedAt: Date

    init(
        isValid: Bool,
        exitCode: Int32,
        configPath: String,
        output: String,
        checkedAt: Date = Date()
    ) {
        self.isValid = isValid
        self.exitCode = exitCode
        self.configPath = configPath
        self.output = output
        self.checkedAt = checkedAt
    }
}

/// 本地 sing-box 可执行文件检查信息。
struct SingBoxBinaryInfo: Equatable, Sendable {
    let executableURL: URL
    let exists: Bool
    let isExecutable: Bool
    let version: String?
    let rawVersionOutput: String?
    let errorMessage: String?

    var isReady: Bool {
        exists && isExecutable
    }
}
