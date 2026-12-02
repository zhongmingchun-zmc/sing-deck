import SwiftUI

/// 实时连接预览。
struct DashboardConnectionsPreviewCard: View {
    @ObservedObject var viewModel: DashboardViewModel
    let onNavigate: (AppSection) -> Void

    var body: some View {
        DashboardCard(padding: 16) {
            VStack(alignment: .leading, spacing: 0) {
                header

                if visibleConnections.isEmpty {
                    emptyState
                } else {
                    VStack(spacing: 0) {
                        ForEach(visibleConnections) { connection in
                            connectionRow(connection)
                        }
                    }
                    .padding(.top, 8)
                }
            }
        }
    }

    private var visibleConnections: [ClashConnection] {
        Array(viewModel.recentConnections.prefix(3))
    }

    private var header: some View {
        HStack(spacing: 10) {
            HStack(spacing: 5) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: AppDashboardIcon.inline, weight: .medium))
                Text("\(viewModel.connections.count)")
                    .fontWeight(.semibold)
                    .monospacedDigit()
                Text("实时连接")
            }
            .font(AppDashboardType.secondaryStrong)
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.16, green: 0.55, blue: 1.0),
                                Color.appAccent
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .shadow(
                        color: Color.appAccent.opacity(0.28),
                        radius: 5,
                        y: 2
                    )
            )

            Text(
                "共 ↑ \(viewModel.uploadTotalText) · ↓ \(viewModel.downloadTotalText)"
            )
            .font(AppDashboardType.secondary)
            .foregroundStyle(Color.appTertiaryText)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.9)

            Spacer(minLength: 6)

            Button {
                onNavigate(.connections)
            } label: {
                HStack(spacing: 2) {
                    Text("查看全部")
                    Image(systemName: "chevron.right")
                        .font(.system(size: AppDashboardIcon.micro, weight: .semibold))
                }
                .font(AppDashboardType.secondary)
                .foregroundStyle(Color.appSecondaryText)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("打开完整连接列表")
        }
        .frame(height: 24, alignment: .center)
    }

    private func connectionRow(_ connection: ClashConnection) -> some View {
        Button {
            onNavigate(.connections)
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(Color.appAccent.opacity(0.75))
                    .frame(width: 6, height: 6)

                Text(connection.domain)
                    .font(AppDashboardType.rowTitle)
                    .foregroundStyle(Color.appPrimaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .layoutPriority(2)

                Text(connectionOutbound(connection))
                    .font(AppDashboardType.secondary)
                    .foregroundStyle(Color.appSecondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .minimumScaleFactor(0.9)
                    .frame(
                        width: DashboardConnectionColumnMetrics.outboundWidth,
                        alignment: .leading
                    )

                Text(
                    "↑ \(connection.upload.formattedByteCount()) · ↓ \(connection.download.formattedByteCount())"
                )
                .font(AppDashboardType.metadata.weight(.medium))
                .foregroundStyle(Color.appSecondaryText)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.9)
                .frame(
                    width: DashboardConnectionColumnMetrics.trafficWidth,
                    alignment: .trailing
                )
            }
            .frame(height: 34)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(Color.appSeparator.opacity(0.35))
                    .frame(height: 0.5)
            }
        }
        .buttonStyle(.plain)
        .help("打开完整连接列表")
    }

    private var emptyState: some View {
        VStack(spacing: 9) {
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.system(size: AppDashboardIcon.emptyState, weight: .regular))
                .foregroundStyle(Color.appTertiaryText)

            VStack(spacing: 4) {
                Text(viewModel.apiStatus.isConnected ? "暂无活动连接" : "连接数据未就绪")
                    .font(AppDashboardType.body)
                    .foregroundStyle(Color.appSecondaryText)

                Text(
                    viewModel.apiStatus.isConnected
                        ? "内核产生流量后，连接会显示在这里"
                        : "启动内核后，连接会显示在这里"
                )
                .font(AppDashboardType.secondary)
                .foregroundStyle(Color.appTertiaryText)
            }
            .multilineTextAlignment(.center)
            .lineLimit(2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .multilineTextAlignment(.center)
    }

    private func connectionOutbound(_ connection: ClashConnection) -> String {
        let outbound = connection.outbound
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return outbound.isEmpty || outbound == "—" ? "未识别出站" : outbound
    }
}

private enum DashboardConnectionColumnMetrics {
    static let outboundWidth: CGFloat = 128
    static let trafficWidth: CGFloat = 104
}

/// 策略组快捷概览。
struct DashboardProxyGroupOverviewCard: View {
    @ObservedObject var viewModel: DashboardViewModel
    let onNavigate: (AppSection) -> Void

