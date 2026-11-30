import CoreGraphics

/// 全局尺寸与间距规范，避免各页面自行发明数值。
enum AppMetrics {
    /// 页面外边距。
    static let pagePadding: CGFloat = 24
    /// 页面内主要区块之间的间距。
    static let sectionSpacing: CGFloat = 20
    /// 紧凑元素之间的间距。
    static let itemSpacing: CGFloat = 8
    /// 卡片内边距。
    static let cardPadding: CGFloat = 16

    /// 小圆角，用于徽标等紧凑元素。
    static let smallCornerRadius: CGFloat = 6
    /// 标准圆角，用于卡片与容器。
    static let cornerRadius: CGFloat = AppRadius.card
}

enum AppSpacing {
    static let xs: CGFloat = 4
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    static let xl: CGFloat = 20
    static let xxl: CGFloat = 24
    static let xxxl: CGFloat = 32
    static let xxxxl: CGFloat = 40
}

enum AppRadius {
    static let compact: CGFloat = 6
    static let control: CGFloat = 8
    static let button: CGFloat = 10
    static let card: CGFloat = 12
    static let container: CGFloat = 16
}
