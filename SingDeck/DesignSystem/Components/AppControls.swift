import SwiftUI

/// 轻量环形加载指示器，适用于按钮与紧凑状态卡片。
struct AppCircularLoader: View {
    var size: CGFloat = 18
    var lineWidth: CGFloat = 2
    var color: Color = .accentColor

    @State private var isSpinning = false

    var body: some View {
        Circle()
            .trim(from: 0.08, to: 0.76)
            .stroke(
                color,
                style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
            )
            .frame(width: size, height: size)
            .rotationEffect(.degrees(isSpinning ? 360 : 0))
            .onAppear {
                withAnimation(
                    .linear(duration: 0.82)
                        .repeatForever(autoreverses: false)
                ) {
                    isSpinning = true
                }
            }
            .accessibilityHidden(true)
    }
}

/// 文本内容变化时使用交叉淡入淡出，避免状态文案瞬间跳变。
struct AppCrossfadeText: View {
    let text: String
    var font: Font = .body
    var color: Color = .primary
    var alignment: Alignment = .leading
    var lineLimit: Int = 1
    var truncationMode: Text.TruncationMode = .tail

    var body: some View {
        ZStack(alignment: alignment) {
            Text(text)
                .font(font)
                .foregroundStyle(color)
                .lineLimit(lineLimit)
                .truncationMode(truncationMode)
                .id(text)
                .transition(.opacity)
        }
        .animation(.easeInOut(duration: 0.28), value: text)
        .accessibilityLabel(text)
    }
}

/// 统一搜索输入框，供连接、配置等列表页复用。
struct AppSearchField: View {
    let placeholder: String
    @Binding var text: String
    var usesLiquidGlass: Bool = false

    var body: some View {
        if usesLiquidGlass {
            fieldContent
                .appGlassSurface(
                    cornerRadius: AppRadius.control,
                    isInteractive: true
                )
        } else {
            fieldContent
                .background(
                    RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                        .fill(Color.appBackground.opacity(0.7))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                        .strokeBorder(Color.appSeparator, lineWidth: 1)
                )
        }
    }

    private var fieldContent: some View {
        HStack(spacing: AppSpacing.sm) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.appTertiaryText)

            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.appBody)

            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.appTertiaryText)
                }
                .buttonStyle(.plain)
                .help("清除搜索")
            }
        }
        .padding(.horizontal, AppSpacing.sm + 2)
        .frame(minHeight: 30, maxHeight: 30)
    }
}

/// 统一筛选 Chip，包含图标、名称和可选计数。
struct AppFilterChip: View {
    let title: String
    let systemImage: String
    var count: Int? = nil
    var isSelected: Bool
    var helpText: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isSelected ? Color.appAccent : Color.appSecondaryText)

                Text(title)
                    .font(.appSecondaryBody.weight(.medium))
                    .foregroundStyle(Color.appPrimaryText)

                if let count {
                    Text("\(count)")
                        .font(.appMetadata)
                        .monospacedDigit()
                        .foregroundStyle(
                            isSelected
                                ? Color.appAccent
                                : Color.appTertiaryText
                        )
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(
                            Capsule()
                                .fill(Color.appBackground.opacity(isSelected ? 0.7 : 0.45))
                        )
                }
            }
            .padding(.horizontal, AppSpacing.sm + 2)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(isSelected ? Color.appAccent.opacity(0.12) : Color.appBackground.opacity(0.45))
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        isSelected ? Color.appAccent.opacity(0.5) : Color.appSeparator,
                        lineWidth: 1
                    )
            )
        }
        .buttonStyle(.plain)
        .help(helpText ?? title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// 代理页与连接页共用的 Liquid Glass 胶囊标签栏。
struct AppGlassTabBar<Item: Hashable>: View {
    let items: [Item]
    @Binding var selection: Item
    let title: (Item) -> String
    let systemImage: (Item) -> String
    let count: (Item) -> Int?
    let helpText: (Item) -> String

    var body: some View {
        HStack(spacing: 6) {
            ForEach(items, id: \.self) { item in
                tab(for: item)
            }
        }
    }

    private func tab(for item: Item) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                selection = item
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: systemImage(item))
                    .font(.system(size: 10, weight: .semibold))

                Text(title(item))
                    .font(.appSecondaryBody.weight(.medium))

                if let itemCount = count(item) {
                    Text("\(itemCount)")
                        .font(.appBadge)
                        .monospacedDigit()
                        .foregroundStyle(
                            selection == item
                                ? Color.appAccent
                                : Color.appTertiaryText
                        )
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(
                            Capsule()
                                .fill(Color.primary.opacity(0.055))
                        )
                }
            }
            .foregroundStyle(Color.appPrimaryText)
            .padding(.horizontal, 11)
            .frame(height: 32)
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.clear)
                    .appGlassSurface(
                        cornerRadius: 16,
                        tint: selection == item
                            ? Color.appAccent.opacity(0.13)
                            : nil,
                        isInteractive: true,
                        usesGlass: true
                    )
                    .allowsHitTesting(false)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        selection == item
                            ? Color.appAccent.opacity(0.4)
                            : Color.clear,
                        lineWidth: 1
                    )
            }
            .contentShape(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .help(helpText(item))
        .accessibilityAddTraits(selection == item ? .isSelected : [])
    }
}
