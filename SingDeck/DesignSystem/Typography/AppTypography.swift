import SwiftUI

/// 统一的字体层级，基于系统文本样式以获得更好的无障碍支持。
extension Font {
    /// 页面主标题。
    static let appPageTitle: Font = .system(.title, design: .default, weight: .bold)
    /// 页面副标题。
    static let appPageSubtitle: Font = .system(.subheadline)
    /// 区块标题。
    static let appSectionTitle: Font = .system(.title3, design: .default, weight: .semibold)
    /// 正文。
    static let appBody: Font = .system(.body)
    /// 辅助说明文字。
    static let appCaption: Font = .system(.caption)
    /// 徽标文字。
    static let appBadge: Font = .system(.caption, design: .default, weight: .medium)
}
