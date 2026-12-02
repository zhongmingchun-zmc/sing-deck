import Combine
import Foundation

/// 跨页面共享的只读内核状态，不复制服务事实源，也不依赖页面或 UI 类型。
@MainActor
final class CoreStatusModel: ObservableObject {
    private let proxyService: ProxyService
    private let clashAPIService: ClashAPIService
    private var cancellables: Set<AnyCancellable> = []

    init(proxyService: ProxyService, clashAPIService: ClashAPIService) {
        self.proxyService = proxyService
        self.clashAPIService = clashAPIService

        proxyService.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)

        clashAPIService.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    var processState: SingBoxProcessState { proxyService.processState }
    var isBootstrapMode: Bool { proxyService.isBootstrapMode }
    var binaryInfo: SingBoxBinaryInfo { proxyService.binaryInfo }
    var activeConfigURL: URL { proxyService.activeConfigURL }
    var logs: [SingBoxLogEntry] { proxyService.logs }
    var lastCheckResult: SingBoxCheckResult? { proxyService.lastCheckResult }

    var statusProcessState: SingBoxProcessState {
        isBootstrapMode ? .stopped : processState
    }

    var statusLabel: String {
        statusProcessState.displayLabel
    }

    var coreHeadline: String {
        switch statusProcessState {
        case .stopped:
            return "内核已停止"
        case .starting:
            return "正在启动内核"
        case .running:
            return "内核运行中"
        case .stopping:
            return "正在停止内核"
        case .failed:
            return "内核启动失败"
        case .unexpectedExit:
            return "内核异常退出"
        }
    }

    var coreStatusIcon: String {
        switch statusProcessState {
        case .stopped:
            return "power.circle"
        case .starting, .stopping:
            return "arrow.triangle.2.circlepath"
        case .running:
            return "bolt.horizontal.circle.fill"
        case .failed, .unexpectedExit:
            return "exclamationmark.triangle.fill"
        }
    }

    var statusDetail: String {
        statusProcessState.detailMessage
    }

    var binaryVersionDisplay: String {
        if let version = binaryInfo.version {
            return "sing-box \(version)"
        }
        if !binaryInfo.exists {
            return "未检测到内核文件"
        }
        if !binaryInfo.isExecutable {
            return "内核文件不可执行"
        }
        return "版本未知"
    }

    var activeConfigName: String {
        activeConfigURL.lastPathComponent
    }

    var coreStartedAt: Date? {
        if case .running(_, let startedAt) = statusProcessState {
            return startedAt
        }
        return nil
    }

    var uploadRateText: String {
        clashAPIService.traffic.uploadBytesPerSecond.formattedRate()
    }

    var downloadRateText: String {
        clashAPIService.traffic.downloadBytesPerSecond.formattedRate()
    }
}
