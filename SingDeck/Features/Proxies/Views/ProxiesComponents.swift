import SwiftUI

enum ProxyCatalogTab: String, CaseIterable, Identifiable {
    case global
    case all
    case groups
    case nodes

    var id: String { rawValue }

    var title: String {
        switch self {
        case .global:
            return "GLOBAL"
        case .all:
            return "全部"
        case .groups:
            return "策略组"
        case .nodes:
            return "节点组"
        }
    }

    var systemImage: String {
        switch self {
        case .global:
            return "globe"
        case .all:
            return "square.grid.2x2"
        case .groups:
            return "square.stack.3d.up"
        case .nodes:
            return "point.3.connected.trianglepath.dotted"
        }
    }
}

enum ProxyGroupSortMode: String, CaseIterable, Identifiable {
    case standard
    case name
    case latency

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard:
            return "配置顺序"
        case .name:
            return "按名称"
        case .latency:
            return "按延迟"
        }
    }
}

extension ProxyNode {
    var supportsManualSelection: Bool {
        isGroup && type.caseInsensitiveCompare("Selector") == .orderedSame
    }

    var isSelectorGroup: Bool {
        isGroup && type.caseInsensitiveCompare("Selector") == .orderedSame
    }

    var isURLTestGroup: Bool {
        isGroup && type.caseInsensitiveCompare("URLTest") == .orderedSame
    }
}

enum ProxyPageStyle {
    static let cardRadius: CGFloat = PageLayoutMetrics.cardRadius
    static let cardHeight: CGFloat = PageLayoutMetrics.cardHeight
    static let tileSize: CGFloat = 38
    static let tileRadius: CGFloat = 11
    static let spacing: CGFloat = 12
    static let horizontalPadding: CGFloat = WorkspaceMetrics.horizontalPadding
    static let groupHorizontalPadding: CGFloat = 12

    static func latencyColor(for milliseconds: Int) -> Color {
        if milliseconds >= 400 {
            return .appNegative
        }
        if milliseconds >= 250 {
            return .appWarning
        }
        return .appPositive
    }
}

/// 从策略组或节点名称中拆出前置 emoji、显示标题和卡片首字。
struct ProxyDisplayName {
    struct Parsed {
        let emoji: String?
        let title: String
        let glyph: String
    }

    static func parse(_ raw: String) -> Parsed {
        var emoji = ""
        var title = ""
        var isLeading = true

        for character in raw {
            if isLeading {
                if character.isProxyDisplayEmoji {
                    emoji.append(character)
                    continue
                }
                if character.isWhitespace {
                    continue
                }
                isLeading = false
            }
            title.append(character)
        }

        if title.isEmpty {
            title = raw
        }

        var glyph = "•"
        if let first = title.first(where: {
            !$0.isWhitespace && !$0.isProxyDisplayEmoji
        }) {
            glyph = String(first).uppercased()
        }

        return Parsed(
            emoji: emoji.isEmpty ? nil : emoji,
            title: title,
            glyph: glyph
        )
    }

    static func glyph(for raw: String) -> String {
        parse(raw).glyph
    }
}

private extension Character {
    var isProxyDisplayEmoji: Bool {
        guard let first = unicodeScalars.first else { return false }
        if first.properties.isEmojiPresentation { return true }
        if unicodeScalars.contains(where: { $0.value == 0xFE0F }) { return true }
        if first.properties.isEmoji && first.value > 0x203C { return true }
        return false
    }
}

struct ProxyCatalogTabBar: View {
    @Binding var selection: ProxyCatalogTab
    let items: [ProxyCatalogTab]
    let counts: [ProxyCatalogTab: Int]

    var body: some View {
        AppGlassTabBar(
            items: items,
            selection: $selection,
            title: { $0.title },
            systemImage: { $0.systemImage },
            count: { counts[$0, default: 0] },
            helpText: { "查看\($0.title)" }
        )
    }
}

