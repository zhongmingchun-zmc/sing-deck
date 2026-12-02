import AppKit
import SwiftUI

/// 配置管理页：列表、来源刷新、文件/链接导入、拖动排序与当前生效切换。
struct ProfilesView: View {
    @ObservedObject var viewModel: ProfilesViewModel

    @State private var isShowingURLSheet = false
    @State private var isShowingAddMenu = false
    @State private var draggedID: UUID?

    var body: some View {
        WorkspacePage(title: "配置", trailing: { headerActions }) {
            content
        }
        .overlay(alignment: .topTrailing) {
            if isShowingAddMenu {
                ZStack(alignment: .topTrailing) {
                    Color.black.opacity(0.001)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(.easeOut(duration: 0.14)) {
                                isShowingAddMenu = false
                            }
                        }

                    PageAddMenuPanel(items: addMenuItems)
                        .padding(.top, PageLayoutMetrics.headerHeight - 12)
                        .padding(.trailing, PageLayoutMetrics.horizontalPadding)
                        .transition(
                            .opacity.combined(
                                with: .scale(
                                    scale: 0.94,
                                    anchor: .topTrailing
                                )
                            )
                        )
                }
            }
        }
        .sheet(item: $viewModel.jsonPreview) { content in
            JSONPreviewSheet(content: content)
        }
        .sheet(isPresented: $isShowingURLSheet) {
            PageLinkImportSheet(
                title: "从链接添加配置",
                linkLabel: "订阅链接",
                linkPlaceholder: "https://example.com/sub",
                nameLabel: "名称（可选）",
                namePlaceholder: "留空则使用域名",
                addButtonTitle: "添加",
                showsUserAgentField: true,
                defaultUserAgent: ClashSubscriptionConverter.defaultUserAgent,
                userAgentPresets: ClashSubscriptionConverter.userAgentPresets,
                templateProvider: {
                    viewModel.clashTemplatePreview()
                }
            ) { url, name, userAgent in
                viewModel.importRemoteConfig(
                    url: url,
                    name: name,
                    userAgent: userAgent
                )
            }
        }
        .alert(
            "操作失败",
            isPresented: Binding(
                get: { viewModel.errorMessage != nil },
                set: { if !$0 { viewModel.clearError() } }
            )
        ) {
            Button("好", role: .cancel) {
                viewModel.clearError()
            }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
        .alert(
            "已存在同名配置",
            isPresented: Binding(
                get: { viewModel.duplicateImportPrompt != nil },
                set: { if !$0 { viewModel.cancelDuplicateImport() } }
            ),
            presenting: viewModel.duplicateImportPrompt
        ) { prompt in
            Button("另存为「\(prompt.suggestedCopyName)」") {
                viewModel.confirmKeepBothDuplicateImport()
            }
            Button("备份旧配置并覆盖", role: .destructive) {
                viewModel.confirmOverwriteDuplicateImport()
            }
            Button("取消", role: .cancel) {
                viewModel.cancelDuplicateImport()
            }
        } message: { prompt in
            Text("配置列表中已存在「\(prompt.existingProfile.name)」。为避免意外覆盖原始配置，请选择处理方式。")
        }
        .alert(
            "切换配置并重启内核？",
            isPresented: Binding(
                get: { viewModel.pendingSwitchProfile != nil },
                set: { if !$0 { viewModel.cancelSwitchProfile() } }
            ),
            presenting: viewModel.pendingSwitchProfile
        ) { _ in
            Button("切换并重启内核") {
                viewModel.confirmSwitchAndRestartCore()
            }
            Button("取消", role: .cancel) {
                viewModel.cancelSwitchProfile()
            }
        } message: { profile in
            Text("切换到「\(profile.name)」前会执行配置校验并备份当前 active.json，随后停止并重启 sing-box 内核以加载新配置。")
        }
        .alert(
            "确认删除配置？",
            isPresented: Binding(
                get: { viewModel.pendingDeleteProfile != nil },
                set: { if !$0 { viewModel.cancelDeleteProfile() } }
            ),
            presenting: viewModel.pendingDeleteProfile
        ) { _ in
            Button("删除", role: .destructive) {
                viewModel.confirmDeleteProfile()
            }
            Button("取消", role: .cancel) {
                viewModel.cancelDeleteProfile()
            }
        } message: { profile in
            Text("将删除配置「\(profile.name)」。删除前会自动备份到 configs/backup/。")
        }
        .alert(
            "重命名配置",
            isPresented: Binding(
                get: { viewModel.pendingRenameProfile != nil },
                set: { if !$0 { viewModel.cancelRenameProfile() } }
            )
        ) {
            TextField("显示名称", text: $viewModel.renameDraft)

            Button("重命名") {
                viewModel.confirmRenameProfile()
            }

            Button("取消", role: .cancel) {
                viewModel.cancelRenameProfile()
            }
        } message: {
            Text("只修改配置卡显示的文本，不会改动内部文件名、配置文件内容或原始导入文件。")
        }
        .navigationTitle("")
    }

