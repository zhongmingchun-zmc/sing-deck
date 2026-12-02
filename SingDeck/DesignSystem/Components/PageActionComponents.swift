import AppKit
import SwiftUI

/// 配置、覆写等管理页共用的尺寸与网格规范。
enum PageLayoutMetrics {
    static let cardRadius: CGFloat = 18
    static let cardWidth: CGFloat = 198
    static let cardHeight: CGFloat = 72
    static let horizontalPadding: CGFloat = WorkspaceMetrics.horizontalPadding
    static let spacing: CGFloat = 12
    static let headerHeight: CGFloat = WorkspaceMetrics.headerHeight
}

enum PageCardGridLayout {
    static let minimumColumns = 2
    static let maximumColumns = 8

    static func columns(forWidth width: CGFloat) -> Int {
        guard width > 0 else { return minimumColumns }
        let fit = Int(
            floor(
                (width + PageLayoutMetrics.spacing)
                    / (PageLayoutMetrics.cardWidth + PageLayoutMetrics.spacing)
            )
        )
        return min(max(fit, minimumColumns), maximumColumns)
    }
}

/// 管理页右上角的圆形 Liquid Glass 操作按钮，支持内嵌加载动画。
struct PageGlassIconButton: View {
    let systemName: String
    var size: CGFloat = 36
    var help: String = ""
    var loadingHelp: String = "正在刷新…"
    var isActive: Bool = false
    var isLoading: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.appSecondaryText)
                .opacity(isLoading ? 0 : 1)
                .overlay {
                    if isLoading {
                        AppCircularLoader(
                            size: 16,
                            lineWidth: 2.3,
                            color: .appAccent
                        )
                        .transition(.opacity.combined(with: .scale(scale: 0.72)))
                    }
                }
                .animation(.easeInOut(duration: 0.16), value: isLoading)
                .frame(width: size, height: size)
                .appGlassSurface(
                    cornerRadius: size / 2,
                    tint: isActive ? Color.appAccent.opacity(0.13) : nil,
                    isInteractive: true,
                    usesGlass: true
                )
                .contentShape(Circle())
        }
        .buttonStyle(PageGlassIconButtonStyle())
        .frame(width: size, height: size)
        .help(isLoading ? loadingHelp : help)
        .accessibilityLabel(isLoading ? loadingHelp : help)
    }
}

struct PageGlassIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .opacity(configuration.isPressed ? 0.72 : 1)
            .animation(
                .easeOut(duration: 0.12),
                value: configuration.isPressed
            )
    }
}

/// 与圆形玻璃按钮保持同一尺寸和按压反馈的菜单入口。
struct PageGlassMenuButton<MenuContent: View>: View {
    let systemName: String
    var size: CGFloat = 36
    var help: String = ""
    private let menuContent: (@escaping () -> Void) -> MenuContent

    @State private var isPresented = false

    init(
        systemName: String,
        size: CGFloat = 36,
        help: String = "",
        @ViewBuilder menuContent: @escaping (_ dismiss: @escaping () -> Void) -> MenuContent
    ) {
        self.systemName = systemName
        self.size = size
        self.help = help
        self.menuContent = menuContent
    }

    var body: some View {
        PageGlassIconButton(
            systemName: systemName,
            size: size,
            help: help,
            isActive: isPresented
        ) {
            withAnimation(.easeOut(duration: 0.14)) {
                isPresented.toggle()
            }
        }
        .popover(
            isPresented: $isPresented,
            arrowEdge: .bottom
        ) {
            menuContent {
                isPresented = false
            }
        }
    }
}

/// 配置与代理节点共用的管理卡片视觉。
struct ManagedResourceCard: View {
    private enum CardLayout {
        static let horizontalInset: CGFloat = 16
        static let topInset: CGFloat = 12
        static let bottomInset: CGFloat = 11
    }

    let title: String
    let subtitle: String
    let isSelected: Bool
    var showsSelectionIndicator: Bool = true
    var subtitleColor: Color = .appTertiaryText
    var isWorking = false
    var isBusy = false
    var badge: AnyView?
    var footerAccessory: AnyView?
    var trailing: AnyView?
    var trailingReservedWidth: CGFloat = 72
    var trailingIsInteractive = false
    var accessibilityText: String?
    var onSelect: (() -> Void)?

    @State private var isHovering = false
    @State private var isTitleTruncated = false
    @State private var isPointerOverContent = false
    @State private var hoverLocation: CGPoint = .zero
    @State private var titleLayoutWidth: CGFloat = 0
    @State private var titleIntrinsicWidth: CGFloat = 0
    @StateObject private var hoverTooltipController = CardHoverTooltipController()

