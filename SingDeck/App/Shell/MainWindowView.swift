import SwiftUI

/// 应用主窗口：左侧导航 + 右侧详情。
struct MainWindowView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        NavigationSplitView {
            SidebarView(selection: $appState.selection)
                .navigationSplitViewColumnWidth(min: 200, ideal: 224, max: 280)
        } detail: {
            AppRouter.destination(for: appState.selection ?? .dashboard)
        }
        .frame(minWidth: 900, minHeight: 600)
    }
}

struct MainWindowView_Previews: PreviewProvider {
    static var previews: some View {
        MainWindowView()
            .environmentObject(AppState())
    }
}
