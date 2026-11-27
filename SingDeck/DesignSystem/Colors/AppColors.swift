import AppKit
import SwiftUI

/// 以 macOS 语义色为基础的应用配色，自动适配浅色与深色模式。
extension Color {
    /// 窗口主背景。
    static let appBackground = Color(nsColor: .windowBackgroundColor)
    /// 卡片、列表等次级容器背景。
    static let appSurface = Color(nsColor: .controlBackgroundColor)
    /// 分隔线。
    static let appSeparator = Color(nsColor: .separatorColor)
    /// 次要文字。
    static let appSecondaryText = Color(nsColor: .secondaryLabelColor)
    /// 弱化文字。
    static let appTertiaryText = Color(nsColor: .tertiaryLabelColor)
    /// 强调色，跟随系统外观设置。
    static let appAccent = Color(nsColor: .controlAccentColor)

    /// 正常 / 运行中。
    static let appPositive = Color(nsColor: .systemGreen)
    /// 提示 / 警告。
    static let appWarning = Color(nsColor: .systemOrange)
    /// 错误 / 失败。
    static let appNegative = Color(nsColor: .systemRed)
    /// 未启用 / 未接入。
    static let appInactive = Color(nsColor: .tertiaryLabelColor)
}
