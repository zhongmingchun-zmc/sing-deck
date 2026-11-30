import SwiftUI

/// 设备局域网地址卡片。
struct DashboardNetworkInfoCard: View {
    @ObservedObject var viewModel: DashboardViewModel
    @State private var didCopy = false

    var body: some View {
        DashboardSquareCard {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    DashboardSectionLabel(title: "内网 IP", systemImage: "globe")

                    Spacer(minLength: 4)

                    Button {
                        viewModel.copyLocalIP()
                        didCopy = true
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 1_500_000_000)
                            didCopy = false
                        }
                    } label: {
                        Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                            .font(.system(size: AppDashboardIcon.inline, weight: .medium))
                            .foregroundStyle(
                                didCopy ? Color.appPositive : Color.appSecondaryText
                            )
                            .frame(width: 26, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.localNetworkInfo.ipv4Address == nil)
                    .help(didCopy ? "已复制" : "复制内网 IP")
                }
                .frame(height: 24, alignment: .center)

                Text(viewModel.localNetworkInfo.displayAddress)
                    .dashboardPrimaryMetricStyle()
                    .padding(.top, 12)

                Spacer(minLength: 6)

                HStack(spacing: 4) {
                    Image(systemName: "wifi")
                        .font(.system(size: AppDashboardIcon.inline, weight: .medium))
                    Text(interfaceText)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    Text("设备地址")
                        .foregroundStyle(Color.appTertiaryText)
                }
                .font(AppDashboardType.metadata)
                .foregroundStyle(Color.appSecondaryText)
            }
        }
    }

    private var interfaceText: String {
        guard let interfaceName = viewModel.localNetworkInfo.interfaceName else {
            return "未获取接口"
        }
        return "接口 \(interfaceName)"
    }
}

/// 当前配置摘要卡片。
struct DashboardConfigInfoCard: View {
    @ObservedObject var viewModel: DashboardViewModel
    let onNavigate: (AppSection) -> Void

    var body: some View {
        DashboardSquareCard {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    DashboardSectionLabel(title: "配置", systemImage: "doc.text")

                    Spacer(minLength: 2)

                    Button {
                        viewModel.validateConfiguration()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: AppDashboardIcon.inline, weight: .medium))
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!viewModel.canValidate)
                    .help("使用 sing-box 校验当前配置")

                    Button {
                        onNavigate(.profiles)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: AppDashboardIcon.micro, weight: .semibold))
                            .frame(width: 22, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("打开配置管理")
                }
                .frame(height: 24, alignment: .center)
                .foregroundStyle(Color.appSecondaryText)

                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(viewModel.profiles) { profile in
                            profileRow(profile)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.automatic)
                .padding(.top, 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                HStack(spacing: 5) {
                    Text(viewModel.configFileSizeText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.9)

                    Spacer(minLength: 2)

                    Text(viewModel.configUpdatedText)
                        .foregroundStyle(Color.appTertiaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.9)
                        .layoutPriority(1)
                }
                .font(AppDashboardType.metadata)
                .foregroundStyle(Color.appSecondaryText)
                .monospacedDigit()
            }
        }
    }

    private func profileRow(_ profile: ConfigProfile) -> some View {
        let isActive = profile.id == viewModel.activeProfile?.id

        return Button {
            viewModel.selectProfile(profile)
        } label: {
            HStack(spacing: 6) {
                ZStack {
                    if isActive {
                        validationBadge
                    }
                }
                .frame(width: 16, height: 16)

                Text(profile.displayName)
                    .font(AppDashboardType.cardTitle)
                    .tracking(-0.25)
                    .foregroundStyle(Color.appPrimaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 0)
            }
            .frame(height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(viewModel.isSwitchingProfile)
        .help(isActive ? "当前配置" : "切换到此配置")
    }

    @ViewBuilder
    private var validationBadge: some View {
        switch viewModel.configValidationStyle {
        case .positive:
            ZStack {
                Circle()
                    .fill(Color.appPositive)
                Image(systemName: "checkmark")
                    .font(.system(size: AppDashboardIcon.badgeGlyph, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: 16, height: 16)
            .accessibilityLabel("配置校验通过")

        case .negative:
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: AppDashboardIcon.badge))
                .foregroundStyle(Color.appNegative)
                .accessibilityLabel("配置校验失败")

        case .warning:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: AppDashboardIcon.badge))
                .foregroundStyle(Color.appWarning)

        case .inactive, .info:
            EmptyView()
        }
    }
}

