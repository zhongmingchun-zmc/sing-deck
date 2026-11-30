import AppKit
import Combine
import Foundation

/// 仪表盘视图模型：内核状态、实时流量、当前节点与最近活动连接。
@MainActor
final class DashboardViewModel: ObservableObject {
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

    @Published private(set) var processState: SingBoxProcessState
    @Published private(set) var binaryInfo: SingBoxBinaryInfo
    @Published private(set) var activeConfigURL: URL
    @Published private(set) var logs: [SingBoxLogEntry]
    @Published private(set) var lastCheckResult: SingBoxCheckResult?
    @Published private(set) var isValidating = false
    @Published private(set) var actionErrorMessage: String?

    @Published private(set) var apiStatus: ClashAPIStatus
    @Published private(set) var traffic: TrafficSnapshot
    @Published private(set) var totals: TrafficTotals
    @Published private(set) var trafficSamples: [TrafficSample] = []
    @Published private(set) var proxies: [ProxyNode]
    @Published private(set) var connections: [ClashConnection]
    @Published private(set) var lastUpdatedAt: Date?
    @Published private(set) var runtimeConfig: ClashRuntimeConfig?
    @Published private(set) var lastSelectedModeRawValue: String?
    @Published private(set) var runtimeProxyGroups: [ProxyNode] = []
    @Published private(set) var hasLoadedRuntimeProxyGroups = false

    @Published private(set) var activeProfile: ConfigProfile?
    @Published private(set) var profiles: [ConfigProfile] = []
    @Published private(set) var isSwitchingProfile = false
    @Published private(set) var configFileSizeBytes: Int64?
    @Published private(set) var configFileUpdatedAt: Date?
    @Published private(set) var configurationSummary: SingBoxConfigurationSummary
    @Published private(set) var localNetworkInfo: LocalNetworkInfo

    @Published private(set) var systemProxyStatus: SystemProxyStatus
    @Published private(set) var systemProxyEndpoint: SystemProxyEndpoint?
    @Published private(set) var systemProxyConfigurationError: String?
    @Published private(set) var systemProxyIsManagedActive: Bool
    @Published private(set) var systemProxyHasPendingBackup: Bool
    @Published private(set) var systemProxyIsBusy: Bool
    @Published private(set) var systemProxyError: String?

    @Published private(set) var serviceResults: [ServiceProbeResult]
    @Published private(set) var isCheckingServices: Bool
    @Published private(set) var diagnosticsError: String?
    @Published private(set) var memorySnapshot: ProcessMemorySnapshot?

    @Published private(set) var isUpdatingMode = false
    @Published private(set) var pendingModeRawValue: String?
    @Published private(set) var modeErrorMessage: String?
    @Published private(set) var peakUploadBytesPerSecond: Int64 = 0
    @Published private(set) var peakDownloadBytesPerSecond: Int64 = 0

    private let proxyService: ProxyService
    private let clashAPIService: ClashAPIService
    private let profileService: ProfileService
    private let overridesService: OverridesService
    private let runtimeConfigurationResolver: RuntimeConfigurationResolver
    private let runtimeCatalogInspector: SingBoxRuntimeProxyCatalogInspector
    private let systemProxyService: SystemProxyService
    private let diagnosticsService: DiagnosticsService
    private let fileStorage: FileStorage
    private let localIPProvider: LocalIPProvider
    private let configurationInspector: SingBoxConfigurationInspector
    private let memoryReader: ProcessMemoryReader
    private let userDefaults: UserDefaults
    private let maximumTrafficSampleCount = 60
    private static let lastOutboundModeDefaultsKey =
        "SingDeck.Dashboard.LastOutboundMode"
    private static let lastOutboundModeListDefaultsKey =
        "SingDeck.Dashboard.LastOutboundModeList"
    private var cancellables: Set<AnyCancellable> = []
    private var memorySamplingTask: Task<Void, Never>?
    private var modeUpdateGeneration = 0
    private var runtimeCatalog: RuntimeProxyCatalog = .empty
    private var cachedRuntimeCatalog: RuntimeCatalogCacheEntry?
    private var catalogLoadGeneration = 0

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

