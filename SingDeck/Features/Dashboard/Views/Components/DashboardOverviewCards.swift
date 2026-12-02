import SwiftUI

/// Dashboard 网格共享尺寸：正方形卡与节点卡同宽。
enum DashboardCardMetrics {
    static let squareSide: CGFloat = PageLayoutMetrics.cardWidth
    static let gap: CGFloat = PageLayoutMetrics.spacing
}

/// Dashboard 统一玻璃卡片外壳。
struct DashboardCard<Content: View>: View {
    let padding: CGFloat
    let cornerRadius: CGFloat
    let tint: Color?
    let contentAlignment: Alignment
    private let content: Content

    init(
        padding: CGFloat = 16,
        cornerRadius: CGFloat = WorkspaceMetrics.cardCornerRadius,
        tint: Color? = nil,
        contentAlignment: Alignment = .topLeading,
        @ViewBuilder content: () -> Content
    ) {
        self.padding = padding
        self.cornerRadius = cornerRadius
        self.tint = tint
        self.contentAlignment = contentAlignment
        self.content = content()
    }

    var body: some View {
        LiquidGlassSurface(cornerRadius: cornerRadius, tint: tint) {
            content
                .padding(padding)
                .frame(
                    maxWidth: .infinity,
                    maxHeight: .infinity,
                    alignment: contentAlignment
                )
        }
    }
}

/// 上传、下载、内网 IP、配置、服务状态、内存共用的圆角正方形卡片。
struct DashboardSquareCard<Content: View>: View {
    let tint: Color?
    private let content: Content

    init(
        tint: Color? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.tint = tint
        self.content = content()
    }

    var body: some View {
        DashboardCard(padding: 16, tint: tint) {
            content
        }
        .frame(height: DashboardCardMetrics.squareSide)
    }
}

/// Prototype 风格的小号卡片标题。
struct DashboardSectionLabel: View {
    let title: String
    let systemImage: String
    var tint: Color = .appSecondaryText

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: systemImage)
                .font(.system(size: AppDashboardIcon.card, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 15)
            Text(title)
                .font(AppDashboardType.secondaryStrong)
                .foregroundStyle(tint)
                .lineLimit(1)
        }
    }
}

/// 第二行控制卡的左侧标题，和下方正文保持同一字号。
struct DashboardControlTitle: View {
    let title: String
    let systemImage: String

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: systemImage)
                .font(.system(size: AppDashboardIcon.control, weight: .semibold))
                .frame(width: 17)
            Text(title)
                .font(AppDashboardType.controlTitle)
                .lineLimit(1)
        }
        .foregroundStyle(Color.appPrimaryText)
    }
}

extension View {
    func dashboardPrimaryMetricStyle() -> some View {
        font(AppDashboardType.standardMetric)
            .tracking(-0.5)
            .foregroundStyle(Color.appPrimaryText)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.85)
    }
}

/// 顶部核心状态卡。
struct ConnectionOverviewCard: View {
    @ObservedObject var viewModel: DashboardViewModel

