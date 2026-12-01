import Combine
import Foundation

/// 仪表盘出站模式状态与偏好；不负责内核或 API 的连接生命周期。
@MainActor
final class DashboardModeModel: ObservableObject {
    @Published private(set) var lastSelectedModeRawValue: String?
    /// 用户显式选择的出站模式偏好；内核启动后自动应用。
    @Published private(set) var outboundModePreference: String?
    @Published private(set) var isUpdatingMode = false
    @Published private(set) var pendingModeRawValue: String?
    @Published private(set) var modeErrorMessage: String?

    private let proxyService: ProxyService
    private let clashAPIService: ClashAPIService
    private let userDefaults: UserDefaults
    private static let lastOutboundModeDefaultsKey =
        "SingDeck.Dashboard.LastOutboundMode"
    private static let lastOutboundModeListDefaultsKey =
        "SingDeck.Dashboard.LastOutboundModeList"
    private static let outboundModePreferenceDefaultsKey =
        "SingDeck.Dashboard.OutboundModePreference"
    private var cancellables: Set<AnyCancellable> = []
    private var modeUpdateGeneration = 0
    private var didApplyPersistedModeForCurrentRun = false

    init(
        proxyService: ProxyService,
        clashAPIService: ClashAPIService,
        userDefaults: UserDefaults = .standard
    ) {
        self.proxyService = proxyService
        self.clashAPIService = clashAPIService
        self.userDefaults = userDefaults

        let preferredMode = userDefaults.string(
            forKey: Self.outboundModePreferenceDefaultsKey
        )
        self.outboundModePreference = preferredMode
        self.lastSelectedModeRawValue =
            userDefaults.string(forKey: Self.lastOutboundModeDefaultsKey)
            ?? preferredMode
            ?? "rule"

        bindServices()
    }

    var runtimeConfig: ClashRuntimeConfig? { clashAPIService.runtimeConfig }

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
        for candidate in [outboundModePreference, lastSelectedModeRawValue] {
            guard let candidate,
                  !candidate.isEmpty,
                  !rawModes.contains(where: {
                      $0.caseInsensitiveCompare(candidate) == .orderedSame
                  }),
                  !rawModes.contains(where: {
                      ClashModeOption(rawValue: $0).title
                          == ClashModeOption(rawValue: candidate).title
                  }) else {
                continue
            }
            rawModes.append(candidate)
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
            ?? outboundModePreference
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
        clashAPIService.status.isConnected && runtimeConfig != nil
    }

    func updateMode(_ modeRawValue: String) {
        guard displayedModeRawValue?.caseInsensitiveCompare(modeRawValue) != .orderedSame else {
            return
        }

        modeUpdateGeneration += 1
        let generation = modeUpdateGeneration
        modeErrorMessage = nil

        // 内核未运行：只保存偏好，等内核启动并连接 API 后自动应用。
        guard canChangeMode else {
            rememberModePreference(modeRawValue)
            pendingModeRawValue = nil
            isUpdatingMode = false
            return
        }

        pendingModeRawValue = modeRawValue
        isUpdatingMode = true
        Task {
            do {
                let updatedConfig = try await clashAPIService.updateMode(modeRawValue)
                guard generation == modeUpdateGeneration else { return }
                let appliedMode = updatedConfig.mode ?? modeRawValue
                rememberModePreference(appliedMode)
                rememberOutboundMode(appliedMode)
                didApplyPersistedModeForCurrentRun = true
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

    private func rememberModePreference(_ rawValue: String) {
        guard !rawValue.isEmpty else { return }
        if outboundModePreference?.caseInsensitiveCompare(rawValue) != .orderedSame {
            outboundModePreference = rawValue
        }
        userDefaults.set(rawValue, forKey: Self.outboundModePreferenceDefaultsKey)
    }

    /// 内核启动并连接 API 后，按用户偏好应用一次出站模式。
    private func applyPreferredModeIfNeeded(currentMode: String?) {
        guard canChangeMode,
              !isUpdatingMode,
              pendingModeRawValue == nil else {
            return
        }

        guard let preferred = outboundModePreference,
              !preferred.isEmpty else {
            if let currentMode, !currentMode.isEmpty {
                rememberOutboundMode(currentMode)
            }
            return
        }

        if let currentMode,
           preferred.caseInsensitiveCompare(currentMode) == .orderedSame {
            didApplyPersistedModeForCurrentRun = true
            rememberOutboundMode(currentMode)
            return
        }

        guard !didApplyPersistedModeForCurrentRun,
              supportedModes.contains(where: {
                  $0.rawValue.caseInsensitiveCompare(preferred) == .orderedSame
              }) else {
            if let currentMode, !currentMode.isEmpty {
                rememberOutboundMode(currentMode)
            }
            return
        }

        didApplyPersistedModeForCurrentRun = true
        updateMode(preferred)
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
            userDefaults.set(modes, forKey: Self.lastOutboundModeListDefaultsKey)
        }
    }

    private func bindServices() {
        proxyService.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)

        clashAPIService.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)

        proxyService.statePublisher
            .sink { [weak self] newState in
                if !newState.isRunning && !newState.isTransitioning {
                    self?.didApplyPersistedModeForCurrentRun = false
                }
            }
            .store(in: &cancellables)

        clashAPIService.$runtimeConfig
            .sink { [weak self] newConfig in
                guard let self else { return }
                self.rememberOutboundModeList(newConfig?.modeList)
                self.schedulePreferredModeApplication()
            }
            .store(in: &cancellables)

        // runtimeConfig 可能早于 status 变为 connected，连接完成后再兜底应用一次偏好。
        clashAPIService.$status
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.schedulePreferredModeApplication()
            }
            .store(in: &cancellables)
    }

    private func schedulePreferredModeApplication() {
        // @Published 在 willSet 中发布：下一次主 Actor 调度再读取已提交的 config/status，
        // 避免首个 config 或 connected 事件仍读到旧值，误判 canChangeMode。
        // 读取最新值而非捕获旧事件，避免 teardown 后应用过期配置。
        Task { [weak self] in
            guard let self else { return }
            self.applyPreferredModeIfNeeded(currentMode: self.runtimeConfig?.mode)
        }
    }
}