    private var headerActions: some View {
        LiquidGlassGroup(spacing: 6, usesGlass: true) {
            HStack(spacing: 6) {
                PageGlassIconButton(
                    systemName: "arrow.clockwise",
                    help: refreshButtonHelp,
                    isLoading: viewModel.isRefreshingActiveProfile
                ) {
                    viewModel.refreshActiveProfile()
                }
                .disabled(
                    viewModel.activeProfile == nil
                        || !viewModel.canRefreshActiveProfile
                        || viewModel.isBusy
                        || viewModel.isRefreshingActiveProfile
                )

                PageGlassIconButton(
                    systemName: "plus",
                    help: "添加配置",
                    isActive: isShowingAddMenu
                ) {
                    withAnimation(.easeOut(duration: 0.14)) {
                        isShowingAddMenu.toggle()
                    }
                }
                .disabled(viewModel.isBusy)
            }
        }
    }

    private var addMenuItems: [PageAddMenuItem] {
        [
            PageAddMenuItem(title: "文件", systemImage: "doc") {
                withAnimation(.easeOut(duration: 0.14)) {
                    isShowingAddMenu = false
                }
                viewModel.presentImportPanel()
            },
            PageAddMenuItem(title: "链接", systemImage: "link") {
                withAnimation(.easeOut(duration: 0.14)) {
                    isShowingAddMenu = false
                }
                isShowingURLSheet = true
            }
        ]
    }

    private var refreshButtonHelp: String {
        guard let activeProfile = viewModel.activeProfile else {
            return "暂无当前生效配置"
        }
        return activeProfile.source == nil
            ? "从受管理配置副本刷新"
            : "刷新当前配置"
    }

