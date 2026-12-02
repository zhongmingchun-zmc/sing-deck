import SwiftUI

/// 仪表盘：Prototype 单屏 12 栏布局，全部卡片在窗口内完整展示。
struct DashboardView: View {
    @ObservedObject var viewModel: DashboardViewModel
    var onNavigate: (AppSection) -> Void = { _ in }

    @State private var isShowingLogs = false
    private let kernelStatusButtonSize: CGFloat = 44

    var body: some View {
        WorkspacePage(title: "仪表盘", trailing: { validationButton }) {
            GeometryReader { geometry in
                let layout = DashboardLayout(
                    contentWidth: max(
                        0,
                        geometry.size.width
                            - WorkspaceMetrics.horizontalPadding * 2
                    ),
                    availableHeight: geometry.size.height
                )

                dashboardGrid(layout)
                    .padding(.horizontal, WorkspaceMetrics.horizontalPadding)
                    .padding(.bottom, WorkspaceMetrics.contentBottomPadding)
            }
        }
        .overlay(alignment: .bottom) {
            errorOverlay
        }
        .task {
            viewModel.refreshDashboard()
        }
        .navigationTitle("")
        .sheet(isPresented: $isShowingLogs) {
            DashboardLogsSheet(
                logsModel: viewModel.logsModel
            )
        }
    }

    private var validationButton: some View {
        Button {
            viewModel.operateKernelStatus()
        } label: {
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [
                                kernelStatusColor.opacity(0.9),
                                kernelStatusColor
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .shadow(
                        color: kernelStatusColor.opacity(0.3),
                        radius: 10,
                        y: 5
                    )

                if viewModel.isCheckingKernel || viewModel.isRestartingKernel {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                } else {
                    Image(systemName: kernelStatusIcon)
                        .font(.system(size: AppDashboardIcon.toolbarAction, weight: .bold))
                        .foregroundStyle(.white)
                        .id(kernelStatusIcon)
                        .transition(
                            .scale(scale: 0.72)
                                .combined(with: .opacity)
                        )
                }
            }
            .frame(
                width: kernelStatusButtonSize,
                height: kernelStatusButtonSize
            )
            .animation(
                .easeInOut(duration: 0.22),
                value: viewModel.isKernelFileHealthy
            )
            .pageHoverTooltip(
                kernelStatusHoverText,
                fixedAnchor: kernelStatusTooltipAnchor
            )
        }
        .buttonStyle(.plain)
        .disabled(!viewModel.canOperateKernelStatus)
        .accessibilityLabel(
            viewModel.isKernelFileHealthy
                ? "内核文件正常，点击重启内核"
                : "内核文件异常，点击重新检查"
        )
        .contextMenu {
            Button {
                viewModel.refreshDashboard()
            } label: {
                Label("刷新概览", systemImage: "arrow.clockwise")
            }

            Button {
                isShowingLogs = true
            } label: {
                Label("查看内核日志", systemImage: "terminal")
            }

            Divider()

            Button {
                onNavigate(.settings)
            } label: {
                Label("打开设置", systemImage: "gearshape")
            }
        }
    }

    private var kernelStatusHoverText: String {
        viewModel.isKernelFileHealthy
            ? "点击重启内核"
            : "内核已损坏, 点击重新检测"
    }

    private var kernelStatusTooltipAnchor: PageHoverTooltipAnchor? {
        let headerToButtonGap = max(
            0,
            (WorkspaceMetrics.headerHeight - kernelStatusButtonSize) / 2
        )
        return PageHoverTooltipAnchor(
            trailingInsetFromContent: WorkspaceMetrics.horizontalPadding,
            centerInsetFromContentTop:
                WorkspaceMetrics.headerHeight - headerToButtonGap / 2
        )
    }

