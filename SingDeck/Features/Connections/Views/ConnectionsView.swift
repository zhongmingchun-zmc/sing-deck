import SwiftUI

/// 连接页：展示真实活动连接，支持搜索、筛选、排序、查看详情与关闭连接。
struct ConnectionsView: View {
    @ObservedObject var viewModel: ConnectionsViewModel

    @State private var detailConnection: ClashConnection?
    @State private var showingCloseAllConfirmation = false

    var body: some View {
        WorkspacePage(title: "连接", trailing: { headerStatus }) {
            VStack(spacing: 0) {
                VStack(spacing: ConnectionsPageStyle.sectionSpacing) {
                    overviewCard
                    feedbackSection
                    filterBar
                }
                .padding(.horizontal, ConnectionsPageStyle.horizontalPadding)

                connectionsTable
                    .padding(.horizontal, ConnectionsPageStyle.horizontalPadding)
                    .padding(.top, ConnectionsPageStyle.sectionSpacing)
                    .padding(.bottom, ConnectionsPageStyle.horizontalPadding)
            }
            .frame(
                maxWidth: .infinity,
                maxHeight: .infinity,
                alignment: .topLeading
            )
        }
        .navigationTitle("")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    viewModel.refresh()
                } label: {
                    Label(viewModel.isRefreshing ? "刷新中…" : "刷新", systemImage: "arrow.clockwise")
                }
                .help("刷新活动连接")
                .disabled(!viewModel.isConnected || viewModel.isRefreshing)

                Button {
                    detailConnection = viewModel.selectedConnection
                } label: {
                    Label("连接详情", systemImage: "sidebar.right")
                }
                .help("查看当前选中连接的完整信息")
                .disabled(viewModel.selectedConnection == nil)

                Button {
                    viewModel.closeSelected()
                } label: {
                    Label("关闭选中", systemImage: "xmark.circle")
                }
                .help("关闭当前选中的连接")
                .disabled(!viewModel.canClose)

                Button {
                    showingCloseAllConfirmation = true
                } label: {
                    Label(viewModel.isClosingAll ? "关闭中…" : "关闭全部", systemImage: "xmark.octagon")
                }
                .help("关闭全部活动连接")
                .foregroundStyle(Color.appNegative)
                .disabled(!viewModel.canCloseAll)