    var body: some View {
        cardSurface
            .onChange(of: showsHoverTooltip) { isVisible in
                if isVisible {
                    showHoverTooltip()
                } else {
                    hoverTooltipController.hide()
                }
            }
            .onChange(of: title) { _ in
                if showsHoverTooltip {
                    showHoverTooltip()
                }
            }
            .onDisappear {
                hoverTooltipController.hide()
            }
    }

    private var cardSurface: some View {
        ZStack(alignment: .bottomTrailing) {
            interactionLayer

            cardContent
                .allowsHitTesting(false)

            if let trailing {
                trailingHoverContent(trailing)
                    .padding(.trailing, CardLayout.horizontalInset)
                    .padding(.bottom, CardLayout.bottomInset)
            }
        }
        .frame(
            minWidth: PageLayoutMetrics.cardWidth,
            maxWidth: PageLayoutMetrics.cardWidth,
            minHeight: PageLayoutMetrics.cardHeight,
            maxHeight: PageLayoutMetrics.cardHeight,
            alignment: .leading
        )
        .appGlassSurface(
            cornerRadius: PageLayoutMetrics.cardRadius,
            tint: isHovering ? Color.primary.opacity(0.025) : nil,
            isInteractive: true
        )
        .overlay {
            RoundedRectangle(
                cornerRadius: PageLayoutMetrics.cardRadius,
                style: .continuous
            )
            .strokeBorder(
                isSelected
                    ? Color.appAccent.opacity(0.55)
                    : Color.clear,
                lineWidth: 1.5
            )
        }
        .contentShape(
            RoundedRectangle(
                cornerRadius: PageLayoutMetrics.cardRadius,
                style: .continuous
            )
        )
        .opacity(isBusy ? 0.72 : 1)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovering = hovering
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText ?? "\(title)，\(subtitle)")
    }

    private var interactionLayer: some View {
        Group {
            if let onSelect {
                Button {
                    guard !isBusy else { return }
                    onSelect()
                } label: {
                    RoundedRectangle(
                        cornerRadius: PageLayoutMetrics.cardRadius,
                        style: .continuous
                    )
                    .fill(Color.clear)
                    .contentShape(
                        RoundedRectangle(
                            cornerRadius: PageLayoutMetrics.cardRadius,
                            style: .continuous
                        )
                    )
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
            } else {
                Color.clear
                    .contentShape(
                        RoundedRectangle(
                            cornerRadius: PageLayoutMetrics.cardRadius,
                            style: .continuous
                        )
                    )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onContinuousHover(coordinateSpace: .local) { phase in
            switch phase {
            case .active(let location):
                if isTitleTruncated {
                    hoverLocation = location
                }
                isPointerOverContent = true
            case .ended:
                isPointerOverContent = false
            }
        }
    }

    @ViewBuilder
    private func trailingHoverContent(_ trailing: AnyView) -> some View {
        if trailingIsInteractive {
            trailing
                .onContinuousHover { phase in
                    if case .active = phase {
                        isPointerOverContent = false
                    }
                }
        } else {
            trailing
                .allowsHitTesting(false)
        }
    }

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            titleRow

            Spacer(minLength: 5)

            subtitleRow
        }
        .padding(.horizontal, CardLayout.horizontalInset)
        .padding(.top, CardLayout.topInset)
        .padding(.bottom, CardLayout.bottomInset)
        .frame(
            maxWidth: .infinity,
            minHeight: PageLayoutMetrics.cardHeight,
            maxHeight: PageLayoutMetrics.cardHeight,
            alignment: .leading
        )
    }

    private var titleRow: some View {
        HStack(spacing: 6) {
            titleText
                .layoutPriority(1)

            if let badge {
                badge
            }

            if isWorking {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.75)
            }

            Spacer(minLength: 4)

            if showsSelectionIndicator {
                Image(
                    systemName: isSelected
                        ? "checkmark.circle.fill"
                        : "circle"
                )
                .font(.system(size: 14))
                .foregroundStyle(
                    isSelected
                        ? Color.appAccent
                        : Color.primary.opacity(0.14)
                )
            }
        }
    }

    private var titleText: some View {
        Text(title)
            .font(.appBody.weight(.semibold))
            .foregroundStyle(Color.appPrimaryText)
            .lineLimit(1)
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: CardTitleLayoutWidthKey.self,
                        value: proxy.size.width
                    )
                }
            }
            .background(alignment: .leading) {
                Text(title)
                    .font(.appBody.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .hidden()
                    .background {
                        GeometryReader { proxy in
                            Color.clear.preference(
                                key: CardTitleIntrinsicWidthKey.self,
                                value: proxy.size.width
                            )
                        }
                    }
            }
            .onPreferenceChange(CardTitleLayoutWidthKey.self) { width in
                titleLayoutWidth = width
                updateTitleTruncation()
            }
            .onPreferenceChange(CardTitleIntrinsicWidthKey.self) { width in
                titleIntrinsicWidth = width
                updateTitleTruncation()
            }
    }

    private var subtitleRow: some View {
        HStack(alignment: .center, spacing: 6) {
            Text(subtitle)
                .font(.appMetadata)
                .foregroundStyle(subtitleColor)
                .lineLimit(1)
                .minimumScaleFactor(0.76)

            if let footerAccessory {
                footerAccessory
            }

            Spacer(minLength: trailingReservedWidth)
        }
    }

    private var showsHoverTooltip: Bool {
        isPointerOverContent && isTitleTruncated
    }

    private func showHoverTooltip() {
        hoverTooltipController.show(
            text: title,
            hoverLocation: hoverLocation,
            cardSize: CGSize(
                width: PageLayoutMetrics.cardWidth,
                height: PageLayoutMetrics.cardHeight
            )
        )
    }

    private func updateTitleTruncation() {
        guard titleLayoutWidth > 0, titleIntrinsicWidth > 0 else {
            return
        }

        let isTruncated = titleIntrinsicWidth > titleLayoutWidth + 0.5
        if isTitleTruncated != isTruncated {
            isTitleTruncated = isTruncated
        }
    }
}

