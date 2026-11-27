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
    static let cornerRadius: CGFloat = 10
}
