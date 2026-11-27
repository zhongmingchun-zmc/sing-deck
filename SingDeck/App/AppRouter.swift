import SwiftUI

/// 把导航分区映射为具体页面。
///
/// 侧边栏与详情区域只依赖 `AppSection`，页面构建集中在这里，
/// 后续新增页面时只需扩展 switch 分支。
enum AppRouter {
    @ViewBuilder
    static func destination(for section: AppSection) -> some View {
        switch section {
        case .dashboard:
            DashboardView()
        case .profiles:
            ProfilesView()
        case .proxies:
            ProxiesView()
        case .connections:
            ConnectionsView()
        case .settings:
            SettingsView()
        }
    }
}
