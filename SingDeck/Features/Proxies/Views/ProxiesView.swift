import SwiftUI

/// 代理页：支持卡片内展开节点、固定两列节点网格和 2/3 列瀑布流。
struct ProxiesView: View {
    @ObservedObject var viewModel: ProxiesViewModel

    @State private var query = ""
    @State private var isSearching = false
    @State private var sortMode: ProxyGroupSortMode = .standard
    @State private var catalogTab: ProxyCatalogTab = .all

    var body: some View {
        WorkspacePage(
            title: "代理",
            leading: {
                if isSearching {
                    searchField
                        .transition(
                            .opacity.combined(with: .move(edge: .leading))
                        )
                }
            },
            trailing: {
                headerActions
            }
        ) {
            VStack(spacing: 0) {
                categoryTabBar
                proxyContent
            }
        }
        .overlay(alignment: .bottom) {
            errorOverlay
        }
        .navigationTitle("")
        .onAppear {
            normalizeCatalogTab()
            viewModel.proxiesPageDidAppear()
        }
        .onChange(of: viewModel.isGlobalMode) { isGlobalMode in
            if isGlobalMode {
                catalogTab = .global
            } else if catalogTab == .global {
                catalogTab = .all
            }
        }
    }

    private var headerActions: some View {
        LiquidGlassGroup(spacing: 6, usesGlass: true) {
            HStack(spacing: 6) {
                PageGlassIconButton(
                    systemName: allVisibleGroupsExpanded
                        ? "rectangle.compress.vertical"
                        : "rectangle.expand.vertical",
                    help: allVisibleGroupsExpanded
                        ? "收起全部代理组"
                        : "展开全部代理组"
                ) {
                    toggleAllVisibleGroups()
                }
                .disabled(expandableVisibleGroupIDs.isEmpty)

                PageGlassIconButton(
                    systemName: viewModel.isTestingAll
                        ? "stop.fill"
                        : "speedometer",
                    help: viewModel.isTestingAll
                        ? "取消测速"
                        : "测速所有节点",
                    loadingHelp: viewModel.isTestingAll
                        ? "正在测速，点击取消（\(viewModel.batchTestProgressText)）"
                        : "测速所有节点",
                    isActive: viewModel.isTestingAll,
                    isLoading: viewModel.isTestingAll
                ) {
                    if viewModel.isTestingAll {
                        viewModel.cancelTestingAll()
                    } else {
                        viewModel.testAll()
                    }
                }
                .disabled(
                    !viewModel.isTestingAll
                        && (
                            !viewModel.isConnected
                                || viewModel.nodes.isEmpty
                                || viewModel.testingGroup != nil
                        )
                )

                PageGlassIconButton(
                    systemName: isSearching ? "xmark" : "magnifyingglass",
                    help: isSearching ? "关闭搜索" : "搜索代理、策略组或节点",
                    isActive: isSearching
                ) {
                    withAnimation(.easeOut(duration: 0.18)) {
                        isSearching.toggle()
                        if !isSearching {
                            query = ""
                        }
                    }
                }

                moreMenu
            }
        }
    }

    private var searchField: some View {
        AppSearchField(
            placeholder: "搜索代理、策略组或节点",
            text: $query,
            usesLiquidGlass: true
        )
        .frame(width: 228, height: 30)
    }

    private var categoryTabBar: some View {
        HStack(spacing: 0) {
            ProxyCatalogTabBar(
                selection: $catalogTab,
                items: availableCatalogTabs,
                counts: catalogCounts
            )

            Spacer(minLength: 0)
        }
        .padding(.horizontal, ProxyPageStyle.horizontalPadding)
        .padding(.bottom, 12)
    }

    private var moreMenu: some View {
        PageGlassMenuButton(
            systemName: "ellipsis",
            help: "代理页操作"
        ) { dismiss in
            moreMenuContent(dismiss: dismiss)
        }
    }

