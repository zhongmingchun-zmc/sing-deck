import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers

/// 覆写页视图模型：负责导入、来源刷新、排序、测试、备份与删除。
@MainActor
final class OverridesViewModel: ObservableObject {
    @Published private(set) var scripts: [OverrideScript] = []
    @Published private(set) var backups: [OverrideBackupRecord] = []
    @Published private(set) var isBusy = false
    @Published private(set) var isRefreshingAll = false
    @Published private(set) var refreshingScriptIDs: Set<UUID> = []
    @Published private(set) var testingScriptID: UUID?
    @Published private(set) var statusMessage: String?
    @Published private(set) var errorMessage: String?

    @Published var pendingDeleteScript: OverrideScript?
    @Published var jsonPreview: JSONPreviewContent?

    var persistenceWarning: String? { overridesService.lastErrorMessage }

    private let overridesService: OverridesService
    private let profileService: ProfileService
    private let runtimeConfigurationService: RuntimeConfigurationService
    private var cancellables: Set<AnyCancellable> = []

    init(
        overridesService: OverridesService,
        profileService: ProfileService,
        runtimeConfigurationService: RuntimeConfigurationService
    ) {
        self.overridesService = overridesService
        self.profileService = profileService
        self.runtimeConfigurationService = runtimeConfigurationService
        self.scripts = overridesService.scripts
        self.backups = overridesService.backups
        bindService()
    }

    var canTestScripts: Bool {
        profileService.activeProfile != nil
    }

    var isWorking: Bool {
        isBusy || testingScriptID != nil
    }

    func presentImportPanel() {
        guard !isBusy else { return }

        let panel = NSOpenPanel()
        panel.title = "导入覆写脚本"
        panel.message = "脚本需定义 main(config) 或导出函数，原始配置会作为参数传入。"
        var allowedTypes: [UTType] = [.plainText]
        if let javascript = UTType(filenameExtension: "js") {
            allowedTypes.append(javascript)
        }
        if let javascript = UTType(filenameExtension: "javascript") {
            allowedTypes.append(javascript)
        }
        panel.allowedContentTypes = allowedTypes
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true

        guard panel.runModal() == .OK, let selectedURL = panel.url else {
            return
        }
        importLocalScript(from: selectedURL)
    }

