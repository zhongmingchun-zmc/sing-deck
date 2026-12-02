import Combine
import Foundation

enum ConnectionFilter: String, CaseIterable, Identifiable {
    case all
    case tcp
    case udp
    case proxy
    case direct
    case ruled

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all:
            return "全部"
        case .tcp:
            return "TCP"
        case .udp:
            return "UDP"
        case .proxy:
            return "代理"
        case .direct:
            return "DIRECT"
        case .ruled:
            return "命中规则"
        }
    }

    var systemImage: String {
        switch self {
        case .all:
            return "line.3.horizontal.decrease.circle"
        case .tcp:
            return "arrow.left.arrow.right"
        case .udp:
            return "dot.radiowaves.left.and.right"
        case .proxy:
            return "network"
        case .direct:
            return "arrow.forward"
        case .ruled:
            return "list.bullet.rectangle"
        }
    }

    func matches(_ connection: ClashConnection) -> Bool {
        switch self {
        case .all:
            return true
        case .tcp:
            return connection.network.caseInsensitiveCompare("tcp") == .orderedSame
        case .udp:
            return connection.network.caseInsensitiveCompare("udp") == .orderedSame
        case .proxy:
            return connection.outbound.caseInsensitiveCompare("DIRECT") != .orderedSame
        case .direct:
            return connection.outbound.caseInsensitiveCompare("DIRECT") == .orderedSame
        case .ruled:
            return !connection.rule.isEmpty || !connection.rulePayload.isEmpty
        }
    }
}

enum ConnectionSort: String, CaseIterable, Identifiable {
    case newest
    case traffic
    case upload
    case download
    case duration
    case host

    var id: String { rawValue }

    var title: String {
        switch self {
        case .newest:
            return "最新连接"
        case .traffic:
            return "总流量"
        case .upload:
            return "上传流量"
        case .download:
            return "下载流量"
        case .duration:
            return "连接时长"
        case .host:
            return "主机名称"
        }
    }
}

/// 连接页视图模型：活动连接、累计流量与关闭连接。
@MainActor
final class ConnectionsViewModel: ObservableObject {
    @Published private(set) var status: ClashAPIStatus
    @Published private(set) var connections: [ClashConnection] = []
    @Published private(set) var totals: TrafficTotals = .zero
    @Published private(set) var lastUpdatedAt: Date?
    @Published private(set) var isRefreshing = false
    @Published private(set) var isClosingSelection = false
    @Published private(set) var isClosingAll = false
    @Published private(set) var errorMessage: String?
    @Published var selection: Set<ClashConnection.ID> = []
    @Published var filter: ConnectionFilter = .all {
        didSet { pruneSelection() }
    }
    @Published var searchText = "" {
        didSet { pruneSelection() }
    }
    @Published var sort: ConnectionSort = .newest

    private let clashAPIService: ClashAPIService
    private var cancellables: Set<AnyCancellable> = []

    init(clashAPIService: ClashAPIService) {
        self.clashAPIService = clashAPIService
        self.status = clashAPIService.status
        self.connections = clashAPIService.connections
        self.totals = clashAPIService.totals
        self.lastUpdatedAt = clashAPIService.lastUpdatedAt
        bindService()
    }

    var isConnected: Bool {
        status == .connected
    }

    var canClose: Bool {
        isConnected && !selection.isEmpty && !isClosingSelection
    }

    var canCloseAll: Bool {
        isConnected && !connections.isEmpty && !isClosingAll
    }

