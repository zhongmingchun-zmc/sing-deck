import AppKit
import SwiftUI

/// 以 macOS 语义色为基础的应用配色，自动适配浅色与深色模式。
extension Color {
    /// 窗口主背景。
    static let appBackground = Color(nsColor: .windowBackgroundColor)
    /// 所有工作页统一使用的内容区背景，与仪表盘保持一致。
    static let appPageBackground = Color(nsColor: .textBackgroundColor)
    /// 侧边栏背景。
    static let appSidebarBackground = Color(nsColor: .windowBackgroundColor)
    /// 卡片、列表等次级容器背景。
    static let appSurface = Color(nsColor: .controlBackgroundColor)
    /// 浮层、弹出内容等更高层级的表面。
    static let appSurfaceElevated = Color(nsColor: .textBackgroundColor)
    /// 鼠标悬停时的轻量背景。
    static let appHover = Color.primary.opacity(0.055)
    /// 当前选中项的轻量背景。
    static let appSelection = Color.accentColor.opacity(0.12)
    /// 分隔线。
    static let appSeparator = Color(nsColor: .separatorColor)
    /// 主要文字。
    static let appPrimaryText = Color(nsColor: .labelColor)
    /// 次要文字。
    static let appSecondaryText = Color(nsColor: .secondaryLabelColor)
    /// 弱化文字。
    static let appTertiaryText = Color(nsColor: .tertiaryLabelColor)
    /// 禁用文字。
    static let appDisabledText = Color(nsColor: .disabledControlTextColor)
    /// 强调色，跟随系统外观设置。
    static let appAccent = Color(nsColor: .controlAccentColor)
    /// Liquid Glass 背景的辅助冷色。
    static let appAuroraTeal = Color(nsColor: .systemTeal)
    /// Liquid Glass 背景的暖色辉光。
    static let appAuroraPink = Color(nsColor: .systemPink)

    /// 信息 / 中性提示。
    static let appInfo = Color(nsColor: .systemBlue)
    /// 正常 / 运行中。
    static let appPositive = Color(nsColor: .systemGreen)
    /// 提示 / 警告。
    static let appWarning = Color(nsColor: .systemOrange)
    /// 错误 / 失败。
    static let appNegative = Color(nsColor: .systemRed)
    /// 未启用 / 未接入。
    static let appInactive = Color(nsColor: .tertiaryLabelColor)
}
