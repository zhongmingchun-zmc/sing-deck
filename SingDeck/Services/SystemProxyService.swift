import Combine
import Foundation

/// 控制系统代理的应用服务：保存原始网络服务设置、应用入站端点并可靠恢复。
@MainActor
final class SystemProxyService: ObservableObject, SystemProxyCoordinating {
    @Published private(set) var status: SystemProxyStatus = .unknown
    @Published private(set) var configuredEndpoint: SystemProxyEndpoint?
    @Published private(set) var configurationError: String?
    @Published private(set) var isManagedActive = false
    @Published private(set) var hasPendingBackup = false
    @Published private(set) var isBusy = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var lastRecoveryMessage: String?
    /// 用户期望的系统代理状态：内核停止时只保存，启动后自动应用。
    @Published private(set) var desiredEnabled: Bool

    private let manager: any SingBoxManaging
    private let fileStorage: any FileStoring
    private let client: SystemProxyClientProtocol
    private let configurationLoader: any SystemProxyConfigurationLoading
    private let userDefaults: UserDefaults

    private static let desiredEnabledDefaultsKey =
        "SingDeck.SystemProxy.DesiredEnabled"

    private var cancellables: Set<AnyCancellable> = []
    private var didBootstrap = false
    private var didAutoApplyForCurrentRun = false
    private var isCoreRestartPaused = false
    private var managedActiveBeforeRestart = false
    private var isTerminating = false
    private var didAttemptSynchronousRestore = false
    private var pendingMutationCount = 0
    private var terminationWaiters: [CheckedContinuation<Void, Never>] = []
    private var lastStatusRefreshAt: Date?
    private var statusRefreshTask: Task<Void, Never>?

    /// 先关闭异步入口，再停止内核；已排队的状态回调也会检查此标志。
    func beginTermination() {
        isTerminating = true
        cancellables.removeAll()
    }

    /// 已开始的操作先收尾，避免同步恢复与异步 apply/restore 交叉执行。
    func waitForPendingOperations() async {
        guard pendingMutationCount > 0 else { return }
        await withCheckedContinuation { terminationWaiters.append($0) }
    }

    private func endMutation() {
        pendingMutationCount -= 1
        if pendingMutationCount == 0 {
            let waiters = terminationWaiters
            terminationWaiters.removeAll()
            waiters.forEach { $0.resume() }
        }
    }

    var snapshotFileURL: URL {
        fileStorage.systemProxySnapshotURL
    }

    var canEnable: Bool {
        !isTerminating
            && manager.state.isRunning
            && !manager.isBootstrapMode
            && !isBusy
    }

    init(
        manager: any SingBoxManaging,
        fileStorage: any FileStoring,
        client: SystemProxyClientProtocol = NetworksetupSystemProxyClient(),
        configurationLoader: any SystemProxyConfigurationLoading = SystemProxyConfigurationLoader(),
        userDefaults: UserDefaults = .standard,
        automaticallyBootstrap: Bool = true
    ) {
        self.manager = manager
        self.fileStorage = fileStorage
        self.client = client
        self.configurationLoader = configurationLoader
        self.userDefaults = userDefaults
        self.desiredEnabled = userDefaults.bool(
            forKey: Self.desiredEnabledDefaultsKey
        )

        refreshConfiguredEndpoint(manager.effectiveConfigURL)
        bindManager()

        if automaticallyBootstrap {
            Task { [weak self] in
                await self?.bootstrap()
                await self?.applyDesiredAfterCoreStarted()
            }
        }
    }

    func setEnabled(_ enabled: Bool) async {
        guard !isTerminating else { return }
        pendingMutationCount += 1
        defer { endMutation() }
        desiredEnabled = enabled
        persistDesiredEnabled()

        if enabled {
            if manager.isBootstrapMode {
                desiredEnabled = false
                persistDesiredEnabled()
                errorMessage =
                    SystemProxyError.bootstrapConfigurationActive.localizedDescription
                return
            }
            guard manager.state.isRunning else {
                // 内核未运行：只保存期望状态，启动后自动应用。
                errorMessage = nil
                return
            }
            do {
                try await enable()
            } catch {
                desiredEnabled = false
                persistDesiredEnabled()
                errorMessage = error.localizedDescription
                hasPendingBackup = hasSnapshot && !isManagedActive
            }
            return
        }

        do {
            if hasSnapshot {
                try await restoreOriginalSettings()
            }
        } catch {
            errorMessage = error.localizedDescription
            hasPendingBackup = hasSnapshot && !isManagedActive
        }
    }

