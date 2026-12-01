import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers

/// 配置管理页视图模型：负责导入、刷新、切换、校验、排序、删除与备份。
@MainActor
final class ProfilesViewModel: ObservableObject {
    struct DuplicateImportPrompt: Equatable {
        enum Origin: Equatable {
            case file(URL)
            case remote(URL, name: String?, userAgent: String?)
        }

        let origin: Origin
        let existingProfile: ConfigProfile
        let suggestedCopyName: String
    }

    @Published private(set) var profiles: [ConfigProfile] = []
    @Published private(set) var activeProfileID: UUID?
    @Published private(set) var backups: [ConfigBackupRecord] = []
    @Published private(set) var overrideScripts: [OverrideScript] = []
    @Published private(set) var processState: SingBoxProcessState

    @Published private(set) var isBusy = false
    @Published private(set) var validatingProfileID: UUID?
    @Published private(set) var refreshingProfileIDs: Set<UUID> = []
    @Published private(set) var statusMessage: String?
    @Published private(set) var errorMessage: String?
    /// 「活动路径 / 索引 / 内核路径」不一致时的持久提醒，不随操作横幅被清除。
    @Published private(set) var consistencyWarning: String?

    @Published var duplicateImportPrompt: DuplicateImportPrompt?
    @Published var pendingSwitchProfile: ConfigProfile?
    @Published var pendingDeleteProfile: ConfigProfile?
    @Published var pendingRenameProfile: ConfigProfile?
    @Published var renameDraft = ""
    @Published var jsonPreview: JSONPreviewContent?

    var persistenceWarning: String? {
        let messages = [consistencyWarning, profileService.lastIndexLoadError, profileService.lastErrorMessage]
            .compactMap { $0 }
        return messages.isEmpty ? nil : messages.joined(separator: "\n")
    }

    private let profileService: ProfileService
    private let proxyService: ProxyService
    private let overridesService: OverridesService
    private let runtimeConfigurationService: RuntimeConfigurationService
    private var cancellables: Set<AnyCancellable> = []

    init(
        profileService: ProfileService,
        proxyService: ProxyService,
        overridesService: OverridesService,
        runtimeConfigurationService: RuntimeConfigurationService
    ) {
        self.profileService = profileService
        self.proxyService = proxyService
        self.overridesService = overridesService
        self.runtimeConfigurationService = runtimeConfigurationService
        self.profiles = profileService.profiles
        self.activeProfileID = profileService.activeProfileID
        self.backups = profileService.backups
        self.overrideScripts = overridesService.scripts
        self.processState = proxyService.processState

        bindServices()
    }

    var activeProfile: ConfigProfile? {
        guard let activeProfileID else { return nil }
        return profiles.first { $0.id == activeProfileID }
    }

    var activeConfigPath: String {
        proxyService.activeConfigURL.path
    }

    var activeConfigExists: Bool {
        FileManager.default.fileExists(atPath: activeConfigPath)
    }

    var isCoreRunning: Bool {
        processState.isRunning || processState == .starting
    }

    var canRefreshActiveProfile: Bool {
        activeProfile != nil
    }

    var isRefreshingActiveProfile: Bool {
        guard let activeProfileID else { return false }
        return refreshingProfileIDs.contains(activeProfileID)
    }

    func reload() {
        clearBanners()
        profileService.reload()
    }

    func presentImportPanel() {
        guard !isBusy else { return }

        let panel = NSOpenPanel()
        panel.title = "导入 sing-box 配置"
        panel.message = "导入时会校验 JSON 格式与 sing-box 配置有效性，不会修改原文件。"
        var allowedTypes: [UTType] = [.json, .plainText]
        if let yaml = UTType(filenameExtension: "yaml") {
            allowedTypes.append(yaml)
        }
        if let yml = UTType(filenameExtension: "yml") {
            allowedTypes.append(yml)
        }
        panel.allowedContentTypes = allowedTypes
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true

        guard panel.runModal() == .OK, let selectedURL = panel.url else {
            return
        }
        importProfile(
            from: .file(selectedURL),
            conflictResolution: .askConfirmation
        )
    }

