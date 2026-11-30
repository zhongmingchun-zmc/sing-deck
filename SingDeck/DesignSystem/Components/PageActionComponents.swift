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
                    isInteractive: true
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
    var accessibilityText: String?
    var onSelect: (() -> Void)?

    @State private var isHovering = false

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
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
            }

            cardContent
                .allowsHitTesting(false)

            if let trailing {
                trailing
                    .padding(.trailing, 16)
                    .padding(.bottom, 11)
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

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.appBody.weight(.semibold))
                    .foregroundStyle(Color.appPrimaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.86)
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

            HStack(spacing: 6) {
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
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(
            maxWidth: .infinity,
            minHeight: PageLayoutMetrics.cardHeight,
            maxHeight: PageLayoutMetrics.cardHeight,
            alignment: .leading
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
