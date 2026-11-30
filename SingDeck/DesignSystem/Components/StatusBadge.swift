import SwiftUI

/// 状态徽标，用于展示内核、连接等运行状态。
struct StatusBadge: View {
    enum Style {
        case inactive
        case info
        case positive
        case warning
        case negative

        var color: Color {
            switch self {
            case .inactive:
                return .appInactive
            case .info:
                return .appInfo
            case .positive:
                return .appPositive
            case .warning:
                return .appWarning
            case .negative:
                return .appNegative
            }
        }
    }

    let label: String
    let style: Style

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(style.color)
                .frame(width: 7, height: 7)
            Text(label)
                .font(.appBadge)
                .foregroundStyle(Color.appPrimaryText)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(Capsule().fill(style.color.opacity(0.1)))
        .overlay(Capsule().strokeBorder(style.color.opacity(0.28), lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }
}
