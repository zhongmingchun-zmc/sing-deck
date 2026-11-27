import Foundation

/// 主窗口侧边栏中的顶层功能分区。
///
/// Phase 1 只负责导航骨架与页面框架，各分区的业务能力会在后续阶段逐步接入。
enum AppSection: String, CaseIterable, Identifiable {
    case dashboard
    case profiles
    case proxies
    case connections
    case settings

    var id: String { rawValue }

    /// 侧边栏与页面标题使用的名称。
    var title: String {
        switch self {
        case .dashboard:
            return "仪表盘"
        case .profiles:
            return "配置"
        case .proxies:
            return "代理"
        case .connections:
            return "连接"
        case .settings:
            return "设置"
        }
    }

    /// 页面副标题，概括该分区提供的能力。
    var subtitle: String {
        switch self {
        case .dashboard:
            return "内核状态、当前节点与实时流量概览"
        case .profiles:
            return "导入、校验与切换 sing-box 配置"
        case .proxies:
            return "查看策略组与代理节点"
        case .connections:
            return "查看当前活动连接"
        case .settings:
            return "应用信息与系统集成设置"
        }
    }

    /// 侧边栏图标，使用 SF Symbols。
    var symbolName: String {
        switch self {
        case .dashboard:
            return "gauge"
        case .profiles:
            return "doc.text"
        case .proxies:
            return "network"
        case .connections:
            return "arrow.left.arrow.right"
        case .settings:
            return "gearshape"
        }
    }
}
