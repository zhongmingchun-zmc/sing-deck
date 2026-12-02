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
    var status: ClashAPIStatus { clashAPIService.status }
    @Published private(set) var groups: [ProxyNode] = []
    @Published private(set) var nodes: [ProxyNode] = []
    var delayResults: [String: Int] {
        applicationDelayResults.merging(clashAPIService.delayResults) { _, live in live }
    }
    var failedDelayProxies: Set<String> {
        applicationFailedDelayProxies.union(clashAPIService.failedDelayProxies)
    }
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
    @Published private(set) var catalogErrorMessage: String?
    @Published private(set) var statusMessage: String?
    @Published private(set) var optimisticSelections: [String: String] = [:]
    @Published private(set) var applicationDelayResults: [String: Int] = [:]
    @Published private(set) var applicationFailedDelayProxies: Set<String> = []
    var versionInfo: ClashVersionInfo? { clashAPIService.versionInfo }
    var apiConfiguration: ClashAPIConfiguration? { clashAPIService.configuration }
    @Published private(set) var globalGroup: ProxyNode?
    @Published private(set) var isGlobalMode = false
    @Published private(set) var hasLoadedRuntimeCatalog = false
    @Published private(set) var hasActiveConfiguration: Bool
    @Published private(set) var expandedGroupIDs: Set<String> = []

    private let clashAPIService: ClashAPIService
    private let proxyService: ProxyService
    private let profileService: ProfileService
    private let overridesService: OverridesService
    private let runtimeCatalogLoader: RuntimeCatalogLoader
    private let applicationDelayTester: any ApplicationDelayTesting
    private let proxySelectionStore: any ProxySelectionStoring
    private var runtimeCatalog: RuntimeProxyCatalog = .empty
    private var cancellables: Set<AnyCancellable> = []
    private var batchTestTask: Task<Void, Never>?
    private var groupTestTask: Task<Void, Never>?
    private var isRuntimeSessionActive = false
    private var hasReplayedPersistedSelections = false
    private var hasCompletedSelectionReplay = false
    private var isReplayingPersistedSelections = false
    private var suppressRuntimeSelectionPersistence = false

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
        runtimeCatalogLoader: RuntimeCatalogLoader,
        applicationDelayTester: any ApplicationDelayTesting,
        proxySelectionStore: any ProxySelectionStoring
    ) {
        self.clashAPIService = clashAPIService
        self.proxyService = proxyService
        self.profileService = profileService
        self.overridesService = overridesService
        self.runtimeCatalogLoader = runtimeCatalogLoader
        self.applicationDelayTester = applicationDelayTester
        self.proxySelectionStore = proxySelectionStore
        self.isGlobalMode = Self.isGlobal(config: clashAPIService.runtimeConfig)
        self.hasActiveConfiguration = FileManager.default.fileExists(
            atPath: proxyService.activeConfigURL.path
        )
        self.isRuntimeSessionActive =
            proxyService.processState.isRunning && !proxyService.isBootstrapMode
        applyLiveState(apiNodes: clashAPIService.proxies)
        bindService()
        bindProxyService()
        bindConfigurationSources()
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.reloadRuntimeCatalog()
            } catch {
                self.catalogErrorMessage = error.localizedDescription
            }
        }
    }

    var isConnected: Bool {
        status == .connected
    }

    var canUseApplicationProxyOperations: Bool {
        !isConnected
            && (clashAPIService.isBootstrapMode || !proxyService.processState.isRunning)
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
        (isConnected || canUseApplicationProxyOperations)
            && group.supportsManualSelection
            && switchingGroup == nil
            && !isReplayingPersistedSelections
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
        (isConnected || canUseApplicationDelayTesting)
            && !isTestingAll
            && testingGroup == nil
            && !members(of: group).isEmpty
    }

    var canTestAll: Bool {
        (isConnected || canUseApplicationDelayTesting)
            && !nodes.isEmpty
            && testingGroup == nil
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
                catalogErrorMessage = error.localizedDescription
            }
        }
    }

    /// 每次进入代理页都重新核对配置与覆写签名；签名未变化时直接复用缓存。
    func proxiesPageDidAppear() {
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.reloadRuntimeCatalog()
            } catch {
                self.catalogErrorMessage = error.localizedDescription
            }
        }
    }

    func reconnect() {
        if clashAPIService.isBootstrapMode {
            statusMessage = "请先在仪表盘应用当前配置"
            return
        }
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
        if canUseApplicationProxyOperations {
            persistApplicationSelections()
            statusMessage = "已保存「\(group.name)」的选择，启动运行时配置后生效。"
            return
        }

        switchingGroup = group.name
        Task {
            defer { switchingGroup = nil }
            do {
                _ = try await clashAPIService.selectProxy(group: group.name, member: member)
                suppressRuntimeSelectionPersistence = false
                optimisticSelections.removeValue(forKey: group.name)
                persistRuntimeSelections(clashAPIService.proxies)
                statusMessage = "已将「\(group.name)」切换为「\(member)」。"
            } catch {
                optimisticSelections.removeValue(forKey: group.name)
                errorMessage = error.localizedDescription
            }
        }
    }

    func measure(node: ProxyNode, in group: ProxyNode) {
        guard isConnected || canUseApplicationDelayTesting else {
            statusMessage = "当前没有可用于测速的配置。"
            return
        }
        clearBanners()
        beginLatencyTest(for: node)
        Task {
            defer { endLatencyTest(for: node) }
            do {
                let delay: Int?
                if canUseApplicationDelayTesting {
                    delay = try await measureWithApplication(
                        node: node,
                        group: group
                    )
                } else {
                    let results = try await clashAPIService.measureGroupDelay(
                        groupName: group.name,
                        memberNames: members(of: group).map(\.name)
                    )
                    delay = results[node.name]
                }
                if let delay {
                    statusMessage = "「\(node.name)」延迟：\(delay) ms"
                } else {
                    statusMessage = "「\(node.name)」测速失败。"
                }
            } catch {
                if canUseApplicationDelayTesting {
                    applicationFailedDelayProxies.insert(node.name)
                }
                statusMessage = "「\(node.name)」测速失败。"
            }
        }
    }

    func testAll() {
        guard !isTestingAll else { return }
        guard isConnected || canUseApplicationDelayTesting else {
            statusMessage = "当前没有可用于测速的配置。"
            return
        }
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
            let result = await self.performBatchTest(
                targets: targets,
                testURL: clashAPIService.defaultDelayTestURL
            ) { completed in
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
            let result = await self.performBatchTest(
                targets: targets,
                testURL: group.testURL ?? clashAPIService.defaultDelayTestURL
            ) { completed in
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
        testURL: URL,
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
                    return await self.measureForBatch(node, testURL: testURL)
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
                        return await self.measureForBatch(node, testURL: testURL)
                    }
                }
            }
        }

        return (succeeded, failed, wasCancelled)
    }

    private func measureForBatch(
        _ node: ProxyNode,
        testURL: URL
    ) async -> DelayTestOutcome {
        if Task.isCancelled {
            return .cancelled
        }

        beginLatencyTest(for: node)
        defer { endLatencyTest(for: node) }

        do {
            if canUseApplicationDelayTesting {
                let delay = try await applicationDelayTester.measureDelay(
                    outboundTag: node.name,
                    sourceConfigURL: proxyService.activeConfigURL,
                    testURL: testURL,
                    timeout: 1
                )
                applicationDelayResults[node.name] = delay
                applicationFailedDelayProxies.remove(node.name)
            } else {
                _ = try await clashAPIService.measureDelay(
                    proxyName: node.name,
                    testURL: testURL,
                    timeoutMilliseconds: 1_000
                )
            }
            return .success
        } catch {
            if canUseApplicationDelayTesting {
                applicationFailedDelayProxies.insert(node.name)
            }
            return Task.isCancelled ? .cancelled : .failure
        }
    }

    private var canUseApplicationDelayTesting: Bool {
        canUseApplicationProxyOperations
            && hasActiveConfiguration
            && FileManager.default.fileExists(
                atPath: proxyService.activeConfigURL.path
            )
    }

    private func measureWithApplication(
        node: ProxyNode,
        group: ProxyNode
    ) async throws -> Int {
        let delay = try await applicationDelayTester.measureDelay(
            outboundTag: node.name,
            sourceConfigURL: proxyService.activeConfigURL,
            testURL: group.testURL ?? clashAPIService.defaultDelayTestURL,
            timeout: 1
        )
        applicationDelayResults[node.name] = delay
        applicationFailedDelayProxies.remove(node.name)
        return delay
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
        catalogErrorMessage = nil
        statusMessage = nil
    }

    private func bindService() {
        clashAPIService.$status
            .sink { [weak self] newStatus in
                guard let self else { return }
                self.objectWillChange.send()

                if !newStatus.isConnected {
                    self.optimisticSelections.removeAll()
                    self.batchTestTask?.cancel()
                    self.groupTestTask?.cancel()
                    self.isTestingAll = false
                    self.testingGroup = nil
                    self.latencyTestCounts.removeAll()
                }

                if newStatus == .connected {
                    self.applicationDelayResults.removeAll()
                    self.applicationFailedDelayProxies.removeAll()
                    self.replayPersistedSelectionsIfNeeded()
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
                self.persistRuntimeSelections(newProxies)
                self.replayPersistedSelectionsIfNeeded()
            }
            .store(in: &cancellables)

        clashAPIService.$delayResults
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        clashAPIService.$failedDelayProxies
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        clashAPIService.$versionInfo
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        clashAPIService.$configuration
            .sink { [weak self] _ in
                self?.objectWillChange.send()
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
        proxyService.effectiveConfigURLPublisher
            .removeDuplicates { lhs, rhs in
                lhs.standardizedFileURL == rhs.standardizedFileURL
            }
            .sink { [weak self] _ in
                guard let self else { return }
                Task {
                    do {
                        try await self.reloadRuntimeCatalog()
                    } catch {
                        self.catalogErrorMessage = error.localizedDescription
                    }
                }
            }
            .store(in: &cancellables)

        proxyService.statePublisher
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] newState in
                guard let self else { return }
                if newState.isRunning, !self.proxyService.isBootstrapMode {
                    if !self.isRuntimeSessionActive {
                        self.isRuntimeSessionActive = true
                        self.hasReplayedPersistedSelections = false
                        self.hasCompletedSelectionReplay = false
                    }
                } else {
                    self.isRuntimeSessionActive = false
                    self.hasReplayedPersistedSelections = false
                    self.hasCompletedSelectionReplay = false
                    self.isReplayingPersistedSelections = false
                    self.suppressRuntimeSelectionPersistence = false
                    self.applicationDelayResults.removeAll()
                    self.applicationFailedDelayProxies.removeAll()
                }

                switch newState {
                case .stopped, .failed, .unexpectedExit:
                    self.reloadCatalogAfterConfigurationChange(state: newState)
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

    private func reloadCatalogAfterConfigurationChange(
        state: SingBoxProcessState? = nil
    ) {
        let currentState = state ?? proxyService.processState
        guard !currentState.isRunning, currentState != .starting else {
            return
        }

        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.reloadRuntimeCatalog()
            } catch {
                self.catalogErrorMessage = error.localizedDescription
            }
        }
    }

    private func reloadRuntimeCatalog(force: Bool = false) async throws {
        runtimeCatalog = try await runtimeCatalogLoader.catalog(force: force)
        hasActiveConfiguration = FileManager.default.fileExists(
            atPath: proxyService.activeConfigURL.path
        )
        applyPersistedSelectionsForApplicationCatalog()
        catalogErrorMessage = nil
        hasLoadedRuntimeCatalog = true
        applyLiveState(apiNodes: clashAPIService.proxies)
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
            all: template.all,
            testURL: template.testURL
        )
    }

    private var proxySelectionConfigurationKey: String {
        profileService.activeProfileID?.uuidString
            ?? proxyService.activeConfigURL.standardizedFileURL.path
    }

    private func applyPersistedSelectionsForApplicationCatalog() {
        guard canUseApplicationProxyOperations else { return }
        let saved = proxySelectionStore.selections(
            configurationKey: proxySelectionConfigurationKey
        )
        let validGroups = Dictionary(
            runtimeCatalog.groups.map { ($0.name, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        optimisticSelections = saved.filter { groupName, member in
            guard let group = validGroups[groupName],
                  group.supportsManualSelection else {
                return false
            }
            return group.groupMembers.contains(member)
        }
    }

    private func persistApplicationSelections() {
        let selectors = groups.filter(\.supportsManualSelection)
        var selections = proxySelectionStore.selections(
            configurationKey: proxySelectionConfigurationKey
        )
        for group in selectors {
            if let member = selectedName(in: group) {
                selections[group.name] = member
            }
        }
        proxySelectionStore.save(
            selections,
            configurationKey: proxySelectionConfigurationKey
        )
    }

    private func persistRuntimeSelections(_ liveNodes: [ProxyNode]) {
        guard isRuntimeSessionActive,
              !proxyService.isBootstrapMode,
              hasCompletedSelectionReplay,
              !isReplayingPersistedSelections,
              !suppressRuntimeSelectionPersistence else {
            return
        }
        let selectors = liveNodes.filter(\.supportsManualSelection)
        let selections = Dictionary(
            uniqueKeysWithValues: selectors.compactMap { group in
                group.now.map { (group.name, $0) }
            }
        )
        guard !selections.isEmpty else { return }
        proxySelectionStore.save(
            selections,
            configurationKey: proxySelectionConfigurationKey
        )
    }

    private func replayPersistedSelectionsIfNeeded() {
        guard isRuntimeSessionActive,
              !proxyService.isBootstrapMode,
              !hasReplayedPersistedSelections else {
            return
        }
        hasReplayedPersistedSelections = true
        let saved = proxySelectionStore.selections(
            configurationKey: proxySelectionConfigurationKey
        )
        guard !saved.isEmpty else {
            hasCompletedSelectionReplay = true
            persistRuntimeSelections(clashAPIService.proxies)
            return
        }

        isReplayingPersistedSelections = true
        optimisticSelections.merge(saved) { _, persisted in persisted }
        Task {
            var didFail = false
            for group in groups where group.supportsManualSelection {
                guard let member = saved[group.name],
                      group.groupMembers.contains(member),
                      group.now != member else {
                    continue
                }
                do {
                    _ = try await clashAPIService.selectProxy(
                        group: group.name,
                        member: member
                    )
                } catch {
                    didFail = true
                }
            }

            isReplayingPersistedSelections = false
            hasCompletedSelectionReplay = true
            optimisticSelections.removeAll()
            if didFail {
                suppressRuntimeSelectionPersistence = true
                statusMessage = "部分代理组选择未能同步，将在下次启动时重试。"
            } else {
                suppressRuntimeSelectionPersistence = false
                persistRuntimeSelections(clashAPIService.proxies)
            }
        }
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

}
