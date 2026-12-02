import Combine
import Foundation

/// Clash API 应用服务：负责配置解析、连接生命周期、HTTP 查询、WebSocket 实时数据与断线状态汇总。
@MainActor
final class ClashAPIService: ObservableObject {
    enum StreamStatus: Equatable {
        case idle
        case connecting
        case connected
        case reconnecting(attempt: Int)
        case failed(String)
    }

    struct DelayTestTarget: Sendable {
        let proxyName: String
        let url: URL
        let timeoutMilliseconds: Int
    }

    @Published private(set) var status: ClashAPIStatus = .idle
    @Published private(set) var trafficStatus: StreamStatus = .idle
    @Published private(set) var connectionsStatus: StreamStatus = .idle
    @Published private(set) var configuration: ClashAPIConfiguration?
    @Published private(set) var versionInfo: ClashVersionInfo?
    @Published private(set) var runtimeConfig: ClashRuntimeConfig?
    @Published private(set) var proxies: [ProxyNode] = []
    @Published private(set) var connections: [ClashConnection] = []
    @Published private(set) var traffic: TrafficSnapshot = .zero
    @Published private(set) var totals: TrafficTotals = .zero
    @Published private(set) var lastUpdatedAt: Date?
    @Published private(set) var lastErrorMessage: String?
    @Published private(set) var delayResults: [String: Int] = [:]
    @Published private(set) var failedDelayProxies: Set<String> = []
    @Published private(set) var routeFinalOutboundName: String?

    let defaultDelayTestURL = URL(string: "https://www.gstatic.com/generate_204")!

    private let manager: any SingBoxManaging
    private let fileStorage: any FileStoring
    private let configurationLoader: any ClashAPIConfigurationLoading
    private let clientFactory: ClashAPIClientFactory
    private let proxyGroupOrderInspector: any ProxyGroupOrderInspecting

    private var client: (any ClashAPIClientProtocol)?
    private var configuredProxyGroupOrder: [String] = []
    private var cancellables: Set<AnyCancellable> = []
    private var trafficTask: Task<Void, Never>?
    private var connectionsTask: Task<Void, Never>?
    private var lifecycleTask: Task<Void, Never>?
    private var isConnecting = false
    private var routingMetadataGeneration = 0
    private var lastAppliedConnectionsSnapshot: ConnectionsSnapshot?

    init(
        manager: any SingBoxManaging,
        fileStorage: any FileStoring,
        clientFactory: @escaping ClashAPIClientFactory = { configuration in
            SingBoxAPIClient(configuration: configuration)
        },
        configurationLoader: (any ClashAPIConfigurationLoading)? = nil,
        proxyGroupOrderInspector: any ProxyGroupOrderInspecting = SingBoxProxyGroupOrderInspector()
    ) {
        self.manager = manager
        self.fileStorage = fileStorage
        self.clientFactory = clientFactory
        self.configurationLoader = configurationLoader
            ?? ClashAPIConfigurationLoader(fileStorage: fileStorage)
        self.proxyGroupOrderInspector = proxyGroupOrderInspector
        Task { [weak self] in await self?.refreshConfigRoutingMetadata() }
        bindManager()
    }

    var isConnected: Bool {
        status.isConnected
    }

    var isBootstrapMode: Bool {
        manager.isBootstrapMode
    }

    var proxiesInGroups: [ProxyNode] {
        proxies.filter { $0.isGroup && $0.name != "GLOBAL" }
    }

    var selectableProxies: [ProxyNode] {
        proxies.filter { !$0.isGroup }
    }

    func proxy(named name: String) -> ProxyNode? {
        proxies.first { $0.name == name }
    }

    /// 按配置的 `route.final` 确定主策略组；GLOBAL 是 Clash API 注入的只读兼容组。
    var primaryGroup: ProxyNode? {
        if let routeFinalOutboundName {
            return proxy(named: routeFinalOutboundName).flatMap { $0.isGroup ? $0 : nil }
        }
        return proxies.first { $0.isGroup && $0.name != "GLOBAL" }
    }