                Button {
                    viewModel.reconnect()
                } label: {
                    Label("重新连接", systemImage: "bolt.horizontal")
                }
                .help("重新连接连接数据服务")
            }
        }
        .confirmationDialog(
            "关闭全部活动连接？",
            isPresented: $showingCloseAllConfirmation,
            titleVisibility: .visible
        ) {
            Button("关闭全部（\(viewModel.connections.count) 条）", role: .destructive) {
                viewModel.closeAll()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("此操作会请求 sing-box 关闭当前全部连接，正在使用网络的应用可能需要重新建立连接。")
        }
        .sheet(item: $detailConnection) { connection in
            ConnectionDetailSheet(
                viewModel: viewModel,
                connectionID: connection.id
            )
        }
    }

    private var headerStatus: some View {
        Label(
            "\(viewModel.connections.count) 条活动连接",
            systemImage: "arrow.left.arrow.right"
        )
        .font(.appSecondaryBody.weight(.medium))
        .foregroundStyle(Color.appSecondaryText)
    }

    // MARK: - Overview

    private var overviewCard: some View {
        HStack(spacing: 0) {
            statusSummary

            overviewDivider

            overviewMetric(
                systemImage: "arrow.left.arrow.right",
                title: "活动连接",
                value: "\(viewModel.connections.count)",
                detail: "TCP \(viewModel.count(for: .tcp)) · UDP \(viewModel.count(for: .udp))",
                tint: .appAccent
            )

            overviewDivider

            overviewMetric(
                systemImage: "arrow.up.circle.fill",
                title: "累计上传",
                value: viewModel.uploadTotalText,
                detail: "本次会话",
                tint: .appPositive
            )

            overviewDivider

            overviewMetric(
                systemImage: "arrow.down.circle.fill",
                title: "累计下载",
                value: viewModel.downloadTotalText,
                detail: "本次会话",
                tint: .appInfo
            )

            overviewDivider

            overviewMetric(
                systemImage: "memorychip",
                title: "内存占用",
                value: viewModel.memoryText,
                detail: "实时统计",
                tint: .appSecondaryText
            )

            overviewDivider

            overviewMetric(
                systemImage: "clock.arrow.circlepath",
                title: "最近更新",
                value: lastUpdatedText,
                detail: "自动刷新",
                tint: .appSecondaryText
            )
        }
        .padding(.horizontal, 14)
        .frame(height: 76)
        .appGlassSurface(
            cornerRadius: ConnectionsPageStyle.cardRadius,
            tint: viewModel.statusBadgeStyle.color.opacity(0.025),
            isInteractive: false
        )
    }

    private var statusSummary: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(viewModel.statusBadgeStyle.color.opacity(0.12))
                Image(systemName: statusIcon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(viewModel.statusBadgeStyle.color)
            }
            .frame(width: 32, height: 32)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(
                            viewModel.isConnected
                                ? Color.appPositive
                                : Color.appInactive
                        )
                        .frame(width: 5, height: 5)

                    Text(viewModel.status.displayLabel)
                        .font(.appBody.weight(.semibold))
                        .foregroundStyle(Color.appPrimaryText)
                }

                Text(statusDescription)
                    .font(.appMetadata)
                    .foregroundStyle(Color.appSecondaryText)
                    .lineLimit(1)
            }
        }
        .frame(minWidth: 178, idealWidth: 205, maxWidth: 235, alignment: .leading)
    }

    private func overviewMetric(
        systemImage: String,
        title: String,
        value: String,
        detail: String?,
        tint: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 13)
                Text(title)
                    .font(.appSecondaryBody)
                    .foregroundStyle(Color.appSecondaryText)
            }

            Text(value)
                .font(.appBody.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)

            if let detail {
                Text(detail)
                    .font(.appMetadata)
                    .foregroundStyle(Color.appTertiaryText)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var overviewDivider: some View {
        Divider()
            .frame(height: 40)
            .padding(.horizontal, 12)
    }

    private var statusDescription: String {
        switch viewModel.status {
        case .idle:
            return "等待内核运行"
        case .connecting:
            return "正在连接数据服务…"
        case .connected:
            return "实时数据已同步"
        case .reconnecting:
            return "连接中断，正在重试…"
        case .failed:
            return "连接服务不可用"
        }
    }

    private var statusIcon: String {
        switch viewModel.status {
        case .connected:
            return "bolt.horizontal.circle.fill"
        case .connecting, .reconnecting:
            return "arrow.triangle.2.circlepath.circle.fill"
        case .failed:
            return "exclamationmark.circle.fill"
        case .idle:
            return "bolt.horizontal.circle"
        }
    }

    private var isAPIFailure: Bool {
        if case .failed = viewModel.status {
            return true
        }
        return false
    }

    // MARK: - Feedback

    @ViewBuilder
    private var feedbackSection: some View {
        if let errorMessage = viewModel.errorMessage {
            if isAPIFailure {
                ErrorBanner(
                    title: "连接数据获取失败",
                    message: errorMessage,
                    actionTitle: "重新连接",
                    action: viewModel.reconnect
                )
            } else {
                ErrorBanner(
                    title: "连接操作失败",
                    message: errorMessage
                )
            }
        } else if case let .failed(message) = viewModel.status {
            ErrorBanner(
                title: "连接服务不可用",
                message: message,
                actionTitle: "重新连接",
                action: viewModel.reconnect
            )
        }
    }

    // MARK: - Search and filters

    private var filterBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                AppSearchField(
                    placeholder: "搜索域名、IP、规则、出站或进程…",
                    text: $viewModel.searchText,
                    usesLiquidGlass: true
                )
                .frame(minWidth: 180, idealWidth: 300, maxWidth: 360)

                Spacer(minLength: AppSpacing.sm)

                Text(resultCountText)
                    .font(.appSecondaryBody.weight(.medium))
                    .foregroundStyle(Color.appSecondaryText)
                    .monospacedDigit()

                sortMenu

                if viewModel.hasActiveFilters {
                    Button {
                        withAnimation(.easeOut(duration: 0.16)) {
                            viewModel.clearFilters()
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.system(size: 10, weight: .semibold))
                            Text("重置")
                                .font(.appSecondaryBody.weight(.medium))
                        }
                        .foregroundStyle(Color.appSecondaryText)
                        .padding(.horizontal, 11)
                        .frame(height: 30)
                        .appGlassSurface(
                            cornerRadius: 15,
                            isInteractive: true,
                            usesGlass: true
                        )
                    }
                    .buttonStyle(.plain)
                    .help("清除搜索与筛选条件")
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                AppGlassTabBar(
                    items: ConnectionFilter.allCases,
                    selection: $viewModel.filter,
                    title: { $0.title },
                    systemImage: { $0.systemImage },
                    count: { viewModel.count(for: $0) },
                    helpText: { "显示\($0.title)连接" }
                )
                .padding(.vertical, 1)
            }
        }
        .padding(12)
        .appGlassSurface(
            cornerRadius: ConnectionsPageStyle.cardRadius,
            isInteractive: false
        )
    }

    private var sortMenu: some View {
        Menu {
            ForEach(ConnectionSort.allCases) { option in
                Button {
                    viewModel.sort = option
                } label: {
                    if viewModel.sort == option {
                        Label(option.title, systemImage: "checkmark")
                    } else {
                        Text(option.title)
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 10, weight: .semibold))
                Text(viewModel.sort.title)
                    .lineLimit(1)
            }
            .font(.appSecondaryBody.weight(.medium))
            .foregroundStyle(Color.appSecondaryText)
            .padding(.horizontal, 11)
            .frame(height: 30)
            .appGlassSurface(
                cornerRadius: 15,
                isInteractive: true,
                usesGlass: true
            )
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("更改连接排序方式")
    }

    private var resultCountText: String {
        if viewModel.hasActiveFilters {
            return "\(viewModel.visibleConnections.count) / \(viewModel.connections.count)"
        }
        return "\(viewModel.connections.count) 条"
    }

    // MARK: - Table

    private var connectionsTable: some View {
        VStack(spacing: 0) {
            tableHeader

            Rectangle()
                .fill(Color.appSeparator.opacity(0.55))
                .frame(height: 1)

            if viewModel.visibleConnections.isEmpty {
                connectionsEmptyState
            } else {
                connectionsTableContent
            }
        }
        .appGlassSurface(
            cornerRadius: ConnectionsPageStyle.cardRadius,
            isInteractive: false
        )
        .clipShape(
            RoundedRectangle(
                cornerRadius: ConnectionsPageStyle.cardRadius,
                style: .continuous
            )
        )
        .frame(maxHeight: .infinity)
    }

    private var tableHeader: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.left.arrow.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.appAccent)

            Text("活动连接")
                .font(.appBody.weight(.semibold))

            Text("\(viewModel.visibleConnections.count) 条")
                .font(.appSecondaryBody)
                .foregroundStyle(Color.appTertiaryText)

            Spacer(minLength: AppSpacing.sm)

            Text("双击查看详情")
                .font(.appMetadata)
                .foregroundStyle(Color.appTertiaryText)

            if !viewModel.selection.isEmpty {
                Text("已选 \(viewModel.selection.count)")
                    .font(.appBadge)
                    .foregroundStyle(Color.appAccent)
            }

            if let lastUpdatedAt = viewModel.lastUpdatedAt {
                Text("更新于 \(timeText(lastUpdatedAt))")
                    .font(.appMetadata)
                    .foregroundStyle(Color.appTertiaryText)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 48)
    }

    private var connectionsTableContent: some View {
        Table(viewModel.visibleConnections, selection: $viewModel.selection) {
            TableColumn("主机 / 域名") { connection in
                HStack(spacing: 6) {
                    Image(systemName: outboundIcon(for: connection))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(outboundColor(for: connection))

                    Text(connection.domain)
                        .font(.appBody)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .help("\(connection.domain) → \(connection.destinationAddress)")
            }
            .width(min: 150, ideal: 220, max: 360)

            TableColumn("网络") { connection in
                Text(connection.network.uppercased())
                    .font(.appBadge)
                    .foregroundStyle(Color.appSecondaryText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(Color.primary.opacity(0.055))
                    )
            }
            .width(min: 50, ideal: 62, max: 80)

            TableColumn("规则") { connection in
                Text(connection.rule.isEmpty ? "—" : connection.rule)
                    .font(.appSecondaryBody)
                    .lineLimit(1)
                    .help(ruleDescription(for: connection))
            }
            .width(min: 80, ideal: 105, max: 170)

            TableColumn("出站链") { connection in
                HStack(spacing: 5) {
                    Circle()
                        .fill(outboundColor(for: connection))
                        .frame(width: 6, height: 6)

                    Text(connection.proxyChainDescription)
                        .font(.appBody)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
                .help("出站链：\(connection.proxyChainDescription)")
            }
            .width(min: 120, ideal: 180, max: 280)

            TableColumn("上传") { connection in
                Text(viewModel.formattedBytes(connection.upload))
                    .font(.appSecondaryBody)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .width(min: 65, ideal: 78, max: 95)

            TableColumn("下载") { connection in
                Text(viewModel.formattedBytes(connection.download))
                    .font(.appSecondaryBody)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .width(min: 65, ideal: 78, max: 95)

            TableColumn("时长") { connection in
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text(viewModel.formattedDuration(connection))
                        .font(.appSecondaryBody)
                        .monospacedDigit()
                        .lineLimit(1)
                }
            }
            .width(min: 55, ideal: 65, max: 80)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: false))
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 140, maxHeight: .infinity)
        .contextMenu(forSelectionType: ClashConnection.ID.self) { ids in
            if let connection = singleConnection(in: ids) {
                Button("查看详情") {
                    detailConnection = connection
                }
            }

            Divider()

            Button("关闭连接", role: .destructive) {
                viewModel.close(ids: ids)
            }
            .disabled(ids.isEmpty || viewModel.isClosingSelection)
        } primaryAction: { ids in
            if let connection = singleConnection(in: ids) {
                detailConnection = connection
            }
        }
    }

    @ViewBuilder
    private var connectionsEmptyState: some View {
        if !viewModel.isConnected {
            ConnectionEmptyState(
                icon: "bolt.horizontal.circle",
                title: "连接服务未就绪",
                message: "启动 sing-box 后，活动连接会在这里实时显示。",
                actionTitle: "重新连接",
                actionSystemImage: "bolt.horizontal",
                action: viewModel.reconnect
            )
        } else if viewModel.connections.isEmpty {
            ConnectionEmptyState(
                icon: "arrow.left.arrow.right",
                title: "暂无活动连接",
                message: "内核运行且产生网络流量后，活动连接会实时显示在这里。",
                actionTitle: "立即刷新",
                actionSystemImage: "arrow.clockwise",
                action: viewModel.refresh
            )
        } else {
            ConnectionEmptyState(
                icon: "line.3.horizontal.decrease.circle",
                title: "没有匹配的连接",
                message: "当前搜索或筛选条件下没有活动连接。",
                actionTitle: "清除筛选",
                actionSystemImage: "xmark.circle",
                action: viewModel.clearFilters
            )
        }
    }

    private func singleConnection(in ids: Set<ClashConnection.ID>) -> ClashConnection? {
        guard ids.count == 1, let id = ids.first else { return nil }
        return viewModel.connections.first { $0.id == id }
    }

    private func outboundIcon(for connection: ClashConnection) -> String {
        if connection.outbound.caseInsensitiveCompare("DIRECT") == .orderedSame {
            return "arrow.forward.circle"
        }
        return "globe"
    }

    private func outboundColor(for connection: ClashConnection) -> Color {
        if connection.outbound.caseInsensitiveCompare("DIRECT") == .orderedSame {
            return .appPositive
        }
        return .appAccent
    }

    private func ruleDescription(for connection: ClashConnection) -> String {
        guard !connection.rulePayload.isEmpty else { return connection.rule }
        return "\(connection.rule)(\(connection.rulePayload))"
    }

    private var lastUpdatedText: String {
        guard let lastUpdatedAt = viewModel.lastUpdatedAt else {
            return "—"
        }
        return timeText(lastUpdatedAt)
    }

    private func timeText(_ date: Date) -> String {
        ConnectionsViewModel.timeFormatter.string(from: date)
    }
}

