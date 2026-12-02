import Combine
import Foundation

enum DNSStrategySelection: String, CaseIterable, Identifiable {
    case inherit
    case preferIPv4
    case preferIPv6
    case ipv4Only
    case ipv6Only

    var id: String { rawValue }

    var title: String {
        switch self {
        case .inherit:
            return "跟随 sing-box 默认"
        case .preferIPv4:
            return "优先 IPv4"
        case .preferIPv6:
            return "优先 IPv6"
        case .ipv4Only:
            return "仅 IPv4"
        case .ipv6Only:
            return "仅 IPv6"
        }
    }

    var strategy: DNSStrategy? {
        switch self {
        case .inherit:
            return nil
        case .preferIPv4:
            return .preferIPv4
        case .preferIPv6:
            return .preferIPv6
        case .ipv4Only:
            return .ipv4Only
        case .ipv6Only:
            return .ipv6Only
        }
    }

    init(strategy: DNSStrategy?) {
        switch strategy {
        case .preferIPv4:
            self = .preferIPv4
        case .preferIPv6:
            self = .preferIPv6
        case .ipv4Only:
            self = .ipv4Only
        case .ipv6Only:
            self = .ipv6Only
        case nil:
            self = .inherit
        }
    }
}

enum DNSModeSelection: String, CaseIterable, Identifiable {
    case realIP
    case fakeIP

    var id: String { rawValue }

    var title: String {
        switch self {
        case .realIP:
            return "Real IP"
        case .fakeIP:
            return "FakeIP"
        }
    }

    var mode: DNSMode {
        switch self {
        case .realIP:
            return .realIP
        case .fakeIP:
            return .fakeIP
        }
    }

    init(mode: DNSMode) {
        switch mode {
        case .realIP:
            self = .realIP
        case .fakeIP:
            self = .fakeIP
        }
    }
}

/// 设置页状态：Geo 资源生命周期、DNS 表单、预览、保存与重启提示。
@MainActor
final class SettingsViewModel: ObservableObject {
    @Published var isGeoExpanded = false
    @Published var isDNSExpanded = false

    @Published private(set) var geoResources: [GeoResourceSnapshot] = []
    @Published private(set) var isRefreshingGeo = false
    @Published private(set) var updatingGeoIDs: Set<String> = []
    @Published private(set) var isUpdatingAllGeo = false
    @Published private(set) var geoStatusMessage: String?

    @Published var dnsEnabled = false
    @Published var dnsModeSelection: DNSModeSelection = .realIP
    @Published var fakeIPv4Range = ""
    @Published var fakeIPv6Range = ""
    @Published var domesticURI = ""
    @Published var foreignURI = ""
    @Published var defaultURI = ""
    @Published var strategySelection: DNSStrategySelection = .inherit
    @Published var isAdvancedExpanded = false

    @Published private(set) var isPreviewingDNS = false
    @Published private(set) var isSavingDNS = false
    @Published private(set) var isRestartingCore = false
    @Published private(set) var dnsStatusMessage: String?
    @Published private(set) var dnsWarnings: [String] = []
    @Published private(set) var needsRestart = false
    @Published private(set) var processState: SingBoxProcessState
    @Published var jsonPreview: JSONPreviewContent?
    @Published private(set) var errorMessage: String?

    private let fileStorage: FileStorage
    private let geoResourceService: GeoResourceService
    private let dnsSettingsStore: DNSOverrideSettingsStore
    private let runtimeConfigurationResolver: RuntimeConfigurationResolver
    private let proxyService: ProxyService
    private let profileService: ProfileService
    private let fileRevealer: any FileRevealing
    private var savedDNSSettings: DNSOverrideSettings
    private var cancellables: Set<AnyCancellable> = []
    private var didLoad = false

    init(
        fileStorage: FileStorage,
        geoResourceService: GeoResourceService,
        dnsSettingsStore: DNSOverrideSettingsStore,
        runtimeConfigurationResolver: RuntimeConfigurationResolver,
        proxyService: ProxyService,
        profileService: ProfileService,
        fileRevealer: any FileRevealing
    ) {
        self.fileStorage = fileStorage
        self.geoResourceService = geoResourceService
        self.dnsSettingsStore = dnsSettingsStore
        self.runtimeConfigurationResolver = runtimeConfigurationResolver
        self.proxyService = proxyService
        self.profileService = profileService
        self.fileRevealer = fileRevealer
        self.processState = proxyService.processState

        let loadedSettings: DNSOverrideSettings
        do {
            loadedSettings = try dnsSettingsStore.load()
        } catch {
            loadedSettings = .defaults
            self.errorMessage = error.localizedDescription
        }
        self.savedDNSSettings = loadedSettings
        applyDNSSettings(loadedSettings)
        bindProcessState()
    }

    var isCoreRunning: Bool {
        processState.isRunning && !proxyService.isBootstrapMode
    }

    var activeConfigurationName: String {
        profileService.activeProfile?.name
            ?? proxyService.activeConfigURL.deletingPathExtension().lastPathComponent
    }