    /// 从配置的最终出站解析「组 → 子组 → 最终节点」链路。
    func primarySelectionChain() -> [String] {
        if let routeFinalOutboundName {
            return selectionChain(startingAt: routeFinalOutboundName)
        }
        guard let primaryGroup else { return [] }
        return selectionChain(startingAt: primaryGroup.name)
    }

    func selectionChain(startingAt name: String) -> [String] {
        var chain: [String] = []
        var current: String? = name
        var visited = Set<String>()

        while let nodeName = current, !visited.contains(nodeName) {
            visited.insert(nodeName)
            chain.append(nodeName)
            guard let node = proxy(named: nodeName), node.isGroup, let selected = node.now else {
                break
            }
            current = selected
        }
        return chain
    }

    /// 手动重连（用于用户点击重试或首次进入 Proxies 页）。
    func reconnect() {
        lifecycleTask?.cancel()
        lifecycleTask = Task { [weak self] in
            await self?.connectIfNeeded(force: true)
        }
    }

    /// 刷新节点与策略组列表。
    func refreshProxies() async throws {
        let client = try requireClient()
        do {
            await refreshConfigRoutingMetadata()
            let nodes = try await client.fetchProxies()
            self.proxies = applyConfiguredProxyOrder(to: nodes)
            self.lastErrorMessage = nil
        } catch {
            self.lastErrorMessage = error.localizedDescription
            throw error
        }
    }

    /// 更新 sing-box 运行模式，并以重新读取的 `/configs` 结果作为最终状态。
    @discardableResult
    func updateMode(_ mode: String) async throws -> ClashRuntimeConfig {
        let client = try requireClient()
        do {
            try await client.updateRuntimeMode(mode)
            let updated = try await client.fetchRuntimeConfig()
            runtimeConfig = updated
            lastErrorMessage = nil
            return updated
        } catch {
            lastErrorMessage = error.localizedDescription
            throw error
        }
    }

    /// 切换策略组选中节点，并刷新真实结果。
    @discardableResult
    func selectProxy(group: String, member: String) async throws -> [ProxyNode] {
        let client = try requireClient()
        do {
            try await client.selectProxy(group: group, member: member)
            let nodes = try await client.fetchProxies()
            let orderedNodes = applyConfiguredProxyOrder(to: nodes)
            self.proxies = orderedNodes
            self.lastErrorMessage = nil
            return orderedNodes
        } catch {
            self.lastErrorMessage = error.localizedDescription
            throw error
        }
    }

    /// 对单个节点执行真实延迟测试。
    @discardableResult
    func measureDelay(
        proxyName: String,
        testURL: URL? = nil,
        timeoutMilliseconds: Int = 5_000
    ) async throws -> Int {
        let client = try requireClient()
        let targetURL = testURL ?? defaultDelayTestURL
        do {
            let delay = try await client.measureDelay(
                proxyName: proxyName,
                testURL: targetURL,
                timeoutMilliseconds: timeoutMilliseconds
            )
            delayResults[proxyName] = delay
            failedDelayProxies.remove(proxyName)
            self.lastErrorMessage = nil
            return delay
        } catch {
            delayResults.removeValue(forKey: proxyName)
            if !Task.isCancelled && !Self.isCancellationError(error) {
                failedDelayProxies.insert(proxyName)
                self.lastErrorMessage = error.localizedDescription
            }
            throw error
        }
    }

    /// 对组执行延迟测试；不传 URL，由 sing-box 使用组配置中的测速 URL。
    @discardableResult
    func measureGroupDelay(
        groupName: String,
        memberNames: [String],
        timeoutMilliseconds: Int = 1_000
    ) async throws -> [String: Int] {
        let client = try requireClient()
        do {
            let results = try await client.measureGroupDelay(
                groupName: groupName,
                timeoutMilliseconds: timeoutMilliseconds
            )
            for memberName in memberNames {
                delayResults.removeValue(forKey: memberName)
                failedDelayProxies.remove(memberName)
            }
            for (proxyName, delay) in results {
                delayResults[proxyName] = delay
                failedDelayProxies.remove(proxyName)
            }
            for memberName in memberNames where results[memberName] == nil {
                failedDelayProxies.insert(memberName)
            }
            self.lastErrorMessage = nil

            do {
                self.proxies = applyConfiguredProxyOrder(
                    to: try await client.fetchProxies()
                )
            } catch {
                self.lastErrorMessage = error.localizedDescription
            }
            return results
        } catch {
            for memberName in memberNames {
                delayResults.removeValue(forKey: memberName)
                if !Task.isCancelled && !Self.isCancellationError(error) {
                    failedDelayProxies.insert(memberName)
                }
            }
            if !Task.isCancelled && !Self.isCancellationError(error) {
                self.lastErrorMessage = error.localizedDescription
            }
            throw error
        }
    }