    func refreshStatus() async {
        if manager.isBootstrapMode {
            status = .unavailable
            configuredEndpoint = nil
            configurationError = nil
            return
        }
        await refreshStatusIfNeeded(force: true)
    }

    func refreshStatusIfNeeded(
        maximumAge: TimeInterval = 3,
        force: Bool = false
    ) async {
        guard !isTerminating else { return }
        if manager.isBootstrapMode {
            status = .unavailable
            configuredEndpoint = nil
            configurationError = nil
            lastStatusRefreshAt = Date()
            return
        }
        if !force,
           let lastStatusRefreshAt,
           Date().timeIntervalSince(lastStatusRefreshAt) < maximumAge {
            return
        }
        if let statusRefreshTask {
            await statusRefreshTask.value
            return
        }

        let task = Task { @MainActor [weak self] in
            await self?.performStatusRefresh()
            self?.statusRefreshTask = nil
        }
        statusRefreshTask = task
        await task.value
    }

    private func performStatusRefresh() async {
        do {
            let allServices = try await client.networkServices()
            let enabledServices = allServices.filter(\.isEnabled)
            guard !isTerminating else { return }
            guard !enabledServices.isEmpty else {
                status = .unavailable
                reconcileBackupState(with: [])
                lastStatusRefreshAt = Date()
                return
            }

            var states: [SystemProxyServiceState] = []
            for service in enabledServices {
                states.append(try await client.readServiceState(named: service.name))
            }
            guard !isTerminating else { return }

            status = Self.makeStatus(from: states)
            reconcileBackupState(with: states)
            lastStatusRefreshAt = Date()
        } catch {
            status = .unavailable
            errorMessage = error.localizedDescription
            hasPendingBackup = hasSnapshot && !isManagedActive
            lastStatusRefreshAt = Date()
        }
    }

    func restoreOriginalSettings() async throws {
        guard !isTerminating else { return }
        pendingMutationCount += 1
        defer { endMutation() }
        guard !isBusy else {
            throw SystemProxyError.operationInProgress
        }

        isBusy = true
        defer {
            isBusy = false
        }

        guard let snapshot = try loadSnapshot() else {
            await refreshStatus()
            return
        }

        do {
            let availableServices = try await client.networkServices()
            let serviceNames = Self.restorableServiceNames(
                for: snapshot,
                availableServices: availableServices
            )
            var currentStates: [SystemProxyServiceState] = []
            for serviceName in serviceNames {
                currentStates.append(
                    try await client.readServiceState(named: serviceName)
                )
            }
            guard !isTerminating else { return }

            switch Self.evaluateRestore(
                snapshot: snapshot,
                availableServices: availableServices,
                currentStates: currentStates
            ) {
            case .restore(let restorableStates):
                try await client.restore(restorableStates)
                try removeSnapshot()

                isManagedActive = false
                hasPendingBackup = false
                errorMessage = nil
                lastRecoveryMessage = "已恢复原始系统代理设置。"
                await refreshStatus()
            case .preserve(let reason):
                isManagedActive = false
                hasPendingBackup = true
                errorMessage = reason
                lastRecoveryMessage = reason
                await refreshStatus()
                hasPendingBackup = true
                errorMessage = reason
            }
        } catch {
            let wrapped = SystemProxyError.restoreFailed(error.localizedDescription)
            errorMessage = wrapped.localizedDescription
            hasPendingBackup = hasSnapshot
            throw wrapped
        }
    }