    var activeConfigurationPath: String {
        proxyService.activeConfigURL.path
    }

    var geoTotalSize: Int64 {
        geoResources.reduce(0) { $0 + $1.actualSize }
    }

    var requiredGeoReady: Bool {
        let required = Set(DNSConfigurationBuilder.requiredRuleSetTags)
        let ready = Set(
            geoResources
                .filter(\.isUsable)
                .map(\.resource.tag)
        )
        return required.isSubset(of: ready)
    }

    var canEnableDNS: Bool {
        dnsEnabled || requiredGeoReady
    }

    var isGeoBusy: Bool {
        isRefreshingGeo || isUpdatingAllGeo || !updatingGeoIDs.isEmpty
    }

    var isDNSBusy: Bool {
        isPreviewingDNS || isSavingDNS || isRestartingCore
    }

    func load() async {
        guard !didLoad else { return }
        didLoad = true
        await refreshGeo()
    }

    func refreshGeo() async {
        guard !isRefreshingGeo else { return }
        isRefreshingGeo = true
        defer { isRefreshingGeo = false }

        do {
            geoResources = try await geoResourceService.prepare()
            geoStatusMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func updateGeoResource(_ snapshot: GeoResourceSnapshot) {
        guard !isGeoBusy else { return }
        updatingGeoIDs.insert(snapshot.id)

        Task {
            defer { updatingGeoIDs.remove(snapshot.id) }
            do {
                let outcome = try await geoResourceService.updateResource(
                    id: snapshot.id
                )
                geoResources = try await geoResourceService.prepare()
                switch outcome.state {
                case .updated:
                    geoStatusMessage = "已更新 \(snapshot.resource.tag)"
                case .notModified:
                    geoStatusMessage = "\(snapshot.resource.tag) 已是最新版本"
                case .failed:
                    geoStatusMessage = outcome.message
                }
            } catch {
                let updateError = error.localizedDescription
                do {
                    geoResources = try await geoResourceService.prepare()
                    errorMessage = updateError
                } catch {
                    errorMessage = "\(updateError)\n刷新 Geo 资源状态失败：\(error.localizedDescription)"
                }
            }
        }
    }

    func updateAllGeoResources() {
        guard !isGeoBusy else { return }
        isUpdatingAllGeo = true
        geoStatusMessage = nil

        Task {
            defer { isUpdatingAllGeo = false }
            let outcomes = await geoResourceService.updateAll()
            do {
                geoResources = try await geoResourceService.prepare()
            } catch {
                errorMessage = "刷新 Geo 资源状态失败：\(error.localizedDescription)"
            }

            let updated = outcomes.filter { $0.state == .updated }.count
            let unchanged = outcomes.filter { $0.state == .notModified }.count
            let failed = outcomes.filter { $0.state == .failed }.count
            geoStatusMessage = "更新完成：\(updated) 个已更新，\(unchanged) 个无变化，\(failed) 个失败"
        }
    }

    func openGeoDirectory() {
        let directory = fileStorage.geoDirectoryURL
        do {
            try fileStorage.ensureDirectoriesExist()
            fileRevealer.open(directory)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func revealGeoResource(_ snapshot: GeoResourceSnapshot) {
        fileRevealer.revealInFinder(snapshot.fileURL)
    }

    func previewDNS() {
        guard !isDNSBusy else { return }
        clearDNSFeedback()
        isPreviewingDNS = true

        Task {
            defer { isPreviewingDNS = false }
            do {
                let draft = try draftDNSSettings()
                let artifact = try await makePreviewArtifact(settings: draft)
                dnsWarnings = artifact.warnings
                dnsStatusMessage = "预览已通过 sing-box check"
                jsonPreview = JSONPreviewContent(
                    title: "DNS 运行时预览",
                    subtitle: previewSubtitle(for: artifact),
                    jsonText: artifact.jsonText,
                    badge: draft.enabled ? "DNS 已启用" : "DNS 未启用"
                )
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func saveDNS(restartCore: Bool = false) {
        guard !isDNSBusy else { return }
        clearDNSFeedback()
        isSavingDNS = true
        if restartCore {
            isRestartingCore = true
        }

        Task {
            var didSave = false
            defer {
                isSavingDNS = false
                isRestartingCore = false
            }

            do {
                let draft = try draftDNSSettings()
                let artifact = try await makePreviewArtifact(settings: draft)
                try dnsSettingsStore.save(draft)
                didSave = true
                savedDNSSettings = draft
                applyDNSSettings(draft, canonicalizeFields: true)
                dnsWarnings = artifact.warnings
                needsRestart = isCoreRunning

                if restartCore, isCoreRunning {
                    try await proxyService.stopCore()
                    try await proxyService.startCore()
                    needsRestart = false
                    dnsStatusMessage = "DNS 设置已保存，内核已重启"
                } else if isCoreRunning {
                    dnsStatusMessage = "DNS 设置已保存，重启内核后生效"
                } else if proxyService.isBootstrapMode {
                    needsRestart = false
                    dnsStatusMessage = "DNS 设置已保存，应用当前配置时生效"
                } else {
                    needsRestart = false
                    dnsStatusMessage = "DNS 设置已保存，下次启动内核时生效"
                }
            } catch {
                if didSave {
                    needsRestart = true
                    errorMessage = "DNS 设置已保存，但内核重启失败：\(error.localizedDescription)"
                } else {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    func restartCoreToApplyDNS() {
        guard !isDNSBusy, isCoreRunning else { return }
        clearDNSFeedback()
        isRestartingCore = true

        Task {
            defer { isRestartingCore = false }
            do {
                try await proxyService.stopCore()
                try await proxyService.startCore()
                needsRestart = false
                dnsStatusMessage = "内核已重启，DNS 设置已生效"
            } catch {
                errorMessage = "重启内核失败：\(error.localizedDescription)"
            }
        }
    }

    func resetDNSSettings() {
        guard !isDNSBusy else { return }
        clearDNSFeedback()
        applyDNSSettings(.defaults, canonicalizeFields: true)
    }

    func setDNSMode(_ selection: DNSModeSelection) {
        guard dnsModeSelection != selection else { return }
        dnsModeSelection = selection
        clearDNSFeedback()
    }

    func dnsInputDidChange() {
        clearDNSFeedback()
    }

    func clearError() {
        errorMessage = nil
    }

    private func draftDNSSettings() throws -> DNSOverrideSettings {
        guard dnsEnabled else {
            var settings = savedDNSSettings
            settings.enabled = false
            settings.mode = dnsModeSelection.mode
            settings.fakeIPv4Range = fakeIPv4Range
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let ipv6 = fakeIPv6Range
                .trimmingCharacters(in: .whitespacesAndNewlines)
            settings.fakeIPv6Range = ipv6.isEmpty ? nil : ipv6
            return settings
        }

        var settings = savedDNSSettings
        settings.enabled = true
        settings.mode = dnsModeSelection.mode
        settings.fakeIPv4Range = fakeIPv4Range
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let ipv6 = fakeIPv6Range
            .trimmingCharacters(in: .whitespacesAndNewlines)
        settings.fakeIPv6Range = ipv6.isEmpty ? nil : ipv6
        settings.detourPolicy = .automatic
        settings.strategy = strategySelection.strategy
        settings.domestic = try parseServer(
            domesticURI,
            fieldName: "国内 DNS"
        )
        settings.foreign = try parseServer(
            foreignURI,
            fieldName: "国外 DNS"
        )
        settings.defaultServer = try parseServer(
            defaultURI,
            fieldName: "默认 DNS"
        )
        guard !settings.defaultServer.address
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty else {
            throw DNSOverrideError.emptyDefaultServer
        }
        return settings
    }

    private func parseServer(
        _ value: String,
        fieldName: String
    ) throws -> DNSServerSetting {
        do {
            return try DNSServerURIParser.parse(value)
        } catch {
            throw SettingsValidationError.message(
                "\(fieldName)：\(error.localizedDescription)"
            )
        }
    }

    private func makePreviewArtifact(
        settings: DNSOverrideSettings
    ) async throws -> RuntimeConfigurationArtifact {
        try await runtimeConfigurationResolver.makeArtifact(
            sourceURL: proxyService.activeConfigURL,
            dnsSettingsOverride: settings
        )
    }

    private func previewSubtitle(
        for artifact: RuntimeConfigurationArtifact
    ) -> String {
        if artifact.warnings.isEmpty {
            return "已通过 sing-box check；预览不会写入设置或重启内核。"
        }
        return "已通过 sing-box check；\(artifact.warnings.joined(separator: "；"))"
    }

    private func applyDNSSettings(
        _ settings: DNSOverrideSettings,
        canonicalizeFields: Bool = false
    ) {
        if canonicalizeFields || domesticURI.isEmpty {
            domesticURI = DNSServerURIParser.format(settings.domestic)
        }
        if canonicalizeFields || foreignURI.isEmpty {
            foreignURI = DNSServerURIParser.format(settings.foreign)
        }
        if canonicalizeFields || defaultURI.isEmpty {
            defaultURI = DNSServerURIParser.format(settings.defaultServer)
        }
        dnsEnabled = settings.enabled
        dnsModeSelection = DNSModeSelection(mode: settings.mode)
        fakeIPv4Range = settings.fakeIPv4Range
        fakeIPv6Range = settings.fakeIPv6Range ?? ""
        strategySelection = DNSStrategySelection(strategy: settings.strategy)
    }

    func clearDNSFeedback() {
        dnsStatusMessage = nil
        dnsWarnings = []
    }

    private func bindProcessState() {
        proxyService.statePublisher
            .sink { [weak self] state in
                guard let self else { return }
                self.processState = state
                if state.isRunning, !self.isSavingDNS {
                    self.needsRestart = false
                }
            }
            .store(in: &cancellables)
    }
}

private enum SettingsValidationError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let value):
            return value
        }
    }
}
