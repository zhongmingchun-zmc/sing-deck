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

    var body: some View {
        ManagedResourceCard(
            title: script.name,
            subtitle: "\(sourceTitle) · \(fileSizeText)",
            isSelected: false,
            showsSelectionIndicator: false,
            subtitleColor: .appSecondaryText,
            isWorking: isRefreshing || isTesting,
            isBusy: isBusy,
            badge: titleAccessory,
            trailing: AnyView(
                Text(updatedText)
                    .font(.appMetadata)
                    .foregroundStyle(Color.appTertiaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            ),
            trailingReservedWidth: 68,
            accessibilityText:
                "\(script.name)，\(sourceTitle)，\(fileSizeText)，\(usageCount > 0 ? "已关联 \(usageCount) 个配置" : "未关联配置")"
        )
    }

    private var titleAccessory: AnyView? {
        guard usageCount > 0 || script.lastTestError != nil else {
            return nil
        }

        return AnyView(
            HStack(spacing: 4) {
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

                if let error = script.lastTestError {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(Color.appNegative)
                        .help(error)
                }
            }
        )
    }
}
