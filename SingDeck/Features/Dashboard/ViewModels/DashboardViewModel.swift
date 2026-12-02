import Combine
import Foundation

/// 仪表盘视图模型：内核状态、实时流量、当前节点与最近活动连接。
@MainActor
final class DashboardViewModel: ObservableObject {
    typealias TrafficSample = DashboardTrafficSampler.TrafficSample

    var processState: SingBoxProcessState { proxyService.processState }
    var isBootstrapMode: Bool { proxyService.isBootstrapMode }
    var binaryInfo: SingBoxBinaryInfo { proxyService.binaryInfo }
    var activeConfigURL: URL { proxyService.activeConfigURL }
    var lastCheckResult: SingBoxCheckResult? { proxyService.lastCheckResult }
    @Published private(set) var isValidating = false
    @Published private(set) var isApplyingRuntimeConfiguration = false
    @Published private(set) var isCheckingKernel = false
    @Published private(set) var isRestartingKernel = false
    @Published private(set) var isKernelFileHealthy = false
    @Published private(set) var actionErrorMessage: String?
    var runtimeCatalogError: String? { runtimeCatalogModel.runtimeCatalogError }
    var apiStatus: ClashAPIStatus { clashAPIService.status }
    var traffic: TrafficSnapshot { trafficSampler.traffic }
    var totals: TrafficTotals { trafficSampler.totals }
    var trafficSamples: [TrafficSample] { trafficSampler.trafficSamples }
    var proxies: [ProxyNode] { clashAPIService.proxies }
    var connections: [ClashConnection] { clashAPIService.connections }
    var lastUpdatedAt: Date? { clashAPIService.lastUpdatedAt }
    var runtimeConfig: ClashRuntimeConfig? { clashAPIService.runtimeConfig }
    var lastSelectedModeRawValue: String? { modeModel.lastSelectedModeRawValue }
    var outboundModePreference: String? { modeModel.outboundModePreference }
    var runtimeProxyGroups: [ProxyNode] { runtimeCatalogModel.runtimeProxyGroups }
    var activeProfile: ConfigProfile? { profileService.activeProfile }
    var profiles: [ConfigProfile] { profileService.profiles }
    @Published private(set) var isSwitchingProfile = false
    @Published private(set) var configFileSizeBytes: Int64?
    @Published private(set) var configFileUpdatedAt: Date?
    @Published private(set) var configurationSummary: SingBoxConfigurationSummary
    @Published private(set) var localNetworkInfo: LocalNetworkInfo
    var systemProxyStatus: SystemProxyStatus { systemProxyService.status }
    var systemProxyEndpoint: SystemProxyEndpoint? { systemProxyService.configuredEndpoint }
    var systemProxyConfigurationError: String? { systemProxyService.configurationError }
    var systemProxyIsManagedActive: Bool { systemProxyService.isManagedActive }
    var systemProxyHasPendingBackup: Bool { systemProxyService.hasPendingBackup }
    var systemProxyIsBusy: Bool { systemProxyService.isBusy }
    var systemProxyError: String? { systemProxyService.errorMessage }
    var serviceResults: [ServiceProbeResult] { diagnosticsService.results }
    var isCheckingServices: Bool { diagnosticsService.isChecking }
    var diagnosticsError: String? { diagnosticsService.errorMessage }
    var memorySnapshot: ProcessMemorySnapshot? { memoryModel.memorySnapshot }
    var isUpdatingMode: Bool { modeModel.isUpdatingMode }
    var pendingModeRawValue: String? { modeModel.pendingModeRawValue }
    var modeErrorMessage: String? { modeModel.modeErrorMessage }
    /// 虚拟网卡偏好：仅做 View 持久化，尚未接入 TUN 后端。
    @Published private(set) var tunPreferenceEnabled: Bool
    var peakUploadBytesPerSecond: Int64 { trafficSampler.peakUploadBytesPerSecond }
    var peakDownloadBytesPerSecond: Int64 { trafficSampler.peakDownloadBytesPerSecond }

