import SwiftUI

/// 主窗口侧边栏导航。
struct SidebarView: View {
    @Binding var selection: AppSection?
    @EnvironmentObject private var appState: AppState

    @State private var rowFrames: [AppSection: CGRect] = [:]
    @State private var highlightFrame: CGRect = .zero

    private let selectionAnimation = Animation.spring(
        response: 0.32,
        dampingFraction: 0.84
    )

    var body: some View {
        VStack(spacing: 0) {
            SidebarBrandHeader()

            ScrollView {
                ZStack(alignment: .topLeading) {
                    selectionHighlight

                    VStack(alignment: .leading, spacing: 18) {
                        SidebarNavigationSection(
                            title: "工作区",
                            sections: [.dashboard, .proxies, .connections],
                            selection: selection
                        ) { section in
                            select(section)
                        }

                        SidebarNavigationSection(
                            title: "配置管理",
                            sections: [.profiles, .overrides],
                            selection: selection
                        ) { section in
                            select(section)
                        }

                        SidebarNavigationSection(
                            title: "系统",
                            sections: [.settings],
                            selection: selection
                        ) { section in
                            select(section)
                        }
                    }
                    .coordinateSpace(name: SidebarNavigationCoordinateSpace.name)
                    .onPreferenceChange(SidebarRowFramePreferenceKey.self) {
                        rowFrames = $0
                        guard let selection,
                              let frame = $0[selection] else {
                            return
                        }

                        if highlightFrame == .zero {
                            highlightFrame = frame
                        } else if frame != highlightFrame {
                            withAnimation(.easeOut(duration: 0.12)) {
                                highlightFrame = frame
                            }
                        }
                    }
                    .onChange(of: selection) { newSelection in
                        guard let newSelection,
                              let frame = rowFrames[newSelection] else {
                            return
                        }
                        withAnimation(selectionAnimation) {
                            highlightFrame = frame
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, SidebarNavigationLayout.contentTopPadding)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.hidden)
        }
        .background(Color.appSidebarBackground)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SidebarCoreStatusView(viewModel: appState.dashboardViewModel) {
                select(.dashboard)
            }
        }
        .navigationTitle("")
    }

    private func select(_ section: AppSection) {
        selection = section
    }

    @ViewBuilder
    private var selectionHighlight: some View {
        if highlightFrame != .zero {
            SidebarSelectionHighlight(frame: highlightFrame)
                .allowsHitTesting(false)
        }
    }
}

private struct SidebarBrandHeader: View {
    var body: some View {
        Text("SingDeck")
            .font(.appWorkspaceTitle)
            .tracking(-0.2)
            .foregroundStyle(Color.appPrimaryText)
            .frame(height: SidebarNavigationLayout.brandHeight, alignment: .leading)
            .padding(.horizontal, 19)
            .padding(.top, SidebarNavigationLayout.brandTopPadding)
            .padding(.bottom, SidebarNavigationLayout.brandBottomPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct SidebarSelectionHighlight: View, Animatable {
    var frame: CGRect

    var animatableData: CGFloat {
        get { frame.minY }
        set { frame.origin.y = newValue }
    }

    var body: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(Color.appAccent)
            .frame(width: frame.width, height: frame.height)
            .offset(x: frame.minX, y: frame.minY)
            .allowsHitTesting(false)
    }
}

private struct SidebarNavigationSection: View {
    let title: String
    let sections: [AppSection]
    let selection: AppSection?
    let onSelect: (AppSection) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.appTertiaryText)
                .padding(.horizontal, 9)
                .padding(.bottom, 2)

            ForEach(sections) { section in
                SidebarNavigationRow(
                    section: section,
                    isSelected: selection == section
                ) {
                    guard selection != section else { return }
                    onSelect(section)
                }
            }
        }
    }
}

