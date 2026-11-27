import SwiftUI

/// 代理：Phase 1 提供页面骨架，节点与策略组数据在后续阶段接入。
struct ProxiesView: View {
    var body: some View {
        PageContainer {
            PageHeader(
                title: AppSection.proxies.title,
                subtitle: AppSection.proxies.subtitle
            )

            EmptyStateView(
                icon: "network",
                title: "暂无代理节点",
                message: "内核运行后，这里会展示策略组与代理节点。"
            )
        }
    }
}

struct ProxiesView_Previews: PreviewProvider {
    static var previews: some View {
        ProxiesView()
            .frame(width: 760, height: 520)
    }
}
