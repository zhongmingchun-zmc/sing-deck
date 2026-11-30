import SwiftUI

/// 把导航分区映射为具体页面。
///
/// 侧边栏与详情区域只依赖 `AppSection`，页面构建集中在这里，
/// 后续新增页面时只需扩展 switch 分支。
enum AppRouter {
    @ViewBuilder
    @MainActor
    static func destination(for section: AppSection, appState: AppState) -> some View {
        Group {
            switch section {
            case .dashboard:
                DashboardView(viewModel: appState.dashboardViewModel) { destination in
                    appState.selection = destination
                }
            case .profiles:
                ProfilesView(viewModel: appState.profilesViewModel)
            case .overrides:
                OverridesView(viewModel: appState.overridesViewModel)
            case .proxies:
                ProxiesView(viewModel: appState.proxiesViewModel)
            case .connections:
                ConnectionsView(viewModel: appState.connectionsViewModel)
            case .settings:
                SettingsView(viewModel: appState.settingsViewModel)
            }
        }
    }
}
