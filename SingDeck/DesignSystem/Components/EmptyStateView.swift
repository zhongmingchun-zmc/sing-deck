import SwiftUI

/// 通用空状态 / 未接入状态视图。
struct EmptyStateView: View {
    let icon: String
    let title: String
    let message: String
    var actionTitle: String?
    var actionSystemImage: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: AppSpacing.md) {
            Image(systemName: icon)
                .font(.system(size: 32, weight: .regular))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Color.appTertiaryText)
            Text(title)
                .font(.appSectionTitle)
            Text(message)
                .font(.appBody)
                .foregroundStyle(Color.appSecondaryText)
                .multilineTextAlignment(.center)
                .lineLimit(4)

            if let actionTitle, let action {
                Button(action: action) {
                    Label(
                        actionTitle,
                        systemImage: actionSystemImage ?? "arrow.right"
                    )
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .padding(.top, AppSpacing.xs)
            }
        }
        .frame(minWidth: 0, maxWidth: 420)
        .padding(AppMetrics.pagePadding)
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .accessibilityElement(children: action == nil ? .combine : .contain)
    }
}
