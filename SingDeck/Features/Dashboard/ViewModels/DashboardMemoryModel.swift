import Combine
import Foundation

/// 仪表盘内存采样与展示；仅此对象负责采样任务生命周期。
@MainActor
final class DashboardMemoryModel: ObservableObject {
    @Published private(set) var memorySnapshot: ProcessMemorySnapshot?

    private let proxyService: ProxyService
    private let readSnapshot: (Int32?) -> ProcessMemorySnapshot
    private var cancellables: Set<AnyCancellable> = []
    private var samplingTask: Task<Void, Never>?

    init(
        proxyService: ProxyService,
        memoryReader: ProcessMemoryReader = ProcessMemoryReader(),
        samplingEnabled: Bool = true,
        snapshotProvider: ((Int32?) -> ProcessMemorySnapshot)? = nil
    ) {
        self.proxyService = proxyService
        self.readSnapshot = snapshotProvider ?? { memoryReader.read(corePID: $0) }
        proxyService.statePublisher
            .sink { [weak self] state in self?.refresh(state: state) }
            .store(in: &cancellables)
        if samplingEnabled {
            samplingTask = Task { [weak self] in
                while !Task.isCancelled {
                    self?.refresh()
                    do {
                        try await Task.sleep(nanoseconds: 3_000_000_000)
                    } catch {
                        return
                    }
                }
            }
        }
    }

    deinit {
        samplingTask?.cancel()
    }

    func refresh(state: SingBoxProcessState? = nil) {
        let state = state ?? proxyService.processState
        memorySnapshot = readSnapshot(state.processIdentifier)
    }

    var applicationMemoryText: String {
        memorySnapshot?.applicationBytes?.formattedByteCount() ?? "—"
    }

    var coreMemoryText: String {
        memorySnapshot?.coreBytes?.formattedByteCount() ?? "—"
    }

    var totalMemoryText: String {
        memorySnapshot?.totalBytes.formattedByteCount() ?? "—"
    }

    var memoryUsageText: String {
        guard let snapshot = memorySnapshot else { return "正在读取" }
        return String(format: "占系统物理内存 %.1f%%", snapshot.systemUsageFraction * 100)
    }

    var memoryUsageFraction: Double {
        memorySnapshot?.systemUsageFraction ?? 0
    }
}
