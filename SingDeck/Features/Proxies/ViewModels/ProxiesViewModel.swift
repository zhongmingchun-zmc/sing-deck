import Combine
import Foundation

enum ProxyLatencyState: Equatable {
    case untested
    case testing
    case timedOut
    case measured(Int)
}

/// 代理页视图模型：策略组、节点、切换与延迟测试。
@MainActor
final class ProxiesViewModel: ObservableObject {
    @Published private(set) var status: ClashAPIStatus
    @Published private(set) var groups: [ProxyNode] = []
    @Published private(set) var nodes: [ProxyNode] = []
    @Published private(set) var delayResults: [String: Int] = [:]
    @Published private(set) var failedDelayProxies: Set<String> = []
    @Published private(set) var switchingGroup: String?
    @Published private(set) var isRefreshing = false
    @Published private(set) var isTestingAll = false
    @Published private(set) var testedCount = 0
    @Published private(set) var testTotalCount = 0
    @Published private(set) var testingGroup: String?
    @Published private(set) var groupTestedCount = 0
    @Published private(set) var groupTestTotalCount = 0
    @Published private(set) var latencyTestCounts: [String: Int] = [:]
    @Published private(set) var errorMessage: String?
    @Published private(set) var statusMessage: String?
    @Published private(set) var optimisticSelections: [String: String] = [:]
    @Published private(set) var versionInfo: ClashVersionInfo?
    @Published private(set) var apiConfiguration: ClashAPIConfiguration?
    @Published private(set) var globalGroup: ProxyNode?
    @Published private(set) var isGlobalMode = false
    @Published private(set) var hasLoadedRuntimeCatalog = false
    @Published private(set) var expandedGroupIDs: Set<String> = []

    private let clashAPIService: ClashAPIService
    private let proxyService: ProxyService
    private let profileService: ProfileService
    private let overridesService: OverridesService
    private let runtimeConfigurationResolver: RuntimeConfigurationResolver
    private let runtimeCatalogInspector: SingBoxRuntimeProxyCatalogInspector
    private var runtimeCatalog: RuntimeProxyCatalog = .empty
    private var cachedRuntimeCatalog: RuntimeCatalogCacheEntry?
    private var catalogLoadGeneration = 0
    private var cancellables: Set<AnyCancellable> = []
    private var batchTestTask: Task<Void, Never>?
    private var groupTestTask: Task<Void, Never>?
    private var hasAutoTestedCurrentConnection = false

    private struct RuntimeCatalogSignature: Equatable {
        let activeProfileID: UUID?
        let configPath: String
        let configModifiedAt: TimeInterval
        let scriptID: UUID?
        let scriptModifiedAt: TimeInterval
    }

    private struct RuntimeCatalogPlan {
        let signature: RuntimeCatalogSignature
        let runtimeURL: URL?
        let sourceURL: URL
    }

    private struct RuntimeCatalogCacheEntry {
        let signature: RuntimeCatalogSignature
        let catalog: RuntimeProxyCatalog
    }

    private enum DelayTestOutcome {
        case success
        case failure
        case cancelled
    }