private struct CardTitleLayoutWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct CardTitleIntrinsicWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

@MainActor
private final class CardHoverTooltipController: ObservableObject {
    private var panel: CardHoverTooltipPanel?

    func show(
        text: String,
        hoverLocation: CGPoint,
        cardSize: CGSize
    ) {
        let panel = panel ?? makePanel()
        let contentView = NSHostingView(
            rootView: CardHoverTooltipView(text: text)
        )
        panel.contentView = contentView
        contentView.layoutSubtreeIfNeeded()

        let size = contentView.fittingSize
        let mouseLocation = NSEvent.mouseLocation
        let cardFrame = NSRect(
            x: mouseLocation.x - hoverLocation.x,
            y: mouseLocation.y + hoverLocation.y - cardSize.height,
            width: cardSize.width,
            height: cardSize.height
        )
        let screenFrame = NSScreen.screens.first {
            NSMouseInRect(mouseLocation, $0.frame, false)
        }?.visibleFrame ?? NSScreen.main?.visibleFrame
        let gap: CGFloat = 8

        var origin = NSPoint(
            x: cardFrame.minX,
            y: cardFrame.minY - size.height - gap
        )

        if let screenFrame {
            if origin.x + size.width > screenFrame.maxX {
                origin.x = cardFrame.maxX - size.width
            }
            if origin.y < screenFrame.minY {
                origin.y = cardFrame.maxY + gap
            }
            origin.x = min(
                max(origin.x, screenFrame.minX + 4),
                screenFrame.maxX - size.width - 4
            )
            origin.y = min(
                max(origin.y, screenFrame.minY + 4),
                screenFrame.maxY - size.height - 4
            )
        }

        panel.setFrame(
            NSRect(origin: origin, size: size),
            display: true
        )
        panel.orderFrontRegardless()
    }

    func showFixedInWindow(
        text: String,
        anchor: PageHoverTooltipAnchor
    ) {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow,
              let windowContentView = window.contentView else {
            return
        }
        let panel = panel ?? makePanel()
        let contentView = NSHostingView(
            rootView: CardHoverTooltipView(text: text)
        )
        panel.contentView = contentView
        contentView.layoutSubtreeIfNeeded()

        let size = contentView.fittingSize
        let screenFrame = NSScreen.screens.first {
            NSMouseInRect(NSEvent.mouseLocation, $0.frame, false)
        }?.visibleFrame ?? NSScreen.main?.visibleFrame
        let contentFrame = window.convertToScreen(
            windowContentView.convert(windowContentView.bounds, to: nil)
        )

        var origin = NSPoint(
            x: contentFrame.maxX
                - anchor.trailingInsetFromContent
                - size.width,
            y: contentFrame.maxY
                - anchor.centerInsetFromContentTop
                - size.height / 2
        )

        if let screenFrame {
            origin.x = min(
                max(origin.x, screenFrame.minX + 4),
                screenFrame.maxX - size.width - 4
            )
            origin.y = min(
                max(origin.y, screenFrame.minY + 4),
                screenFrame.maxY - size.height - 4
            )
        }

        panel.setFrame(
            NSRect(origin: origin, size: size),
            display: true
        )
        panel.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
    }