private enum ConnectionsPageStyle {
    static let cardRadius: CGFloat = 16
    static let sectionSpacing: CGFloat = 12
    static let horizontalPadding: CGFloat = WorkspaceMetrics.horizontalPadding
}

private struct ConnectionEmptyState: View {
    let icon: String
    let title: String
    let message: String
    var actionTitle: String?
    var actionSystemImage: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 26, weight: .light))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Color.appTertiaryText.opacity(0.75))
                .padding(.bottom, 6)

            Text(title)
                .font(.appBody)
                .foregroundStyle(Color.appSecondaryText)

            Text(message)
                .font(.appSecondaryBody)
                .foregroundStyle(Color.appTertiaryText)
                .multilineTextAlignment(.center)
                .lineLimit(3)

            if let actionTitle, let action {
                Button(action: action) {
                    HStack(spacing: 6) {
                        Image(systemName: actionSystemImage ?? "arrow.right")
                            .font(.system(size: 10, weight: .semibold))
                        Text(actionTitle)
                            .font(.appSecondaryBody.weight(.medium))
                    }
                    .foregroundStyle(Color.appPrimaryText)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .appGlassSurface(
                        cornerRadius: 15,
                        tint: Color.appAccent.opacity(0.08),
                        isInteractive: true,
                        usesGlass: true
                    )
                }
                .buttonStyle(.plain)
                .padding(.top, 5)
            }
        }
        .padding(.horizontal, 34)
        .padding(.vertical, 28)
        .frame(maxWidth: 460)
        .appGlassSurface(cornerRadius: 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: action == nil ? .combine : .contain)
    }
}

