import SwiftUI

/// 覆写脚本卡片：展示名称、来源类型、关联数量、脚本大小与更新时间。
struct OverrideScriptCard: View {
    let script: OverrideScript
    let sourceTitle: String
    let usageCount: Int
    let fileSizeText: String
    let updatedText: String
    let isRefreshing: Bool
    let isTesting: Bool
    let isBusy: Bool

    @State private var isHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(script.name)
                    .font(.appBody.weight(.semibold))
                    .foregroundStyle(Color.appPrimaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.86)
                    .layoutPriority(1)

                if usageCount > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "link")
                            .font(.system(size: 8, weight: .semibold))

                        Text("\(usageCount)")
                            .font(.system(size: 9, weight: .semibold))
                            .monospacedDigit()
                    }
                    .foregroundStyle(Color.appAccent)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(Color.appAccent.opacity(0.1))
                    )
                    .help("已关联 \(usageCount) 个配置")
                }

                if isRefreshing || isTesting {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.75)
                } else if script.lastTestError != nil {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(Color.appNegative)
                        .help(script.lastTestError ?? "")
                }

                Spacer(minLength: 4)

                Image(systemName: "curlybraces")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.appTertiaryText)
            }

            HStack(spacing: 6) {
                Image(systemName: sourceSymbol)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(Color.appTertiaryText)

                Text(sourceTitle)
                    .font(.appMetadata)
                    .foregroundStyle(Color.appSecondaryText)
                    .lineLimit(1)

                Text("·")
                    .font(.appMetadata)
                    .foregroundStyle(Color.appTertiaryText)

                Text(fileSizeText)
                    .font(.appMetadata)
                    .foregroundStyle(Color.appTertiaryText)
                    .monospacedDigit()
                    .lineLimit(1)

                Spacer(minLength: 4)

                Text(updatedText)
                    .font(.appMetadata)
                    .foregroundStyle(Color.appTertiaryText)
                    .lineLimit(1)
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
        .appGlassSurface(
            cornerRadius: PageLayoutMetrics.cardRadius,
            tint: isHovering ? Color.primary.opacity(0.025) : nil,
            isInteractive: true
        )
        .contentShape(
            RoundedRectangle(
                cornerRadius: PageLayoutMetrics.cardRadius,
                style: .continuous
            )
        )
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovering = hovering
            }
        }
        .opacity(isBusy ? 0.72 : 1)
        .help("右键管理脚本，拖动调整顺序")
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "\(script.name)，\(sourceTitle)，\(usageCount > 0 ? "已关联 \(usageCount) 个配置" : "未关联配置")"
        )
    }

    private var sourceSymbol: String {
        switch script.source {
        case .file:
            return "doc"
        case .remote:
            return "link"
        case nil:
            return "doc.on.doc"
        }
    }
}