    private func makePanel() -> CardHoverTooltipPanel {
        let panel = CardHoverTooltipPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [
            .canJoinAllSpaces,
            .transient,
            .ignoresCycle
        ]
        self.panel = panel
        return panel
    }
}

private final class CardHoverTooltipPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct CardHoverTooltipView: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.appMetadata.weight(.medium))
            .foregroundStyle(Color.appPrimaryText)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(.regularMaterial)
                    .overlay {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.appSeparator, lineWidth: 1)
                    }
                    .shadow(color: .black.opacity(0.14), radius: 5, y: 2)
            }
            .padding(8)
    }
}

struct PageHoverTooltipAnchor: Equatable {
    let trailingInsetFromContent: CGFloat
    let centerInsetFromContentTop: CGFloat
}

struct PageHoverTooltipModifier: ViewModifier {
    let text: String
    let fixedAnchor: PageHoverTooltipAnchor?

    @StateObject private var hoverTooltipController = CardHoverTooltipController()
    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .background {
                PageHoverTrackingView { hovering in
                    isHovering = hovering
                    if hovering {
                        showTooltip()
                    } else {
                        hoverTooltipController.hide()
                    }
                }
            }
            .onChange(of: fixedAnchor) { _ in
                if isHovering {
                    showTooltip()
                }
            }
            .onChange(of: text) { _ in
                if isHovering {
                    showTooltip()
                }
            }
            .onDisappear {
                isHovering = false
                hoverTooltipController.hide()
            }
    }

    private func showTooltip() {
        guard let fixedAnchor else {
            return
        }
        hoverTooltipController.showFixedInWindow(
            text: text,
            anchor: fixedAnchor
        )
    }
}

private struct PageHoverTrackingView: NSViewRepresentable {
    let onHover: (Bool) -> Void

    func makeNSView(context: Context) -> PageHoverTrackingNSView {
        let view = PageHoverTrackingNSView()
        view.onHover = onHover
        return view
    }

    func updateNSView(
        _ nsView: PageHoverTrackingNSView,
        context: Context
    ) {
        nsView.onHover = onHover
    }
}

private final class PageHoverTrackingNSView: NSView {
    var onHover: ((Bool) -> Void)?

    private var trackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [
                .mouseEnteredAndExited,
                .activeInActiveApp,
                .inVisibleRect
            ],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
        super.updateTrackingAreas()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func mouseEntered(with event: NSEvent) {
        onHover?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHover?(false)
    }

    deinit {
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
    }
}

extension View {
    func pageHoverTooltip(
        _ text: String,
        fixedAnchor: PageHoverTooltipAnchor? = nil
    ) -> some View {
        modifier(
            PageHoverTooltipModifier(
                text: text,
                fixedAnchor: fixedAnchor
            )
        )
    }
}

/// 管理页“添加”按钮展开的共享下拉面板。
struct PageAddMenuItem: Identifiable {
    let id = UUID()
    let title: String
    let systemImage: String
    let action: () -> Void
}

struct PageAddMenuPanel: View {
    let items: [PageAddMenuItem]