    /// 应用退出时在主线程同步执行，确保 `networksetup` 完成恢复后再结束进程。
    func restoreSynchronouslyIfNeeded() {
        beginTermination()
        guard !didAttemptSynchronousRestore else { return }
        didAttemptSynchronousRestore = true
        let snapshot: SystemProxySnapshot
        do {
            guard let loaded = try loadSnapshot() else { return }
            snapshot = loaded
        } catch {
            hasPendingBackup = hasSnapshot
            errorMessage = "读取原始系统代理快照失败：\(error.localizedDescription)"
            return
        }

        do {
            let availableServices = try client.networkServicesSynchronously()
            let serviceNames = Self.restorableServiceNames(
                for: snapshot,
                availableServices: availableServices
            )
            var currentStates: [SystemProxyServiceState] = []
            for serviceName in serviceNames {
                currentStates.append(
                    try client.readServiceStateSynchronously(named: serviceName)
                )
            }

            switch Self.evaluateRestore(
                snapshot: snapshot,
                availableServices: availableServices,
                currentStates: currentStates
            ) {
            case .restore(let restorableStates):
                try client.restoreSynchronously(restorableStates)
                try removeSnapshot()

                isManagedActive = false
                hasPendingBackup = false
                errorMessage = nil
                lastRecoveryMessage = "已恢复原始系统代理设置。"
            case .preserve(let reason):
                isManagedActive = false
                hasPendingBackup = true
                errorMessage = reason
                lastRecoveryMessage = reason
            }
        } catch {
            // 保留快照，下次启动时继续尝试恢复，避免静默丢失原始设置。
            hasPendingBackup = hasSnapshot
            errorMessage = SystemProxyError.restoreFailed(
                error.localizedDescription
            ).localizedDescription
        }
    }

    private func bootstrap() async {
        guard !isTerminating, !didBootstrap else {
            return
        }
        didBootstrap = true

        if hasSnapshot {
            await recoverStaleSnapshotIfNeeded()
        }
        await refreshStatus()
    }

    private func recoverStaleSnapshotIfNeeded() async {
        guard !isTerminating, !isBusy else {
            return
        }
        pendingMutationCount += 1
        defer { endMutation() }

        isBusy = true
        defer {
            isBusy = false
        }

        do {
            guard let snapshot = try loadSnapshot() else {
                return
            }

            let allServices = try await client.networkServices()
            let serviceNames = Self.restorableServiceNames(
                for: snapshot,
                availableServices: allServices
            )
            var currentStates: [SystemProxyServiceState] = []
            for serviceName in serviceNames {
                currentStates.append(try await client.readServiceState(named: serviceName))
            }
            guard !isTerminating else { return }

            switch Self.evaluateRestore(
                snapshot: snapshot,
                availableServices: allServices,
                currentStates: currentStates
            ) {
            case .restore(let restorableStates):
                try await client.restore(restorableStates)
                try removeSnapshot()

                isManagedActive = false
                hasPendingBackup = false
                errorMessage = nil
                lastRecoveryMessage = "已恢复上次异常退出前的原始系统代理设置。"
            case .preserve(let reason):
                isManagedActive = false
                hasPendingBackup = true
                errorMessage = reason
                lastRecoveryMessage = reason
            }
        } catch {
            hasPendingBackup = hasSnapshot
            errorMessage = SystemProxyError.restoreFailed(error.localizedDescription).localizedDescription
        }
    }

    private func enable() async throws {
        guard !isTerminating else { return }
        guard !manager.isBootstrapMode else {
            throw SystemProxyError.bootstrapConfigurationActive
        }
        guard !isBusy else {
            throw SystemProxyError.operationInProgress
        }

        isBusy = true
        defer {
            isBusy = false
        }

        errorMessage = nil

        guard manager.state.isRunning else {
            throw SystemProxyError.coreNotRunning
        }
        guard !hasSnapshot else {
            throw SystemProxyError.snapshotConflict
        }

        let endpoint = try configurationLoader.load(from: manager.effectiveConfigURL)
        configuredEndpoint = endpoint

        let allServices = try await client.networkServices()
        let enabledServiceNames = allServices.filter(\.isEnabled).map(\.name)
        guard !enabledServiceNames.isEmpty else {
            throw SystemProxyError.noEnabledNetworkServices
        }

        var originalStates: [SystemProxyServiceState] = []
        for serviceName in enabledServiceNames {
            let state = try await client.readServiceState(named: serviceName)
            if Self.requiresAuthentication(state) {
                throw SystemProxyError.originalProxyRequiresAuthentication(serviceName)
            }
            originalStates.append(state)
        }

        guard !isTerminating else { return }
        let snapshot = SystemProxySnapshot(endpoint: endpoint, services: originalStates)
        try saveSnapshot(snapshot)

        do {
            try await client.apply(endpoint, to: enabledServiceNames)

            var currentStates: [SystemProxyServiceState] = []
            for serviceName in enabledServiceNames {
                currentStates.append(try await client.readServiceState(named: serviceName))
            }
            try Self.verify(currentStates, endpoint: endpoint)

            guard manager.state.isRunning else {
                throw SystemProxyError.coreNotRunning
            }

            status = Self.makeStatus(from: currentStates)
            isManagedActive = true
            hasPendingBackup = false
            errorMessage = nil
            lastRecoveryMessage = nil
        } catch {
            let originalError = error
            do {
                try await client.restore(originalStates)
                try removeSnapshot()
                await refreshStatus()
            } catch let restoreError {
                hasPendingBackup = true
                let wrapped = SystemProxyError.restoreFailed(
                    "\(originalError.localizedDescription)；\(restoreError.localizedDescription)"
                )
                errorMessage = wrapped.localizedDescription
                throw wrapped
            }
            throw originalError
        }
    }

