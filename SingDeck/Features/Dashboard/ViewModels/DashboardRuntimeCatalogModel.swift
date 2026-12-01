import Combine
import Foundation

/// 仪表盘运行时目录门面：统一刷新触发与实时合并，不复制 Loader 的缓存实现。
@MainActor
final class DashboardRuntimeCatalogModel: ObservableObject {
    @Published private(set) var runtimeProxyGroups: [ProxyNode] = []
    @Published private(set) var runtimeCatalogError: String?

    private let loader: RuntimeCatalogLoader
    private let proxyService: ProxyService
    private let clashAPIService: ClashAPIService
    private var catalog: RuntimeProxyCatalog = .empty
    private var cancellables: Set<AnyCancellable> = []

    init(
        loader: RuntimeCatalogLoader,
        proxyService: ProxyService,
        clashAPIService: ClashAPIService,
        profileService: ProfileService,
        overridesService: OverridesService
    ) {
        self.loader = loader
        self.proxyService = proxyService
        self.clashAPIService = clashAPIService

        clashAPIService.$proxies
            .sink { [weak self] nodes in self?.applyLiveState(apiNodes: nodes) }
            .store(in: &cancellables)
        proxyService.activeConfigURLPublisher
            .sink { [weak self] _ in self?.scheduleReload() }
            .store(in: &cancellables)
        proxyService.effectiveConfigURLPublisher
            .removeDuplicates { $0.standardizedFileURL == $1.standardizedFileURL }
            .sink { [weak self] _ in
                Task { [weak self] in await self?.refresh() }
            }
            .store(in: &cancellables)
        proxyService.statePublisher
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] state in
                switch state {
                case .stopped, .failed, .unexpectedExit:
                    self?.scheduleReload(state: state)
                case .starting, .running, .stopping:
                    break
                }
            }
            .store(in: &cancellables)
        profileService.$profiles.combineLatest(profileService.$activeProfileID)
            .sink { [weak self] _ in self?.scheduleReload() }
            .store(in: &cancellables)
        overridesService.$scripts
            .dropFirst()
            .map { scripts in
                scripts.map { "\($0.id.uuidString)-\($0.updatedAt.timeIntervalSince1970)" }
            }
            .removeDuplicates()
            .sink { [weak self] _ in self?.scheduleReload() }
            .store(in: &cancellables)
        Task { [weak self] in await self?.refresh() }
    }

    var proxyGroups: [ProxyNode] {
        runtimeProxyGroups.filter { $0.name != "GLOBAL" }
    }

    func scheduleReload(state: SingBoxProcessState? = nil) {
        let state = state ?? proxyService.processState
        guard !state.isRunning, state != .starting else { return }
        Task { [weak self] in await self?.refresh() }
    }

    func refresh(force: Bool = false) async {
        do {
            catalog = try await loader.catalog(force: force)
            applyLiveState(apiNodes: clashAPIService.proxies)
            runtimeCatalogError = nil
        } catch {
            guard !(error is CancellationError) else { return }
            runtimeCatalogError = "运行时代理目录刷新失败：\(error.localizedDescription)"
        }
    }

    func applyLiveState(apiNodes: [ProxyNode]) {
        let liveNodes = Dictionary(
            apiNodes.map { ($0.name, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        runtimeProxyGroups = catalog.groups.map { group in
            let live = liveNodes[group.name]
            return ProxyNode(
                name: group.name,
                type: group.type,
                udp: live?.udp ?? group.udp,
                history: live?.history ?? group.history,
                now: live?.now ?? group.now,
                all: group.all
            )
        }
    }
}