    @ViewBuilder
    private func moreMenuContent(
        dismiss: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ProxyMoreMenuRow(
                title: viewModel.isRefreshing
                    ? "正在重新加载…"
                    : "重新加载配置",
                systemImage: "arrow.clockwise",
                isDisabled: viewModel.isRefreshing
            ) {
                viewModel.refresh()
                dismiss()
            }

            ProxyMoreMenuRow(
                title: viewModel.isTestingAll
                    ? "取消测速（\(viewModel.batchTestProgressText)）"
                    : "测速全部节点",
                systemImage: viewModel.isTestingAll
                    ? "stop.circle"
                    : "speedometer",
                isDisabled: !viewModel.isTestingAll
                    && (
                        !viewModel.isConnected
                            || viewModel.nodes.isEmpty
                            || viewModel.testingGroup != nil
                    )
            ) {
                if viewModel.isTestingAll {
                    viewModel.cancelTestingAll()
                } else {
                    viewModel.testAll()
                }
                dismiss()
            }

            if let testingGroup = viewModel.testingGroup {
                ProxyMoreMenuRow(
                    title: "取消「\(testingGroup)」测速（\(viewModel.groupTestProgressText)）",
                    systemImage: "stop.circle"
                ) {
                    viewModel.cancelGroupTesting()
                    dismiss()
                }
            }

            if catalogTab == .groups || catalogTab == .nodes {
                Divider()
                    .padding(.vertical, 4)

                HStack(spacing: 8) {
                    Text("排序")
                        .font(.appSecondaryBody.weight(.medium))
                        .foregroundStyle(Color.appPrimaryText)

                    Spacer(minLength: 8)

                    Picker("排序", selection: $sortMode) {
                        ForEach(ProxyGroupSortMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 112)
                }
                .padding(.horizontal, 9)
                .frame(height: 30)
            }

            Divider()
                .padding(.vertical, 4)

            ProxyMoreMenuRow(
                title: "重新连接 Clash API",
                systemImage: "bolt.horizontal"
            ) {
                viewModel.reconnect()
                dismiss()
            }
        }
        .padding(8)
        .frame(width: 236)
    }

    private var proxyContent: some View {
        GeometryReader { proxy in
            let contentWidth = max(
                proxy.size.width - ProxyPageStyle.horizontalPadding * 2,
                0
            )
            let columnCount = ProxyMasonryLayout.columns(forWidth: contentWidth)
            let shownGroups = visibleGroupsForCurrentTab

            ScrollView(.vertical) {
                if shownGroups.isEmpty {
                    emptyState
                        .frame(minHeight: max(proxy.size.height - 24, 240))
                } else {
                    groupMasonry(
                        groups: shownGroups,
                        columnCount: columnCount,
                        columnWidth: ProxyMasonryLayout.groupWidth
                    )
                    .padding(.horizontal, ProxyPageStyle.horizontalPadding)
                    .padding(.bottom, 22)
                }
            }
            .scrollIndicators(.automatic)
        }
    }