    var visibleConnections: [ClashConnection] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = connections.filter { connection in
            guard filter.matches(connection) else { return false }
            guard !query.isEmpty else { return true }
            return searchableText(for: connection).localizedCaseInsensitiveContains(query)
        }
        return filtered.sorted(by: sort.comparator)
    }

    var selectedConnection: ClashConnection? {
        guard selection.count == 1, let id = selection.first else { return nil }
        return connections.first { $0.id == id }
    }

    var hasActiveFilters: Bool {
        filter != .all || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var statusBadgeStyle: StatusBadge.Style {
        switch status {
        case .connected:
            return .positive
        case .connecting, .reconnecting:
            return .warning
        case .failed:
            return .negative
        case .idle:
            return .inactive
        }
    }

    var uploadTotalText: String {
        totals.uploadTotal.formattedByteCount()
    }

    var downloadTotalText: String {
        totals.downloadTotal.formattedByteCount()
    }

    var memoryText: String {
        totals.memoryBytes.formattedByteCount()
    }

    func count(for filter: ConnectionFilter) -> Int {
        connections.filter(filter.matches).count
    }

    func refresh() {
        if clashAPIService.isBootstrapMode {
            errorMessage = nil
            return
        }
        guard !isRefreshing else { return }
        errorMessage = nil
        isRefreshing = true
        Task {
            defer { isRefreshing = false }
            do {
                try await clashAPIService.refreshConnections()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func reconnect() {
        if clashAPIService.isBootstrapMode {
            errorMessage = nil
            return
        }
        errorMessage = nil
        clashAPIService.reconnect()
    }

    func close(ids: Set<ClashConnection.ID>) {
        guard !ids.isEmpty, !isClosingSelection else { return }
        errorMessage = nil
        isClosingSelection = true
        Task {
            defer { isClosingSelection = false }
            do {
                for id in ids {
                    try await clashAPIService.closeConnection(id: id)
                }
                selection.subtract(ids)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func closeSelected() {
        close(ids: selection)
    }

    func clearFilters() {
        searchText = ""
        filter = .all
    }

    func closeAll() {
        guard !isClosingAll else { return }
        errorMessage = nil
        isClosingAll = true
        Task {
            defer { isClosingAll = false }
            do {
                try await clashAPIService.closeAllConnections()
                selection.removeAll()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func formattedBytes(_ bytes: Int64) -> String {
        bytes.formattedByteCount()
    }

    func formattedDuration(_ connection: ClashConnection) -> String {
        guard let duration = connection.duration, duration >= 0 else { return "—" }
        let totalSeconds = Int(duration)
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        if minutes > 0 {
            return "\(minutes)m \(seconds)s"
        }
        return "\(seconds)s"
    }

    static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private func searchableText(for connection: ClashConnection) -> String {
        [
            connection.domain,
            connection.sourceAddress,
            connection.destinationAddress,
            connection.network,
            connection.connectionType,
            connection.outbound,
            connection.chains.joined(separator: " "),
            connection.rule,
            connection.rulePayload,
            connection.metadata.dnsMode,
            connection.metadata.processPath
        ]
        .compactMap { $0 }
        .joined(separator: " ")
    }

    private func pruneSelection() {
        let visibleIDs = Set(visibleConnections.map(\.id))
        selection = selection.intersection(visibleIDs)
    }

    private func bindService() {
        clashAPIService.$status
            .combineLatest(
                clashAPIService.$connections,
                clashAPIService.$totals,
                clashAPIService.$lastUpdatedAt
            )
            .map { _ in () }
            .receive(on: RunLoop.main)
            .throttle(
                for: .milliseconds(250),
                scheduler: RunLoop.main,
                latest: true
            )
            .sink { [weak self] in
                self?.syncFromService()
            }
            .store(in: &cancellables)
    }

    private func syncFromService() {
        let newStatus = clashAPIService.status
        if status != newStatus {
            status = newStatus
        }

        let newConnections = clashAPIService.connections
        if connections != newConnections {
            connections = newConnections
            if !selection.isEmpty {
                let validIDs = Set(newConnections.map(\.id))
                selection = selection.intersection(validIDs)
                pruneSelection()
            }
        }

        let newTotals = clashAPIService.totals
        if totals != newTotals {
            totals = newTotals
        }

        let newDate = clashAPIService.lastUpdatedAt
        if lastUpdatedAt != newDate {
            lastUpdatedAt = newDate
        }
    }
}

private extension ConnectionSort {
    var comparator: (ClashConnection, ClashConnection) -> Bool {
        switch self {
        case .newest:
            return { lhs, rhs in
                switch (lhs.startedAt, rhs.startedAt) {
                case let (left?, right?):
                    if left == right {
                        return lhs.domain.localizedStandardCompare(rhs.domain) == .orderedAscending
                    }
                    return left > right
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                case (nil, nil):
                    return lhs.domain.localizedStandardCompare(rhs.domain) == .orderedAscending
                }
            }
        case .traffic:
            return numericComparator { $0.totalBytes }
        case .upload:
            return numericComparator { $0.upload }
        case .download:
            return numericComparator { $0.download }
        case .duration:
            return numericComparator { Int64($0.duration ?? 0) }
        case .host:
            return { lhs, rhs in
                lhs.domain.localizedStandardCompare(rhs.domain) == .orderedAscending
            }
        }
    }

    func numericComparator(_ value: @escaping (ClashConnection) -> Int64)
        -> (ClashConnection, ClashConnection) -> Bool {
        return { lhs, rhs in
            let left = value(lhs)
            let right = value(rhs)
            if left == right {
                return lhs.domain.localizedStandardCompare(rhs.domain) == .orderedAscending
            }
            return left > right
        }
    }
}
