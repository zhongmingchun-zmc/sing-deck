import SwiftUI

struct ErrorBanner: View {
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?
    var usesLiquidGlass: Bool = false

    var body: some View {
        if usesLiquidGlass {
            bannerContent
                .appGlassSurface(
                    cornerRadius: AppRadius.card,
                    tint: Color.appNegative.opacity(0.1)
                )
                .accessibilityElement(children: action == nil ? .combine : .contain)
        } else {
            bannerContent
                .background(
                    RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
                        .fill(Color.appNegative.opacity(0.07))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
                        .strokeBorder(Color.appNegative.opacity(0.22), lineWidth: 1)
                )
                .accessibilityElement(children: action == nil ? .combine : .contain)
        }
    }

    private var bannerContent: some View {
        HStack(alignment: .top, spacing: AppSpacing.md) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.appNegative)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: AppSpacing.sm) {
                Text(title)
                    .font(.appBody)
                    .fontWeight(.semibold)

                ScrollView {
                    Text(message)
                        .font(.appMonospaced)
                        .foregroundStyle(Color.appSecondaryText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 96)

                if let actionTitle, let action {
                    Button(actionTitle, action: action)
                        .controlSize(.small)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(AppMetrics.cardPadding)
    }
}
