import Combine
import Foundation

/// 控制系统代理的应用服务：保存原始网络服务设置、应用入站端点并可靠恢复。
@MainActor
final class SystemProxyService: ObservableObject {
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
    private let fileStorage: FileStorage
    private let client: SystemProxyClientProtocol
    private let configurationLoader: SystemProxyConfigurationLoader
    private let userDefaults: UserDefaults

    private static let desiredEnabledDefaultsKey =
        "SingDeck.SystemProxy.DesiredEnabled"

    private var cancellables: Set<AnyCancellable> = []
    private var didBootstrap = false
    private var didAutoApplyForCurrentRun = false

    var snapshotFileURL: URL {
        fileStorage.systemProxySnapshotURL
    }

    var canEnable: Bool {
        manager.state.isRunning && !isBusy
    }

    init(
        manager: any SingBoxManaging,
        fileStorage: FileStorage,
        client: SystemProxyClientProtocol = NetworksetupSystemProxyClient(),
        configurationLoader: SystemProxyConfigurationLoader = SystemProxyConfigurationLoader(),
        userDefaults: UserDefaults = .standard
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

        Task { [weak self] in
            await self?.bootstrap()
            await self?.applyDesiredAfterCoreStarted()
        }
    }

    func setEnabled(_ enabled: Bool) async {
        desiredEnabled = enabled
        persistDesiredEnabled()

        if enabled {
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
        do {
            let allServices = try await client.networkServices()
            let enabledServices = allServices.filter(\.isEnabled)
            guard !enabledServices.isEmpty else {
                status = .unavailable
                reconcileBackupState(with: [])
                return
            }

            var states: [SystemProxyServiceState] = []
            for service in enabledServices {
                states.append(try await client.readServiceState(named: service.name))
            }

            status = Self.makeStatus(from: states)
            reconcileBackupState(with: states)
        } catch {
            status = .unavailable
            errorMessage = error.localizedDescription
            hasPendingBackup = hasSnapshot && !isManagedActive
        }
    }

    func restoreOriginalSettings() async throws {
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
        guard let snapshot = try? loadSnapshot() else {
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
        guard !didBootstrap else {
            return
        }
        didBootstrap = true

        if hasSnapshot {
            await recoverStaleSnapshotIfNeeded()
        }
        await refreshStatus()
    }

    private func recoverStaleSnapshotIfNeeded() async {
        guard !isBusy else {
            return
        }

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
                switch state {
                case .stopped, .failed, .unexpectedExit:
                    self?.didAutoApplyForCurrentRun = false
                    Task { @MainActor [weak self] in
                        await self?.restoreAfterCoreStopped()
                    }
                case .running:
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

    private func restoreAfterCoreStopped() async {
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
        guard desiredEnabled,
              !didAutoApplyForCurrentRun,
              !isBusy,
              manager.state.isRunning,
              !isManagedActive else {
            return
        }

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
        do {
            configuredEndpoint = try configurationLoader.load(from: configURL)
            configurationError = nil
        } catch {
            configuredEndpoint = nil
            configurationError = error.localizedDescription
        }
    }

    private func reconcileBackupState(with enabledServiceStates: [SystemProxyServiceState]) {
        guard let snapshot = try? loadSnapshot() else {
            isManagedActive = false
            hasPendingBackup = false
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