    func importRemoteConfig(
        url: URL,
        name: String?,
        userAgent: String?
    ) {
        let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        importProfile(
            from: .remote(
                url,
                name: trimmedName?.isEmpty == true ? nil : trimmedName,
                userAgent: userAgent
            ),
            conflictResolution: .askConfirmation
        )
    }

    func clashTemplatePreview() -> String? {
        do {
            return try profileService.clashTemplatePreviewText()
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func confirmOverwriteDuplicateImport() {
        guard let prompt = duplicateImportPrompt else { return }
        duplicateImportPrompt = nil
        importProfile(
            from: prompt.origin,
            conflictResolution: .overwriteExisting
        )
    }

    func confirmKeepBothDuplicateImport() {
        guard let prompt = duplicateImportPrompt else { return }
        duplicateImportPrompt = nil
        importProfile(
            from: prompt.origin,
            conflictResolution: .keepBothAsCopy
        )
    }

    func cancelDuplicateImport() {
        duplicateImportPrompt = nil
    }

    func selectProfile(_ profile: ConfigProfile) {
        guard activeProfileID != profile.id else { return }
        requestSwitchProfile(profile)
    }

    func refreshActiveProfile() {
        guard let activeProfile else { return }
        refreshProfile(activeProfile)
    }

    func refreshProfile(_ profile: ConfigProfile) {
        guard !refreshingProfileIDs.contains(profile.id) else { return }

        clearBanners()
        refreshingProfileIDs.insert(profile.id)
        let refreshStartedAt = Date()

        Task {
            defer { refreshingProfileIDs.remove(profile.id) }
            let result: Result<ConfigProfile, Error>
            do {
                result = .success(
                    try await profileService.refreshProfile(profile)
                )
            } catch {
                result = .failure(error)
            }

            await waitForMinimumRefreshFeedback(since: refreshStartedAt)

            switch result {
            case .success(let updated):
                statusMessage = "已刷新「\(updated.name)」。"
                if updated.id == activeProfileID {
                    requestSwitchProfile(updated)
                }
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
    }

    func moveProfile(_ draggedID: UUID, over targetID: UUID) {
        guard draggedID != targetID,
              let sourceIndex = profiles.firstIndex(where: { $0.id == draggedID }),
              let targetIndex = profiles.firstIndex(where: { $0.id == targetID }) else {
            return
        }

        let moved = profiles.remove(at: sourceIndex)
        profiles.insert(moved, at: min(targetIndex, profiles.count))
    }

    func commitProfileOrder() {
        do {
            try profileService.reorderProfiles(byIDs: profiles.map(\.id))
        } catch {
            errorMessage = error.localizedDescription
            profileService.reload()
        }
    }

    func validateProfile(_ profile: ConfigProfile) {
        guard !isBusy else { return }
        clearBanners()
        isBusy = true
        validatingProfileID = profile.id

        Task {
            defer {
                isBusy = false
                validatingProfileID = nil
            }
            do {
                _ = try await profileService.validateProfile(profile)
                statusMessage = "配置「\(profile.name)」校验通过。"
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func setOverrideScript(
        _ scriptID: UUID?,
        for profile: ConfigProfile
    ) {
        guard !isBusy else { return }
        clearBanners()

        do {
            try profileService.setOverrideScript(scriptID, for: profile.id)
            if let scriptID,
               let script = overrideScripts.first(where: { $0.id == scriptID }) {
                statusMessage = "已将「\(profile.name)」关联到覆写脚本「\(script.name)」，下次启动内核时生效。"
            } else {
                statusMessage = "已取消「\(profile.name)」的覆写关联，下次启动内核时生效。"
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func requestRenameProfile(_ profile: ConfigProfile) {
        guard !isBusy else { return }
        clearBanners()
        renameDraft = profile.displayName
        pendingRenameProfile = profile
    }

    func cancelRenameProfile() {
        pendingRenameProfile = nil
        renameDraft = ""
    }

    func confirmRenameProfile() {
        guard let profile = pendingRenameProfile else { return }
        let requestedName = renameDraft
        pendingRenameProfile = nil
        renameDraft = ""
        clearBanners()

        do {
            let updated = try profileService.renameProfile(
                profile.id,
                to: requestedName
            )
            statusMessage = "已重命名为「\(updated.displayName)」。"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func viewRuntimeConfiguration(_ profile: ConfigProfile) {
        guard !isBusy else { return }
        clearBanners()
        isBusy = true

        Task {
            defer { isBusy = false }
            do {
                let script = overrideScripts.first {
                    $0.id == profile.overrideScriptID
                }

                if isCoreRunning,
                   profile.id == activeProfileID,
                   let runtimeURL = proxyService.runtimeConfigURL,
                   FileManager.default.fileExists(atPath: runtimeURL.path) {
                    let data = try Data(contentsOf: runtimeURL)
                    jsonPreview = JSONPreviewContent(
                        title: "运行时配置 · \(profile.name)",
                        subtitle: "当前内核实际加载的配置，已写入 configs/runtime/active-runtime.json。",
                        jsonText: try JSONDocumentFormatter.prettyString(from: data),
                        badge: "当前运行"
                    )
                    return
                }

                let sourceURL = profileService.profileFileURL(for: profile)
                let artifact = try await runtimeConfigurationService.makeArtifact(
                    sourceURL: sourceURL,
                    script: script
                )

                jsonPreview = JSONPreviewContent(
                    title: "运行时配置 · \(profile.name)",
                    subtitle: runtimeSubtitle(
                        for: artifact,
                        profile: profile
                    ),
                    jsonText: artifact.jsonText,
                    badge: artifact.didTransformConfiguration
                        ? "运行时生成"
                        : "原始配置"
                )
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func requestSwitchProfile(_ profile: ConfigProfile) {
        guard !isBusy else { return }
        clearBanners()

        if isCoreRunning {
            pendingSwitchProfile = profile
        } else {
            executeSwitchProfile(profile)
        }
    }

    func confirmSwitchAndRestartCore() {
        guard let profile = pendingSwitchProfile else { return }
        pendingSwitchProfile = nil
        executeSwitchProfile(profile)
    }

    func cancelSwitchProfile() {
        pendingSwitchProfile = nil
    }

    func requestDeleteProfile(_ profile: ConfigProfile) {
        guard !isBusy else { return }
        clearBanners()

        if activeProfileID == profile.id && isCoreRunning {
            errorMessage = ProfileError.cannotDeleteRunningActiveProfile.localizedDescription
            return
        }
        pendingDeleteProfile = profile
    }

    func confirmDeleteProfile() {
        guard let profile = pendingDeleteProfile else { return }
        pendingDeleteProfile = nil
        clearBanners()

        do {
            let backupURL = try profileService.deleteProfile(profile)
            if let backupURL {
                statusMessage = "已删除配置「\(profile.name)」，并备份为 \(backupURL.lastPathComponent)。"
            } else {
                statusMessage = "已删除配置「\(profile.name)」。"
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func cancelDeleteProfile() {
        pendingDeleteProfile = nil
    }

    func createManualBackup() {
        guard !isBusy else { return }
        clearBanners()

        do {
            let record = try profileService.createBackupOfActiveConfig(prefix: "manual-active")
            statusMessage = "已备份当前配置：\(record.fileName)"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func restoreBackupAsProfile(_ backup: ConfigBackupRecord) {
        guard !isBusy else { return }
        clearBanners()
        isBusy = true

        Task {
            defer { isBusy = false }
            do {
                let restored = try await profileService.restoreBackupAsProfile(backup)
                statusMessage = "已从备份恢复为配置「\(restored.name)」。"
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func revealProfileInFinder(_ profile: ConfigProfile) {
        let url = profileService.profileFileURL(for: profile)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(profileService.profilesDirectoryURL)
        }
    }

    func openBackupsDirectory() {
        NSWorkspace.shared.open(profileService.backupsDirectoryURL)
    }

    func formattedByteSize(_ bytes: Int64) -> String {
        Self.byteCountFormatter.string(fromByteCount: bytes)
    }

    func formattedDate(_ date: Date) -> String {
        Self.dateFormatter.string(from: date)
    }

    func clearError() {
        errorMessage = nil
    }

    private func importProfile(
        from origin: DuplicateImportPrompt.Origin,
        conflictResolution: ProfileImportConflictResolution
    ) {
        guard !isBusy else { return }
        clearBanners()
        isBusy = true

        Task {
            do {
                let imported: ConfigProfile
                switch origin {
                case .file(let url):
                    imported = try await profileService.importProfile(
                        from: url,
                        customName: nil,
                        conflictResolution: conflictResolution
                    )
                case .remote(let url, let name, let userAgent):
                    imported = try await profileService.importRemoteProfile(
                        from: url,
                        customName: name,
                        userAgent: userAgent,
                        conflictResolution: conflictResolution
                    )
                }

                isBusy = false
                let conversionNote = profileService.lastRemoteConversionSummary
                statusMessage = "已导入并通过校验：「\(imported.name)」。"
                    + (conversionNote.map { " \($0)" } ?? "")
                requestSwitchProfile(imported)
            } catch let error as ProfileError {
                isBusy = false
                if case .duplicateProfileName(let existing, let suggestedName) = error {
                    duplicateImportPrompt = DuplicateImportPrompt(
                        origin: origin,
                        existingProfile: existing,
                        suggestedCopyName: suggestedName
                    )
                } else {
                    errorMessage = error.localizedDescription
                }
            } catch {
                isBusy = false
                errorMessage = error.localizedDescription
            }
        }
    }

    private func executeSwitchProfile(_ profile: ConfigProfile) {
        clearBanners()
        isBusy = true

        Task {
            defer { isBusy = false }
            do {
                let result = try await profileService.switchProfile(profile)
                if let failure = result.failureMessage {
                    errorMessage = failure
                } else if let status = result.statusMessage {
                    statusMessage = status
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func clearBanners() {
        statusMessage = nil
        errorMessage = nil
    }

    private func waitForMinimumRefreshFeedback(since startDate: Date) async {
        let elapsed = Date().timeIntervalSince(startDate)
        guard elapsed < Self.minimumRefreshFeedbackDuration else { return }

        try? await Task.sleep(
            nanoseconds: UInt64(
                (Self.minimumRefreshFeedbackDuration - elapsed)
                    * 1_000_000_000
            )
        )
    }

    private func bindServices() {
        profileService.$lastIndexLoadError
            .combineLatest(profileService.$lastErrorMessage)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        profileService.$profiles
            .sink { [weak self] items in
                self?.profiles = items
            }
            .store(in: &cancellables)

        profileService.$activeProfileID
            .sink { [weak self] activeID in
                self?.activeProfileID = activeID
            }
            .store(in: &cancellables)

        profileService.$backups
            .sink { [weak self] items in
                self?.backups = items
            }
            .store(in: &cancellables)

        profileService.$activeConfigConsistencyWarning
            .sink { [weak self] warning in
                self?.consistencyWarning = warning
            }
            .store(in: &cancellables)

        overridesService.$scripts
            .sink { [weak self] items in
                self?.overrideScripts = items
            }
            .store(in: &cancellables)

        proxyService.statePublisher
            .sink { [weak self] state in
                self?.processState = state
            }
            .store(in: &cancellables)
    }

    private func runtimeSubtitle(
        for artifact: RuntimeConfigurationArtifact,
        profile: ConfigProfile
    ) -> String {
        var changes: [String] = []
        if let scriptName = artifact.scriptName {
            changes.append("覆写脚本「\(scriptName)」")
        }
        if artifact.didApplyGeoBinding {
            changes.append("Geo 本地绑定")
        }
        if artifact.didApplyDNSOverride {
            changes.append("Real IP DNS 覆写")
        }
        if artifact.didApplyRoutingNormalization {
            changes.append("非 TUN 接口路由归一化")
        }
        guard !changes.isEmpty else {
            return "「\(profile.name)」没有运行时转换，以下为原始配置。"
        }
        return "已应用\(changes.joined(separator: "、"))，下次启动内核时会重新生成。"
    }

    private static let byteCountFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    private static let minimumRefreshFeedbackDuration: TimeInterval = 1.0

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()
}