    var body: some View {
        DashboardCard(
            padding: 16,
            tint: Color.appAccent.opacity(0.045)
        ) {
            VStack(alignment: .leading, spacing: 0) {
                statusLine

                HStack(spacing: 14) {
                    powerTile

                    VStack(alignment: .leading, spacing: 4) {
                        AppCrossfadeText(
                            text: primaryIdentity,
                            font: AppDashboardType.standardMetric,
                            color: .appPrimaryText,
                            truncationMode: .middle
                        )
                        .tracking(-0.35)

                        Text(viewModel.binaryVersionDisplay)
                            .font(AppDashboardType.secondary)
                            .foregroundStyle(Color.appSecondaryText)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    actionButton
                }
                .padding(.top, 8)

                Spacer(minLength: 4)

                statusFoot
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(alignment: .topTrailing) {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color.appAccent.opacity(0.13), .clear],
                            center: .center,
                            startRadius: 0,
                            endRadius: 170
                        )
                    )
                    .frame(width: 340, height: 340)
                    .offset(x: 82, y: -128)
                    .allowsHitTesting(false)
            }
        }
    }

    private var statusLine: some View {
        HStack(spacing: 10) {
            DashboardSectionLabel(title: "状态", systemImage: "power")

            HStack(spacing: 6) {
                if viewModel.statusProcessState.isRunning
                    || viewModel.statusProcessState.isTransitioning {
                    Circle()
                        .fill(statusIndicatorColor)
                        .frame(width: 6, height: 6)
                }
                AppCrossfadeText(
                    text: viewModel.statusLabel,
                    font: AppDashboardType.secondary,
                    color: statusIndicatorColor
                )
            }

            Spacer(minLength: 0)
        }
        .frame(height: 24, alignment: .center)
        .animation(.easeInOut(duration: 0.28), value: viewModel.statusProcessState)
    }

    private var powerTile: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 17, style: .continuous)
                .fill(Color.appSurface.opacity(0.58))
                .overlay(
                    RoundedRectangle(cornerRadius: 17, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.62), lineWidth: 1)
                )

            Image("SFMAppIcon")
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: 40, height: 40)
                .shadow(
                    color: Color.black.opacity(0.1),
                    radius: 4,
                    y: 2
                )
                .opacity(
                    viewModel.statusProcessState.isRunning
                        ? 1
                        : 0.78
                )
                .accessibilityHidden(true)
        }
        .frame(width: 56, height: 56)
        .animation(.easeInOut(duration: 0.28), value: viewModel.processState)
    }

    private var actionButton: some View {
        Button {
            if viewModel.processState.isRunning && viewModel.isBootstrapMode {
                viewModel.applyRuntimeConfiguration()
            } else if viewModel.processState.isRunning {
                viewModel.stopCore()
            } else if viewModel.canStart {
                viewModel.startCore()
            }
        } label: {
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: launchGradient,
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .shadow(
                        color: Color.appAccent.opacity(0.42),
                        radius: 14,
                        y: 7
                    )
                    .opacity(showsStopAppearance ? 0 : 1)

                Circle()
                    .fill(
                        LinearGradient(
                            colors: stopGradient,
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .shadow(
                        color: Color.black.opacity(0.42),
                        radius: 14,
                        y: 7
                    )
                    .opacity(showsStopAppearance ? 1 : 0)

                if viewModel.processState.isTransitioning {
                    AppCircularLoader(
                        size: 23,
                        lineWidth: 3,
                        color: .white
                    )
                } else if showsStopAppearance {
                    Image(systemName: viewModel.canStop ? "stop.fill" : "play.fill")
                        .font(.system(size: AppDashboardIcon.action, weight: .bold))
                        .foregroundStyle(.white)
                        .transition(.scale(scale: 0.72).combined(with: .opacity))
                } else {
                    Image(systemName: "play.fill")
                        .font(.system(size: AppDashboardIcon.action, weight: .bold))
                        .foregroundStyle(.white)
                        .offset(x: 2)
                        .transition(.scale(scale: 0.72).combined(with: .opacity))
                }
            }
            .frame(width: 62, height: 62)
            .contentShape(Circle())
            .animation(
                .easeInOut(duration: 0.22),
                value: showsStopAppearance
            )
        }
        .buttonStyle(.plain)
        .disabled(viewModel.primaryActionDisabled)
        .opacity(viewModel.primaryActionOpacity)
        .help(actionHelpText)
        .accessibilityLabel(actionAccessibilityLabel)
    }

    private var statusFoot: some View {
        VStack(spacing: 0) {
            Divider()
                .opacity(0.42)

            HStack(alignment: .bottom, spacing: 32) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("运行时长")
                        .font(AppDashboardType.metadata)
                        .foregroundStyle(Color.appTertiaryText)
                    uptimeValue
                        .font(AppDashboardType.body.weight(.semibold))
                        .foregroundStyle(Color.appPrimaryText)
                        .monospacedDigit()
                        .lineLimit(1)
                        .animation(
                            .easeInOut(duration: 0.28),
                            value: viewModel.coreStartedAt == nil
                        )
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("主策略组")
                        .font(AppDashboardType.metadata)
                        .foregroundStyle(Color.appTertiaryText)
                    AppCrossfadeText(
                        text: groupDisplayText,
                        font: AppDashboardType.body.weight(.semibold),
                        color: .appPrimaryText,
                        truncationMode: .middle
                    )
                }

                Spacer(minLength: 8)

                AppCrossfadeText(
                    text: modeHint,
                    font: AppDashboardType.metadata,
                    color: .appTertiaryText
                )
            }
            .padding(.top, 10)
        }
    }

    @ViewBuilder
    private var uptimeValue: some View {
        if let startedAt = viewModel.coreStartedAt {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(ConnectionOverviewCard.uptimeText(from: startedAt, to: context.date))
            }
            .transition(.opacity)
        } else {
            Text("—")
                .transition(.opacity)
        }
    }

    private var primaryIdentity: String {
        switch viewModel.statusProcessState {
        case .running:
            return viewModel.hasProxySelection
                ? viewModel.currentNodeName
                : "sing-box 运行中"
        case .starting:
            return "正在启动 sing-box"
        case .stopping:
            return "正在停止 sing-box"
        case .failed:
            return "sing-box 启动失败"
        case .unexpectedExit:
            return "sing-box 异常退出"
        case .stopped:
            return "sing-box 未运行"
        }
    }

    private var modeHint: String {
        guard viewModel.statusProcessState.isRunning else {
            return "未配置"
        }
        guard viewModel.apiStatus.isConnected else {
            return "读取中…"
        }
        return viewModel.currentModeDisplay
    }

    private var groupDisplayText: String {
        if let name = viewModel.currentGroupName {
            return name
        }
        return viewModel.processState.isRunning ? "读取中…" : "—"
    }

    private var showsStopAppearance: Bool {
        viewModel.statusProcessState.isRunning
            || viewModel.statusProcessState == .stopping
    }

    private var launchGradient: [Color] {
        [
            Color(red: 0.16, green: 0.55, blue: 1.0),
            Color.appAccent
        ]
    }

    private var stopGradient: [Color] {
        [
            Color(red: 0.19, green: 0.20, blue: 0.23),
            Color(red: 0.08, green: 0.09, blue: 0.11)
        ]
    }

    private var statusIndicatorColor: Color {
        switch viewModel.statusProcessState {
        case .running:
            return .appPositive
        case .starting, .stopping:
            return .appWarning
        case .failed, .unexpectedExit:
            return .appNegative
        case .stopped:
            return .appSecondaryText
        }
    }

    private var actionHelpText: String {
        if viewModel.isApplyingRuntimeConfiguration {
            return "正在使用当前运行时配置启动内核"
        }
        switch viewModel.statusProcessState {
        case .starting:
            return "sing-box 内核启动中"
        case .stopping:
            return "sing-box 内核停止中"
        case .running:
            return "停止 sing-box 内核"
        default:
            if viewModel.isBootstrapMode {
                return viewModel.canApplyRuntimeConfiguration
                    ? "使用当前运行时配置启动内核"
                    : "请先在配置页导入并选择配置"
            }
            return "启动 sing-box 内核"
        }
    }

    private var actionAccessibilityLabel: String {
        if viewModel.isApplyingRuntimeConfiguration {
            return "正在使用当前运行时配置启动内核"
        }
        switch viewModel.statusProcessState {
        case .starting:
            return "内核启动中"
        case .stopping:
            return "内核停止中"
        case .running:
            return "停止内核"
        default:
            if viewModel.isBootstrapMode {
                return viewModel.canApplyRuntimeConfiguration
                    ? "使用当前运行时配置启动内核"
                    : "请先在配置页导入并选择配置"
            }
            return "启动内核"
        }
    }

    static func uptimeText(from start: Date, to end: Date) -> String {
        let totalSeconds = max(0, Int(end.timeIntervalSince(start)))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60

        if hours > 0 {
            return String(format: "%02d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }
}

/// 单个方向的实时流量卡。
struct DashboardTrafficCard: View {
    enum Direction {
        case upload
        case download

        var title: String {
            self == .upload ? "上传" : "下载"
        }

        var systemImage: String {
            self == .upload ? "arrow.up" : "arrow.down"
        }
    }

    let direction: Direction
    let rateText: String
    let peakText: String
    let totalText: String

    var body: some View {
        DashboardSquareCard(tint: tint) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    DashboardSectionLabel(
                        title: direction.title,
                        systemImage: direction.systemImage
                    )

                    Spacer(minLength: 6)

                    Text("峰值 \(peakText)")
                        .font(AppDashboardType.metadata)
                        .foregroundStyle(Color.appTertiaryText)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.9)
                }
                .frame(height: 24, alignment: .center)

                Spacer(minLength: 8)

                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(rateComponents.value)
                        .font(AppDashboardType.heroMetric)
                        .tracking(-1.5)
                        .foregroundStyle(Color.appPrimaryText)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)

                    Text(rateComponents.unit)
                        .font(AppDashboardType.secondary)
                        .foregroundStyle(Color.appSecondaryText)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Text("累计 \(totalText)")
                    .font(AppDashboardType.metadata)
                    .foregroundStyle(Color.appTertiaryText)
                    .monospacedDigit()
                    .lineLimit(1)
            }
        }
    }

    private var rateComponents: (value: String, unit: String) {
        let components = rateText.split(separator: " ", maxSplits: 1).map(String.init)
        guard components.count == 2 else {
            return (rateText, "")
        }
        return (components[0], components[1])
    }

    private var tint: Color {
        switch direction {
        case .upload:
            return Color.appInfo.opacity(0.035)
        case .download:
            return Color.appPositive.opacity(0.03)
        }
    }
}

