import SwiftUI

struct DNSOverrideSettingsSection: View {
    @ObservedObject var viewModel: SettingsViewModel
    @Binding var isExpanded: Bool

    var body: some View {
        SettingsSectionCard(
            title: "DNS 覆写",
            subtitle: "受控的 Real IP / FakeIP DNS 配置",
            systemImage: "network.badge.shield.half.filled",
            tint: .appPositive,
            isExpanded: $isExpanded
        ) {
            Toggle("DNS 覆写", isOn: $viewModel.dnsEnabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(!viewModel.canEnableDNS || viewModel.isDNSBusy)
                .help(viewModel.dnsEnabled ? "关闭 DNS 覆写" : "启用 DNS 覆写")
        } content: {
            VStack(alignment: .leading, spacing: 12) {
                if !viewModel.requiredGeoReady {
                    inlineWarning(
                        "必需的 geosite-cn / geosite-geolocation-!cn 尚不可用。请先在左侧更新或修复 Geo 资源。"
                    )
                }

                modeRow

                if viewModel.dnsModeSelection == .fakeIP {
                    fakeIPOptions
                }

                DNSURIField(
                    title: "国内 DNS",
                    subtitle: "geosite-cn 命中的域名",
                    text: $viewModel.domesticURI,
                    placeholder: "223.5.5.5",
                    isDisabled: !viewModel.dnsEnabled || viewModel.isDNSBusy
                )

                DNSURIField(
                    title: "国外 DNS",
                    subtitle: "geosite-geolocation-!cn 命中的域名",
                    text: $viewModel.foreignURI,
                    placeholder: "https://dns.google/dns-query",
                    isDisabled: !viewModel.dnsEnabled || viewModel.isDNSBusy
                )

                DNSURIField(
                    title: "默认 DNS",
                    subtitle: "兜底解析与 route.default_domain_resolver",
                    text: $viewModel.defaultURI,
                    placeholder: "1.1.1.1",
                    isDisabled: !viewModel.dnsEnabled || viewModel.isDNSBusy
                )

                advancedOptions

                if !viewModel.dnsWarnings.isEmpty {
                    warningList
                }

                footer
            }
        }
    }

    private var modeRow: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("解析模式")
                    .font(.appSecondaryBody.weight(.semibold))
                Text(
                    viewModel.dnsModeSelection == .fakeIP
                        ? "国外 A/AAAA 使用 FakeIP，其他查询仍走真实 DNS"
                        : "国内、国外和默认域名均返回真实 DNS 结果"
                )
                    .font(.appMetadata)
                    .foregroundStyle(Color.appSecondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            Picker(
                "解析模式",
                selection: Binding(
                    get: { viewModel.dnsModeSelection },
                    set: { viewModel.setDNSMode($0) }
                )
            ) {
                ForEach(DNSModeSelection.allCases) { selection in
                    Text(selection.title).tag(selection)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 188)
            .disabled(!viewModel.dnsEnabled || viewModel.isDNSBusy)
        }
    }

    private var fakeIPOptions: some View {
        VStack(alignment: .leading, spacing: 8) {
            DNSRangeField(
                title: "IPv4 范围",
                placeholder: "198.18.0.0/15",
                text: $viewModel.fakeIPv4Range,
                isDisabled: !viewModel.dnsEnabled || viewModel.isDNSBusy
            )

            DNSRangeField(
                title: "IPv6 范围（可选）",
                placeholder: "2001:2::/48",
                text: $viewModel.fakeIPv6Range,
                isDisabled: !viewModel.dnsEnabled || viewModel.isDNSBusy
            )

            Label(
                "仅 A/AAAA 走 FakeIP；HTTPS、SVCB 等查询继续使用真实 DNS。",
                systemImage: "arrow.triangle.branch"
            )
            .font(.appMetadata)
            .foregroundStyle(Color.appTertiaryText)
            .fixedSize(horizontal: false, vertical: true)

            Label(
                "保存时自动启用 experimental.cache_file，已有缓存路径会保留。",
                systemImage: "externaldrive.fill.badge.checkmark"
            )
            .font(.appMetadata)
            .foregroundStyle(Color.appTertiaryText)
            .fixedSize(horizontal: false, vertical: true)

            Label(
                "修改范围后需要重启内核，已有连接会失效；直连出口会使 FakeIP 失效。",
                systemImage: "exclamationmark.triangle.fill"
            )
            .font(.appMetadata)
            .foregroundStyle(Color.appWarning)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                .fill(Color.appInfo.opacity(0.06))
        )
    }

    private var advancedOptions: some View {
        DisclosureGroup(isExpanded: $viewModel.isAdvancedExpanded) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("DNS 解析策略")
                            .font(.appSecondaryBody)
                        Text("应用到国内、国外和默认 DNS 服务器。")
                            .font(.appMetadata)
                            .foregroundStyle(Color.appTertiaryText)
                    }

                    Spacer(minLength: 8)

                    Picker("DNS 解析策略", selection: $viewModel.strategySelection) {
                        ForEach(DNSStrategySelection.allCases) { selection in
                            Text(selection.title).tag(selection)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 176)
                    .disabled(!viewModel.dnsEnabled || viewModel.isDNSBusy)
                }

                SettingsRow(
                    title: "DNS 出站策略",
                    subtitle: "自动：国内 DNS 直连，国外 DNS 仅在 route.final 为代理时跟随该出站。",
                    systemImage: "arrow.triangle.branch"
                ) {
                    Text("自动")
                        .font(.appSecondaryBody)
                        .foregroundStyle(Color.appSecondaryText)
                }

                SettingsRow(
                    title: "主机名引导",
                    subtitle: "DoH / DoT / DoQ 使用主机名时默认通过 singdeck-dns-local 解析。",
                    systemImage: "lock.shield"
                ) {
                    Text("本地 DNS")
                        .font(.appSecondaryBody)
                        .foregroundStyle(Color.appSecondaryText)
                }
            }
            .padding(.top, 10)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 11, weight: .semibold))
                Text("高级选项")
                    .font(.appSecondaryBody.weight(.medium))
            }
            .foregroundStyle(Color.appSecondaryText)
        }
    }

    private var warningList: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(viewModel.dnsWarnings.enumerated()), id: \.offset) { _, warning in
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.appMetadata)
                    .foregroundStyle(Color.appWarning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: AppRadius.control, style: .continuous)
                .fill(Color.appWarning.opacity(0.08))
        )
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "doc.text")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.appTertiaryText)

                Text("当前配置：\(viewModel.activeConfigurationName)")
                    .font(.appMetadata)
                    .foregroundStyle(Color.appTertiaryText)
                    .lineLimit(1)
            }

            if let message = viewModel.dnsStatusMessage {
                Label(message, systemImage: "checkmark.circle")
                    .font(.appMetadata)
                    .foregroundStyle(Color.appPositive)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if viewModel.needsRestart {
                HStack(spacing: 10) {
                    Label(
                        "设置已保存，等待重启内核后生效。",
                        systemImage: "arrow.clockwise.circle"
                    )
                    .font(.appMetadata)
                    .foregroundStyle(Color.appWarning)

                    Spacer(minLength: 8)

                    Button("重启内核以应用") {
                        viewModel.restartCoreToApplyDNS()
                    }
                    .controlSize(.small)
                    .disabled(viewModel.isDNSBusy || !viewModel.isCoreRunning)
                }
                .padding(10)
                .background(
                    RoundedRectangle(
                        cornerRadius: AppRadius.control,
                        style: .continuous
                    )
                    .fill(Color.appWarning.opacity(0.08))
                )
            }

            HStack(spacing: 8) {
                Button("恢复默认") {
                    viewModel.resetDNSSettings()
                }
                .controlSize(.small)
                .disabled(viewModel.isDNSBusy)

                Spacer(minLength: 8)

                Button {
                    viewModel.previewDNS()
                } label: {
                    HStack(spacing: 5) {
                        if viewModel.isPreviewingDNS {
                            AppCircularLoader(
                                size: 11,
                                lineWidth: 1.8,
                                color: .appAccent
                            )
                        } else {
                            Image(systemName: "doc.text.magnifyingglass")
                        }
                        Text("预览")
                    }
                }
                .controlSize(.small)
                .disabled(viewModel.isDNSBusy)

                Button {
                    viewModel.saveDNS()
                } label: {
                    HStack(spacing: 5) {
                        if viewModel.isSavingDNS && !viewModel.isRestartingCore {
                            AppCircularLoader(
                                size: 11,
                                lineWidth: 1.8,
                                color: .white
                            )
                        }
                        Text("保存")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(viewModel.isDNSBusy)

                if viewModel.isCoreRunning {
                    Button {
                        viewModel.saveDNS(restartCore: true)
                    } label: {
                        HStack(spacing: 5) {
                            if viewModel.isRestartingCore {
                                AppCircularLoader(
                                    size: 11,
                                    lineWidth: 1.8,
                                    color: .appAccent
                                )
                            }
                            Text("保存并重启")
                        }
                    }
                    .controlSize(.small)
                    .disabled(viewModel.isDNSBusy)
                }
            }
        }
        .padding(.top, 2)
    }

    private func inlineWarning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.appMetadata)
            .foregroundStyle(Color.appWarning)
            .fixedSize(horizontal: false, vertical: true)
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(
                    cornerRadius: AppRadius.control,
                    style: .continuous
                )
                .fill(Color.appWarning.opacity(0.08))
            )
    }
}

private struct DNSURIField: View {
    let title: String
    let subtitle: String
    @Binding var text: String
    let placeholder: String
    let isDisabled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.appSecondaryBody.weight(.semibold))

                Text(subtitle)
                    .font(.appMetadata)
                    .foregroundStyle(Color.appTertiaryText)
                    .lineLimit(1)
            }

            TextField(placeholder, text: $text)
                .textFieldStyle(.roundedBorder)
                .font(.appMonospaced)
                .disabled(isDisabled)
        }
    }
}

private struct DNSRangeField: View {
    let title: String
    let placeholder: String
    @Binding var text: String
    let isDisabled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.appMetadata.weight(.semibold))
                .foregroundStyle(Color.appSecondaryText)

            TextField(placeholder, text: $text)
                .textFieldStyle(.roundedBorder)
                .font(.appMonospaced)
                .disabled(isDisabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