    var body: some View {
        VStack(spacing: 2) {
            ForEach(items) { item in
                Button(action: item.action) {
                    row(title: item.title, systemImage: item.systemImage)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
        .frame(width: 142)
        .appGlassSurface(cornerRadius: 14, isInteractive: false)
        .zIndex(2)
    }

    private func row(
        title: String,
        systemImage: String
    ) -> some View {
        HStack(spacing: 9) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.appSecondaryText)
                .frame(width: 16)

            Text(title)
                .font(.appSecondaryBody.weight(.medium))
                .foregroundStyle(Color.appPrimaryText)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .frame(height: 32)
        .contentShape(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
    }
}

/// 配置与覆写页共用的“从链接导入”表单。
struct PageLinkImportSheet: View {
    let title: String
    let linkLabel: String
    let linkPlaceholder: String
    let nameLabel: String
    let namePlaceholder: String
    let addButtonTitle: String
    let showsUserAgentField: Bool
    let defaultUserAgent: String
    let userAgentPresets: [String]
    let templateProvider: (() -> String?)?
    let onAdd: (URL, String?, String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @State private var name = ""
    @State private var userAgent: String
    @State private var templatePreview: JSONPreviewContent?

    init(
        title: String,
        linkLabel: String,
        linkPlaceholder: String,
        nameLabel: String,
        namePlaceholder: String,
        addButtonTitle: String,
        showsUserAgentField: Bool = false,
        defaultUserAgent: String = "",
        userAgentPresets: [String] = [],
        templateProvider: (() -> String?)? = nil,
        onAdd: @escaping (URL, String?, String?) -> Void
    ) {
        self.title = title
        self.linkLabel = linkLabel
        self.linkPlaceholder = linkPlaceholder
        self.nameLabel = nameLabel
        self.namePlaceholder = namePlaceholder
        self.addButtonTitle = addButtonTitle
        self.showsUserAgentField = showsUserAgentField
        self.defaultUserAgent = defaultUserAgent
        self.userAgentPresets = userAgentPresets
        self.templateProvider = templateProvider
        self.onAdd = onAdd
        _userAgent = State(initialValue: defaultUserAgent)
    }

    private var parsedURL: URL? {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            return nil
        }
        return url
    }

    private var trimmedUserAgent: String {
        userAgent.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isDefaultUserAgent: Bool {
        trimmedUserAgent.caseInsensitiveCompare(defaultUserAgent) == .orderedSame
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))

            VStack(alignment: .leading, spacing: 6) {
                Text(linkLabel)
                    .font(.appSecondaryBody)
                    .foregroundStyle(Color.appSecondaryText)

                TextField(linkPlaceholder, text: $link)
                    .textFieldStyle(.roundedBorder)
                    .font(.appBody)
            }

            if showsUserAgentField {
                VStack(alignment: .leading, spacing: 6) {
                    Text("User-Agent")
                        .font(.appSecondaryBody)
                        .foregroundStyle(Color.appSecondaryText)

                    HStack(spacing: 6) {
                        TextField(
                            defaultUserAgent.isEmpty
                                ? "User-Agent"
                                : defaultUserAgent,
                            text: $userAgent
                        )
                        .textFieldStyle(.roundedBorder)
                        .font(.appBody)

                        Menu {
                            ForEach(userAgentPresets, id: \.self) { preset in
                                Button(preset) {
                                    userAgent = preset
                                }
                            }
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .frame(width: 26, height: 24)
                                .contentShape(Rectangle())
                        }
                        .menuStyle(.borderlessButton)
                        .frame(width: 28)
                        .help("选择常用 User-Agent")
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(nameLabel)
                    .font(.appSecondaryBody)
                    .foregroundStyle(Color.appSecondaryText)

                TextField(namePlaceholder, text: $name)
                    .textFieldStyle(.roundedBorder)
                    .font(.appBody)
            }

            HStack {
                if let templateProvider, isDefaultUserAgent {
                    Button("查看配置模板") {
                        guard let text = templateProvider() else {
                            return
                        }
                        templatePreview = JSONPreviewContent(
                            title: "sing-box 配置模板",
                            subtitle: "由当前生效配置去除节点与代理组后生成；{{ALL_NODES}} 会在转换时展开为 Clash 订阅节点。",
                            jsonText: text,
                            badge: "Clash 转换模板"
                        )
                    }
                    .controlSize(.small)
                }

                Spacer()

                Button("取消") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(addButtonTitle) {
                    guard let parsedURL else { return }
                    let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    onAdd(
                        parsedURL,
                        trimmedName.isEmpty ? nil : trimmedName,
                        trimmedUserAgent.isEmpty ? nil : trimmedUserAgent
                    )
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(parsedURL == nil)
            }
        }
        .padding(20)
        .frame(width: 400)
        .sheet(item: $templatePreview) { content in
            JSONPreviewSheet(content: content)
        }
    }
}

/// 配置与覆写卡片共用的拖动排序代理。
struct PageReorderDropDelegate: DropDelegate {
    let targetID: UUID
    @Binding var draggedID: UUID?
    let onMove: (UUID, UUID) -> Void
    let onCommit: () -> Void

    func dropEntered(info: DropInfo) {
        guard let draggedID, draggedID != targetID else { return }
        withAnimation(.easeInOut(duration: 0.18)) {
            onMove(draggedID, targetID)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggedID = nil
        onCommit()
        return true
    }
}