// MARK: - Detail

private struct ConnectionDetailSheet: View {
    @ObservedObject var viewModel: ConnectionsViewModel
    let connectionID: ClashConnection.ID

    @Environment(\.dismiss) private var dismiss

    private let detailColumns = [
        GridItem(.flexible(minimum: 180), spacing: AppSpacing.lg),
        GridItem(.flexible(minimum: 180), spacing: AppSpacing.lg)
    ]

    private var connection: ClashConnection? {
        viewModel.connections.first { $0.id == connectionID }
    }

    var body: some View {
        VStack(spacing: 0) {
            detailHeader

            Divider()

            if let connection {
                ScrollView {
                    VStack(alignment: .leading, spacing: AppSpacing.lg) {
                        overviewSection(connection)
                        trafficSection(connection)
                        routingSection(connection)
                        metadataSection(connection)
                    }
                    .padding(AppMetrics.pagePadding)
                }
            } else {
                EmptyStateView(
                    icon: "checkmark.circle",
                    title: "连接已关闭",
                    message: "该连接已不在当前活动连接列表中。"
                )
            }

            Divider()
            detailFooter
        }
        .frame(
            minWidth: 680,
            idealWidth: 740,
            maxWidth: 860,
            minHeight: 560,
            idealHeight: 660,
            maxHeight: 780
        )
        .background(Color.appBackground)
    }