    let trafficSampler: DashboardTrafficSampler
    let memoryModel: DashboardMemoryModel
    let runtimeCatalogModel: DashboardRuntimeCatalogModel
    let modeModel: DashboardModeModel
    let logsModel: DashboardLogsModel
    private let coreStatusModel: CoreStatusModel
    private let proxyService: ProxyService
    private let clashAPIService: ClashAPIService
    private let profileService: ProfileService
    private let overridesService: OverridesService
    private let systemProxyService: SystemProxyService
    private let diagnosticsService: DiagnosticsService
    private let fileStorage: FileStorage
    private let clipboard: any ClipboardWriting
    private let localIPProvider: LocalIPProvider
    private let configurationInspector: SingBoxConfigurationInspector
    private let userDefaults: UserDefaults
    private static let tunPreferenceDefaultsKey = "SingDeck.Dashboard.TunPreferenceEnabled"
    private var cancellables: Set<AnyCancellable> = []
    private var configurationRefreshGeneration = 0
    private var lastInvalidationSnapshot: DashboardInvalidationSnapshot?
    private var validatedKernelFileMarker: KernelFileMarker?
    private var kernelHealthMonitorTask: Task<Void, Never>?

    private struct KernelFileMarker: Equatable {
        let modifiedAt: TimeInterval
        let size: Int64
    }

    init(
        proxyService: ProxyService,
        clashAPIService: ClashAPIService,
        profileService: ProfileService,
        overridesService: OverridesService,
        runtimeCatalogLoader: RuntimeCatalogLoader,
        systemProxyService: SystemProxyService,
        diagnosticsService: DiagnosticsService,
        fileStorage: FileStorage,
        clipboard: any ClipboardWriting,
        localIPProvider: LocalIPProvider = LocalIPProvider(),
        configurationInspector: SingBoxConfigurationInspector = SingBoxConfigurationInspector(),
        memoryReader: ProcessMemoryReader = ProcessMemoryReader(),
        userDefaults: UserDefaults = .standard,
        coreStatusModel: CoreStatusModel? = nil
    ) {
        self.proxyService = proxyService
        self.clashAPIService = clashAPIService
        self.profileService = profileService
        self.overridesService = overridesService
        self.systemProxyService = systemProxyService
        self.diagnosticsService = diagnosticsService
        self.fileStorage = fileStorage
        self.clipboard = clipboard
        self.localIPProvider = localIPProvider
        self.configurationInspector = configurationInspector
        self.userDefaults = userDefaults
        self.coreStatusModel = coreStatusModel ?? CoreStatusModel(
            proxyService: proxyService, clashAPIService: clashAPIService
        )
        self.logsModel = DashboardLogsModel(
            proxyService: proxyService,
            clipboard: clipboard
        )
        self.trafficSampler = DashboardTrafficSampler(
            proxyService: proxyService, clashAPIService: clashAPIService
        )
        self.memoryModel = DashboardMemoryModel(proxyService: proxyService, memoryReader: memoryReader)
        self.runtimeCatalogModel = DashboardRuntimeCatalogModel(
            loader: runtimeCatalogLoader, proxyService: proxyService,
            clashAPIService: clashAPIService, profileService: profileService,
            overridesService: overridesService
        )
        self.modeModel = DashboardModeModel(
            proxyService: proxyService, clashAPIService: clashAPIService, userDefaults: userDefaults
        )
        self.tunPreferenceEnabled = userDefaults.bool(forKey: Self.tunPreferenceDefaultsKey)
        self.configurationSummary = .unavailable
        self.localNetworkInfo = .unavailable

        bindServiceInvalidations()
        bindProxyService()
        refreshSupplementalData()
        refreshKernelFileHealth(recordValidationIfHealthy: true)
        startKernelHealthMonitoring()
    }

    deinit {
        kernelHealthMonitorTask?.cancel()
    }

    // MARK: - Kernel state

    var statusLabel: String { coreStatusModel.statusLabel }
    var coreHeadline: String { coreStatusModel.coreHeadline }
    var coreStatusIcon: String { coreStatusModel.coreStatusIcon }
    var statusDetail: String { coreStatusModel.statusDetail }
    var statusProcessState: SingBoxProcessState {
        coreStatusModel.statusProcessState
    }

