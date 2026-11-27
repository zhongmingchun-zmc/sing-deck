import SwiftUI

/// 配置：Phase 1 提供页面骨架，导入与校验能力在后续阶段接入。
struct ProfilesView: View {
    var body: some View {
        PageContainer {
            PageHeader(
                title: AppSection.profiles.title,
                subtitle: AppSection.profiles.subtitle
            )

            EmptyStateView(
                icon: "doc.text",
                title: "暂无配置",
                message: "导入 sing-box JSON 配置后，可在此查看、校验与切换配置。"
            )
        }
    }
}

struct ProfilesView_Previews: PreviewProvider {
    static var previews: some View {
        ProfilesView()
            .frame(width: 760, height: 520)
    }
}