    private var detailHeader: some View {
        HStack(spacing: AppSpacing.md) {
            ZStack {
                RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                    .fill(Color.appAccent.opacity(0.12))
                Image(systemName: "arrow.left.arrow.right.circle.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.appAccent)
            }
            .frame(width: 38, height: 38)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: AppSpacing.sm) {
                    Text("连接详情")
                        .font(.appSectionTitle)

                    if let connection {
                        StatusBadge(
                            label: outboundLabel(for: connection),
                            style: outboundBadgeStyle(for: connection)
                        )
                    }
                }

                Text(connection?.domain ?? "连接已关闭")
                    .font(.appSecondaryBody)
                    .foregroundStyle(Color.appSecondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: AppSpacing.md)

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 17))
                    .foregroundStyle(Color.appTertiaryText)
            }
            .buttonStyle(.plain)
            .help("关闭详情")
        }
        .padding(.horizontal, AppMetrics.pagePadding)
        .padding(.vertical, AppSpacing.lg)
    }

    private func overviewSection(_ connection: ClashConnection) -> some View {
        detailCard(title: "连接概览", systemImage: "network") {
            LazyVGrid(columns: detailColumns, alignment: .leading, spacing: AppSpacing.lg) {
                detailField(
                    label: "域名",
                    value: connection.domain,
                    systemImage: "globe"
                )
                detailField(
                    label: "网络协议",
                    value: connection.network.uppercased(),
                    systemImage: "arrow.left.arrow.right"
                )
                detailField(
                    label: "入站",
                    value: connection.connectionType,
                    systemImage: "arrow.down.right.and.arrow.up.left"
                )
                detailField(
                    label: "来源地址",
                    value: connection.sourceAddress,
                    systemImage: "arrow.up.right"
                )
                detailField(
                    label: "目标地址",
                    value: connection.destinationAddress,
                    systemImage: "arrow.down.left"
                )
            }
        }
    }

    private func trafficSection(_ connection: ClashConnection) -> some View {
        detailCard(title: "流量与时长", systemImage: "chart.bar.xaxis") {
            LazyVGrid(columns: detailColumns, alignment: .leading, spacing: AppSpacing.lg) {
                detailField(
                    label: "上传",
                    value: connection.upload.formattedByteCount(),
                    systemImage: "arrow.up.circle.fill"
                )
                detailField(
                    label: "下载",
                    value: connection.download.formattedByteCount(),
                    systemImage: "arrow.down.circle.fill"
                )
                detailField(
                    label: "总流量",
                    value: connection.totalBytes.formattedByteCount(),
                    systemImage: "sum"
                )

                if let startedAt = connection.startedAt {
                    detailField(
                        label: "开始时间",
                        value: Self.dateTimeFormatter.string(from: startedAt),
                        systemImage: "calendar",
                        monospaced: true
                    )
                } else {
                    detailField(
                        label: "开始时间",
                        value: "—",
                        systemImage: "calendar"
                    )
                }

                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    detailField(
                        label: "连接时长",
                        value: viewModel.formattedDuration(connection),
                        systemImage: "clock",
                        monospaced: true
                    )
                }
            }
        }
    }

    private func routingSection(_ connection: ClashConnection) -> some View {
        detailCard(title: "路由与出站", systemImage: "point.3.connected.trianglepath.dotted") {
            LazyVGrid(columns: detailColumns, alignment: .leading, spacing: AppSpacing.lg) {
                detailField(
                    label: "命中规则",
                    value: connection.rule.isEmpty ? "—" : connection.rule,
                    systemImage: "list.bullet.rectangle"
                )
                detailField(
                    label: "规则参数",
                    value: connection.rulePayload.isEmpty ? "—" : connection.rulePayload,
                    systemImage: "text.append"
                )
                detailField(
                    label: "当前出站",
                    value: connection.outbound,
                    systemImage: "arrow.turn.down.right"
                )
                detailField(
                    label: "出站链",
                    value: connection.proxyChainDescription,
                    systemImage: "link"
                )
            }
        }
    }

    private func metadataSection(_ connection: ClashConnection) -> some View {
        detailCard(title: "DNS 与进程", systemImage: "info.circle") {
            LazyVGrid(columns: detailColumns, alignment: .leading, spacing: AppSpacing.lg) {
                detailField(
                    label: "DNS 模式",
                    value: connection.metadata.dnsMode ?? "—",
                    systemImage: "network.badge.shield.half.filled"
                )
                detailField(
                    label: "连接 ID",
                    value: connection.id,
                    systemImage: "number",
                    monospaced: true
                )
                detailField(
                    label: "进程路径",
                    value: connection.metadata.processPath ?? "—",
                    systemImage: "terminal",
                    monospaced: true
                )
            }
        }
    }

    private func detailCard<Content: View>(
        title: String,
        systemImage: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        AppCard {
            VStack(alignment: .leading, spacing: AppSpacing.lg) {
                SectionHeader(
                    title: title,
                    systemImage: systemImage
                )
                content()
            }
        }
    }

    private func detailField(
        label: String,
        value: String,
        systemImage: String,
        monospaced: Bool = false
    ) -> some View {
        let displayValue = value.isEmpty ? "—" : value
        let valueFont: Font = monospaced ? .appMonospaced : .appBody

        return HStack(alignment: .top, spacing: AppSpacing.sm) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.appTertiaryText)
                .frame(width: 16, height: 18)

            VStack(alignment: .leading, spacing: 3) {
                Text(label)
                    .font(.appSecondaryBody)
                    .foregroundStyle(Color.appSecondaryText)

                Text(displayValue)
                    .font(valueFont)
                    .textSelection(.enabled)
                    .lineLimit(4)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var detailFooter: some View {
        HStack(spacing: AppSpacing.md) {
            Text(connection.map { "连接 ID：\($0.id)" } ?? "连接已关闭")
                .font(.appMonospaced)
                .foregroundStyle(Color.appTertiaryText)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)

            Spacer(minLength: AppSpacing.md)

            Button("关闭连接", role: .destructive) {
                viewModel.close(ids: [connectionID])
                dismiss()
            }
            .disabled(connection == nil || viewModel.isClosingSelection)

            Button("完成") {
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, AppMetrics.pagePadding)
        .padding(.vertical, AppSpacing.md)
    }

    private func outboundLabel(for connection: ClashConnection) -> String {
        connection.outbound.caseInsensitiveCompare("DIRECT") == .orderedSame
            ? "DIRECT"
            : "代理"
    }

    private func outboundBadgeStyle(for connection: ClashConnection) -> StatusBadge.Style {
        connection.outbound.caseInsensitiveCompare("DIRECT") == .orderedSame
            ? .positive
            : .info
    }

    private static let dateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()
}

struct ConnectionsView_Previews: PreviewProvider {
    static var previews: some View {
        let appState = AppState()
        ConnectionsView(viewModel: appState.connectionsViewModel)
            .frame(width: 1000, height: 700)
    }
}
