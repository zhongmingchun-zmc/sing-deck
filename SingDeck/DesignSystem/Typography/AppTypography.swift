import SwiftUI

/// 统一的字体层级，基于系统文本样式以获得更好的无障碍支持。
extension Font {
    /// 应用内的大标题。
    static let appLargeTitle: Font = .system(.largeTitle, design: .default, weight: .bold)
    /// 工作页统一标题。
    static let appWorkspaceTitle: Font = .system(size: 24, weight: .semibold)
    /// 区块标题。
    static let appSectionTitle: Font = .system(.title3, design: .default, weight: .semibold)
    /// 正文。
    static let appBody: Font = .system(size: 14)
    /// 次要正文。
    static let appSecondaryBody: Font = .system(size: 12)
    /// 紧凑元数据。
    static let appMetadata: Font = .system(size: 11)
    /// 徽标文字。
    static let appBadge: Font = .system(size: 10, weight: .medium, design: .default)
    /// 指标数值。
    static let appMetricValue: Font = .system(.title2, design: .rounded, weight: .semibold)
    /// 等宽数据文字。
    static let appMonospaced: Font = .system(size: 12, design: .monospaced)
}

/// Dashboard 专用字体角色，避免页面内散落显式字号。
enum AppDashboardType {
    static let heroMetric: Font = .system(size: 44, weight: .semibold)
    static let standardMetric: Font = .system(size: 24, weight: .semibold)
    static let cardTitle: Font = .system(size: 18, weight: .semibold)
    static let controlTitle: Font = .system(size: 16, weight: .semibold)
    static let rowTitle: Font = .system(size: 14, weight: .medium)
    static let body: Font = .system(size: 14)
    static let secondary: Font = .system(size: 12)
    static let secondaryStrong: Font = .system(size: 12, weight: .medium)
    static let metadata: Font = .system(size: 11)
    static let micro: Font = .system(size: 10, weight: .medium)
}

/// Dashboard 图标尺寸，避免在卡片中重复出现魔法数字。
enum AppDashboardIcon {
    static let micro: CGFloat = 10
    static let inline: CGFloat = 12
    static let card: CGFloat = 14
    static let control: CGFloat = 15
    static let badge: CGFloat = 16
    static let badgeGlyph: CGFloat = 8
    static let toolbarAction: CGFloat = 20
    static let action: CGFloat = 22
    static let emptyState: CGFloat = 24
}
