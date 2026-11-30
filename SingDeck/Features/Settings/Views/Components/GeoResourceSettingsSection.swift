import SwiftUI

struct GeoResourceSettingsSection: View {
    @ObservedObject var viewModel: SettingsViewModel
    @Binding var isExpanded: Bool

    var body: some View {
        SettingsSectionCard(
            title: "Geo 资源",
            subtitle: "运行时绑定为本地 .srs 规则集",
            systemImage: "globe.asia.australia.fill",
            tint: .appInfo,
            isExpanded: $isExpanded
        ) {
            LiquidGlassGroup(spacing: 6) {
                HStack(spacing: 6) {
                    PageGlassIconButton(
                        systemName: "arrow.triangle.2.circlepath",
                        size: 30,
                        help: "更新全部 Geo 资源",
                        isLoading: viewModel.isUpdatingAllGeo
                    ) {
                        viewModel.updateAllGeoResources()
                    }
                    .disabled(viewModel.isGeoBusy || viewModel.geoResources.isEmpty)

                    PageGlassIconButton(
                        systemName: "folder",
                        size: 30,
                        help: "打开 Geo 目录"
                    ) {
                        viewModel.openGeoDirectory()
                    }
                }
            }
        } content: {
            VStack(alignment: .leading, spacing: 12) {
                summary

                if viewModel.geoResources.isEmpty {
                    loadingOrEmptyState
                } else {
                    LazyVGrid(
                        columns: [
                            GridItem(
                                .fixed(PageLayoutMetrics.cardWidth),
                                spacing: PageLayoutMetrics.spacing
                            ),
                            GridItem(
                                .fixed(PageLayoutMetrics.cardWidth),
                                spacing: PageLayoutMetrics.spacing
                            )
                        ],
                        alignment: .leading,
                        spacing: PageLayoutMetrics.spacing
                    ) {
                        ForEach(viewModel.geoResources) { snapshot in
                            GeoResourceNodeCard(
                                snapshot: snapshot,
                                isUpdating: viewModel.updatingGeoIDs.contains(snapshot.id),
                                isDisabled: viewModel.isGeoBusy
                            ) {
                                viewModel.updateGeoResource(snapshot)
                            } onReveal: {
                                viewModel.revealGeoResource(snapshot)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                if let message = viewModel.geoStatusMessage {
                    Text(message)
                        .font(.appMetadata)
                        .foregroundStyle(Color.appSecondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 10)
                }
            }
        }
    }

    private var summary: some View {
        HStack(spacing: 8) {
            Label(
                "\(viewModel.geoResources.count) 个资源",
                systemImage: "shippingbox"
            )
            .font(.appSecondaryBody)
            .foregroundStyle(Color.appSecondaryText)

            Spacer(minLength: 8)

            Text(Self.byteCountFormatter.string(fromByteCount: viewModel.geoTotalSize))
                .font(.appMetadata.monospacedDigit())
                .foregroundStyle(Color.appTertiaryText)
        }
    }

    private var loadingOrEmptyState: some View {
        HStack(spacing: 8) {
            if viewModel.isRefreshingGeo {
                AppCircularLoader(size: 13, lineWidth: 2, color: .appAccent)
                Text("正在检查 Geo 资源…")
            } else {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(Color.appWarning)
                Text("未能读取 Geo 资源")
            }
        }
        .font(.appSecondaryBody)
        .foregroundStyle(Color.appSecondaryText)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 14)
    }

    private static let byteCountFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()
}

private struct GeoResourceNodeCard: View {
    let snapshot: GeoResourceSnapshot
    let isUpdating: Bool
    let isDisabled: Bool
    let onUpdate: () -> Void
    let onReveal: () -> Void

    var body: some View {
        ManagedResourceCard(
            title: snapshot.resource.tag,
            subtitle: subtitleText,
            isSelected: false,
            showsSelectionIndicator: false,
            subtitleColor: snapshot.resource.lastError == nil
                ? .appTertiaryText
                : .appNegative,
            footerAccessory: AnyView(statusAccessory),
            trailing: AnyView(updateButton),
            trailingReservedWidth: 28,
            accessibilityText: "\(snapshot.resource.tag)，\(snapshot.status.title)"
        )
        .contextMenu {
            Button("在 Finder 中显示", action: onReveal)
            Button("更新此资源", action: onUpdate)
                .disabled(isDisabled)
        }
        .help(helpText)
    }

    private var statusAccessory: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(snapshot.status.color)
                .frame(width: 5, height: 5)

            Text(snapshot.status.title)
                .font(.appBadge)
                .foregroundStyle(snapshot.status.color)
        }
    }

    private var updateButton: some View {
        Button(action: onUpdate) {
            Group {
                if isUpdating {
                    AppCircularLoader(
                        size: 10,
                        lineWidth: 1.5,
                        color: .appAccent
                    )
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.appSecondaryText)
                }
            }
            .frame(width: 22, height: 22)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .help("更新 \(snapshot.resource.tag)")
    }

    private var subtitleText: String {
        if let error = snapshot.resource.lastError {
            return error
        }
        return "\(snapshot.resource.kind.displayName) · \(sizeText)"
    }

    private var helpText: String {
        let updated = snapshot.resource.updatedAt.map(Self.fullDateFormatter.string)
            ?? "尚未记录更新"
        return "\(snapshot.resource.tag)\n\(snapshot.resource.kind.displayName) · \(sizeText)\n更新于 \(updated)"
    }

    private var sizeText: String {
        Self.byteCountFormatter.string(
            fromByteCount: snapshot.actualSize
        )
    }

    private static let byteCountFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    private static let fullDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()
}

private extension GeoResourceKind {
    var displayName: String {
        switch self {
        case .geosite:
            return "Geosite"
        case .geoip:
            return "GeoIP"
        }
    }
}

private extension GeoResourceStatus {
    var title: String {
        switch self {
        case .ready:
            return "正常"
        case .checksumMismatch:
            return "校验不一致"
        case .missing:
            return "缺失"
        case .failed:
            return "失败"
        }
    }

    var color: Color {
        switch self {
        case .ready:
            return .appPositive
        case .checksumMismatch:
            return .appWarning
        case .missing, .failed:
            return .appNegative
        }
    }
}
