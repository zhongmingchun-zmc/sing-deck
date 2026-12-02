import Combine
import Foundation

/// 日志面板专用状态：仅在面板可见时观察日志，并合并高频写入。
@MainActor
final class DashboardLogsModel: ObservableObject {
    @Published private(set) var entries: [SingBoxLogEntry]

    private let proxyService: ProxyService
    private let clipboard: any ClipboardWriting
    private var subscription: AnyCancellable?

    init(
        proxyService: ProxyService,
        clipboard: any ClipboardWriting
    ) {
        self.proxyService = proxyService
        self.clipboard = clipboard
        self.entries = proxyService.logs
    }

    func start() {
        entries = proxyService.logs
        guard subscription == nil else { return }
        subscription = proxyService.logUpdatesPublisher
            .throttle(
                for: .milliseconds(250),
                scheduler: RunLoop.main,
                latest: true
            )
            .removeDuplicates()
            .sink { [weak self] entries in
                self?.entries = entries
            }
    }

    func stop() {
        subscription = nil
    }

    func clear() {
        proxyService.clearLogs()
        entries = []
    }

    func copyToPasteboard() {
        let formatter = Self.timeFormatter
        let content = entries
            .map {
                "[\(formatter.string(from: $0.timestamp))] [\($0.level.tag)] \($0.message)"
            }
            .joined(separator: "\n")
        clipboard.writeString(content)
    }

    func formattedTimestamp(_ date: Date) -> String {
        Self.timeFormatter.string(from: date)
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()
}