private struct SidebarNavigationRow: View {
    let section: AppSection
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: section.symbolName)
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 18)

                Text(section.title)
                    .font(.appBody.weight(isSelected ? .semibold : .regular))

                Spacer(minLength: 0)
            }
            .foregroundStyle(isSelected ? Color.white : Color.appPrimaryText)
            .animation(.easeInOut(duration: 0.28), value: isSelected)
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background {
                if isHovering && !isSelected {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.appHover)
                }
            }
            .contentShape(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .background {
            GeometryReader { proxy in
                Color.clear.preference(
                    key: SidebarRowFramePreferenceKey.self,
                    value: [
                        section: proxy.frame(
                            in: .named(SidebarNavigationCoordinateSpace.name)
                        )
                    ]
                )
            }
        }
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovering = hovering
            }
        }
        .help(section.subtitle)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(section.title)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

private enum SidebarNavigationCoordinateSpace {
    static let name = "sidebar-navigation"
}

private enum SidebarNavigationLayout {
    static let brandHeight: CGFloat = 30
    /// 侧栏与详情栏的安全区起点略有差异，补偿后使两处标题共用同一水平基线。
    static let brandTopPadding: CGFloat =
        WorkspaceMetrics.headerHeight / 2 - brandHeight / 2 - 2
    static let brandBottomPadding: CGFloat = 10
    /// 与工作区 88pt 标题区对齐：分区标题及行间距约 18pt。
    static let topPadding: CGFloat =
        WorkspaceMetrics.headerHeight - 18
    static let contentTopPadding: CGFloat =
        topPadding - brandHeight - brandTopPadding - brandBottomPadding
}

private struct SidebarRowFramePreferenceKey: PreferenceKey {
    static var defaultValue: [AppSection: CGRect] = [:]

    static func reduce(
        value: inout [AppSection: CGRect],
        nextValue: () -> [AppSection: CGRect]
    ) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

private struct SidebarCoreStatusView: View {
    @ObservedObject var viewModel: DashboardViewModel
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            cardContent
                .appGlassSurface(
                    cornerRadius: AppRadius.container,
                    isInteractive: true
                )
        }
        .buttonStyle(.plain)
        .padding(.horizontal, AppSpacing.sm)
        .padding(.bottom, WorkspaceMetrics.contentBottomPadding)
        .help("打开仪表盘查看 sing-box 内核详情")
        .accessibilityLabel(
            "sing-box，\(viewModel.statusLabel)，上传 \(viewModel.uploadRateText)，下载 \(viewModel.downloadRateText)"
        )
    }

    private var cardContent: some View {
        HStack(spacing: AppSpacing.sm) {
            coreStatusIcon

            HStack(spacing: 12) {
                rateColumn(
                    systemImage: "arrow.up",
                    text: viewModel.uploadRateText
                )
                rateColumn(
                    systemImage: "arrow.down",
                    text: viewModel.downloadRateText
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(Color.appTertiaryText)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    private var coreStatusIcon: some View {
        RoundedRectangle(
            cornerRadius: 11,
            style: .continuous
        )
        .fill(Color.appSurface.opacity(0.58))
        .overlay(
            RoundedRectangle(
                cornerRadius: 11,
                style: .continuous
            )
            .strokeBorder(Color.white.opacity(0.62), lineWidth: 1)
        )
        .overlay {
            Image("SFMAppIcon")
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: 26, height: 26)
                .saturation(0)
                .opacity(viewModel.processState.isRunning ? 1 : 0.45)
        }
        .frame(width: 34, height: 34)
        .animation(
            .easeInOut(duration: 0.28),
            value: viewModel.processState
        )
    }

    private func rateColumn(
        systemImage: String,
        text: String
    ) -> some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(
                    systemImage == "arrow.up"
                        ? Color.appInfo
                        : Color.appPositive
                )
                .frame(width: 10)

            Text(text)
                .font(.appSecondaryBody.weight(.medium))
                .foregroundStyle(Color.appPrimaryText)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.82)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

}

struct SidebarView_Previews: PreviewProvider {
    static var previews: some View {
        SidebarView(selection: .constant(.dashboard))
            .environmentObject(AppState())
            .frame(width: 224, height: 480)
    }
}
