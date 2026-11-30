import SwiftUI

struct SectionHeader<Trailing: View>: View {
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
            VStack(alignment: .leading, spacing: AppSpacing.xs) {
                HStack(spacing: AppSpacing.sm) {
                    if let systemImage {
                        Image(systemName: systemImage)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.appAccent)
                    }
                    Text(title)
                        .font(.appBody.weight(.semibold))
                }
                if let subtitle {
                    Text(subtitle)
                        .font(.appSecondaryBody)
                        .foregroundStyle(Color.appSecondaryText)
                }
            }

            Spacer(minLength: AppSpacing.sm)
            trailing
        }
    }
}

extension SectionHeader where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil, systemImage: String? = nil) {
        self.init(title: title, subtitle: subtitle, systemImage: systemImage) {
            EmptyView()
        }
    }
}