    init(
        clashAPIService: ClashAPIService,
        proxyService: ProxyService,
        profileService: ProfileService,
        overridesService: OverridesService,
        runtimeConfigurationResolver: RuntimeConfigurationResolver,
        runtimeCatalogInspector: SingBoxRuntimeProxyCatalogInspector =
            SingBoxRuntimeProxyCatalogInspector()
    ) {
        self.clashAPIService = clashAPIService
        self.proxyService = proxyService
        self.profileService = profileService
        self.overridesService = overridesService
        self.runtimeConfigurationResolver = runtimeConfigurationResolver
        self.runtimeCatalogInspector = runtimeCatalogInspector
        self.status = clashAPIService.status
        self.versionInfo = clashAPIService.versionInfo
        self.apiConfiguration = clashAPIService.configuration
        self.delayResults = clashAPIService.delayResults
        self.failedDelayProxies = clashAPIService.failedDelayProxies
        self.isGlobalMode = Self.isGlobal(config: clashAPIService.runtimeConfig)
        applyLiveState(apiNodes: clashAPIService.proxies)
        bindService()
        bindProxyService()
        bindConfigurationSources()
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.reloadRuntimeCatalog()
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    var isConnected: Bool {
        status == .connected
    }

    var apiAddressText: String {
        apiConfiguration?.address ?? "未连接"
    }

    var apiVersionText: String {
        versionInfo?.version ?? "—"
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

    func group(named name: String) -> ProxyNode? {
        groups.first { $0.name == name }
    }

    func proxy(named name: String) -> ProxyNode? {
        if name == "GLOBAL", let globalGroup {
            return globalGroup
        }
        return groups.first { $0.name == name }
            ?? nodes.first { $0.name == name }
    }

    func members(of group: ProxyNode) -> [ProxyNode] {
        var seenNames = Set<String>()
        return group.groupMembers.compactMap { name in
            guard seenNames.insert(name).inserted else { return nil }
            return proxy(named: name)
        }
    }

    func selectedName(in group: ProxyNode) -> String? {
        optimisticSelections[group.name] ?? group.now
    }

    func selectedNode(in group: ProxyNode) -> ProxyNode? {
        selectedName(in: group).flatMap { proxy(named: $0) }
    }

    func isSelected(_ node: ProxyNode, in group: ProxyNode) -> Bool {
        selectedName(in: group) == node.name
    }

    func canSelect(in group: ProxyNode) -> Bool {
        isConnected && group.supportsManualSelection && switchingGroup == nil
    }

    func delay(for node: ProxyNode) -> Int? {
        delayResults[node.name] ?? node.lastDelayMilliseconds
    }

    func latencyState(for node: ProxyNode) -> ProxyLatencyState {
        if isNodeTesting(node) {
            return .testing
        }
        if failedDelayProxies.contains(node.name) {
            return .timedOut
        }
        if let delay = delay(for: node) {
            return .measured(delay)
        }
        return .untested
    }

    func canMeasure(_ node: ProxyNode) -> Bool {
        isConnected && !isNodeTesting(node)
    }

    func compactDelayText(for node: ProxyNode) -> String {
        if isNodeTesting(node) {
            return "测试中…"
        }
        if failedDelayProxies.contains(node.name) {
            return "失败"
        }
        guard let delay = delay(for: node) else {
            return "—"
        }
        return "\(delay) ms"
    }

    func delayText(for node: ProxyNode) -> String {
        if isNodeTesting(node) {
            return "测试中…"
        }
        if failedDelayProxies.contains(node.name) {
            return "失败"
        }
        if let delay = delay(for: node) {
            return "\(delay) ms"
        }
        return "未测试"
    }

    func delayStyle(for node: ProxyNode) -> StatusBadge.Style {
        if isNodeTesting(node) {
            return .warning
        }
        if failedDelayProxies.contains(node.name) {
            return .negative
        }
        guard let delay = delay(for: node) else {
            return .inactive
        }
        if delay < 100 {
            return .positive
        }
        if delay < 300 {
            return .warning
        }
        return .negative
    }

    var batchTestProgressText: String {
        "测速 \(testedCount)/\(testTotalCount)"
    }

    var groupTestProgressText: String {
        "测速 \(groupTestedCount)/\(groupTestTotalCount)"
    }

    func isTesting(_ group: ProxyNode) -> Bool {
        testingGroup == group.name
    }

    func isGroupExpanded(_ group: ProxyNode) -> Bool {
        expandedGroupIDs.contains(group.name)
    }

    func toggleGroupExpansion(_ group: ProxyNode) {
        if expandedGroupIDs.contains(group.name) {
            expandedGroupIDs.remove(group.name)
        } else {
            expandedGroupIDs.insert(group.name)
        }
    }

    func setGroupsExpanded(
        _ groupIDs: Set<String>,
        isExpanded: Bool
    ) {
        if isExpanded {
            expandedGroupIDs.formUnion(groupIDs)
        } else {
            expandedGroupIDs.subtract(groupIDs)
        }
    }

    func canTestGroup(_ group: ProxyNode) -> Bool {
        isConnected
            && !isTestingAll
            && testingGroup == nil
            && !members(of: group).isEmpty
    }

    func refresh() {
        guard !isRefreshing else { return }
        clearBanners()
        isRefreshing = true
        Task {
            defer { isRefreshing = false }
            do {
                try await reloadRuntimeCatalog(force: true)
                if isConnected {
                    try await clashAPIService.refreshProxies()
                }
                statusMessage = "已刷新节点与策略组。"
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// 每次进入代理页都重新核对配置与覆写签名；签名未变化时直接复用缓存。
    func proxiesPageDidAppear() {
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.reloadRuntimeCatalog(force: true)
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func reconnect() {
        clearBanners()
        statusMessage = "正在重新连接 Clash API…"
        clashAPIService.reconnect()
    }

    func select(group: ProxyNode, member: String) {
        guard switchingGroup == nil else { return }
        clearBanners()

        guard group.supportsManualSelection else {
            statusMessage = "该策略组由 sing-box 自动选择节点，无法手动切换。"
            return
        }

        if selectedName(in: group) == member {
            return
        }

        optimisticSelections[group.name] = member
        switchingGroup = group.name
        Task {
            defer { switchingGroup = nil }
            do {
                _ = try await clashAPIService.selectProxy(group: group.name, member: member)
                optimisticSelections.removeValue(forKey: group.name)
                statusMessage = "已将「\(group.name)」切换为「\(member)」。"
            } catch {
                optimisticSelections.removeValue(forKey: group.name)
                errorMessage = error.localizedDescription
            }
        }
    }

    func measure(node: ProxyNode) {
        guard canMeasure(node) else { return }
        clearBanners()
        beginLatencyTest(for: node)
        Task {
            defer { endLatencyTest(for: node) }
            do {
                let delay = try await clashAPIService.measureDelay(proxyName: node.name)
                statusMessage = "「\(node.name)」延迟：\(delay) ms"
            } catch {
                statusMessage = "「\(node.name)」测速失败。"
            }
        }
    }

    func testAll() {
        guard !isTestingAll else { return }
        let targets = nodes
        guard !targets.isEmpty else {
            statusMessage = "当前没有可测试的节点。"
            return
        }

        clearBanners()
        isTestingAll = true
        testedCount = 0
        testTotalCount = targets.count

        batchTestTask = Task { [weak self] in
            guard let self else { return }
            let result = await self.performBatchTest(targets: targets) { completed in
                self.testedCount = completed
            }

            self.isTestingAll = false
            self.batchTestTask = nil

            if result.cancelled {
                self.statusMessage = "已取消测速（完成 \(self.testedCount)/\(self.testTotalCount)）。"
            } else {
                self.statusMessage = "测速完成：成功 \(result.succeeded)，失败 \(result.failed)。"
            }
        }
    }

    func cancelTestingAll() {
        batchTestTask?.cancel()
    }

    func testGroup(_ group: ProxyNode) {
        guard canTestGroup(group) else { return }
        let targets = members(of: group)
        guard !targets.isEmpty else {
            return
        }

        clearBanners()
        testingGroup = group.name
        groupTestedCount = 0
        groupTestTotalCount = targets.count

        groupTestTask = Task { [weak self] in
            guard let self else { return }
            let result = await self.performBatchTest(targets: targets) { completed in
                self.groupTestedCount = completed
            }

            self.testingGroup = nil
            self.groupTestTask = nil

            if result.cancelled {
                self.statusMessage = "已取消「\(group.name)」测速（完成 \(self.groupTestedCount)/\(self.groupTestTotalCount)）。"
            } else {
                self.statusMessage = "「\(group.name)」测速完成：成功 \(result.succeeded)，失败 \(result.failed)。"
            }
        }
    }

    func cancelGroupTesting() {
        groupTestTask?.cancel()
    }

    private func performBatchTest(
        targets: [ProxyNode],
        onProgress: @escaping (Int) -> Void
    ) async -> (succeeded: Int, failed: Int, cancelled: Bool) {
        guard !targets.isEmpty else {
            return (0, 0, false)
        }

        var succeeded = 0
        var failed = 0
        var completed = 0
        var wasCancelled = false
        let maximumConcurrentTests = min(4, targets.count)

        await withTaskGroup(of: DelayTestOutcome.self) { taskGroup in
            var nextIndex = 0

            for _ in 0..<maximumConcurrentTests {
                let node = targets[nextIndex]
                nextIndex += 1
                taskGroup.addTask { [weak self] in
                    guard let self else { return .cancelled }
                    return await self.measureForBatch(node)
                }
            }

            while let outcome = await taskGroup.next() {
                switch outcome {
                case .success:
                    succeeded += 1
                    completed += 1
                case .failure:
                    failed += 1
                    completed += 1
                case .cancelled:
                    wasCancelled = true
                }

                onProgress(completed)

                if Task.isCancelled {
                    wasCancelled = true
                    taskGroup.cancelAll()
                } else if nextIndex < targets.count {
                    let node = targets[nextIndex]
                    nextIndex += 1
                    taskGroup.addTask { [weak self] in
                        guard let self else { return .cancelled }
                        return await self.measureForBatch(node)
                    }
                }
            }
        }

        return (succeeded, failed, wasCancelled)
    }

    private func measureForBatch(_ node: ProxyNode) async -> DelayTestOutcome {
        if Task.isCancelled {
            return .cancelled
        }

        beginLatencyTest(for: node)
        defer { endLatencyTest(for: node) }

        do {
            _ = try await clashAPIService.measureDelay(proxyName: node.name)
            return .success
        } catch {
            return Task.isCancelled ? .cancelled : .failure
        }
    }

    private func isNodeTesting(_ node: ProxyNode) -> Bool {
        latencyTestCounts[node.name, default: 0] > 0
    }

    private func beginLatencyTest(for node: ProxyNode) {
        latencyTestCounts[node.name, default: 0] += 1
    }

    private func endLatencyTest(for node: ProxyNode) {
        let remaining = latencyTestCounts[node.name, default: 0] - 1
        if remaining > 0 {
            latencyTestCounts[node.name] = remaining
        } else {
            latencyTestCounts.removeValue(forKey: node.name)
        }
    }

    private func applyLiveState(apiNodes: [ProxyNode]) {
        let liveNodes = Dictionary(
            apiNodes.map { ($0.name, $0) },
            uniquingKeysWith: { _, latest in latest }
        )

        groups = runtimeCatalog.groups.map {
            merge(template: $0, live: liveNodes[$0.name])
        }
        nodes = runtimeCatalog.nodes.map {
            merge(template: $0, live: liveNodes[$0.name])
        }

        let globalTemplate = ProxyNode(
            name: "GLOBAL",
            type: "Selector",
            all: nodes.map(\.name)
        )
        globalGroup = merge(
            template: globalTemplate,
            live: liveNodes["GLOBAL"]
        )
    }

    private func clearBanners() {
        errorMessage = nil
        statusMessage = nil
    }

    private func bindService() {
        clashAPIService.$status
            .sink { [weak self] newStatus in
                guard let self else { return }
                self.status = newStatus

                if !newStatus.isConnected {
                    self.optimisticSelections.removeAll()
                    self.batchTestTask?.cancel()
                    self.groupTestTask?.cancel()
                    self.isTestingAll = false
                    self.testingGroup = nil
                    self.latencyTestCounts.removeAll()
                    self.hasAutoTestedCurrentConnection = false
                } else {
                    self.startAutoTestIfNeeded()
                }

                if newStatus == .connected,
                   self.statusMessage == "正在重新连接 Clash API…" {
                    self.statusMessage = nil
                }
            }
            .store(in: &cancellables)

        clashAPIService.$proxies
            .sink { [weak self] newProxies in
                guard let self else { return }
                self.applyLiveState(apiNodes: newProxies)
                self.startAutoTestIfNeeded()
            }
            .store(in: &cancellables)

        clashAPIService.$delayResults
            .sink { [weak self] newResults in
                self?.delayResults = newResults
            }
            .store(in: &cancellables)

        clashAPIService.$failedDelayProxies
            .sink { [weak self] newFailures in
                self?.failedDelayProxies = newFailures
            }
            .store(in: &cancellables)

        clashAPIService.$versionInfo
            .sink { [weak self] newVersion in
                self?.versionInfo = newVersion
            }
            .store(in: &cancellables)

        clashAPIService.$configuration
            .sink { [weak self] newConfiguration in
                self?.apiConfiguration = newConfiguration
            }
            .store(in: &cancellables)

        clashAPIService.$runtimeConfig
            .sink { [weak self] newConfig in
                guard let self else { return }
                self.isGlobalMode = Self.isGlobal(config: newConfig)
            }
            .store(in: &cancellables)
    }

    private func bindProxyService() {
        proxyService.$effectiveConfigURL
            .removeDuplicates { lhs, rhs in
                lhs.standardizedFileURL == rhs.standardizedFileURL
            }
            .sink { [weak self] _ in
                guard let self else { return }
                Task {
                    do {
                        try await self.reloadRuntimeCatalog()
                    } catch {
                        self.errorMessage = error.localizedDescription
                    }
                }
            }
            .store(in: &cancellables)

        proxyService.$processState
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] newState in
                guard let self else { return }
                switch newState {
                case .stopped, .failed, .unexpectedExit:
                    self.reloadCatalogAfterConfigurationChange()
                case .starting, .running, .stopping:
                    break
                }
            }
            .store(in: &cancellables)
    }

    private func bindConfigurationSources() {
        profileService.$activeProfileID
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.reloadCatalogAfterConfigurationChange()
            }
            .store(in: &cancellables)

        profileService.$profiles
            .dropFirst()
            .map { [weak self] profiles in
                profiles.first {
                    $0.id == self?.profileService.activeProfileID
                }?.overrideScriptID
            }
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.reloadCatalogAfterConfigurationChange()
            }
            .store(in: &cancellables)

        overridesService.$scripts
            .dropFirst()
            .map { scripts in
                scripts.map {
                    "\($0.id.uuidString)-\($0.updatedAt.timeIntervalSince1970)"
                }
            }
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.reloadCatalogAfterConfigurationChange()
            }
            .store(in: &cancellables)
    }

    private func reloadCatalogAfterConfigurationChange() {
        let state = proxyService.processState
        guard !state.isRunning, state != .starting else {
            return
        }

        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.reloadRuntimeCatalog(force: true)
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    private func reloadRuntimeCatalog(force: Bool = false) async throws {
        catalogLoadGeneration += 1
        let generation = catalogLoadGeneration
        let plan = try makeRuntimeCatalogPlan()

        if !force,
           let cachedRuntimeCatalog,
           cachedRuntimeCatalog.signature == plan.signature {
            runtimeCatalog = cachedRuntimeCatalog.catalog
            hasLoadedRuntimeCatalog = true
            applyLiveState(apiNodes: clashAPIService.proxies)
            startAutoTestIfNeeded()
            return
        }

        let inspector = runtimeCatalogInspector
        let data: Data
        if let runtimeURL = plan.runtimeURL {
            data = try await Task.detached(priority: .userInitiated) {
                do {
                    return try Data(contentsOf: runtimeURL)
                } catch {
                    throw RuntimeProxyCatalogError.unreadable(
                        error.localizedDescription
                    )
                }
            }.value
        } else {
            data = try await runtimeConfigurationResolver
                .makeArtifact(sourceURL: plan.sourceURL)
                .jsonData
        }

        guard generation == catalogLoadGeneration else {
            return
        }

        let catalog = try await Task.detached(priority: .userInitiated) {
            try inspector.catalog(data: data)
        }.value

        guard generation == catalogLoadGeneration else {
            return
        }

        cachedRuntimeCatalog = RuntimeCatalogCacheEntry(
            signature: plan.signature,
            catalog: catalog
        )
        runtimeCatalog = catalog
        hasLoadedRuntimeCatalog = true
        applyLiveState(apiNodes: clashAPIService.proxies)
        startAutoTestIfNeeded()
    }

    private func makeRuntimeCatalogPlan() throws -> RuntimeCatalogPlan {
        let state = proxyService.processState
        let isCoreActive = state.isRunning || state == .starting

        if isCoreActive,
           let runtimeURL = proxyService.runtimeConfigURL,
           FileManager.default.fileExists(atPath: runtimeURL.path) {
            return RuntimeCatalogPlan(
                signature: RuntimeCatalogSignature(
                    activeProfileID: profileService.activeProfileID,
                    configPath: runtimeURL.path,
                    configModifiedAt: modificationDate(of: runtimeURL),
                    scriptID: nil,
                    scriptModifiedAt: 0
                ),
                runtimeURL: runtimeURL,
                sourceURL: proxyService.activeConfigURL
            )
        }

        let sourceURL = proxyService.activeConfigURL
        let script = try runtimeConfigurationResolver.associatedScript(
            sourceURL: sourceURL
        )
        let scriptURL = script.map { overridesService.scriptFileURL(for: $0) }

        return RuntimeCatalogPlan(
            signature: RuntimeCatalogSignature(
                activeProfileID: profileService.activeProfileID,
                configPath: sourceURL.path,
                configModifiedAt: modificationDate(of: sourceURL),
                scriptID: script?.id,
                scriptModifiedAt: scriptURL.map { modificationDate(of: $0) } ?? 0
            ),
            runtimeURL: nil,
            sourceURL: sourceURL
        )
    }

    private func modificationDate(of url: URL) -> TimeInterval {
        guard let attributes = try? FileManager.default.attributesOfItem(
            atPath: url.path
        ),
            let date = attributes[.modificationDate] as? Date else {
            return 0
        }
        return date.timeIntervalSince1970
    }

    private func merge(
        template: ProxyNode,
        live: ProxyNode?
    ) -> ProxyNode {
        ProxyNode(
            name: template.name,
            type: template.type,
            udp: live?.udp ?? template.udp,
            history: live?.history ?? template.history,
            now: live?.now ?? template.now,
            all: template.all
        )
    }

    private static func isGlobal(config: ClashRuntimeConfig?) -> Bool {
        guard let rawMode = config?.mode else {
            return false
        }
        let normalized = rawMode
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return normalized == "global"
            || normalized == "全局"
            || normalized.contains("global")
            || normalized.contains("全局")
    }

    private func startAutoTestIfNeeded() {
        guard isConnected, !hasAutoTestedCurrentConnection else {
            return
        }
        guard !nodes.isEmpty else {
            return
        }

        hasAutoTestedCurrentConnection = true
        testAll()
    }
}
