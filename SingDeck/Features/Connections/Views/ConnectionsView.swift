import SwiftUI

/// 连接：Phase 1 提供页面骨架，活动连接数据在后续阶段接入。
struct ConnectionsView: View {
    var body: some View {
        PageContainer {
            PageHeader(
                title: AppSection.connections.title,
                subtitle: AppSection.connections.subtitle
            )

            EmptyStateView(
                icon: "arrow.left.arrow.right",
                title: "暂无活动连接",
                message: "内核运行并产生流量后，这里会展示活动连接。"
            )
        }
    }
}

struct ConnectionsView_Previews: PreviewProvider {
    static var previews: some View {
        ConnectionsView()
            .frame(width: 760, height: 520)
    }
}