    /// 手动刷新活动连接（WebSocket 正常时也会自动推送）。
    func refreshConnections() async throws {
        let client = try requireClient()
        do {
            let snapshot = try await client.fetchConnections()
            apply(snapshot: snapshot)
            self.lastErrorMessage = nil
        } catch {
            self.lastErrorMessage = error.localizedDescription
            throw error
        }
    }

    func closeConnection(id: String) async throws {
        let client = try requireClient()
        do {
            try await client.closeConnection(id: id)
            self.connections.removeAll { $0.id == id }
            self.lastErrorMessage = nil
        } catch {
            self.lastErrorMessage = error.localizedDescription
            throw error
        }
    }

    func closeAllConnections() async throws {
        let client = try requireClient()
        do {
            try await client.closeAllConnections()
            self.connections = []
            self.lastErrorMessage = nil
        } catch {
            self.lastErrorMessage = error.localizedDescription
            throw error
        }
    }

    // MARK: - Lifecycle

    private static func isCancellationError(_ error: Error) -> Bool {
        if error is CancellationError {
            return true
        }
        if let urlError = error as? URLError, urlError.code == .cancelled {
            return true
        }
        return false
    }

    private func bindManager() {
        manager.statePublisher
            .removeDuplicates()
            .sink { [weak self] state in
                guard let self else { return }
                if state.isRunning && !self.manager.isBootstrapMode {
                    self.scheduleConnect()
                } else {
                    self.teardown()
                    if self.manager.isBootstrapMode {
                        self.status = .idle
                        self.lastErrorMessage = nil
                    }
                }
            }
            .store(in: &cancellables)

        manager.effectiveConfigURLPublisher
            .removeDuplicates { lhs, rhs in
                lhs.standardizedFileURL == rhs.standardizedFileURL
            }
            .sink { [weak self] url in
                guard let self else { return }
                guard !self.manager.isBootstrapMode else {
                    self.teardown()
                    self.status = .idle
                    self.lastErrorMessage = nil
                    return
                }
                Task { [weak self] in await self?.refreshConfigRoutingMetadata(configURL: url) }
                guard self.manager.state.isRunning else { return }
                self.scheduleConnect()
            }
            .store(in: &cancellables)
    }

    private func refreshConfigRoutingMetadata(configURL: URL? = nil) async {
        guard !manager.isBootstrapMode else {
            routeFinalOutboundName = nil
            configuredProxyGroupOrder = []
            return
        }
        let url = configURL ?? manager.effectiveConfigURL
        routingMetadataGeneration += 1
        let generation = routingMetadataGeneration
        let storage = fileStorage
        let inspector = proxyGroupOrderInspector
        let (final, order) = await Task.detached(priority: .userInitiated) {
            (Self.loadRouteFinalOutboundName(from: url, fileStorage: storage), inspector.groupTags(configURL: url))
        }.value
        guard !Task.isCancelled, generation == routingMetadataGeneration,
              url.standardizedFileURL == manager.effectiveConfigURL.standardizedFileURL else { return }
        routeFinalOutboundName = final
        configuredProxyGroupOrder = order
    }

