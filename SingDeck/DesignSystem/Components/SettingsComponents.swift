import SwiftUI

enum SettingsLayoutMetrics {
    static let sectionWidth =
        PageLayoutMetrics.cardWidth * 2
        + PageLayoutMetrics.spacing
        + AppSpacing.md * 2
    static let sectionSpacing = PageLayoutMetrics.spacing
    static let contentPadding = AppSpacing.md
    static let tileSize: CGFloat = 38
    static let tileRadius: CGFloat = 11
}

/// 设置页分组卡片：统一图标、标题、说明、状态与内容的视觉层级。
struct SettingsSectionCard<Content: View, Trailing: View>: View {
    let title: String
    var subtitle: String?
    let systemImage: String
    var tint: Color = .appAccent
    private let isExpanded: Binding<Bool>?
    private let trailing: Trailing
    private let content: Content

    init(
        title: String,
        subtitle: String? = nil,
        systemImage: String,
        tint: Color = .appAccent,
        isExpanded: Binding<Bool>? = nil,
        @ViewBuilder trailing: () -> Trailing,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.tint = tint
        self.isExpanded = isExpanded
        self.trailing = trailing()
        self.content = content()
    }

    private var expanded: Bool {
        isExpanded?.wrappedValue ?? true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: AppSpacing.md) {
                Button(action: toggleExpansion) {
                    HStack(spacing: 11) {
                        ZStack {
                            RoundedRectangle(
                                cornerRadius: SettingsLayoutMetrics.tileRadius,
                                style: .continuous
                            )
                            .fill(tint.opacity(0.12))

                            Image(systemName: systemImage)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(tint)
                        }
                        .frame(
                            width: SettingsLayoutMetrics.tileSize,
                            height: SettingsLayoutMetrics.tileSize
                        )

                        VStack(alignment: .leading, spacing: 2) {
                            Text(title)
                                .font(.appBody.weight(.semibold))
                                .foregroundStyle(Color.appPrimaryText)

                            if let subtitle {
                                Text(subtitle)
                                    .font(.appSecondaryBody)
                                    .foregroundStyle(Color.appSecondaryText)
                                    .lineLimit(1)
                            }
                        }

                        Spacer(minLength: AppSpacing.md)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isExpanded == nil)
                .help(expanded ? "收起 \(title)" : "展开 \(title)")

                trailing

                if isExpanded != nil {
                    Button(action: toggleExpansion) {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(Color.appSecondaryText)
                            .rotationEffect(.degrees(expanded ? 180 : 0))
                            .frame(width: 22, height: 22)
                            .appGlassSurface(
                                cornerRadius: 11,
                                isInteractive: true,
                                usesGlass: true
                            )
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(expanded ? "收起 \(title)" : "展开 \(title)")
                }
            }
            .padding(.horizontal, AppSpacing.md)
            .frame(height: 52)
            .padding(.vertical, 10)

            SettingsSectionBody(isExpanded: expanded) {
                content
            }
        }
        .appGlassSurface(cornerRadius: PageLayoutMetrics.cardRadius)
        .clipShape(
            RoundedRectangle(
                cornerRadius: PageLayoutMetrics.cardRadius,
                style: .continuous
            )
        )
    }

    private func toggleExpansion() {
        guard let isExpanded else { return }
        withAnimation(.easeInOut(duration: 0.22)) {
            isExpanded.wrappedValue.toggle()
        }
    }
}

private struct SettingsSectionBody<Content: View>: View {
    let isExpanded: Bool
    private let content: Content

    @State private var contentHeight: CGFloat = 0

    init(isExpanded: Bool, @ViewBuilder content: () -> Content) {
        self.isExpanded = isExpanded
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
                .overlay(Color.appSeparator)

            content
                .padding(SettingsLayoutMetrics.contentPadding)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            GeometryReader { proxy in
                Color.clear
                    .preference(
                        key: SettingsSectionHeightKey.self,
                        value: proxy.size.height
                    )
            }
        }
        .frame(height: isExpanded ? contentHeight : 0, alignment: .top)
        .clipped()
        .opacity(isExpanded ? 1 : 0)
        .allowsHitTesting(isExpanded)
        .disabled(!isExpanded)
        .accessibilityHidden(!isExpanded)
        .onPreferenceChange(SettingsSectionHeightKey.self) { height in
            contentHeight = height
        }
    }
}

private struct SettingsSectionHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

extension SettingsSectionCard where Trailing == EmptyView {
    init(
        title: String,
        subtitle: String? = nil,
        systemImage: String,
        tint: Color = .appAccent,
        isExpanded: Binding<Bool>? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            systemImage: systemImage,
            tint: tint,
            isExpanded: isExpanded
        ) {
            EmptyView()
        } content: {
            content()
        }
    }
}

/// 设置项信息行：左侧固定标题与可选说明，右侧承载状态、值或操作。
struct SettingsRow<Trailing: View>: View {
    let title: String
    var subtitle: String?
    var systemImage: String?
    private let trailing: Trailing

    init(
        title: String,
        subtitle: String? = nil,
        systemImage: String? = nil,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .center, spacing: AppSpacing.md) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.appTertiaryText)
                    .frame(width: 16)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.appBody)

                if let subtitle {
                    Text(subtitle)
                        .font(.appMetadata)
                        .foregroundStyle(Color.appSecondaryText)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: AppSpacing.md)

            trailing
                .layoutPriority(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, AppSpacing.xs + 2)
        .accessibilityElement(children: .contain)
    }
}

extension SettingsRow where Trailing == EmptyView {
    init(
        title: String,
        subtitle: String? = nil,
        systemImage: String? = nil
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            systemImage: systemImage
        ) {
            EmptyView()
        }
    }
}