    private func bindManager() {
        manager.statePublisher
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] state in
                guard let self, !self.isTerminating else { return }
                switch state {
                case .stopped, .failed, .unexpectedExit:
                    self.didAutoApplyForCurrentRun = false
                    // 配置切换事务期间的短暂停止不等于用户显式停止。
                    guard !self.isCoreRestartPaused else { break }
                    Task { @MainActor [weak self] in
                        await self?.restoreAfterCoreStopped()
                    }
                case .running:
                    // 事务期间的运行事件由 endCoreRestartAndReapply 统一处理。
                    guard !self.isCoreRestartPaused else { break }
                    Task { @MainActor [weak self] in
                        await self?.applyDesiredAfterCoreStarted()
                    }
                case .starting, .stopping:
                    break
                }
            }
            .store(in: &cancellables)

        manager.effectiveConfigURLPublisher
            .removeDuplicates()
            .sink { [weak self] url in
                self?.refreshConfiguredEndpoint(url)
            }
            .store(in: &cancellables)
    }

    // MARK: - 内核重启事务（配置切换）

    /// 配置切换会让内核短暂「停止 → 启动」：暂停自动恢复，避免切换期间系统代理被关掉。
    func beginCoreRestart() {
        isCoreRestartPaused = true
        managedActiveBeforeRestart = isManagedActive
    }

    /// 内核重启事务结束：内核恢复运行则按新入站重新应用；未恢复则按停止语义还原。
    func endCoreRestartAndReapply() async {
        defer {
            isCoreRestartPaused = false
            managedActiveBeforeRestart = false
        }

        guard manager.state.isRunning else {
            // 内核未能恢复（如回滚后仍失败）：与用户显式停止保持同一恢复语义。
            didAutoApplyForCurrentRun = false
            await restoreAfterCoreStopped(allowDuringRestart: true)
            return
        }

        guard managedActiveBeforeRestart else {
            // 切换前未开启系统代理；如果用户期望开启，按新配置重新尝试。
            await applyDesiredAfterCoreStarted()
            return
        }
        await reapplyManagedEndpoint()
    }

    /// 把既有原始快照重新指向当前生效配置的入站端口；快照中的原始设置保持不变。
    private func reapplyManagedEndpoint() async {
        guard !isTerminating else { return }
        pendingMutationCount += 1
        defer { endMutation() }
        let snapshot: SystemProxySnapshot
        do {
            guard let loaded = try loadSnapshot() else {
                isManagedActive = false
                hasPendingBackup = false
                await applyDesiredAfterCoreStarted()
                return
            }
            snapshot = loaded
        } catch {
            hasPendingBackup = hasSnapshot
            errorMessage = "读取原始系统代理快照失败，未覆盖备份：\(error.localizedDescription)"
            return
        }

        do {
            let endpoint = try configurationLoader.load(from: manager.effectiveConfigURL)
            let serviceNames = snapshot.services.map(\.serviceName)
            guard !serviceNames.isEmpty else {
                try await restoreOriginalSettings()
                errorMessage = SystemProxyError.restoreFailed("快照中没有可恢复的网络服务。").localizedDescription
                return
            }

            try await client.apply(endpoint, to: serviceNames)
            var currentStates: [SystemProxyServiceState] = []
            for serviceName in serviceNames {
                currentStates.append(try await client.readServiceState(named: serviceName))
            }
            try Self.verify(currentStates, endpoint: endpoint)

            try saveSnapshot(SystemProxySnapshot(endpoint: endpoint, services: snapshot.services))

            configuredEndpoint = endpoint
            status = Self.makeStatus(from: currentStates)
            isManagedActive = true
            hasPendingBackup = false
            errorMessage = nil
            lastRecoveryMessage = "系统代理已随配置切换更新到 \(endpoint.displayAddress)，原始设置仍在备份中。"
            // 受管代理已重新应用，防止后续常规自动应用流程重复执行。
            didAutoApplyForCurrentRun = true
        } catch {
            // 新端点应用失败：按失败语义恢复原始设置，并保留重新应用失败的原因。
            // restoreOriginalSettings 成功时可能会清空 errorMessage，因此恢复后再补写。
            let reapplyMessage =
                "配置切换完成，但重新应用系统代理失败：\(error.localizedDescription)"
            do {
                try await restoreOriginalSettings()
                errorMessage = reapplyMessage
            } catch {
                hasPendingBackup = hasSnapshot
                errorMessage = "\(reapplyMessage)\n恢复原始设置失败：\(error.localizedDescription)"
            }
        }
    }

    private func restoreAfterCoreStopped(allowDuringRestart: Bool = false) async {
        guard !isTerminating, !isCoreRestartPaused || allowDuringRestart else { return }
        pendingMutationCount += 1
        defer { endMutation() }
        guard hasSnapshot else {
            await refreshStatus()
            return
        }

        do {
            try await restoreOriginalSettings()
        } catch {
            errorMessage = error.localizedDescription
            hasPendingBackup = hasSnapshot
        }
    }

    /// 内核启动后按用户期望自动应用系统代理；失败时回退为关并报错，避免假装已开启。
    private func applyDesiredAfterCoreStarted() async {
        guard !isTerminating, desiredEnabled,
              !didAutoApplyForCurrentRun,
              !isBusy,
              manager.state.isRunning,
              !manager.isBootstrapMode,
              !isManagedActive else {
            return
        }

        pendingMutationCount += 1
        defer { endMutation() }
        didAutoApplyForCurrentRun = true
        do {
            try await enable()
        } catch {
            desiredEnabled = false
            persistDesiredEnabled()
            errorMessage = "内核已启动，但自动应用系统代理失败：\(error.localizedDescription)"
            hasPendingBackup = hasSnapshot && !isManagedActive
        }
    }

    private func persistDesiredEnabled() {
        userDefaults.set(desiredEnabled, forKey: Self.desiredEnabledDefaultsKey)
    }

    private func refreshConfiguredEndpoint(_ configURL: URL) {
        if manager.isBootstrapMode {
            configuredEndpoint = nil
            configurationError = nil
            return
        }
        do {
            configuredEndpoint = try configurationLoader.load(from: configURL)
            configurationError = nil
        } catch {
            configuredEndpoint = nil
            configurationError = error.localizedDescription
        }
    }

    private func reconcileBackupState(with enabledServiceStates: [SystemProxyServiceState]) {
        let snapshot: SystemProxySnapshot
        do {
            guard let loaded = try loadSnapshot() else {
                isManagedActive = false
                hasPendingBackup = false
                return
            }
            snapshot = loaded
        } catch {
            isManagedActive = false
            hasPendingBackup = hasSnapshot
            errorMessage = "读取系统代理备份状态失败：\(error.localizedDescription)"
            return
        }

        let currentByName = Dictionary(
            uniqueKeysWithValues: enabledServiceStates.map { ($0.serviceName, $0) }
        )
        let relevantStates = snapshot.services.compactMap {
            currentByName[$0.serviceName]
        }

        isManagedActive = !relevantStates.isEmpty && relevantStates.allSatisfy {
            Self.matchesManagedSettings($0, endpoint: snapshot.managedEndpoint)
        }
        hasPendingBackup = !isManagedActive
    }

    private static func makeStatus(from states: [SystemProxyServiceState]) -> SystemProxyStatus {
        var activeNames: [String] = []
        var host: String?
        var port: Int?

        for state in states {
            let protocols = [state.web, state.secureWeb, state.socks]
            for proxy in protocols where proxy.isEnabled {
                if host == nil, let server = proxy.server, let proxyPort = proxy.port {
                    host = server
                    port = proxyPort
                }
            }

            if protocols.contains(where: \.isEnabled) ||
                state.autoProxyEnabled ||
                state.autoDiscoveryEnabled {
                activeNames.append(state.serviceName)
            }
        }

        return SystemProxyStatus(
            isAvailable: true,
            isEnabled: !activeNames.isEmpty,
            host: host,
            port: port,
            serviceNames: activeNames
        )
    }

    private static func verify(
        _ states: [SystemProxyServiceState],
        endpoint: SystemProxyEndpoint
    ) throws {
        for state in states {
            guard matchesManagedSettings(state, endpoint: endpoint) else {
                throw SystemProxyError.verificationFailed(
                    "网络服务“\(state.serviceName)”没有按预期指向 \(endpoint.displayAddress)。"
                )
            }
        }
    }

    private enum RestoreEvaluation {
        case restore([SystemProxyServiceState])
        case preserve(reason: String)
    }

    private static let externallyModifiedSnapshotMessage =
        "检测到系统代理已被其他程序修改，未自动覆盖；原始设置备份已保留。"
    private static let noRestorableServicesMessage =
        "未找到可恢复的网络服务，原始系统代理备份已保留，未自动覆盖。"

    private static func restorableServiceNames(
        for snapshot: SystemProxySnapshot,
        availableServices: [SystemProxyNetworkService]
    ) -> [String] {
        let availableNames = Set(availableServices.map(\.name))
        return snapshot.services
            .map(\.serviceName)
            .filter(availableNames.contains)
            .sorted()
    }

    private static func evaluateRestore(
        snapshot: SystemProxySnapshot,
        availableServices: [SystemProxyNetworkService],
        currentStates: [SystemProxyServiceState]
    ) -> RestoreEvaluation {
        let availableNames = Set(availableServices.map(\.name))
        let restorableStates = snapshot.services.filter {
            availableNames.contains($0.serviceName)
        }

        guard !restorableStates.isEmpty else {
            return .preserve(reason: noRestorableServicesMessage)
        }

        let currentByName = Dictionary(
            uniqueKeysWithValues: currentStates.map { ($0.serviceName, $0) }
        )
        let stillManaged = restorableStates.allSatisfy { snapshotState in
            guard let currentState = currentByName[snapshotState.serviceName] else {
                return false
            }
            return matchesManagedSettings(
                currentState,
                endpoint: snapshot.managedEndpoint
            )
        }

        guard stillManaged else {
            return .preserve(reason: externallyModifiedSnapshotMessage)
        }

        return .restore(restorableStates)
    }

    static func matchesManagedSettings(
        _ state: SystemProxyServiceState,
        endpoint: SystemProxyEndpoint
    ) -> Bool {
        guard !state.autoProxyEnabled, !state.autoDiscoveryEnabled else {
            return false
        }

        if endpoint.supportsHTTP {
            guard matches(state.web, endpoint: endpoint),
                  matches(state.secureWeb, endpoint: endpoint) else {
                return false
            }
        }

        if endpoint.supportsSOCKS {
            guard matches(state.socks, endpoint: endpoint) else {
                return false
            }
        }

        return endpoint.supportsHTTP || endpoint.supportsSOCKS
    }

    private static func matches(
        _ proxy: SystemProxyProtocolState,
        endpoint: SystemProxyEndpoint
    ) -> Bool {
        proxy.isEnabled &&
            proxy.server == endpoint.host &&
            proxy.port == endpoint.port
    }

    private static func requiresAuthentication(_ state: SystemProxyServiceState) -> Bool {
        state.web.requiresAuthentication ||
            state.secureWeb.requiresAuthentication ||
            state.socks.requiresAuthentication
    }

    private var hasSnapshot: Bool {
        fileStorage.fileExists(at: fileStorage.systemProxySnapshotURL)
    }

    nonisolated private func loadSnapshot() throws -> SystemProxySnapshot? {
        let url = fileStorage.systemProxySnapshotURL
        guard fileStorage.fileExists(at: url) else {
            return nil
        }

        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let snapshot = try decoder.decode(SystemProxySnapshot.self, from: data)
            guard snapshot.version == SystemProxySnapshot.currentVersion else {
                throw SystemProxyError.snapshotReadFailed("不支持的备份版本 \(snapshot.version)。")
            }
            return snapshot
        } catch let error as SystemProxyError {
            throw error
        } catch {
            throw SystemProxyError.snapshotReadFailed(error.localizedDescription)
        }
    }

    nonisolated private func saveSnapshot(_ snapshot: SystemProxySnapshot) throws {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(snapshot)
            try fileStorage.writeDataAtomically(data, to: fileStorage.systemProxySnapshotURL)
        } catch {
            throw SystemProxyError.snapshotWriteFailed(error.localizedDescription)
        }
    }

    nonisolated private func removeSnapshot() throws {
        do {
            try fileStorage.removeItemIfExists(at: fileStorage.systemProxySnapshotURL)
        } catch {
            throw SystemProxyError.snapshotWriteFailed(error.localizedDescription)
        }
    }
}
