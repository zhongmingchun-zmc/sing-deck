import SwiftUI

/// 仪表盘：Phase 1 提供页面骨架，内核接入后展示真实状态与流量。
struct DashboardView: View {
    var body: some View {
        PageContainer {
            PageHeader(
                title: AppSection.dashboard.title,
                subtitle: AppSection.dashboard.subtitle
            )

            GroupBox {
                HStack(spacing: AppMetrics.itemSpacing) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("sing-box 内核")
                            .font(.appBody)
                        Text("尚未接入内核进程")
                            .font(.appCaption)
                            .foregroundStyle(Color.appSecondaryText)
                    }
                    Spacer(minLength: AppMetrics.itemSpacing)
                    StatusBadge(label: "未接入", style: .inactive)
                }
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity)
            }

            EmptyStateView(
                icon: "waveform.path.ecg",
                title: "暂无运行数据",
                message: "内核接入后，这里会展示当前节点、实时速率与累计流量。"
            )
        }
    }
}

struct DashboardView_Previews: PreviewProvider {
    static var previews: some View {
        DashboardView()
            .frame(width: 760, height: 520)
    }
}