    var statusBadgeStyle: StatusBadge.Style {
        switch statusProcessState {
        case .stopped:
            return .inactive
        case .starting, .stopping:
            return .warning
        case .running:
            return isBootstrapMode ? .warning : .positive
        case .failed, .unexpectedExit:
            return .negative
        }
    }

    var binaryVersionDisplay: String { coreStatusModel.binaryVersionDisplay }

    var configFileExists: Bool {
        FileManager.default.fileExists(atPath: activeConfigURL.path)
    }

    var kernelFileExists: Bool {
        fileStorage.fileExists(at: binaryInfo.executableURL)
    }

    var canOperateKernelStatus: Bool {
        !isCheckingKernel
            && !isRestartingKernel
            && !processState.isTransitioning
    }

    var activeConfigName: String { coreStatusModel.activeConfigName }
    var coreStartedAt: Date? { coreStatusModel.coreStartedAt }

    var canStart: Bool {
        (
            processState.canStart
                || (isBootstrapMode && processState.isRunning)
        )
            && !isValidating
            && binaryInfo.isReady
    }

    var canStop: Bool {
        processState.canStop
    }

    var canApplyRuntimeConfiguration: Bool {
        processState.isRunning
            && isBootstrapMode
            && configFileExists
            && !isApplyingRuntimeConfiguration
            && binaryInfo.isReady
    }

    var primaryActionDisabled: Bool {
        if processState.isTransitioning
            || isApplyingRuntimeConfiguration
            || isRestartingKernel {
            return true
        }
        if processState.isRunning && isBootstrapMode {
            return !canApplyRuntimeConfiguration
        }
        return !canStop && !canStart
    }

    var primaryActionOpacity: Double {
        primaryActionDisabled ? 0.55 : 1
    }

    var canValidate: Bool {
        !isValidating && !processState.isTransitioning && binaryInfo.isReady
    }

    var displayedErrorMessage: String? {
        let messages = [
            actionErrorMessage, runtimeCatalogError,
            profileService.lastIndexLoadError, profileService.lastErrorMessage,
            overridesService.lastErrorMessage, proxyService.logStorageErrorMessage
        ].compactMap { $0 }.filter { !$0.isEmpty }
        if !messages.isEmpty {
            return messages.joined(separator: "\n")
        }
        switch processState {
        case .failed(let message):
            return message
        case .unexpectedExit(let exitCode, let reason):
            return reason.isEmpty
                ? "进程异常退出（退出码: \(exitCode)）"
                : "进程异常退出（退出码: \(exitCode)）：\n\(reason)"
        default:
            return nil
        }
    }

    // MARK: - Clash API state

    var apiErrorMessage: String? {
        if case .failed(let message) = apiStatus {
            return message
                .replacingOccurrences(of: "Clash API", with: "实时数据服务")
                .replacingOccurrences(of: " 实时数据服务", with: "实时数据服务")
        }
        return nil
    }

    var apiStatusLabel: String {
        apiStatus.displayLabel
    }

