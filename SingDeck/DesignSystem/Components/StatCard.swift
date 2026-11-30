import SwiftUI

struct MetricTile: View {
    let title: String
    let value: String
    let systemImage: String
    var detail: String?
    var tint: Color = .appAccent

    init(
        title: String,
        value: String,
        systemImage: String,
        detail: String? = nil,
        tint: Color = .appAccent
    ) {
        self.title = title
        self.value = value
        self.systemImage = systemImage
        self.detail = detail
        self.tint = tint
    }

    var body: some View {
        AppCard {
            VStack(alignment: .leading, spacing: AppSpacing.sm) {
                HStack(spacing: AppSpacing.sm) {
                    Image(systemName: systemImage)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(tint)
                        .frame(width: 18)
                    Text(title)
                        .font(.appSecondaryBody)
                        .fontWeight(.medium)
                        .foregroundStyle(Color.appSecondaryText)
                }

                Text(value)
                    .font(.appMetricValue)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)

                if let detail {
                    Text(detail)
                        .font(.appMetadata)
                        .foregroundStyle(Color.appTertiaryText)
                        .lineLimit(1)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct StatCard: View {
    let title: String
    let value: String
    let systemImage: String
    var subtitle: String?
    var tint: Color = .appAccent

    var body: some View {
        MetricTile(
            title: title,
            value: value,
            systemImage: systemImage,
            detail: subtitle,
            tint: tint
        )
    }
}