/// 外部服务真实 HTTP 连通性卡片。
struct DashboardServiceStatusCard: View {
    @ObservedObject var viewModel: DashboardViewModel

    var body: some View {
        DashboardSquareCard {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    DashboardSectionLabel(
                        title: "服务状态",
                        systemImage: "waveform.path.ecg"
                    )

                    Spacer(minLength: 2)

                    Button {
                        viewModel.checkServices()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: AppDashboardIcon.inline, weight: .medium))
                            .foregroundStyle(Color.appSecondaryText)
                            .frame(width: 26, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.isCheckingServices)
                    .help("重新检测 HTTP 连通性")
                }
                .frame(height: 24, alignment: .center)

                VStack(spacing: 0) {
                    ForEach(viewModel.serviceResults) { result in
                        serviceRow(result)
                    }
                }
                .padding(.top, 8)

                Spacer(minLength: 4)

                Text("HTTP 连通性，不代表 ICMP 延迟")
                    .font(AppDashboardType.metadata)
                    .foregroundStyle(Color.appTertiaryText)
                    .lineLimit(1)
            }
        }
    }

    private func serviceRow(_ result: ServiceProbeResult) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(serviceDotColor(result.state))
                .frame(width: 6, height: 6)
                .shadow(
                    color: serviceDotColor(result.state).opacity(0.2),
                    radius: 3
                )

            Image(systemName: result.service.systemImage)
                .font(.system(size: AppDashboardIcon.card, weight: .medium))
                .foregroundStyle(Color.appSecondaryText)
                .frame(width: 16)

            serviceStateView(result.state)

            Spacer(minLength: 0)
        }
        .frame(height: 27)
        .help(result.service.title)
        .accessibilityLabel("\(result.service.title) 连通性")
    }

    private func serviceDotColor(_ state: ServiceProbeState) -> Color {
        switch state {
        case .success:
            return .appPositive
        case .failure:
            return .appNegative
        case .idle, .checking:
            return .appTertiaryText
        }
    }

    @ViewBuilder
    private func serviceStateView(_ state: ServiceProbeState) -> some View {
        switch state {
        case .idle:
            Text("未检测")
                .font(AppDashboardType.secondary)
                .foregroundStyle(Color.appTertiaryText)

        case .checking:
            ProgressView()
                .controlSize(.mini)

        case .success(let latency):
            Text("\(latency) ms")
                .font(AppDashboardType.body.weight(.semibold))
                .foregroundStyle(Color.appPrimaryText)
                .monospacedDigit()

        case .failure(let message):
            Text("失败")
                .font(AppDashboardType.secondaryStrong)
                .foregroundStyle(Color.appNegative)
                .help(message)
        }
    }
}

/// SingDeck 与 sing-box 进程真实内存占用。
struct DashboardMemoryInfoCard: View {
    @ObservedObject var viewModel: DashboardViewModel

    var body: some View {
        DashboardSquareCard {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    DashboardSectionLabel(title: "内存信息", systemImage: "memorychip")
                    Spacer(minLength: 4)
                    Text("实时")
                        .font(AppDashboardType.metadata)
                        .foregroundStyle(Color.appTertiaryText)
                }
                .frame(height: 24, alignment: .center)

                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(memoryComponents.value)
                        .dashboardPrimaryMetricStyle()

                    Text(memoryComponents.unit)
                        .font(AppDashboardType.secondary)
                        .foregroundStyle(Color.appSecondaryText)

                    Spacer(minLength: 4)

                    Text(memoryPercentageText)
                        .font(AppDashboardType.metadata)
                        .foregroundStyle(Color.appSecondaryText)
                        .monospacedDigit()
                        .lineLimit(1)
                }
                .padding(.top, 12)

                Spacer(minLength: 6)