    var body: some View {
        DashboardCard(padding: 16) {
            VStack(alignment: .leading, spacing: 0) {
                header

                if visibleGroups.isEmpty {
                    Color.clear
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView(.vertical) {
                        LazyVStack(spacing: 0) {
                            ForEach(visibleGroups) { group in
                                groupRow(group)
                            }
                        }
                        .padding(.top, 8)
                    }
                    .scrollIndicators(.automatic)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private var visibleGroups: [ProxyNode] {
        viewModel.proxyGroups
    }

    private var header: some View {
        HStack(spacing: 8) {
            DashboardSectionLabel(
                title: "策略组",
                systemImage: "square.stack.3d.up"
            )

            Text("\(viewModel.proxyGroups.count)")
                .font(AppDashboardType.secondaryStrong)
                .foregroundStyle(Color.appTertiaryText)
                .monospacedDigit()

            Spacer(minLength: 4)

            Button {
                onNavigate(.proxies)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: AppDashboardIcon.micro, weight: .semibold))
                    .foregroundStyle(Color.appSecondaryText)
                    .frame(width: 22, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("打开代理组管理")
        }
        .frame(height: 24, alignment: .center)
    }

    private func groupRow(_ group: ProxyNode) -> some View {
        let selectedNode = group.now.flatMap { selectedName in
            viewModel.proxies.first { $0.name == selectedName }
        }
        let delay = selectedNode?.lastDelayMilliseconds

        return HStack(spacing: 10) {
            Text(group.name)
                .font(AppDashboardType.rowTitle)
                .foregroundStyle(Color.appPrimaryText)
                .lineLimit(1)
                .layoutPriority(1)

            Text(group.now ?? "未选择节点")
                .font(AppDashboardType.secondary)
                .foregroundStyle(Color.appSecondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .trailing)

            Text(delay.map { "\($0) ms" } ?? "—")
                .font(AppDashboardType.metadata.weight(.medium))
                .foregroundStyle(delayColor(delay))
                .monospacedDigit()
                .frame(width: 46, alignment: .trailing)
        }
        .frame(height: 36)
        .overlay(alignment: .bottom) {
            Divider()
                .opacity(0.35)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "\(group.name)，当前 \(group.now ?? "未选择")，\(delay.map { "\($0) 毫秒" } ?? "延迟未知")"
        )
    }

    private func delayColor(_ delay: Int?) -> Color {
        guard let delay else {
            return .appTertiaryText
        }
        return delay > 120 ? .appWarning : .appPositive
    }
}

/// 内核日志独立面板。
struct DashboardLogsSheet: View {
    @ObservedObject var logsModel: DashboardLogsModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Label("内核日志", systemImage: "terminal")
                    .font(AppDashboardType.controlTitle)

                Text("\(logsModel.entries.count) 条")
                    .font(AppDashboardType.secondary)
                    .foregroundStyle(Color.appSecondaryText)

                Spacer()

                Button("复制") {
                    logsModel.copyToPasteboard()
                }
                .disabled(logsModel.entries.isEmpty)

                Button("清空") {
                    logsModel.clear()
                }
                .disabled(logsModel.entries.isEmpty)

                Button("关闭") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
            .padding(16)

            Divider()

            if logsModel.entries.isEmpty {
                Text("执行配置校验或启动 sing-box 后，日志将显示在这里。")
                    .font(AppDashboardType.secondary)
                    .foregroundStyle(Color.appSecondaryText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 5) {
                            ForEach(logsModel.entries) { entry in
                                logRow(entry)
                                    .id(entry.id)
                            }
                        }
                        .padding(12)
                    }
                    .onChange(of: logsModel.entries.last?.id) { lastID in
                        if let lastID {
                            proxy.scrollTo(lastID, anchor: .bottom)
                        }
                    }
                }
            }
        }
        .frame(minWidth: 720, minHeight: 480)
        .background {
            LiquidGlassBackdrop()
        }
        .onAppear {
            logsModel.start()
        }
        .onDisappear {
            logsModel.stop()
        }
    }

    private func logRow(_ entry: SingBoxLogEntry) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(logsModel.formattedTimestamp(entry.timestamp))
                .foregroundStyle(Color.appTertiaryText)
            Text(entry.level.tag)
                .fontWeight(.semibold)
                .foregroundStyle(tagColor(for: entry.level))
                .frame(width: 40, alignment: .leading)
            Text(entry.message)
                .foregroundStyle(messageColor(for: entry.level))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.appMonospaced)
    }

    private func tagColor(for level: SingBoxLogLevel) -> Color {
        switch level {
        case .trace, .debug:
            return .appTertiaryText
        case .info:
            return .appPositive
        case .warn:
            return .appWarning
        case .error, .fatal:
            return .appNegative
        case .system:
            return .appAccent
        }
    }

    private func messageColor(for level: SingBoxLogLevel) -> Color {
        switch level {
        case .trace, .debug:
            return .appSecondaryText
        case .info, .system:
            return .appPrimaryText
        case .warn:
            return .appWarning
        case .error, .fatal:
            return .appNegative
        }
    }
}