    func importLocalScript(from url: URL) {
        guard !isBusy else { return }
        clearBanners()
        isBusy = true

        Task {
            defer { isBusy = false }
            do {
                let script = try await overridesService.importLocalScript(from: url)
                statusMessage = "已导入覆写脚本「\(script.name)」。"
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func importRemoteScript(url: URL, name: String?) {
        guard !isBusy else { return }
        clearBanners()
        isBusy = true

        Task {
            defer { isBusy = false }
            do {
                let script = try await overridesService.importRemoteScript(
                    from: url,
                    customName: name
                )
                statusMessage = "已从链接导入覆写脚本「\(script.name)」。"
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func refreshAllScripts() {
        guard !isBusy, !scripts.isEmpty else { return }
        clearBanners()
        isBusy = true
        isRefreshingAll = true
        let refreshStartedAt = Date()
        let snapshot = scripts

        Task {
            var failures: [String] = []
            var refreshedCount = 0

            for script in snapshot where script.source != nil {
                do {
                    _ = try await overridesService.refreshScript(script)
                    refreshedCount += 1
                } catch {
                    failures.append("「\(script.name)」：\(error.localizedDescription)")
                }
            }

            await waitForMinimumRefreshFeedback(since: refreshStartedAt)
            isRefreshingAll = false
            isBusy = false

            if failures.isEmpty {
                statusMessage = refreshedCount == 0
                    ? "当前没有可刷新的来源脚本。"
                    : "已刷新 \(refreshedCount) 个脚本来源。"
            } else {
                errorMessage = "部分脚本刷新失败：\n" + failures.joined(separator: "\n")
            }
        }
    }

    func refreshScript(_ script: OverrideScript) {
        guard !isBusy,
              !refreshingScriptIDs.contains(script.id),
              script.source != nil else {
            return
        }
        clearBanners()
        refreshingScriptIDs.insert(script.id)

        Task {
            defer { refreshingScriptIDs.remove(script.id) }
            do {
                let updated = try await overridesService.refreshScript(script)
                statusMessage = "已刷新覆写脚本「\(updated.name)」。"
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func moveScript(_ draggedID: UUID, over targetID: UUID) {
        guard draggedID != targetID,
              let sourceIndex = scripts.firstIndex(where: { $0.id == draggedID }),
              let targetIndex = scripts.firstIndex(where: { $0.id == targetID }) else {
            return
        }

        let moved = scripts.remove(at: sourceIndex)
        scripts.insert(moved, at: min(targetIndex, scripts.count))
    }

    func commitScriptOrder() {
        do {
            try overridesService.reorderScripts(byIDs: scripts.map(\.id))
        } catch {
            errorMessage = error.localizedDescription
            overridesService.reload()
        }
    }

    func testScript(_ script: OverrideScript) {
        guard testingScriptID == nil else { return }
        clearBanners()
        guard let profile = profileService.activeProfile else {
            errorMessage = OverrideError.noActiveProfile.localizedDescription
            return
        }

        testingScriptID = script.id
        let profileURL = profileService.profileFileURL(for: profile)

        Task {
            defer { testingScriptID = nil }
            do {
                let artifact = try await runtimeConfigurationService.makeArtifact(
                    sourceURL: profileURL,
                    script: script
                )
                overridesService.recordTestResult(
                    scriptID: script.id,
                    errorMessage: nil
                )
                jsonPreview = JSONPreviewContent(
                    title: "覆写测试 · \(script.name)",
                    subtitle: "基于生效配置「\(profile.name)」生成，启动内核时会再次运行 sing-box 校验。",
                    jsonText: artifact.jsonText,
                    badge: "测试通过"
                )
            } catch {
                let message = error.localizedDescription
                overridesService.recordTestResult(
                    scriptID: script.id,
                    errorMessage: message
                )
                errorMessage = message
            }
        }
    }

    func duplicateScript(_ script: OverrideScript) {
        guard !isBusy else { return }
        clearBanners()
        isBusy = true

        Task {
            defer { isBusy = false }
            do {
                let copy = try await overridesService.duplicateScript(script)
                statusMessage = "已复制为「\(copy.name)」。"
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func requestDeleteScript(_ script: OverrideScript) {
        guard !isBusy else { return }
        clearBanners()
        pendingDeleteScript = script
    }

    func confirmDeleteScript() {
        guard let script = pendingDeleteScript else { return }
        pendingDeleteScript = nil
        clearBanners()

        do {
            let backupURL = try overridesService.deleteScript(script)
            if let backupURL {
                statusMessage = "已删除「\(script.name)」，并备份为 \(backupURL.lastPathComponent)。"
            } else {
                statusMessage = "已删除「\(script.name)」。"
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func cancelDeleteScript() {
        pendingDeleteScript = nil
    }

    func backupScript(_ script: OverrideScript) {
        guard !isBusy else { return }
        clearBanners()

        do {
            let record = try overridesService.backupScript(script)
            statusMessage = "已备份「\(script.name)」为 \(record.fileName)。"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func restoreBackup(_ backup: OverrideBackupRecord) {
        guard !isBusy else { return }
        clearBanners()
        isBusy = true

        Task {
            defer { isBusy = false }
            do {
                let script = try await overridesService.restoreBackupAsScript(backup)
                statusMessage = "已从备份恢复为「\(script.name)」。"
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func revealScriptInFinder(_ script: OverrideScript) {
        let url = overridesService.scriptFileURL(for: script)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(overridesService.overridesDirectoryURL)
        }
    }

    func openBackupsDirectory() {
        NSWorkspace.shared.open(overridesService.backupsDirectoryURL)
    }

    func usageCount(for script: OverrideScript) -> Int {
        profileService.profiles.filter { $0.overrideScriptID == script.id }.count
    }

    func sourceTitle(for script: OverrideScript) -> String {
        script.source?.kindTitle ?? "脚本副本"
    }

    func formattedByteSize(_ bytes: Int64) -> String {
        Self.byteCountFormatter.string(fromByteCount: bytes)
    }

    func relativeDate(_ date: Date) -> String {
        let seconds = max(0, Date().timeIntervalSince(date))
        if seconds < 60 {
            return "刚刚"
        }
        if seconds < 3_600 {
            return "\(Int(seconds / 60)) 分钟前"
        }
        if seconds < 86_400 {
            return "\(Int(seconds / 3_600)) 小时前"
        }
        if seconds < 86_400 * 30 {
            return "\(Int(seconds / 86_400)) 天前"
        }
        return Self.dateFormatter.string(from: date)
    }

    func clearError() {
        errorMessage = nil
    }

    private func clearBanners() {
        statusMessage = nil
        errorMessage = nil
    }

    private func bindService() {
        overridesService.$lastErrorMessage
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        overridesService.$scripts
            .sink { [weak self] items in
                self?.scripts = items
            }
            .store(in: &cancellables)

        overridesService.$backups
            .sink { [weak self] items in
                self?.backups = items
            }
            .store(in: &cancellables)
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

    private static let minimumRefreshFeedbackDuration: TimeInterval = 1.0

    private static let byteCountFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
}