    var apiStatusBadgeStyle: StatusBadge.Style {
        switch apiStatus {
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

    var apiEndpointText: String {
        clashAPIService.configuration?.address ?? "未配置"
    }

    var apiVersionText: String {
        clashAPIService.versionInfo?.version ?? "—"
    }

    var trafficStatusLabel: String {
        if !statusProcessState.isRunning {
            return "内核未运行"
        }
        if apiStatus.isConnected {
            return "实时"
        }
        return apiStatus.displayLabel
    }

    var uploadRateText: String { trafficSampler.uploadRateText }
    var downloadRateText: String { trafficSampler.downloadRateText }
    var uploadTotalText: String { trafficSampler.uploadTotalText }
    var downloadTotalText: String { trafficSampler.downloadTotalText }
    var memoryText: String { trafficSampler.memoryText }

    var selectionChain: [String] {
        guard processState.isRunning, apiStatus.isConnected, !proxies.isEmpty else {
            return []
        }
        return clashAPIService.primarySelectionChain()
    }

    var currentNodeName: String {
        selectionChain.last ?? "—"
    }

    var currentGroupName: String? {
        clashAPIService.primaryGroup?.name
    }

    var currentGroup: ProxyNode? {
        clashAPIService.primaryGroup
    }

    var selectionChainText: String {
        guard !selectionChain.isEmpty else {
            if statusProcessState.isRunning && !apiStatus.isConnected {
                return "正在读取当前出口"
            }
            return "启动内核后自动读取"
        }
        return selectionChain.joined(separator: " → ")
    }

    var hasProxySelection: Bool {
        currentProxyNode != nil || currentGroup != nil
    }

    var currentProxyNode: ProxyNode? {
        guard let currentProxyName = selectionChain.last else {
            return nil
        }
        return proxies.first { $0.name == currentProxyName }
    }

    var currentProxyTypeText: String {
        currentProxyNode?.type ?? "—"
    }

    var currentProxyDelay: Int? {
        guard let node = currentProxyNode else { return nil }
        return clashAPIService.delayResults[node.name] ?? node.lastDelayMilliseconds
    }

    var currentProxyDelayText: String {
        guard let delay = currentProxyDelay else { return "延迟未知" }
        return "\(delay) ms"
    }

    var currentProxyDelayStyle: StatusBadge.Style {
        guard let delay = currentProxyDelay else { return .inactive }
        switch delay {
        case ..<100:
            return .positive
        case ..<300:
            return .warning
        default:
            return .negative
        }
    }

    var currentGroupMemberCountText: String {
        guard let group = currentGroup else { return "—" }
        return "\(group.groupMembers.count) 个成员"
    }

    var peakUploadRateText: String { trafficSampler.peakUploadRateText }
    var peakDownloadRateText: String { trafficSampler.peakDownloadRateText }
    var proxyGroups: [ProxyNode] { runtimeCatalogModel.proxyGroups }

    var configDisplayName: String {
        activeProfile?.name ?? activeConfigName
    }

    var configFileSizeText: String {
        configFileSizeBytes?.formattedByteCount() ?? "—"
    }

    var configUpdatedText: String {
        configFileUpdatedAt.map(Self.profileDateFormatter.string(from:)) ?? "—"
    }

    var configValidationText: String {
        if let result = lastCheckResult {
            return result.isValid ? "校验通过" : "校验失败"
        }
        if activeProfile?.lastValidatedAt != nil {
            return "已校验"
        }
        return "未校验"
    }

    var configValidationDetailText: String {
        if let result = lastCheckResult {
            return "本次校验 \(Self.profileDateFormatter.string(from: result.checkedAt))"
        }
        if let lastValidatedAt = activeProfile?.lastValidatedAt {
            return "上次校验 \(Self.profileDateFormatter.string(from: lastValidatedAt))"
        }
        return "尚未使用 sing-box 校验"
    }

    var configValidationStyle: StatusBadge.Style {
        if let result = lastCheckResult {
            return result.isValid ? .positive : .negative
        }
        if activeProfile?.lastValidatedAt != nil {
            return .positive
        }
        return .inactive
    }

    var supportedModes: [ClashModeOption] { modeModel.supportedModes }
    var currentModeRawValue: String? { modeModel.currentModeRawValue }
    var currentModeDisplay: String { modeModel.currentModeDisplay }
    var displayedModeRawValue: String? { modeModel.displayedModeRawValue }
    var canChangeMode: Bool { modeModel.canChangeMode }

    var isCoreRunning: Bool {
        processState.isRunning && !isBootstrapMode
    }

    var systemProxyToggleValue: Bool {
        if isBootstrapMode {
            return false
        }
        return isCoreRunning
            ? systemProxyIsManagedActive
            : systemProxyService.desiredEnabled
    }

    var systemProxyStatusText: String {
        if systemProxyIsBusy {
            return "处理中"
        }
        if isBootstrapMode {
            return systemProxyService.desiredEnabled
                ? "启动内核后自动开启"
                : "启动内核后可开启"
        }
        if !isCoreRunning {
            return systemProxyService.desiredEnabled
                ? "内核停止 · 启动后自动应用"
                : "未启用"
        }
        if !systemProxyStatus.isLoaded {
            return "检查中"
        }
        if !systemProxyStatus.isAvailable {
            return "不可用"
        }
        if systemProxyIsManagedActive {
            return "已开启"
        }
        if systemProxyStatus.isEnabled {
            return "已由其他配置开启"
        }
        return "已关闭"
    }

    var systemProxyBadgeStyle: StatusBadge.Style {
        if systemProxyIsBusy {
            return .warning
        }
        if isBootstrapMode {
            return .inactive
        }
        if !isCoreRunning {
            return systemProxyService.desiredEnabled ? .warning : .inactive
        }
        if !systemProxyStatus.isLoaded {
            return .inactive
        }
        if systemProxyIsManagedActive {
            return .positive
        }
        if systemProxyStatus.isEnabled {
            return .warning
        }
        return systemProxyStatus.isAvailable ? .inactive : .negative
    }

    var systemProxyEndpointText: String {
        systemProxyEndpoint?.displayAddress
            ?? systemProxyStatus.displayAddress
            ?? systemProxyConfigurationError
            ?? "未读取"
    }

    var canToggleSystemProxy: Bool {
        !systemProxyIsBusy
            && !isBootstrapMode
    }

    var localIPDetailText: String {
        if let interfaceName = localNetworkInfo.interfaceName {
            return "接口 \(interfaceName) · 设备地址，非代理监听地址"
        }
        return localNetworkInfo.errorMessage ?? "设备地址，非代理监听地址"
    }

    var tunStateText: String {
        let actual: String
        if let hasTunInbound = configurationSummary.hasTunInbound {
            actual = hasTunInbound ? "配置已声明 TUN" : "未配置 TUN"
        } else {
            actual = "配置不可读"
        }
        return tunPreferenceEnabled ? "\(actual) · 偏好已开启" : "\(actual) · 偏好已关闭"
    }

    var tunStateDetail: String {
        let actualDetail: String
        if let tag = configurationSummary.tunTag, !tag.isEmpty {
            actualDetail = "入站 \(tag)"
        } else {
            actualDetail = "实际状态仅来自当前配置"
        }
        let preference = tunPreferenceEnabled
            ? "偏好：开启（仅保存，尚未接入 TUN 后端）"
            : "偏好：关闭（仅保存，尚未接入 TUN 后端）"
        return "\(actualDetail) · \(preference)"
    }

    var tunBadgeStyle: StatusBadge.Style {
        guard let hasTunInbound = configurationSummary.hasTunInbound else {
            return .inactive
        }
        return hasTunInbound ? .warning : .inactive
    }

    var applicationMemoryText: String { memoryModel.applicationMemoryText }
    var coreMemoryText: String { memoryModel.coreMemoryText }
    var totalMemoryText: String { memoryModel.totalMemoryText }
    var memoryUsageText: String { memoryModel.memoryUsageText }
    var memoryUsageFraction: Double { memoryModel.memoryUsageFraction }

    var lastUpdatedText: String {
        guard let lastUpdatedAt else { return "等待实时数据" }
        return "更新于 \(Self.clockFormatter.string(from: lastUpdatedAt))"
    }

    var recentConnections: [ClashConnection] {
        connections
            .sorted { lhs, rhs in
                switch (lhs.startedAt, rhs.startedAt) {
                case let (left?, right?):
                    return left > right
                case (.some, .none):
                    return true
                case (.none, .some):
                    return false
                case (.none, .none):
                    return false
                }
            }
            .prefix(5)
            .map { $0 }
    }

    // MARK: - Actions

    func startCore() {
        actionErrorMessage = nil
        Task {
            do {
                try await proxyService.startCore()
            } catch {
                actionErrorMessage = error.localizedDescription
            }
        }
    }

    func applyRuntimeConfiguration() {
        guard canApplyRuntimeConfiguration else { return }
        actionErrorMessage = nil
        isApplyingRuntimeConfiguration = true
        Task {
            defer { isApplyingRuntimeConfiguration = false }
            do {
                try await proxyService.restartWithActiveRuntimeConfiguration()
            } catch {
                actionErrorMessage = error.localizedDescription
            }
        }
    }

    func stopCore() {
        actionErrorMessage = nil
        Task {
            do {
                try await proxyService.restartWithBootstrapConfiguration()
            } catch {
                actionErrorMessage = error.localizedDescription
            }
        }
    }

    func operateKernelStatus() {
        if isKernelFileHealthy {
            restartKernelWithCurrentConfiguration()
        } else {
            checkKernelFile()
        }
    }

    func checkKernelFile() {
        guard !isCheckingKernel else { return }
        actionErrorMessage = nil
        isCheckingKernel = true
        Task {
            await proxyService.verifyCoreInfo()
            refreshKernelFileHealth(recordValidationIfHealthy: true)
            isCheckingKernel = false
        }
    }

    func restartKernelWithCurrentConfiguration() {
        guard isKernelFileHealthy, !isRestartingKernel else { return }
        actionErrorMessage = nil
        isRestartingKernel = true
        Task {
            defer { isRestartingKernel = false }
            await proxyService.verifyCoreInfo()
            refreshKernelFileHealth(recordValidationIfHealthy: true)
            guard isKernelFileHealthy else {
                actionErrorMessage = binaryInfo.errorMessage
                    ?? "内核文件不可用，请重新检查或恢复内核文件。"
                return
            }
            do {
                try await proxyService.restartWithCurrentConfiguration()
            } catch {
                actionErrorMessage = error.localizedDescription
            }
        }
    }

    func validateConfiguration() {
        actionErrorMessage = nil
        isValidating = true
        Task {
            defer { isValidating = false }
            do {
                _ = try await proxyService.validateCurrentConfiguration()
            } catch {
                actionErrorMessage = error.localizedDescription
            }
        }
    }

    /// 仪表盘快捷切换配置；与配置页共用 ProfileSwitchResult 的结果语义。
    func selectProfile(_ profile: ConfigProfile) {
        guard !isSwitchingProfile else { return }
        guard activeProfile?.id != profile.id else { return }

        actionErrorMessage = nil
        isSwitchingProfile = true
        Task {
            defer { isSwitchingProfile = false }
            do {
                let result = try await profileService.switchProfile(profile)
                refreshSupplementalData()
                runtimeCatalogModel.scheduleReload()
                if let failure = result.failureMessage {
                    actionErrorMessage = failure
                }
            } catch {
                actionErrorMessage = error.localizedDescription
            }
        }
    }

    func refreshDashboard() {
        refreshSupplementalData(forceSystemProxyRefresh: true)
        Task { [weak self] in
            await self?.runtimeCatalogModel.refresh()
        }
        if serviceResults.allSatisfy({ $0.state == .idle }) {
            checkServices()
        }
    }

    func refreshSupplementalData(
        forceSystemProxyRefresh: Bool = false
    ) {
        refreshConfigurationFileInfo()
        memoryModel.refresh()

        Task {
            await systemProxyService.refreshStatusIfNeeded(
                force: forceSystemProxyRefresh
            )
        }
    }

    func checkServices() {
        guard !isCheckingServices else { return }
        Task {
            await diagnosticsService.checkAll()
        }
    }

    func updateMode(_ modeRawValue: String) {
        modeModel.updateMode(modeRawValue)
    }

    func setSystemProxyEnabled(_ enabled: Bool) {
        guard !systemProxyIsBusy else { return }
        Task {
            await systemProxyService.setEnabled(enabled)
        }
    }

    func setTunEnabled(_ enabled: Bool) {
        guard tunPreferenceEnabled != enabled else { return }
        tunPreferenceEnabled = enabled
        userDefaults.set(enabled, forKey: Self.tunPreferenceDefaultsKey)
    }

    func copyLocalIP() {
        guard let address = localNetworkInfo.ipv4Address else { return }
        clipboard.writeString(address)
    }

    func reconnectAPI() {
        actionErrorMessage = nil
        clashAPIService.reconnect()
    }

    func formattedBytes(_ bytes: Int64) -> String {
        bytes.formattedByteCount()
    }

    // MARK: - Bindings

    private func bindServiceInvalidations() {
        let publishers: [AnyPublisher<Void, Never>] = [
            proxyService.objectWillChange, clashAPIService.objectWillChange,
            systemProxyService.objectWillChange, diagnosticsService.objectWillChange,
            profileService.objectWillChange, overridesService.objectWillChange,
            trafficSampler.objectWillChange, memoryModel.objectWillChange,
            runtimeCatalogModel.objectWillChange, modeModel.objectWillChange
        ].map { $0.eraseToAnyPublisher() }

        Publishers.MergeMany(publishers)
            .throttle(
                for: .milliseconds(50),
                scheduler: RunLoop.main,
                latest: true
            )
            .sink { [weak self] in
                self?.invalidateForChangedDashboardValues()
            }
            .store(in: &cancellables)
    }

    private func invalidateForChangedDashboardValues() {
        let snapshot = DashboardInvalidationSnapshot(
            processState: processState,
            binaryInfo: binaryInfo,
            activeConfigURL: activeConfigURL,
            lastCheckResult: lastCheckResult,
            logStorageErrorMessage: proxyService.logStorageErrorMessage,
            apiStatus: apiStatus,
            apiConfiguration: clashAPIService.configuration,
            apiVersion: clashAPIService.versionInfo,
            traffic: traffic,
            totals: totals,
            proxies: proxies,
            connections: connections,
            lastUpdatedAt: lastUpdatedAt,
            runtimeConfig: runtimeConfig,
            routeFinalOutboundName: clashAPIService.routeFinalOutboundName,
            delayResults: clashAPIService.delayResults,
            selectionChain: selectionChain,
            activeProfile: activeProfile,
            profiles: profiles,
            profileIndexError: profileService.lastIndexLoadError,
            profileError: profileService.lastErrorMessage,
            overrideError: overridesService.lastErrorMessage,
            systemProxyStatus: systemProxyStatus,
            systemProxyEndpoint: systemProxyEndpoint,
            systemProxyConfigurationError: systemProxyConfigurationError,
            systemProxyIsManagedActive: systemProxyIsManagedActive,
            systemProxyHasPendingBackup: systemProxyHasPendingBackup,
            systemProxyIsBusy: systemProxyIsBusy,
            systemProxyError: systemProxyError,
            systemProxyDesiredEnabled: systemProxyService.desiredEnabled,
            serviceResults: serviceResults,
            isCheckingServices: isCheckingServices,
            diagnosticsError: diagnosticsError,
            memorySnapshot: memorySnapshot,
            lastSelectedModeRawValue: lastSelectedModeRawValue,
            outboundModePreference: outboundModePreference,
            isUpdatingMode: isUpdatingMode,
            pendingModeRawValue: pendingModeRawValue,
            modeErrorMessage: modeErrorMessage,
            runtimeProxyGroups: runtimeProxyGroups,
            runtimeCatalogError: runtimeCatalogError,
            trafficSamples: trafficSamples,
            peakUploadBytesPerSecond: peakUploadBytesPerSecond,
            peakDownloadBytesPerSecond: peakDownloadBytesPerSecond
        )
        guard snapshot != lastInvalidationSnapshot else { return }
        lastInvalidationSnapshot = snapshot
        objectWillChange.send()
    }

    private func bindProxyService() {
        proxyService.statePublisher
            .sink { [weak self] state in
                if state.isRunning || state == .stopped {
                    self?.actionErrorMessage = nil
                }
            }
            .store(in: &cancellables)
        proxyService.activeConfigURLPublisher
            .sink { [weak self] url in
                guard let self else { return }
                self.actionErrorMessage = nil
                self.refreshConfigurationFileInfo(url: url)
            }
            .store(in: &cancellables)
    }

    private func refreshConfigurationFileInfo(url: URL? = nil) {
        let targetURL = url ?? activeConfigURL
        configurationRefreshGeneration += 1
        let generation = configurationRefreshGeneration
        let storage = fileStorage
        let provider = localIPProvider
        let inspector = configurationInspector
        Task { [weak self] in
            let (file, network) = await Task.detached(priority: .userInitiated) {
                (ConfigurationFileSnapshot.read(at: targetURL, storage: storage, inspector: inspector), provider.currentInfo())
            }.value
            guard let self, generation == self.configurationRefreshGeneration else { return }
            self.configurationSummary = file.summary
            self.configFileSizeBytes = file.sizeBytes
            self.configFileUpdatedAt = file.modifiedAt
            self.localNetworkInfo = network
        }
    }

    private func startKernelHealthMonitoring() {
        kernelHealthMonitorTask?.cancel()
        kernelHealthMonitorTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                } catch {
                    return
                }
                guard let self else { return }
                self.refreshKernelFileHealth()
            }
        }
    }

    private func refreshKernelFileHealth(
        recordValidationIfHealthy: Bool = false
    ) {
        let url = binaryInfo.executableURL
        let exists = fileStorage.fileExists(at: url)
        let executable = exists && fileStorage.isExecutable(at: url)
        let marker = kernelFileMarker(at: url)
        if recordValidationIfHealthy,
           exists,
           executable,
           binaryInfo.errorMessage == nil {
            validatedKernelFileMarker = marker
        }

        let markerHasChanged: Bool
        if let validatedKernelFileMarker {
            markerHasChanged = marker != validatedKernelFileMarker
        } else {
            markerHasChanged = false
        }
        let healthy =
            exists
            && executable
            && binaryInfo.errorMessage == nil
            && !markerHasChanged
        if isKernelFileHealthy != healthy {
            isKernelFileHealthy = healthy
        }
    }

    private func kernelFileMarker(at url: URL) -> KernelFileMarker? {
        guard let attributes = try? FileManager.default.attributesOfItem(
            atPath: url.path
        ) else {
            return nil
        }
        let modifiedAt = (attributes[.modificationDate] as? Date)?
            .timeIntervalSince1970 ?? 0
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        return KernelFileMarker(modifiedAt: modifiedAt, size: size)
    }

    private static let profileDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    private static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()
}

