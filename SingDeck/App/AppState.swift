import Combine
import Foundation

/// 应用级共享状态。
///
/// Phase 1 只保存导航状态与应用信息；
/// 内核状态、当前配置等在后续阶段加入。
@MainActor
final class AppState: ObservableObject {
    /// 侧边栏当前选中的分区。允许为 nil 以兼容 `List` 的选择语义，
    /// 未选中时详情区域回落到仪表盘。
    @Published var selection: AppSection? = .dashboard

    /// 应用自身的基础信息，供设置页展示。
    let appInfo: AppInfo

    init(appInfo: AppInfo = .current) {
        self.appInfo = appInfo
    }
}
