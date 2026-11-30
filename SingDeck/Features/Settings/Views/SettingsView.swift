import SwiftUI

/// 设置页：Geo 资源管理与 DNS 覆写。两者都写入统一的运行时配置生成链路。
struct SettingsView: View {
    @ObservedObject var viewModel: SettingsViewModel

    var body: some View {
        WorkspacePage(title: "设置") {
            ScrollView {
                HStack(
                    alignment: .top,
                    spacing: SettingsLayoutMetrics.sectionSpacing
                ) {
                    GeoResourceSettingsSection(
                        viewModel: viewModel,
                        isExpanded: $viewModel.isGeoExpanded
                    )
                    .frame(width: SettingsLayoutMetrics.sectionWidth)

                    DNSOverrideSettingsSection(
                        viewModel: viewModel,
                        isExpanded: $viewModel.isDNSExpanded
                    )
                    .frame(width: SettingsLayoutMetrics.sectionWidth)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, WorkspaceMetrics.horizontalPadding)
                .padding(.bottom, WorkspaceMetrics.contentBottomPadding)
            }
            .scrollContentBackground(.hidden)
            .background(Color.clear)
        }
        .navigationTitle("")
        .task {
            await viewModel.load()
        }
        .onChange(of: viewModel.dnsEnabled) { _ in
            viewModel.clearDNSFeedback()
        }
        .onChange(of: viewModel.dnsModeSelection) { _ in
            viewModel.dnsInputDidChange()
        }
        .onChange(of: viewModel.fakeIPv4Range) { _ in
            viewModel.dnsInputDidChange()
        }
        .onChange(of: viewModel.fakeIPv6Range) { _ in
            viewModel.dnsInputDidChange()
        }
        .sheet(item: $viewModel.jsonPreview) { content in
            JSONPreviewSheet(content: content)
        }
        .alert(
            "操作失败",
            isPresented: Binding(
                get: { viewModel.errorMessage != nil },
                set: { if !$0 { viewModel.clearError() } }
            )
        ) {
            Button("好", role: .cancel) {
                viewModel.clearError()
            }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
    }
}
