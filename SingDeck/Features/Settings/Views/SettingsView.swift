import SwiftUI

/// 设置：Phase 1 展示应用基础信息，系统代理与内核路径等在后续阶段接入。
struct SettingsView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        PageContainer {
            PageHeader(
                title: AppSection.settings.title,
                subtitle: AppSection.settings.subtitle
            )

            Form {
                Section("应用信息") {
                    LabeledContent("名称", value: appState.appInfo.name)
                    LabeledContent("版本", value: appState.appInfo.versionDisplay)
                    LabeledContent("标识符", value: appState.appInfo.bundleIdentifier)
                }

                Section {
                    Text("系统代理控制、内核路径与日志查看将在后续阶段接入。")
                        .font(.appCaption)
                        .foregroundStyle(Color.appSecondaryText)
                }
            }
            .formStyle(.grouped)
        }
    }
}

struct SettingsView_Previews: PreviewProvider {
    static var previews: some View {
        SettingsView()
            .environmentObject(AppState())
            .frame(width: 760, height: 520)
    }
}