    @ViewBuilder
    private var content: some View {
        VStack(spacing: 0) {
            if let warning = viewModel.persistenceWarning {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(.yellow)
                    Text(warning)
                        .font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, PageLayoutMetrics.horizontalPadding)
                .padding(.vertical, 6)
            }
            if viewModel.profiles.isEmpty {
                emptyState
            } else {
                GeometryReader { proxy in
                    let contentWidth = max(
                        proxy.size.width
                            - PageLayoutMetrics.horizontalPadding * 2,
                        0
                    )
                    let columnCount = PageCardGridLayout.columns(
                        forWidth: contentWidth
                    )

                    ScrollView(.vertical) {
                        LazyVGrid(
                            columns: Array(
                                repeating: GridItem(
                                    .fixed(PageLayoutMetrics.cardWidth),
                                    spacing: PageLayoutMetrics.spacing,
                                    alignment: .top
                                ),
                                count: columnCount
                            ),
                            alignment: .leading,
                            spacing: PageLayoutMetrics.spacing
                        ) {
                            ForEach(viewModel.profiles) { profile in
                                ConfigProfileCard(
                                    profile: profile,
                                    isSelected: profile.id == viewModel.activeProfileID,
                                    isWorking: viewModel.refreshingProfileIDs.contains(profile.id)
                                        || viewModel.validatingProfileID == profile.id,
                                    isBusy: viewModel.isBusy
                                ) {
                                    viewModel.selectProfile(profile)
                                }
                                .contextMenu {
                                    profileContextMenu(profile)
                                }
                                .onDrag {
                                    draggedID = profile.id
                                    return NSItemProvider(
                                        object: profile.id.uuidString as NSString
                                    )
                                }
                                .onDrop(
                                    of: [.text],
                                    delegate: PageReorderDropDelegate(
                                        targetID: profile.id,
                                        draggedID: $draggedID,
                                        onMove: viewModel.moveProfile,
                                        onCommit: viewModel.commitProfileOrder
                                    )
                                )
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, PageLayoutMetrics.horizontalPadding)
                        .padding(.bottom, 22)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func profileContextMenu(_ profile: ConfigProfile) -> some View {
        Button {
            viewModel.refreshProfile(profile)
        } label: {
            Label("从来源刷新", systemImage: "arrow.clockwise")
        }
        .disabled(profile.source == nil || viewModel.isBusy)

        Picker(
            selection: Binding(
                get: { profile.overrideScriptID },
                set: { viewModel.setOverrideScript($0, for: profile) }
            )
        ) {
            Text("不使用覆写")
                .tag(Optional<UUID>.none)

            ForEach(viewModel.overrideScripts) { script in
                Text(script.name)
                    .tag(Optional(script.id))
            }
        } label: {
            Label("覆写", systemImage: "slider.horizontal.3")
        }
        .disabled(viewModel.isBusy)

        Button {
            viewModel.validateProfile(profile)
        } label: {
            Label("校验配置", systemImage: "checkmark.shield")
        }
        .disabled(viewModel.isBusy)

        Button {
            viewModel.viewRuntimeConfiguration(profile)
        } label: {
            Label("查看运行时配置", systemImage: "curlybraces.square")
        }
        .disabled(viewModel.isBusy)

        Button {
            viewModel.revealProfileInFinder(profile)
        } label: {
            Label("在访达中显示", systemImage: "folder")
        }

        Button {
            viewModel.requestRenameProfile(profile)
        } label: {
            Label("重命名", systemImage: "pencil")
        }
        .disabled(viewModel.isBusy)

        Divider()

        Button {
            viewModel.createManualBackup()
        } label: {
            Label("备份当前生效配置", systemImage: "archivebox")
        }
        .disabled(viewModel.isBusy || !viewModel.activeConfigExists)

        Button {
            viewModel.openBackupsDirectory()
        } label: {
            Label("打开备份目录", systemImage: "folder.badge.gearshape")
        }

        if !viewModel.backups.isEmpty {
            Menu("从备份恢复") {
                ForEach(viewModel.backups.prefix(10)) { backup in
                    Button(backup.fileName) {
                        viewModel.restoreBackupAsProfile(backup)
                    }
                }
            }
            .disabled(viewModel.isBusy)
        }

        Divider()

        Button(role: .destructive) {
            viewModel.requestDeleteProfile(profile)
        } label: {
            Label("删除配置", systemImage: "trash")
        }
        .disabled(
            viewModel.isBusy
                || (
                    profile.id == viewModel.activeProfileID
                        && viewModel.isCoreRunning
                )
        )
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "doc.badge.plus")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(Color.appTertiaryText)
                .padding(.bottom, 4)

            Text("还没有配置文件")
                .font(.appBody)
                .foregroundStyle(Color.appSecondaryText)

            Text("点右上角的加号，从文件或链接导入。")
                .font(.appSecondaryBody)
                .foregroundStyle(Color.appTertiaryText)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }
}

private struct ConfigProfileCard: View {
    let profile: ConfigProfile
    let isSelected: Bool
    let isWorking: Bool
    let isBusy: Bool
    let onSelect: () -> Void

    var body: some View {
        let traffic = ConfigProfileFormat.traffic(profile)
        let subtitle = traffic ?? ConfigProfileFormat.sourceKind(profile)

        ManagedResourceCard(
            title: profile.displayName,
            subtitle: subtitle,
            isSelected: isSelected,
            subtitleColor: traffic == nil
                ? Color.appTertiaryText
                : Color.appSecondaryText,
            isWorking: isWorking,
            isBusy: isBusy,
            badge: ConfigProfileFormat.expiry(profile.expiry).map { expiry in
                AnyView(
                    Text(expiry)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.white)
                        .monospacedDigit()
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background {
                            Capsule().fill(Color.appAccent)
                        }
                )
            },
            footerAccessory: profile.overrideScriptID == nil
                ? nil
                : AnyView(
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Color.appAccent)
                        .help("已关联覆写脚本")
                ),
            trailing: AnyView(
                TimelineView(.periodic(from: .now, by: 60)) { _ in
                    Text(ConfigProfileFormat.relative(profile.updatedAt))
                        .font(.appMetadata)
                        .foregroundStyle(Color.appTertiaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                }
                .allowsHitTesting(false)
            ),
            trailingReservedWidth: 68,
            accessibilityText:
                "\(profile.displayName)，\(ConfigProfileFormat.relative(profile.updatedAt))，\(isSelected ? "当前生效" : "未生效")",
            onSelect: {
                guard !isBusy else { return }
                onSelect()
            }
        )
    }
}

private enum ConfigProfileFormat {
    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static func relative(_ date: Date) -> String {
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
        return dateFormatter.string(from: date)
    }

    static func expiry(_ date: Date?) -> String? {
        guard let date else { return nil }
        return dateFormatter.string(from: date)
    }

    static func traffic(_ profile: ConfigProfile) -> String? {
        guard let used = profile.usedBytes,
              let total = profile.totalBytes,
              total > 0 else {
            return nil
        }
        return "\(bytes(used)) / \(bytes(total))"
    }

    static func sourceKind(_ profile: ConfigProfile) -> String {
        if let source = profile.source {
            return source.kindTitle
        }
        return profile.sourceFileName == nil ? "配置" : "文件"
    }

    private static func bytes(_ value: Int64) -> String {
        let tb = 1_000_000_000_000.0
        let gb = 1_000_000_000.0
        let mb = 1_000_000.0
        let number = Double(value)

        if number >= tb {
            return trim(number / tb) + "TB"
        }
        if number >= gb {
            return trim(number / gb) + "GB"
        }
        if number >= mb {
            return trim(number / mb) + "MB"
        }
        return "\(value)B"
    }

    private static func trim(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        if rounded == rounded.rounded() {
            return String(Int(rounded))
        }
        return String(format: "%.1f", rounded)
    }
}

struct ProfilesView_Previews: PreviewProvider {
    static var previews: some View {
        let appState = AppState()
        ProfilesView(viewModel: appState.profilesViewModel)
            .frame(width: 1000, height: 700)
    }
}