    private func applyConfiguredProxyOrder(
        to nodes: [ProxyNode]
    ) -> [ProxyNode] {
        guard !configuredProxyGroupOrder.isEmpty else {
            return nodes
        }

        let groupRanks = Dictionary(
            uniqueKeysWithValues: configuredProxyGroupOrder.enumerated().map {
                ($0.element, $0.offset)
            }
        )
        let groups = nodes.filter(\.isGroup).sorted { lhs, rhs in
            let leftRank = groupRanks[lhs.name] ?? Int.max
            let rightRank = groupRanks[rhs.name] ?? Int.max
            if leftRank != rightRank {
                return leftRank < rightRank
            }
            return lhs.name.localizedStandardCompare(rhs.name)
                == .orderedAscending
        }
        return groups + nodes.filter { !$0.isGroup }
    }

    nonisolated private static func loadRouteFinalOutboundName(
        from configURL: URL,
        fileStorage: any FileStoring
    ) -> String? {
        guard let data = try? fileStorage.readData(at: configURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let route = root["route"] as? [String: Any],
              let final = route["final"] as? String else {
            return nil
        }
        let trimmed = final.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func scheduleConnect() {
        lifecycleTask?.cancel()
        lifecycleTask = Task { [weak self] in
            await self?.connectIfNeeded(force: true)
        }
    }

    private func connectIfNeeded(force: Bool) async {
        guard !manager.isBootstrapMode else { return }
        guard manager.state.isRunning else { return }
        if !force, isConnected { return }
        if isConnecting { return }

        isConnecting = true
        defer { isConnecting = false }

        stopStreams()
        trafficStatus = .connecting
        connectionsStatus = .connecting
        recomputeStatus()

        let resolved: ClashAPIConfiguration
        do {
            await refreshConfigRoutingMetadata()
            guard !Task.isCancelled, manager.state.isRunning else { return }
            let loader = configurationLoader
            let url = manager.effectiveConfigURL
            resolved = try await Task.detached(priority: .userInitiated) {
                try loader.load(from: url)
            }.value
            guard !Task.isCancelled, manager.state.isRunning else { return }
        } catch {
            guard !Task.isCancelled, manager.state.isRunning else { return }
            let message = error.localizedDescription
            configuration = nil
            client = nil
            trafficStatus = .failed(message)
            connectionsStatus = .failed(message)
            lastErrorMessage = message
            recomputeStatus()
            return
        }

        configuration = resolved
        let newClient = clientFactory(resolved)
        client = newClient

        guard await waitUntilAPIAvailable(client: newClient) else {
            if manager.state.isRunning {
                let message = lastErrorMessage
                    ?? "Clash API 在等待超时后仍不可用（\(resolved.address)）。"
                trafficStatus = .failed(message)
                connectionsStatus = .failed(message)
                lastErrorMessage = message
                recomputeStatus()
            }
            return
        }

        do {
            versionInfo = try await newClient.fetchVersion()
            runtimeConfig = try await newClient.fetchRuntimeConfig()
            proxies = applyConfiguredProxyOrder(
                to: try await newClient.fetchProxies()
            )
            let snapshot = try await newClient.fetchConnections()
            apply(snapshot: snapshot)
        } catch {
            lastErrorMessage = error.localizedDescription
            if case .unauthorized = (error as? ClashAPIError) ?? .notConnected {
                trafficStatus = .failed(error.localizedDescription)
                connectionsStatus = .failed(error.localizedDescription)
                recomputeStatus()
                return
            }
        }

        startStreams(configuration: resolved)
    }

    private func waitUntilAPIAvailable(client: any ClashAPIClientProtocol) async -> Bool {
        for attempt in 0..<15 {
            if Task.isCancelled { return false }
            do {
                _ = try await client.fetchVersion()
                return true
            } catch let error as ClashAPIError {
                if case .unauthorized = error {
                    lastErrorMessage = error.localizedDescription
                    return false
                }
            } catch {
                // 继续重试
            }
            if !manager.state.isRunning { return false }
            try? await Task.sleep(nanoseconds: 200_000_000)
            if attempt == 14 { return false }
        }
        return false
    }

    private func startStreams(configuration: ClashAPIConfiguration) {
        trafficStatus = .connecting
        connectionsStatus = .connecting
        recomputeStatus()

        let trafficStream = ClashAPIWebSocketFactory.makeStream(path: "/traffic", configuration: configuration)
        let connectionsStream = ClashAPIWebSocketFactory.makeStream(path: "/connections", configuration: configuration)

        trafficTask = Task { [weak self] in
            for await event in trafficStream {
                guard let self else { return }
                await self.handleTrafficEvent(event)
            }
        }

        connectionsTask = Task { [weak self] in
            for await event in connectionsStream {
                guard let self else { return }
                await self.handleConnectionsEvent(event)
            }
        }
    }

    private func handleTrafficEvent(_ event: ClashAPIStreamEvent) async {
        switch event {
        case .connected:
            trafficStatus = .connected
            recomputeStatus()
        case .reconnecting(let attempt):
            trafficStatus = .reconnecting(attempt: attempt)
            recomputeStatus()
        case .disconnected(let reason):
            trafficStatus = .failed(reason)
            lastErrorMessage = reason
            recomputeStatus()
        case .message(let data):
            let frame = await Task.detached(priority: .userInitiated) {
                try? JSONDecoder().decode(TrafficFrame.self, from: data)
            }.value
            guard let frame else {
                return
            }
            traffic = TrafficSnapshot(
                uploadBytesPerSecond: frame.up,
                downloadBytesPerSecond: frame.down
            )
            lastUpdatedAt = Date()
        }
    }

    private func handleConnectionsEvent(_ event: ClashAPIStreamEvent) async {
        switch event {
        case .connected:
            connectionsStatus = .connected
            recomputeStatus()
        case .reconnecting(let attempt):
            connectionsStatus = .reconnecting(attempt: attempt)
            recomputeStatus()
        case .disconnected(let reason):
            connectionsStatus = .failed(reason)
            lastErrorMessage = reason
            recomputeStatus()
        case .message(let data):
            let snapshot = await Task.detached(priority: .userInitiated) {
                try? JSONDecoder().decode(ConnectionsSnapshot.self, from: data)
            }.value
            guard let snapshot else {
                return
            }
            apply(snapshot: snapshot)
        }
    }

    private func apply(snapshot: ConnectionsSnapshot) {
        guard snapshot != lastAppliedConnectionsSnapshot else { return }
        lastAppliedConnectionsSnapshot = snapshot

        if connections != snapshot.connections {
            connections = snapshot.connections
        }
        let updatedTotals = TrafficTotals(
            uploadTotal: snapshot.uploadTotal,
            downloadTotal: snapshot.downloadTotal,
            memoryBytes: snapshot.memory
        )
        if totals != updatedTotals {
            totals = updatedTotals
        }
        lastUpdatedAt = Date()
    }

    private func recomputeStatus() {
        let statuses = [trafficStatus, connectionsStatus]

        if statuses.allSatisfy({ $0 == .connected }) {
            status = .connected
            lastErrorMessage = nil
            return
        }

        if statuses.contains(.connected) {
            status = .connecting
            return
        }

        let reconnectAttempts = statuses.compactMap { status -> Int? in
            if case .reconnecting(let attempt) = status { return attempt }
            return nil
        }
        if let maxAttempt = reconnectAttempts.max() {
            status = .reconnecting(attempt: maxAttempt)
            return
        }

        if statuses.contains(.connecting) {
            status = .connecting
            return
        }

        for case .failed(let reason) in statuses {
            status = .failed(reason)
            return
        }

        status = .idle
    }

    private func requireClient() throws -> any ClashAPIClientProtocol {
        guard let client else {
            throw ClashAPIError.notConnected
        }
        return client
    }

    private func stopStreams() {
        trafficTask?.cancel()
        connectionsTask?.cancel()
        trafficTask = nil
        connectionsTask = nil
    }

    private func teardown() {
        lifecycleTask?.cancel()
        lifecycleTask = nil
        stopStreams()
        client = nil
        configuration = nil
        versionInfo = nil
        runtimeConfig = nil
        proxies = []
        connections = []
        traffic = .zero
        totals = .zero
        delayResults = [:]
        failedDelayProxies = []
        lastAppliedConnectionsSnapshot = nil
        lastUpdatedAt = nil
        trafficStatus = .idle
        connectionsStatus = .idle
        status = .idle
        lastErrorMessage = nil
    }
}