struct ProxyGroupCard: View {
    @ObservedObject var viewModel: ProxiesViewModel
    let group: ProxyNode
    let isExpanded: Bool
    var onToggle: () -> Void

    @State private var isHovering = false

    private var liveGroup: ProxyNode {
        viewModel.group(named: group.name) ?? group
    }

    private var parsedName: ProxyDisplayName.Parsed {
        ProxyDisplayName.parse(liveGroup.name)
    }

    private var selectedName: String? {
        viewModel.selectedName(in: liveGroup)
    }

    private var selectedNameParsed: ProxyDisplayName.Parsed? {
        selectedName.map { ProxyDisplayName.parse($0) }
    }

    private var members: [ProxyNode] {
        viewModel.members(of: liveGroup)
    }

    private var canExpand: Bool {
        !members.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

            if isExpanded && canExpand {
                nodeGrid
                    .padding(.top, 10)
            }
        }
        .padding(.horizontal, ProxyPageStyle.groupHorizontalPadding)
        .padding(.vertical, 10)
        .appGlassSurface(
            cornerRadius: ProxyPageStyle.cardRadius,
            tint: glassTint,
            isInteractive: true
        )
        .contentShape(
            RoundedRectangle(
                cornerRadius: ProxyPageStyle.cardRadius,
                style: .continuous
            )
        )
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovering = hovering
            }
        }
        .contextMenu {
            Button {
                viewModel.testGroup(liveGroup)
            } label: {
                Label("测速组内全部节点", systemImage: "speedometer")
            }
            .disabled(!viewModel.canTestGroup(liveGroup))

            Button {
                viewModel.refresh()
            } label: {
                Label("刷新代理组", systemImage: "arrow.clockwise")
            }
            .disabled(!viewModel.isConnected || viewModel.isRefreshing)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            "\(parsedName.title)，\(liveGroup.type)，当前 \(selectedName ?? "未选择")"
        )
    }

    private var glassTint: Color? {
        if isHovering {
            return Color.appAccent.opacity(0.065)
        }
        if isExpanded {
            return Color.appAccent.opacity(0.03)
        }
        return nil
    }

    private var header: some View {
        HStack(spacing: 11) {
            expandableHeader
            trailingControl
        }
        .frame(height: ProxyPageStyle.cardHeight - 20)
    }

    @ViewBuilder
    private var expandableHeader: some View {
        if canExpand {
            Button(action: onToggle) {
                headerContent
            }
            .buttonStyle(.plain)
            .help(isExpanded ? "收起节点" : "展开节点")
        } else {
            headerContent
        }
    }

    private var headerContent: some View {
        HStack(spacing: 11) {
            glyphTile

            VStack(alignment: .leading, spacing: 3) {
                titleLine
                subtitleLine
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
    }

    private var glyphTile: some View {
        Text(parsedName.glyph)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(Color.appSecondaryText)
            .frame(width: ProxyPageStyle.tileSize, height: ProxyPageStyle.tileSize)
            .appGlassSurface(
                cornerRadius: ProxyPageStyle.tileRadius,
                isInteractive: false
            )
    }

    private var titleLine: some View {
        HStack(spacing: 7) {
            if let emoji = parsedName.emoji {
                Text(emoji)
                    .font(.system(size: 14))
            }

            Text(parsedName.title)
                .font(.appBody.weight(.semibold))
                .foregroundStyle(Color.appPrimaryText)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private var subtitleLine: some View {
        HStack(spacing: 6) {
            if let emoji = selectedNameParsed?.emoji {
                Text(emoji)
                    .font(.system(size: 10))
            }

            Text(selectedNameParsed?.title ?? "未选择")
                .font(.appSecondaryBody)
                .foregroundStyle(Color.appSecondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    @ViewBuilder
    private var trailingControl: some View {
        if canExpand {
            if isExpanded {
                HStack(spacing: 4) {
                    groupTestControl
                    controlButton("chevron.up", help: "收起", action: onToggle)
                }
            } else {
                Button(action: onToggle) {
                    HStack(spacing: 7) {
                        Text(liveGroup.type)
                            .font(.appSecondaryBody)
                            .foregroundStyle(Color.appSecondaryText)
                            .lineLimit(1)

                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(Color.appSecondaryText)
                            .frame(width: 22, height: 22)
                            .appGlassSurface(
                                cornerRadius: 11,
                                isInteractive: true,
                                usesGlass: true
                            )
                    }
                }
                .buttonStyle(.plain)
                .help("展开节点")
            }
        } else {
            Text(liveGroup.type)
                .font(.appSecondaryBody)
                .foregroundStyle(Color.appSecondaryText)
                .lineLimit(1)
        }
    }

    private var groupTestControl: some View {
        Button {
            viewModel.testGroup(liveGroup)
        } label: {
            Group {
                if viewModel.isTesting(liveGroup) {
                    AppCircularLoader(
                        size: 10,
                        lineWidth: 1.5,
                        color: .appSecondaryText
                    )
                } else {
                    Image(systemName: "speedometer")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.appSecondaryText)
                }
            }
            .frame(width: 22, height: 22)
            .appGlassSurface(
                cornerRadius: 11,
                isInteractive: true,
                usesGlass: true
            )
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!viewModel.canTestGroup(liveGroup))
        .help(
            viewModel.isTesting(liveGroup)
                ? viewModel.groupTestProgressText
                : "测速当前代理组的全部节点"
        )
        .accessibilityLabel("测速当前代理组的全部节点")
    }

    private func controlButton(
        _ systemName: String,
        help: String,
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color.appSecondaryText)
                .frame(width: 22, height: 22)
                .appGlassSurface(
                    cornerRadius: 11,
                    isInteractive: true,
                    usesGlass: true
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .help(help)
    }

    private var nodeGrid: some View {
        LazyVGrid(
            columns: [
                GridItem(
                    .flexible(minimum: 0),
                    spacing: PageLayoutMetrics.spacing
                ),
                GridItem(
                    .flexible(minimum: 0),
                    spacing: PageLayoutMetrics.spacing
                )
            ],
            spacing: PageLayoutMetrics.spacing
        ) {
            ForEach(members) { node in
                ProxyNodeCard(
                    viewModel: viewModel,
                    node: node,
                    isSelected: viewModel.isSelected(node, in: liveGroup),
                    canSelect: viewModel.canSelect(in: liveGroup)
                ) {
                    viewModel.select(
                        group: liveGroup,
                        member: node.name
                    )
                }
            }
        }
    }
}

struct ProxyNodeCard: View {
    @ObservedObject var viewModel: ProxiesViewModel
    let node: ProxyNode
    let isSelected: Bool
    let canSelect: Bool
    var onSelect: () -> Void

    private var parsedName: ProxyDisplayName.Parsed {
        ProxyDisplayName.parse(node.name)
    }

    var body: some View {
        ManagedResourceCard(
            title: displayTitle,
            subtitle: node.type,
            isSelected: isSelected,
            trailing: AnyView(
                ProxyLatencyBadge(viewModel: viewModel, node: node)
            ),
            trailingReservedWidth: 74,
            trailingIsInteractive: true,
            accessibilityText: "\(parsedName.title)，\(node.type)",
            onSelect: canSelect ? onSelect : nil
        )
        .contextMenu {
            Button {
                viewModel.measure(node: node)
            } label: {
                Label("测试此节点", systemImage: "speedometer")
            }
            .disabled(!viewModel.canMeasure(node))
        }
        .accessibilityValue(
            isSelected
                ? "已选中"
                : (canSelect ? "" : "自动选择")
        )
    }

    private var displayTitle: String {
        if let emoji = parsedName.emoji {
            return "\(emoji) \(parsedName.title)"
        }
        return parsedName.title
    }
}

struct ProxyLatencyBadge: View {
    @ObservedObject var viewModel: ProxiesViewModel
    let node: ProxyNode

    private var state: ProxyLatencyState {
        viewModel.latencyState(for: node)
    }

    var body: some View {
        Button {
            viewModel.measure(node: node)
        } label: {
            Group {
                switch state {
                case .testing:
                    AppCircularLoader(
                        size: 10,
                        lineWidth: 1.5,
                        color: .appAccent
                    )
                case .untested:
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.35), radius: 1, y: 0.5)
                case .timedOut:
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Color.appNegative)
                case .measured(let milliseconds):
                    Text("\(milliseconds) ms")
                        .font(.system(size: 9, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(
                            ProxyPageStyle.latencyColor(
                                for: milliseconds
                            )
                        )
                        .lineLimit(1)
                }
            }
            .padding(.top, 10)
            .frame(minWidth: 22, alignment: .trailing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!viewModel.canMeasure(node))
        .help(helpText)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint("运行延迟测试")
    }

    private var helpText: String {
        switch state {
        case .testing:
            return "正在测试延迟"
        case .untested:
            return "点击测试延迟"
        case .timedOut:
            return "测速超时，点击重试"
        case .measured(let milliseconds):
            return "\(milliseconds) ms，点击重新测速"
        }
    }

    private var accessibilityLabel: String {
        switch state {
        case .testing:
            return "正在测试延迟"
        case .untested:
            return "未测试延迟"
        case .timedOut:
            return "测速超时"
        case .measured(let milliseconds):
            return "\(milliseconds) 毫秒"
        }
    }
}

struct ProxyNodeRowCard: View {
    @ObservedObject var viewModel: ProxiesViewModel
    let node: ProxyNode
    var detail: String

    @State private var isHovering = false

    private var parsedName: ProxyDisplayName.Parsed {
        ProxyDisplayName.parse(node.name)
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            HStack(spacing: 11) {
                Text(parsedName.glyph)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.appSecondaryText)
                    .frame(
                        width: ProxyPageStyle.tileSize,
                        height: ProxyPageStyle.tileSize
                    )
                    .appGlassSurface(
                        cornerRadius: ProxyPageStyle.tileRadius,
                        isInteractive: false
                    )

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        if let emoji = parsedName.emoji {
                            Text(emoji)
                                .font(.system(size: 14))
                        }

                        Text(parsedName.title)
                            .font(.appBody.weight(.semibold))
                            .foregroundStyle(Color.appPrimaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Text(detail)
                        .font(.appSecondaryBody)
                        .foregroundStyle(Color.appSecondaryText)
                        .lineLimit(1)
                }
                .padding(.trailing, 58)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .frame(
                maxWidth: .infinity,
                minHeight: ProxyPageStyle.cardHeight,
                alignment: .leading
            )

            ProxyLatencyBadge(viewModel: viewModel, node: node)
                .padding(.trailing, 12)
                .padding(.bottom, 7)
        }
        .frame(maxWidth: .infinity)
        .appGlassSurface(
            cornerRadius: ProxyPageStyle.cardRadius,
            tint: isHovering ? Color.appAccent.opacity(0.055) : nil,
            isInteractive: true
        )
        .contentShape(
            RoundedRectangle(
                cornerRadius: ProxyPageStyle.cardRadius,
                style: .continuous
            )
        )
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovering = hovering
            }
        }
        .contextMenu {
            Button {
                viewModel.measure(node: node)
            } label: {
                Label("测试此节点", systemImage: "speedometer")
            }
            .disabled(!viewModel.canMeasure(node))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(parsedName.title)，\(detail)")
    }
}

struct ProxyEmptyState: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "square.stack.3d.up.slash")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(Color.appTertiaryText.opacity(0.7))
                .padding(.bottom, 6)

            Text(title)
                .font(.appBody)
                .foregroundStyle(Color.appSecondaryText)

            Text(detail)
                .font(.appSecondaryBody)
                .foregroundStyle(Color.appTertiaryText)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 34)
        .padding(.vertical, 30)
        .frame(maxWidth: 420)
        .appGlassSurface(cornerRadius: 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