    init(
        proxyService: ProxyService,
        clashAPIService: ClashAPIService,
        profileService: ProfileService,
        overridesService: OverridesService,
        runtimeConfigurationResolver: RuntimeConfigurationResolver,
        systemProxyService: SystemProxyService,
        diagnosticsService: DiagnosticsService,
        fileStorage: FileStorage,
        localIPProvider: LocalIPProvider = LocalIPProvider(),
        configurationInspector: SingBoxConfigurationInspector = SingBoxConfigurationInspector(),
        runtimeCatalogInspector: SingBoxRuntimeProxyCatalogInspector =
            SingBoxRuntimeProxyCatalogInspector(),
        memoryReader: ProcessMemoryReader = ProcessMemoryReader(),
        userDefaults: UserDefaults = .standard
    ) {
        self.proxyService = proxyService
        self.clashAPIService = clashAPIService
        self.profileService = profileService
        self.overridesService = overridesService
        self.runtimeConfigurationResolver = runtimeConfigurationResolver
        self.runtimeCatalogInspector = runtimeCatalogInspector
        self.systemProxyService = systemProxyService
        self.diagnosticsService = diagnosticsService
        self.fileStorage = fileStorage
        self.localIPProvider = localIPProvider
        self.configurationInspector = configurationInspector
        self.memoryReader = memoryReader
        self.userDefaults = userDefaults

        self.processState = proxyService.processState
        self.binaryInfo = proxyService.binaryInfo
        self.activeConfigURL = proxyService.activeConfigURL
        self.logs = proxyService.logs
        self.lastCheckResult = proxyService.lastCheckResult

        self.apiStatus = clashAPIService.status
        self.traffic = clashAPIService.traffic
        self.totals = clashAPIService.totals
        self.proxies = clashAPIService.proxies
        self.connections = clashAPIService.connections
        self.lastUpdatedAt = clashAPIService.lastUpdatedAt
        self.runtimeConfig = clashAPIService.runtimeConfig
        self.lastSelectedModeRawValue =
            userDefaults.string(forKey: Self.lastOutboundModeDefaultsKey)
            ?? "rule"
        self.activeProfile = profileService.activeProfile
        self.profiles = profileService.profiles
        self.configFileSizeBytes = nil
        self.configFileUpdatedAt = nil
        self.configurationSummary = .unavailable
        self.localNetworkInfo = .unavailable
        self.systemProxyStatus = systemProxyService.status
        self.systemProxyEndpoint = systemProxyService.configuredEndpoint
        self.systemProxyConfigurationError = systemProxyService.configurationError
        self.systemProxyIsManagedActive = systemProxyService.isManagedActive
        self.systemProxyHasPendingBackup = systemProxyService.hasPendingBackup
        self.systemProxyIsBusy = systemProxyService.isBusy
        self.systemProxyError = systemProxyService.errorMessage
        self.serviceResults = diagnosticsService.results
        self.isCheckingServices = diagnosticsService.isChecking
        self.diagnosticsError = diagnosticsService.errorMessage
        self.memorySnapshot = nil

        bindProxyService()
        bindClashAPIService()
        bindProfileService()
        bindOverrideService()
        bindSystemProxyService()
        bindDiagnosticsService()
        refreshSupplementalData()
        startMemorySampling()
        Task { [weak self] in
            guard let self else { return }
            try? await self.reloadRuntimeProxyGroups()
        }
    }

    deinit {
        memorySamplingTask?.cancel()
    }

    // MARK: - Kernel state

    var statusLabel: String {
        processState.displayLabel
    }