private struct DashboardInvalidationSnapshot: Equatable {
    let processState: SingBoxProcessState
    let binaryInfo: SingBoxBinaryInfo
    let activeConfigURL: URL
    let lastCheckResult: SingBoxCheckResult?
    let logStorageErrorMessage: String?
    let apiStatus: ClashAPIStatus
    let apiConfiguration: ClashAPIConfiguration?
    let apiVersion: ClashVersionInfo?
    let traffic: TrafficSnapshot
    let totals: TrafficTotals
    let proxies: [ProxyNode]
    let connections: [ClashConnection]
    let lastUpdatedAt: Date?
    let runtimeConfig: ClashRuntimeConfig?
    let routeFinalOutboundName: String?
    let delayResults: [String: Int]
    let selectionChain: [String]
    let activeProfile: ConfigProfile?
    let profiles: [ConfigProfile]
    let profileIndexError: String?
    let profileError: String?
    let overrideError: String?
    let systemProxyStatus: SystemProxyStatus
    let systemProxyEndpoint: SystemProxyEndpoint?
    let systemProxyConfigurationError: String?
    let systemProxyIsManagedActive: Bool
    let systemProxyHasPendingBackup: Bool
    let systemProxyIsBusy: Bool
    let systemProxyError: String?
    let systemProxyDesiredEnabled: Bool
    let serviceResults: [ServiceProbeResult]
    let isCheckingServices: Bool
    let diagnosticsError: String?
    let memorySnapshot: ProcessMemorySnapshot?
    let lastSelectedModeRawValue: String?
    let outboundModePreference: String?
    let isUpdatingMode: Bool
    let pendingModeRawValue: String?
    let modeErrorMessage: String?
    let runtimeProxyGroups: [ProxyNode]
    let runtimeCatalogError: String?
    let trafficSamples: [DashboardTrafficSampler.TrafficSample]
    let peakUploadBytesPerSecond: Int64
    let peakDownloadBytesPerSecond: Int64
}
