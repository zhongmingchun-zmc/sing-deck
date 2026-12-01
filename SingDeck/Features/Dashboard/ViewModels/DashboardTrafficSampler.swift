import Combine
import Foundation

/// 仪表盘流量采样：只保存历史与峰值，当前速率和累计量仍读取 API 事实源。
@MainActor
final class DashboardTrafficSampler: ObservableObject {
    struct TrafficSample: Identifiable, Equatable {
        let id: UUID
        let receivedAt: Date
        let uploadBytesPerSecond: Int64
        let downloadBytesPerSecond: Int64

        init(
            id: UUID = UUID(),
            receivedAt: Date,
            uploadBytesPerSecond: Int64,
            downloadBytesPerSecond: Int64
        ) {
            self.id = id
            self.receivedAt = receivedAt
            self.uploadBytesPerSecond = uploadBytesPerSecond
            self.downloadBytesPerSecond = downloadBytesPerSecond
        }
    }

    @Published private(set) var trafficSamples: [TrafficSample] = []
    @Published private(set) var peakUploadBytesPerSecond: Int64 = 0
    @Published private(set) var peakDownloadBytesPerSecond: Int64 = 0

    private let proxyService: ProxyService
    private let clashAPIService: ClashAPIService
    private let maximumSampleCount: Int
    /// 采样窗口由状态事件提前收口，避免 willSet 期间 API teardown 的零速率回填历史。
    private var acceptsTrafficForCurrentRun = false
    private var cancellables: Set<AnyCancellable> = []

    init(proxyService: ProxyService, clashAPIService: ClashAPIService, maximumSampleCount: Int = 60) {
        self.proxyService = proxyService
        self.clashAPIService = clashAPIService
        self.maximumSampleCount = maximumSampleCount
        self.acceptsTrafficForCurrentRun = proxyService.processState.isRunning

        clashAPIService.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
        clashAPIService.$traffic
            .sink { [weak self] snapshot in self?.recordTraffic(snapshot) }
            .store(in: &cancellables)
        proxyService.statePublisher
            .sink { [weak self] state in
                self?.acceptsTrafficForCurrentRun = state.isRunning
                if !state.isRunning && !state.isTransitioning {
                    self?.reset()
                }
            }
            .store(in: &cancellables)
    }

    var traffic: TrafficSnapshot { clashAPIService.traffic }
    var totals: TrafficTotals { clashAPIService.totals }
    var uploadRateText: String { traffic.uploadBytesPerSecond.formattedRate() }
    var downloadRateText: String { traffic.downloadBytesPerSecond.formattedRate() }
    var uploadTotalText: String { totals.uploadTotal.formattedByteCount() }
    var downloadTotalText: String { totals.downloadTotal.formattedByteCount() }
    var memoryText: String { totals.memoryBytes.formattedByteCount() }
    var peakUploadRateText: String { peakUploadBytesPerSecond.formattedRate() }
    var peakDownloadRateText: String { peakDownloadBytesPerSecond.formattedRate() }

    func recordTraffic(_ snapshot: TrafficSnapshot) {
        guard acceptsTrafficForCurrentRun, proxyService.processState.isRunning else { return }
        peakUploadBytesPerSecond = max(peakUploadBytesPerSecond, snapshot.uploadBytesPerSecond)
        peakDownloadBytesPerSecond = max(peakDownloadBytesPerSecond, snapshot.downloadBytesPerSecond)
        trafficSamples.append(TrafficSample(
            receivedAt: snapshot.receivedAt,
            uploadBytesPerSecond: snapshot.uploadBytesPerSecond,
            downloadBytesPerSecond: snapshot.downloadBytesPerSecond
        ))
        if trafficSamples.count > maximumSampleCount {
            trafficSamples.removeFirst(trafficSamples.count - maximumSampleCount)
        }
    }

    private func reset() {
        trafficSamples = []
        peakUploadBytesPerSecond = 0
        peakDownloadBytesPerSecond = 0
    }
}