/// 出站模式分段控制卡。
struct DashboardModeControlCard: View {
    @ObservedObject var viewModel: DashboardViewModel

    var body: some View {
        DashboardCard(
            padding: 16,
            contentAlignment: .center
        ) {
            HStack(spacing: 14) {
                DashboardControlTitle(
                    title: "出站模式",
                    systemImage: "arrow.triangle.branch"
                )

                Spacer(minLength: 8)

                DashboardModeSegmentedControl(
                    modes: viewModel.supportedModes,
                    selection: viewModel.displayedModeRawValue,
                    isEmphasized: viewModel.canChangeMode,
                    onSelect: viewModel.updateMode
                )
                .frame(minWidth: 250, maxWidth: 330)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

/// 固定分段宽度的出站模式选择器。
private struct DashboardModeSegmentedControl: View {
    let modes: [ClashModeOption]
    let selection: String?
    /// 仅控制强调色：内核未运行时淡化，但仍可点击并保存偏好。
    let isEmphasized: Bool
    let onSelect: (String) -> Void

    @State private var visualSelection: String?

    private var animation: Animation {
        .easeInOut(duration: 0.26)
    }

    init(
        modes: [ClashModeOption],
        selection: String?,
        isEmphasized: Bool,
        onSelect: @escaping (String) -> Void
    ) {
        self.modes = modes
        self.selection = selection
        self.isEmphasized = isEmphasized
        self.onSelect = onSelect
        _visualSelection = State(initialValue: selection)
    }

    var body: some View {
        GeometryReader { geometry in
            let count = max(modes.count, 1)
            let segmentWidth = max(geometry.size.width - 8, 0) / CGFloat(count)
            let selectedIndex = index(of: visualSelection)

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color.primary.opacity(0.075),
                                Color.primary.opacity(0.045)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay(
                        RoundedRectangle(
                            cornerRadius: 14,
                            style: .continuous
                        )
                        .strokeBorder(
                            Color.primary.opacity(0.06),
                            lineWidth: 1
                        )
                    )
                    .allowsHitTesting(false)

                if let selectedIndex {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(selectedSegmentFill)
                        .shadow(
                            color: selectedSegmentShadow,
                            radius: 5,
                            y: 2
                        )
                        .frame(
                            width: max(segmentWidth - 4, 0),
                            height: 32
                        )
                        .offset(
                            x: 6 + CGFloat(selectedIndex) * segmentWidth,
                            y: 4
                        )
                        .allowsHitTesting(false)
                        .animation(
                            .easeInOut(duration: 0.22),
                            value: isEmphasized
                        )
                }

                HStack(spacing: 0) {
                    ForEach(modes) { mode in
                        modeButton(
                            mode,
                            width: segmentWidth,
                            isSelected: matches(visualSelection, mode.rawValue)
                        )
                    }
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 4)
            }
        }
        .frame(maxWidth: 540)
        .frame(height: 40)
        .onChange(of: selection) { newValue in
            guard !matches(visualSelection, newValue) else { return }
            if visualSelection == nil {
                visualSelection = newValue
            } else {
                withAnimation(animation) {
                    visualSelection = newValue
                }
            }
        }
    }

    private func modeButton(
        _ mode: ClashModeOption,
        width: CGFloat,
        isSelected: Bool
    ) -> some View {
        Button {
            withAnimation(animation) {
                visualSelection = mode.rawValue
            }
            onSelect(mode.rawValue)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: mode.systemImage)
                    .font(.system(size: AppDashboardIcon.inline, weight: .medium))
                Text(mode.title)
                    .font(
                        AppDashboardType.body.weight(
                            isSelected ? .semibold : .regular
                        )
                    )
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
            }
            .foregroundStyle(
                modeButtonColor(isSelected: isSelected)
            )
            .frame(width: width, height: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(mode.title)
    }

    private func index(of rawValue: String?) -> Int? {
        guard let rawValue else { return nil }
        return modes.firstIndex {
            $0.rawValue.caseInsensitiveCompare(rawValue) == .orderedSame
        }
    }

    private var selectedSegmentFill: LinearGradient {
        let colors: [Color]
        if isEmphasized {
            colors = [
                Color.appNegative,
                Color.appNegative.opacity(0.88)
            ]
        } else {
            colors = [
                Color.appNegative.opacity(0.22),
                Color.appNegative.opacity(0.14)
            ]
        }
        return LinearGradient(
            colors: colors,
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private var selectedSegmentShadow: Color {
        Color.appNegative.opacity(isEmphasized ? 0.24 : 0.06)
    }

    private func modeButtonColor(isSelected: Bool) -> Color {
        guard isSelected else { return .appSecondaryText }
        return isEmphasized
            ? .white
            : Color.appNegative.opacity(0.9)
    }

    private func matches(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs, let rhs else { return false }
        return lhs.caseInsensitiveCompare(rhs) == .orderedSame
    }
}

/// 系统代理快捷开关。
struct DashboardSystemProxyControlCard: View {
    @ObservedObject var viewModel: DashboardViewModel

    var body: some View {
        DashboardCard(
            padding: 16,
            contentAlignment: .topLeading
        ) {
            HStack(spacing: 12) {
                DashboardControlTitle(
                    title: "系统代理",
                    systemImage: "globe"
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 24, alignment: .center)

                if viewModel.systemProxyIsBusy {
                    ProgressView()
                        .controlSize(.mini)
                }

                Toggle(
                    "系统代理",
                    isOn: Binding(
                        get: { viewModel.systemProxyToggleValue },
                        set: { viewModel.setSystemProxyEnabled($0) }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.regular)
                .disabled(!viewModel.canToggleSystemProxy)
                .opacity(viewModel.isCoreRunning ? 1 : 0.55)
                .animation(
                    .easeInOut(duration: 0.2),
                    value: viewModel.isCoreRunning
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
        .help(systemProxyHelp)
    }

    private var systemProxyHelp: String {
        if let error = viewModel.systemProxyError {
            return error
        }
        if viewModel.isBootstrapMode {
            return viewModel.systemProxyStatusText
        }
        if !viewModel.isCoreRunning {
            return "内核停止时仅保存偏好，启动后自动应用 · \(viewModel.systemProxyEndpointText)"
        }
        return viewModel.systemProxyEndpointText
    }
}

/// TUN 偏好开关：仅做 View 逻辑与持久化，暂未接入 TUN 后端。
struct DashboardTunControlCard: View {
    @ObservedObject var viewModel: DashboardViewModel

    var body: some View {
        DashboardCard(
            padding: 16,
            contentAlignment: .topLeading
        ) {
            HStack(spacing: 12) {
                DashboardControlTitle(
                    title: "虚拟网卡",
                    systemImage: "display"
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 24, alignment: .center)

                Toggle(
                    "虚拟网卡",
                    isOn: Binding(
                        get: { viewModel.tunPreferenceEnabled },
                        set: { viewModel.setTunEnabled($0) }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.regular)
                .opacity(viewModel.isCoreRunning ? 1 : 0.55)
                .animation(
                    .easeInOut(duration: 0.2),
                    value: viewModel.isCoreRunning
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
        .help(viewModel.tunStateDetail)
    }
}