    private func dashboardGrid(_ layout: DashboardLayout) -> some View {
        VStack(spacing: layout.rowGap) {
            HStack(spacing: layout.columnGap) {
                ConnectionOverviewCard(viewModel: viewModel)
                    .frame(width: layout.wideWidth, height: layout.squareHeight)

                DashboardTrafficCard(
                    direction: .upload,
                    rateText: viewModel.uploadRateText,
                    peakText: viewModel.peakUploadRateText,
                    totalText: viewModel.uploadTotalText
                )
                .frame(width: layout.columnWidth, height: layout.squareHeight)

                DashboardTrafficCard(
                    direction: .download,
                    rateText: viewModel.downloadRateText,
                    peakText: viewModel.peakDownloadRateText,
                    totalText: viewModel.downloadTotalText
                )
                .frame(width: layout.columnWidth, height: layout.squareHeight)
            }

            HStack(spacing: layout.columnGap) {
                DashboardModeControlCard(viewModel: viewModel)
                    .frame(width: layout.wideWidth, height: layout.controlHeight)

                DashboardSystemProxyControlCard(
                    viewModel: viewModel
                )
                .frame(width: layout.columnWidth, height: layout.controlHeight)

                DashboardTunControlCard(
                    viewModel: viewModel
                )
                .frame(width: layout.columnWidth, height: layout.controlHeight)
            }

            HStack(spacing: layout.columnGap) {
                DashboardNetworkInfoCard(viewModel: viewModel)
                    .frame(width: layout.columnWidth, height: layout.squareHeight)

                DashboardConfigInfoCard(viewModel: viewModel, onNavigate: onNavigate)
                    .frame(width: layout.columnWidth, height: layout.squareHeight)

                DashboardServiceStatusCard(viewModel: viewModel)
                    .frame(width: layout.columnWidth, height: layout.squareHeight)

                DashboardMemoryInfoCard(viewModel: viewModel)
                    .frame(width: layout.columnWidth, height: layout.squareHeight)
            }

            HStack(spacing: layout.columnGap) {
                DashboardConnectionsPreviewCard(
                    viewModel: viewModel,
                    onNavigate: onNavigate
                )
                .frame(width: layout.wideWidth, height: layout.bottomHeight)

                DashboardProxyGroupOverviewCard(
                    viewModel: viewModel,
                    onNavigate: onNavigate
                )
                .frame(width: layout.wideWidth, height: layout.bottomHeight)
            }
        }
        .frame(width: layout.contentWidth, alignment: .leading)
    }

    @ViewBuilder
    private var errorOverlay: some View {
        if let message = viewModel.displayedErrorMessage {
            ErrorBanner(
                title: "内核 / 配置错误",
                message: message,
                usesLiquidGlass: true
            )
            .frame(maxWidth: 680)
            .padding(.horizontal, WorkspaceMetrics.horizontalPadding)
            .padding(.bottom, 18)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if let apiMessage = viewModel.apiErrorMessage {
            ErrorBanner(
                title: "实时数据连接失败",
                message: apiMessage,
                actionTitle: "重新连接",
                action: viewModel.reconnectAPI,
                usesLiquidGlass: true
            )
            .frame(maxWidth: 680)
            .padding(.horizontal, WorkspaceMetrics.horizontalPadding)
            .padding(.bottom, 18)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if let modeMessage = viewModel.modeErrorMessage {
            ErrorBanner(
                title: "出站模式切换失败",
                message: modeMessage,
                usesLiquidGlass: true
            )
            .frame(maxWidth: 680)
            .padding(.horizontal, WorkspaceMetrics.horizontalPadding)
            .padding(.bottom, 18)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if let proxyMessage = viewModel.systemProxyError {
            ErrorBanner(
                title: "系统代理操作失败",
                message: proxyMessage,
                usesLiquidGlass: true
            )
            .frame(maxWidth: 680)
            .padding(.horizontal, WorkspaceMetrics.horizontalPadding)
            .padding(.bottom, 18)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private var kernelStatusColor: Color {
        viewModel.isKernelFileHealthy ? .appPositive : .appNegative
    }

    private var kernelStatusIcon: String {
        viewModel.isKernelFileHealthy ? "checkmark" : "xmark"
    }
}

/// 固定高度布局：所有行的高度总和严格等于可用内容高度。
private struct DashboardLayout {
    let contentWidth: CGFloat
    let columnWidth: CGFloat
    let squareHeight: CGFloat
    let wideWidth: CGFloat
    let columnGap: CGFloat
    let rowGap: CGFloat

    let controlHeight: CGFloat
    let bottomHeight: CGFloat

    init(contentWidth: CGFloat, availableHeight: CGFloat) {
        rowGap = DashboardCardMetrics.gap
        self.contentWidth = contentWidth

        columnGap = rowGap
        squareHeight = DashboardCardMetrics.squareSide
        columnWidth = max(
            0,
            (contentWidth - columnGap * 3) / 4
        )
        wideWidth = columnWidth * 2 + columnGap
        controlHeight = PageLayoutMetrics.cardHeight

        let rowsHeight = max(
            0,
            availableHeight
                - WorkspaceMetrics.contentBottomPadding
                - rowGap * 3
        )
        bottomHeight = max(
            0,
            rowsHeight - squareHeight * 2 - controlHeight
        )
    }
}

struct DashboardView_Previews: PreviewProvider {
    static var previews: some View {
        let appState = AppState()
        DashboardView(viewModel: appState.dashboardViewModel)
            .frame(width: 921, height: 800)
    }
}