                VStack(spacing: 6) {
                    memoryRow(
                        title: "应用",
                        value: viewModel.applicationMemoryText,
                        tint: .appInfo
                    )
                    memoryRow(
                        title: "内核",
                        value: viewModel.coreMemoryText,
                        tint: .appPositive
                    )
                }
            }
        }
    }

    private var memoryComponents: (value: String, unit: String) {
        let parts = viewModel.totalMemoryText
            .split(separator: " ", maxSplits: 1)
            .map(String.init)
        guard parts.count == 2 else {
            return (viewModel.totalMemoryText, "")
        }
        return (parts[0], parts[1])
    }

    private var memoryPercentageText: String {
        String(format: "%.1f%%", viewModel.memoryUsageFraction * 100)
    }

    private func memoryRow(title: String, value: String, tint: Color) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(tint)
                .frame(width: 5, height: 5)

            Text(title)
                .font(AppDashboardType.secondary)
                .foregroundStyle(Color.appSecondaryText)

            Spacer(minLength: 2)

            Text(value)
                .font(AppDashboardType.secondaryStrong)
                .foregroundStyle(Color.appSecondaryText)
                .monospacedDigit()
                .lineLimit(1)
        }
    }
}

private struct DashboardTypographyPreview: View {
    private struct Sample {
        let role: String
        let value: String
        let font: Font
    }

    private let samples: [Sample] = [
        Sample(
            role: "Hero Metric",
            value: "1234 MB/s",
            font: AppDashboardType.heroMetric
        ),
        Sample(
            role: "Standard Metric",
            value: "192.168.100.209",
            font: AppDashboardType.standardMetric
        ),
        Sample(
            role: "Card Title",
            value: "singbox_custom_override_配置_2026",
            font: AppDashboardType.cardTitle
        ),
        Sample(
            role: "Control Title",
            value: "出站模式 · 规则",
            font: AppDashboardType.controlTitle
        ),
        Sample(
            role: "Row Title",
            value: "香港高速 01|BGP|CMCMU · 日本东京 · 新加坡",
            font: AppDashboardType.rowTitle
        ),
        Sample(
            role: "Body",
            value: "启动内核后，连接会显示在这里。",
            font: AppDashboardType.body
        ),
        Sample(
            role: "Secondary",
            value: "HTTP 连通性，不代表 ICMP 延迟",
            font: AppDashboardType.secondary
        ),
        Sample(
            role: "Secondary Strong",
            value: "实时连接 · 共 ↑ 0 KB · ↓ 0 KB",
            font: AppDashboardType.secondaryStrong
        ),
        Sample(
            role: "Metadata",
            value: "34 KB · 已校验 · 2026-11-28 13:55",
            font: AppDashboardType.metadata
        ),
        Sample(
            role: "Micro",
            value: "↑ 1234 KB · ↓ 5678 KB",
            font: AppDashboardType.micro
        )
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Dashboard Typography")
                .font(AppDashboardType.controlTitle)
                .foregroundStyle(Color.appPrimaryText)

            ForEach(Array(samples.enumerated()), id: \.offset) { _, sample in
                VStack(alignment: .leading, spacing: 3) {
                    Text(sample.role)
                        .font(AppDashboardType.metadata)
                        .foregroundStyle(Color.appTertiaryText)

                    Text(sample.value)
                        .font(sample.font)
                        .foregroundStyle(Color.appPrimaryText)
                        .lineLimit(2)
                }
            }
        }
        .padding(24)
        .frame(
            maxWidth: .infinity,
            maxHeight: .infinity,
            alignment: .topLeading
        )
        .background(Color.appBackground)
    }
}

struct DashboardTypographyPreview_Previews: PreviewProvider {
    static var previews: some View {
        DashboardTypographyPreview()
            .frame(width: 1280, height: 800)
            .preferredColorScheme(.light)
            .previewDisplayName("1280×800 Light")

        DashboardTypographyPreview()
            .frame(width: 1280, height: 800)
            .preferredColorScheme(.dark)
            .previewDisplayName("1280×800 Dark")

        DashboardTypographyPreview()
            .frame(width: 1200, height: 780)
            .preferredColorScheme(.light)
            .previewDisplayName("1200×780 Light")

        DashboardTypographyPreview()
            .frame(width: 1200, height: 780)
            .preferredColorScheme(.dark)
            .previewDisplayName("1200×780 Dark")
    }
}