    private func groupMasonry(
        groups: [ProxyNode],
        columnCount: Int,
        columnWidth: CGFloat
    ) -> some View {
        let columns = ProxyMasonryLayout.distribute(
            groups,
            columnCount: columnCount
        )

        return HStack(alignment: .top, spacing: ProxyMasonryLayout.spacing) {
            ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                LazyVStack(spacing: ProxyMasonryLayout.spacing) {
                    ForEach(column) { group in
                        ProxyGroupCard(
                            viewModel: viewModel,
                            group: group,
                            isExpanded: viewModel.isGroupExpanded(group),
                            onToggle: {
                                toggle(group)
                            }
                        )
                    }
                }
                .frame(width: columnWidth, alignment: .top)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var emptyState: some View {
        ProxyEmptyState(
            title: emptyStateTitle,
            detail: emptyStateDetail
        )
    }

    private var emptyStateTitle: String {
        if hasSearchQuery {
            switch catalogTab {
            case .global:
                return "GLOBAL 中没有匹配内容"
            case .all:
                return "没有匹配的代理内容"
            case .groups:
                return "没有匹配的策略组"
            case .nodes:
                return "没有匹配的节点组"
            }
        }

        if !viewModel.hasActiveConfiguration {
            return "尚未选择配置"
        }

        if !viewModel.hasLoadedRuntimeCatalog {
            return "正在读取运行时配置"
        }

        if catalogTab == .global, viewModel.globalGroup == nil {
            return "GLOBAL 代理组不可用"
        }

        if viewModel.groups.isEmpty {
            return "运行时配置没有代理组"
        }

        if catalogTab == .groups,
           !viewModel.groups.contains(where: \.isSelectorGroup) {
            return "运行时配置没有策略组"
        }

        if catalogTab == .nodes,
           !viewModel.groups.contains(where: \.isURLTestGroup) {
            return "运行时配置没有 URLTest 节点组"
        }

        switch viewModel.status {
        case .idle:
            return "Clash API 尚未连接"
        case .connecting, .reconnecting:
            return "正在连接 Clash API"
        case .failed:
            return "Clash API 连接失败"
        case .connected:
            switch catalogTab {
            case .global:
                return "GLOBAL 代理组不可用"
            case .all:
                return "当前配置没有可用代理"
            case .groups:
                return "当前配置没有策略组"
            case .nodes:
                return "当前配置没有节点组"
            }
        }
    }

    private var emptyStateDetail: String {
        if hasSearchQuery {
            return "换个关键词，或检查配置是否已加载。"
        }

        if !viewModel.hasActiveConfiguration {
            return "请先在「配置」页导入并切换一份配置。"
        }

        if !viewModel.hasLoadedRuntimeCatalog {
            return "正在解析当前配置与覆写后的最终 outbounds。"
        }

        if viewModel.groups.isEmpty {
            return "当前运行时配置的 outbounds 中没有代理组。"
        }

        if catalogTab == .groups {
            return "当前运行时配置中没有 Selector 类型的代理组。"
        }

        if catalogTab == .nodes {
            return "当前运行时配置中没有 URLTest 类型的节点组。"
        }

        if catalogTab == .global {
            return "切换到全局模式后，Clash API 会提供可用的 GLOBAL 代理组。"
        }

        switch viewModel.status {
        case .idle:
            return "启动 sing-box 后会自动读取策略组与节点。"
        case .connecting, .reconnecting:
            return "正在等待当前配置中的 Clash API 就绪。"
        case .failed:
            return "请打开右上角菜单，重新连接 Clash API。"
        case .connected:
            return "Clash API 已连接，但没有返回策略组或代理节点。"
        }
    }

    private var searchFilteredGroups: [ProxyNode] {
        var result = viewModel.groups

        if hasSearchQuery {
            result = result.filter { group in
                if group.name.localizedCaseInsensitiveContains(trimmedQuery) {
                    return true
                }
                if viewModel.selectedName(in: group)?
                    .localizedCaseInsensitiveContains(trimmedQuery) == true {
                    return true
                }
                return group.groupMembers.contains {
                    $0.localizedCaseInsensitiveContains(trimmedQuery)
                }
            }
        }

        return result
    }

    private var filteredGlobalGroups: [ProxyNode] {
        guard let globalGroup = viewModel.globalGroup else { return [] }
        guard hasSearchQuery else { return [globalGroup] }

        let matchesName = globalGroup.name.localizedCaseInsensitiveContains(
            trimmedQuery
        )
        let matchesMember = globalGroup.groupMembers.contains {
            $0.localizedCaseInsensitiveContains(trimmedQuery)
        }
        return matchesName || matchesMember ? [globalGroup] : []
    }

    private var sortedVisibleGroups: [ProxyNode] {
        var result = searchFilteredGroups

        switch sortMode {
        case .standard:
            break
        case .name:
            result.sort {
                ProxyDisplayName.parse($0.name).title.localizedStandardCompare(
                    ProxyDisplayName.parse($1.name).title
                ) == .orderedAscending
            }
        case .latency:
            result.sort { lhs, rhs in
                let left = selectedDelay(for: lhs) ?? Int.max
                let right = selectedDelay(for: rhs) ?? Int.max
                if left == right {
                    return ProxyDisplayName.parse(lhs.name).title.localizedStandardCompare(
                        ProxyDisplayName.parse(rhs.name).title
                    ) == .orderedAscending
                }
                return left < right
            }
        }

        return result
    }

    private var visibleGroupsForCurrentTab: [ProxyNode] {
        switch catalogTab {
        case .global:
            return filteredGlobalGroups
        case .all:
            return searchFilteredGroups
        case .groups:
            return sortedVisibleGroups.filter(\.isSelectorGroup)
        case .nodes:
            return sortedVisibleGroups.filter(\.isURLTestGroup)
        }
    }

    private func selectedDelay(for group: ProxyNode) -> Int? {
        guard let selectedNode = viewModel.selectedNode(in: group) else {
            return nil
        }
        return viewModel.delay(for: selectedNode)
    }

    private func toggle(_ group: ProxyNode) {
        guard !viewModel.members(of: group).isEmpty else {
            return
        }

        withAnimation(.easeInOut(duration: 0.22)) {
            viewModel.toggleGroupExpansion(group)
        }
    }

    private var expandableVisibleGroupIDs: Set<String> {
        Set(
            visibleGroupsForCurrentTab
                .filter { !viewModel.members(of: $0).isEmpty }
                .map(\.name)
        )
    }

    private var allVisibleGroupsExpanded: Bool {
        let identifiers = expandableVisibleGroupIDs
        return !identifiers.isEmpty
            && identifiers.isSubset(of: viewModel.expandedGroupIDs)
    }

    private func toggleAllVisibleGroups() {
        let identifiers = expandableVisibleGroupIDs
        guard !identifiers.isEmpty else {
            return
        }

        withAnimation(.easeInOut(duration: 0.22)) {
            viewModel.setGroupsExpanded(
                identifiers,
                isExpanded: !allVisibleGroupsExpanded
            )
        }
    }

    private var catalogCounts: [ProxyCatalogTab: Int] {
        [
            .global: viewModel.globalGroup == nil ? 0 : 1,
            .all: viewModel.groups.count,
            .groups: viewModel.groups.filter(\.isSelectorGroup).count,
            .nodes: viewModel.groups.filter(\.isURLTestGroup).count
        ]
    }

    private var availableCatalogTabs: [ProxyCatalogTab] {
        if viewModel.isGlobalMode {
            return [.global, .all, .groups, .nodes]
        }
        return [.all, .groups, .nodes]
    }

    private func normalizeCatalogTab() {
        if !viewModel.isGlobalMode, catalogTab == .global {
            catalogTab = .all
        }
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasSearchQuery: Bool {
        !trimmedQuery.isEmpty
    }

    @ViewBuilder
    private var errorOverlay: some View {
        if let error = displayedError {
            ErrorBanner(
                title: "代理操作失败",
                message: error,
                actionTitle: isAPIFailure ? "重新连接 API" : nil,
                action: isAPIFailure
                    ? { viewModel.reconnect() }
                    : nil,
                usesLiquidGlass: true
            )
            .frame(maxWidth: 620)
            .padding(.horizontal, ProxyPageStyle.horizontalPadding)
            .padding(.bottom, 16)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private var displayedError: String? {
        if let errorMessage = viewModel.errorMessage ?? viewModel.catalogErrorMessage {
            return errorMessage
        }
        if case .failed(let message) = viewModel.status {
            return message
        }
        return nil
    }

    private var isAPIFailure: Bool {
        if case .failed = viewModel.status {
            return true
        }
        return false
    }
}

private struct ProxyMoreMenuRow: View {
    let title: String
    let systemImage: String
    var isDisabled = false
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(
                        isDisabled
                            ? Color.appTertiaryText
                            : Color.appSecondaryText
                    )
                    .frame(width: 15)

                Text(title)
                    .font(.appSecondaryBody.weight(.medium))
                    .foregroundStyle(
                        isDisabled
                            ? Color.appTertiaryText
                            : Color.appPrimaryText
                    )
                    .lineLimit(1)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(
                        isHovering && !isDisabled
                            ? Color.primary.opacity(0.065)
                            : Color.clear
                    )
            }
            .contentShape(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.1)) {
                isHovering = hovering
            }
        }
    }
}

private enum ProxyMasonryLayout {
    static let groupWidth =
        PageLayoutMetrics.cardWidth * 2
        + PageLayoutMetrics.spacing
        + ProxyPageStyle.groupHorizontalPadding * 2
    static let spacing = ProxyPageStyle.spacing
    static let minimumColumns = 2
    static let maximumColumns = 2

    static func columns(forWidth width: CGFloat) -> Int {
        guard width > 0 else {
            return minimumColumns
        }
        let fit = Int(floor((width + spacing) / (groupWidth + spacing)))
        return min(max(fit, minimumColumns), maximumColumns)
    }

    /// 只按折叠高度分配，保证展开某张卡片时其他列不会跳位。
    static func distribute(
        _ groups: [ProxyNode],
        columnCount: Int
    ) -> [[ProxyNode]] {
        let count = max(columnCount, 1)
        var columns = Array(repeating: [ProxyNode](), count: count)
        var heights = Array(repeating: CGFloat.zero, count: count)

        for group in groups {
            let shortestColumn = heights.enumerated()
                .min { $0.element < $1.element }?
                .offset ?? 0
            columns[shortestColumn].append(group)
            heights[shortestColumn] += ProxyPageStyle.cardHeight + spacing
        }

        return columns
    }
}

struct ProxiesView_Previews: PreviewProvider {
    static var previews: some View {
        let appState = AppState()
        ProxiesView(viewModel: appState.proxiesViewModel)
            .frame(width: 921, height: 800)
    }
}