    var coreHeadline: String {
        switch processState {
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
        switch processState {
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
        processState.detailMessage
    }

    var statusBadgeStyle: StatusBadge.Style {
        switch processState {
        case .stopped:
            return .inactive
        case .starting, .stopping:
            return .warning
        case .running:
            return .positive
        case .failed, .unexpectedExit:
            return .negative
        }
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

    var configFileExists: Bool {
        FileManager.default.fileExists(atPath: activeConfigURL.path)
    }

    var activeConfigName: String {
        activeConfigURL.lastPathComponent
    }

    var coreStartedAt: Date? {
        if case .running(_, let startedAt) = processState {
            return startedAt
        }
        return nil
    }

    var canStart: Bool {
        processState.canStart && !isValidating && binaryInfo.isReady
    }

    var canStop: Bool {
        processState.canStop
    }

    var canValidate: Bool {
        !isValidating && !processState.isTransitioning && binaryInfo.isReady
    }

    var displayedErrorMessage: String? {
        if let actionErrorMessage, !actionErrorMessage.isEmpty {
            return actionErrorMessage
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
        if !processState.isRunning {
            return "内核未运行"
        }
        if apiStatus.isConnected {
            return "实时"
        }
        return apiStatus.displayLabel
    }

    var uploadRateText: String {
        traffic.uploadBytesPerSecond.formattedRate()
    }

    var downloadRateText: String {
        traffic.downloadBytesPerSecond.formattedRate()
    }

    var uploadTotalText: String {
        totals.uploadTotal.formattedByteCount()
    }

    var downloadTotalText: String {
        totals.downloadTotal.formattedByteCount()
    }

    var memoryText: String {
        totals.memoryBytes.formattedByteCount()
    }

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
            if processState.isRunning && !apiStatus.isConnected {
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

    var peakUploadRateText: String {
        peakUploadBytesPerSecond.formattedRate()
    }

    var peakDownloadRateText: String {
        peakDownloadBytesPerSecond.formattedRate()
    }

    var proxyGroups: [ProxyNode] {
        runtimeProxyGroups.filter { $0.name != "GLOBAL" }
    }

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

    var supportedModes: [ClashModeOption] {
        var rawModes = runtimeConfig?.modeList ?? []
        if let currentMode = runtimeConfig?.mode,
           !currentMode.isEmpty,
           !rawModes.contains(where: {
               $0.caseInsensitiveCompare(currentMode) == .orderedSame
           }) {
            rawModes.append(currentMode)
        }
        if rawModes.isEmpty {
            rawModes = userDefaults.stringArray(
                forKey: Self.lastOutboundModeListDefaultsKey
            ) ?? []
        }
        if rawModes.isEmpty {
            rawModes = ["rule", "global", "direct"]
        }
        if let lastMode = lastSelectedModeRawValue,
           !lastMode.isEmpty,
           !rawModes.contains(where: {
               $0.caseInsensitiveCompare(lastMode) == .orderedSame
           }),
           !rawModes.contains(where: {
               ClashModeOption(rawValue: $0).title
                   == ClashModeOption(rawValue: lastMode).title
           }) {
            rawModes.append(lastMode)
        }

        var seenTitles = Set<String>()
        var options: [ClashModeOption] = []
        for rawMode in rawModes where !rawMode.isEmpty {
            let option = ClashModeOption(rawValue: rawMode)
            guard seenTitles.insert(option.title.lowercased()).inserted else {
                continue
            }
            options.append(option)
        }
        return options
    }

    var currentModeRawValue: String? {
        runtimeConfig?.mode
    }

    var currentModeDisplay: String {
        guard let currentModeRawValue else { return "未读取" }
        return ClashModeOption(rawValue: currentModeRawValue).title
    }

    var displayedModeRawValue: String? {
        let candidate = pendingModeRawValue
            ?? currentModeRawValue
            ?? lastSelectedModeRawValue
        guard let candidate else { return nil }

        let modes = supportedModes
        if let exact = modes.first(where: {
            $0.rawValue.caseInsensitiveCompare(candidate) == .orderedSame
        }) {
            return exact.rawValue
        }

        let title = ClashModeOption(rawValue: candidate).title
        return modes.first(where: { $0.title == title })?.rawValue
            ?? candidate
    }

    var canChangeMode: Bool {
        apiStatus.isConnected && runtimeConfig != nil
    }

    var systemProxyStatusText: String {
        if systemProxyIsBusy {
            return "处理中"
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
        if systemProxyIsBusy {
            return false
        }
        if systemProxyIsManagedActive {
            return true
        }
        return processState.isRunning
            && systemProxyEndpoint != nil
            && !systemProxyHasPendingBackup
    }

    var localIPDetailText: String {
        if let interfaceName = localNetworkInfo.interfaceName {
            return "接口 \(interfaceName) · 设备地址，非代理监听地址"
        }
        return localNetworkInfo.errorMessage ?? "设备地址，非代理监听地址"
    }

    var tunStateText: String {
        guard let hasTunInbound = configurationSummary.hasTunInbound else {
            return "配置不可读"
        }
        return hasTunInbound ? "配置已声明 TUN" : "未配置 TUN"
    }

    var tunStateDetail: String {
        if let tag = configurationSummary.tunTag, !tag.isEmpty {
            return "入站 \(tag) · MVP 未提供动态开关"
        }
        return "仅来自当前配置，MVP 未提供 TUN 动态开关"
    }

    var tunBadgeStyle: StatusBadge.Style {
        guard let hasTunInbound = configurationSummary.hasTunInbound else {
            return .inactive
        }
        return hasTunInbound ? .warning : .inactive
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
        let percent = snapshot.systemUsageFraction * 100
        return String(format: "占系统物理内存 %.1f%%", percent)
    }

    var memoryUsageFraction: Double {
        memorySnapshot?.systemUsageFraction ?? 0
    }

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

    func stopCore() {
        actionErrorMessage = nil
        Task {
            do {
                try await proxyService.stopCore()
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

    /// 仪表盘快捷切换配置；内核运行中时由 ProfileService 自动校验并重启内核。
    func selectProfile(_ profile: ConfigProfile) {
        guard !isSwitchingProfile else { return }
        guard activeProfile?.id != profile.id else { return }

        actionErrorMessage = nil
        isSwitchingProfile = true
        Task {
            defer { isSwitchingProfile = false }
            do {
                _ = try await profileService.switchProfile(profile)
                refreshSupplementalData()
                scheduleRuntimeProxyGroupsReload()
            } catch {
                actionErrorMessage = error.localizedDescription
            }
        }
    }

    func refreshDashboard() {
        refreshSupplementalData()
        if !hasLoadedRuntimeProxyGroups {
            Task { [weak self] in
                try? await self?.reloadRuntimeProxyGroups()
            }
        }
        if serviceResults.allSatisfy({ $0.state == .idle }) {
            checkServices()
        }
    }

    func refreshSupplementalData() {
        localNetworkInfo = localIPProvider.currentInfo()
        configurationSummary = configurationInspector.inspect(configURL: activeConfigURL)
        activeProfile = profileService.activeProfile
        refreshConfigurationFileInfo()
        refreshMemoryUsage()

        Task {
            await systemProxyService.refreshStatus()
        }
    }

    func checkServices() {
        guard !isCheckingServices else { return }
        Task {
            await diagnosticsService.checkAll()
        }
    }

    func updateMode(_ modeRawValue: String) {
        guard canChangeMode,
              displayedModeRawValue?.caseInsensitiveCompare(modeRawValue) != .orderedSame else {
            return
        }

        modeUpdateGeneration += 1
        let generation = modeUpdateGeneration
        modeErrorMessage = nil
        pendingModeRawValue = modeRawValue
        isUpdatingMode = true
        Task {
            do {
                let updatedConfig = try await clashAPIService.updateMode(modeRawValue)
                guard generation == modeUpdateGeneration else { return }
                runtimeConfig = updatedConfig
                rememberOutboundMode(updatedConfig.mode ?? modeRawValue)
                pendingModeRawValue = nil
                isUpdatingMode = false
                if let actualMode = updatedConfig.mode,
                   actualMode.caseInsensitiveCompare(modeRawValue) != .orderedSame {
                    modeErrorMessage = "内核返回的模式为「\(actualMode)」。"
                }
            } catch {
                guard generation == modeUpdateGeneration else { return }
                pendingModeRawValue = nil
                isUpdatingMode = false
                modeErrorMessage = error.localizedDescription
            }
        }
    }

    private func rememberOutboundMode(_ rawValue: String?) {
        guard let rawValue, !rawValue.isEmpty else { return }
        if lastSelectedModeRawValue?.caseInsensitiveCompare(rawValue) != .orderedSame {
            lastSelectedModeRawValue = rawValue
        }
        userDefaults.set(rawValue, forKey: Self.lastOutboundModeDefaultsKey)
    }

    private func rememberOutboundModeList(_ modeList: [String]?) {
        guard let modeList else { return }
        let modes = modeList.filter {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !modes.isEmpty else { return }
        if userDefaults.stringArray(
            forKey: Self.lastOutboundModeListDefaultsKey
        ) != modes {
            userDefaults.set(
                modes,
                forKey: Self.lastOutboundModeListDefaultsKey
            )
        }
    }

    func setSystemProxyEnabled(_ enabled: Bool) {
        guard !systemProxyIsBusy else { return }
        Task {
            await systemProxyService.setEnabled(enabled)
        }
    }

    func copyLocalIP() {
        guard let address = localNetworkInfo.ipv4Address else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(address, forType: .string)
    }

    func clearLogs() {
        proxyService.clearLogs()
    }

    func copyLogsToPasteboard() {
        let formatter = Self.logTimeFormatter
        let content = logs
            .map { "[\(formatter.string(from: $0.timestamp))] [\($0.level.tag)] \($0.message)" }
            .joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(content, forType: .string)
    }

    func reconnectAPI() {
        actionErrorMessage = nil
        clashAPIService.reconnect()
    }

    func formattedTimestamp(_ date: Date) -> String {
        Self.logTimeFormatter.string(from: date)
    }

    func formattedBytes(_ bytes: Int64) -> String {
        bytes.formattedByteCount()
    }

    // MARK: - Bindings

    private func bindProxyService() {
        proxyService.$processState
            .sink { [weak self] newState in
                self?.processState = newState
                if newState.isRunning || newState == .stopped {
                    self?.actionErrorMessage = nil
                }
                if !newState.isRunning && !newState.isTransitioning {
                    self?.trafficSamples = []
                    self?.peakUploadBytesPerSecond = 0
                    self?.peakDownloadBytesPerSecond = 0
                }
                self?.refreshMemoryUsage()
            }
            .store(in: &cancellables)

        proxyService.$binaryInfo
            .sink { [weak self] newInfo in
                self?.binaryInfo = newInfo
            }
            .store(in: &cancellables)

        proxyService.$activeConfigURL
            .sink { [weak self] newURL in
                self?.activeConfigURL = newURL
                self?.actionErrorMessage = nil
                self?.configurationSummary = self?.configurationInspector.inspect(configURL: newURL)
                    ?? .unavailable
                self?.refreshConfigurationFileInfo()
                self?.scheduleRuntimeProxyGroupsReload()
            }
            .store(in: &cancellables)

        proxyService.$effectiveConfigURL
            .removeDuplicates { lhs, rhs in
                lhs.standardizedFileURL == rhs.standardizedFileURL
            }
            .sink { [weak self] _ in
                guard let self else { return }
                Task {
                    try? await self.reloadRuntimeProxyGroups()
                }
            }
            .store(in: &cancellables)

        proxyService.$processState
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] newState in
                switch newState {
                case .stopped, .failed, .unexpectedExit:
                    self?.scheduleRuntimeProxyGroupsReload()
                case .starting, .running, .stopping:
                    break
                }
            }
            .store(in: &cancellables)

        proxyService.$logs
            .sink { [weak self] newLogs in
                self?.logs = newLogs
            }
            .store(in: &cancellables)

        proxyService.$lastCheckResult
            .sink { [weak self] newResult in
                self?.lastCheckResult = newResult
            }
            .store(in: &cancellables)
    }

    private func bindClashAPIService() {
        clashAPIService.$status
            .sink { [weak self] newStatus in
                self?.apiStatus = newStatus
            }
            .store(in: &cancellables)

        clashAPIService.$runtimeConfig
            .sink { [weak self] newConfig in
                self?.runtimeConfig = newConfig
                self?.rememberOutboundMode(newConfig?.mode)
                self?.rememberOutboundModeList(newConfig?.modeList)
            }
            .store(in: &cancellables)

        clashAPIService.$traffic
            .sink { [weak self] newTraffic in
                self?.traffic = newTraffic
                self?.recordTraffic(newTraffic)
            }
            .store(in: &cancellables)

        clashAPIService.$totals
            .sink { [weak self] newTotals in
                self?.totals = newTotals
            }
            .store(in: &cancellables)

        clashAPIService.$proxies
            .sink { [weak self] newProxies in
                self?.proxies = newProxies
                self?.applyRuntimeProxyLiveState()
            }
            .store(in: &cancellables)

        clashAPIService.$connections
            .sink { [weak self] newConnections in
                self?.connections = newConnections
            }
            .store(in: &cancellables)

        clashAPIService.$lastUpdatedAt
            .sink { [weak self] updatedAt in
                self?.lastUpdatedAt = updatedAt
            }
            .store(in: &cancellables)
    }

    private func bindProfileService() {
        Publishers.CombineLatest(
            profileService.$profiles,
            profileService.$activeProfileID
        )
        .sink { [weak self] profiles, _ in
            guard let self else { return }
            self.profiles = profiles
            self.activeProfile = self.profileService.activeProfile
            self.scheduleRuntimeProxyGroupsReload()
        }
        .store(in: &cancellables)
    }

    private func bindOverrideService() {
        overridesService.$scripts
            .dropFirst()
            .map { scripts in
                scripts.map {
                    "\($0.id.uuidString)-\($0.updatedAt.timeIntervalSince1970)"
                }
            }
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.scheduleRuntimeProxyGroupsReload()
            }
            .store(in: &cancellables)
    }

    private func bindSystemProxyService() {
        systemProxyService.$status
            .sink { [weak self] newStatus in
                self?.systemProxyStatus = newStatus
            }
            .store(in: &cancellables)

        systemProxyService.$configuredEndpoint
            .sink { [weak self] endpoint in
                self?.systemProxyEndpoint = endpoint
            }
            .store(in: &cancellables)

        systemProxyService.$configurationError
            .sink { [weak self] message in
                self?.systemProxyConfigurationError = message
            }
            .store(in: &cancellables)

        systemProxyService.$isManagedActive
            .sink { [weak self] isActive in
                self?.systemProxyIsManagedActive = isActive
            }
            .store(in: &cancellables)

        systemProxyService.$hasPendingBackup
            .sink { [weak self] hasPendingBackup in
                self?.systemProxyHasPendingBackup = hasPendingBackup
            }
            .store(in: &cancellables)

        systemProxyService.$isBusy
            .sink { [weak self] isBusy in
                self?.systemProxyIsBusy = isBusy
            }
            .store(in: &cancellables)

        systemProxyService.$errorMessage
            .sink { [weak self] message in
                self?.systemProxyError = message
            }
            .store(in: &cancellables)
    }

    private func bindDiagnosticsService() {
        diagnosticsService.$results
            .sink { [weak self] results in
                self?.serviceResults = results
            }
            .store(in: &cancellables)

        diagnosticsService.$isChecking
            .sink { [weak self] isChecking in
                self?.isCheckingServices = isChecking
            }
            .store(in: &cancellables)

        diagnosticsService.$errorMessage
            .sink { [weak self] message in
                self?.diagnosticsError = message
            }
            .store(in: &cancellables)
    }

    private func recordTraffic(_ snapshot: TrafficSnapshot) {
        guard processState.isRunning else { return }

        peakUploadBytesPerSecond = max(peakUploadBytesPerSecond, snapshot.uploadBytesPerSecond)
        peakDownloadBytesPerSecond = max(peakDownloadBytesPerSecond, snapshot.downloadBytesPerSecond)

        trafficSamples.append(
            TrafficSample(
                receivedAt: snapshot.receivedAt,
                uploadBytesPerSecond: snapshot.uploadBytesPerSecond,
                downloadBytesPerSecond: snapshot.downloadBytesPerSecond
            )
        )

        if trafficSamples.count > maximumTrafficSampleCount {
            trafficSamples.removeFirst(trafficSamples.count - maximumTrafficSampleCount)
        }
    }

    private func refreshConfigurationFileInfo() {
        guard fileStorage.fileExists(at: activeConfigURL) else {
            configFileSizeBytes = nil
            configFileUpdatedAt = nil
            return
        }

        configFileSizeBytes = fileStorage.fileSize(at: activeConfigURL)
        let attributes = try? FileManager.default.attributesOfItem(atPath: activeConfigURL.path)
        configFileUpdatedAt = attributes?[.modificationDate] as? Date
    }

    private func refreshMemoryUsage() {
        memorySnapshot = memoryReader.read(corePID: processState.processIdentifier)
    }

    private func startMemorySampling() {
        memorySamplingTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.refreshMemoryUsage()
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }

    private func scheduleRuntimeProxyGroupsReload() {
        let state = proxyService.processState
        guard !state.isRunning, state != .starting else {
            return
        }

        Task { [weak self] in
            try? await self?.reloadRuntimeProxyGroups()
        }
    }

    private func reloadRuntimeProxyGroups(force: Bool = false) async throws {
        catalogLoadGeneration += 1
        let generation = catalogLoadGeneration
        let plan = try makeRuntimeCatalogPlan()

        if !force,
           let cachedRuntimeCatalog,
           cachedRuntimeCatalog.signature == plan.signature {
            runtimeCatalog = cachedRuntimeCatalog.catalog
            hasLoadedRuntimeProxyGroups = true
            applyRuntimeProxyLiveState()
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
        hasLoadedRuntimeProxyGroups = true
        applyRuntimeProxyLiveState()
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

    private func applyRuntimeProxyLiveState() {
        let liveNodes = Dictionary(
            proxies.map { ($0.name, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        runtimeProxyGroups = runtimeCatalog.groups.map { group in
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

    private func modificationDate(of url: URL) -> TimeInterval {
        guard let attributes = try? FileManager.default.attributesOfItem(
            atPath: url.path
        ),
            let date = attributes[.modificationDate] as? Date else {
            return 0
        }
        return date.timeIntervalSince1970
    }

    private static let logTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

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
