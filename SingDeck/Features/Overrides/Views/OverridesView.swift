import AppKit
import SwiftUI

/// 覆写管理页：脚本导入、来源刷新、拖动排序、测试与生命周期操作。
struct OverridesView: View {
    @ObservedObject var viewModel: OverridesViewModel

    @State private var isShowingURLSheet = false
    @State private var isShowingAddMenu = false
    @State private var draggedID: UUID?

    var body: some View {
        WorkspacePage(title: "覆写", trailing: { headerActions }) {
            VStack(spacing: 0) {
                if let warning = viewModel.persistenceWarning {
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, PageLayoutMetrics.horizontalPadding)
                        .padding(.vertical, 6)
                }
                content
            }
        }
        .overlay(alignment: .topTrailing) {
            if isShowingAddMenu {
                ZStack(alignment: .topTrailing) {
                    Color.black.opacity(0.001)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(.easeOut(duration: 0.14)) {
                                isShowingAddMenu = false
                            }
                        }

                    PageAddMenuPanel(items: addMenuItems)
                        .padding(.top, PageLayoutMetrics.headerHeight - 12)
                        .padding(.trailing, PageLayoutMetrics.horizontalPadding)
                        .transition(
                            .opacity.combined(
                                with: .scale(
                                    scale: 0.94,
                                    anchor: .topTrailing
                                )
                            )
                        )
                }
            }
        }
        .sheet(item: $viewModel.jsonPreview) { content in
            JSONPreviewSheet(content: content)
        }
        .sheet(isPresented: $isShowingURLSheet) {
            PageLinkImportSheet(
                title: "从链接添加覆写脚本",
                linkLabel: "脚本链接",
                linkPlaceholder: "https://example.com/override.js",
                nameLabel: "名称（可选）",
                namePlaceholder: "留空则使用文件名",
                addButtonTitle: "添加"
            ) { url, name, _ in
                viewModel.importRemoteScript(url: url, name: name)
            }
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
        .alert(
            "确认删除覆写脚本？",
            isPresented: Binding(
                get: { viewModel.pendingDeleteScript != nil },
                set: { if !$0 { viewModel.cancelDeleteScript() } }
            ),
            presenting: viewModel.pendingDeleteScript
        ) { script in
            Button("删除", role: .destructive) {
                viewModel.confirmDeleteScript()
            }
            Button("取消", role: .cancel) {
                viewModel.cancelDeleteScript()
            }
        } message: { script in
            let usage = viewModel.usageCount(for: script)
            if usage > 0 {
                Text("将删除「\(script.name)」并自动备份。当前有 \(usage) 个配置关联此脚本，删除后会解除关联。")
            } else {
                Text("将删除「\(script.name)」。删除前会自动备份到 overrides/backup/。")
            }
        }
        .navigationTitle("")
    }

    private var headerActions: some View {
        LiquidGlassGroup(spacing: 6, usesGlass: true) {
            HStack(spacing: 6) {
                PageGlassIconButton(
                    systemName: "arrow.clockwise",
                    help: "刷新全部脚本来源",
                    isLoading: viewModel.isRefreshingAll
                ) {
                    viewModel.refreshAllScripts()
                }
                .disabled(
                    viewModel.scripts.isEmpty
                        || viewModel.isWorking
                        || viewModel.isRefreshingAll
                )

                PageGlassIconButton(
                    systemName: "plus",
                    help: "添加覆写脚本",
                    isActive: isShowingAddMenu
                ) {
                    withAnimation(.easeOut(duration: 0.14)) {
                        isShowingAddMenu.toggle()
                    }
                }
                .disabled(viewModel.isWorking)
            }
        }
    }

    private var addMenuItems: [PageAddMenuItem] {
        [
            PageAddMenuItem(title: "文件", systemImage: "doc") {
                closeAddMenu()
                viewModel.presentImportPanel()
            },
            PageAddMenuItem(title: "链接", systemImage: "link") {
                closeAddMenu()
                isShowingURLSheet = true
            }
        ]
    }

    @ViewBuilder
    private var content: some View {
        if viewModel.scripts.isEmpty {
            emptyState
        } else {
            GeometryReader { proxy in
                let contentWidth = max(
                    proxy.size.width
                        - PageLayoutMetrics.horizontalPadding * 2,
                    0
                )
                let columnCount = PageCardGridLayout.columns(
                    forWidth: contentWidth
                )

                ScrollView(.vertical) {
                    LazyVGrid(
                        columns: Array(
                            repeating: GridItem(
                                .fixed(PageLayoutMetrics.cardWidth),
                                spacing: PageLayoutMetrics.spacing,
                                alignment: .top
                            ),
                            count: columnCount
                        ),
                        alignment: .leading,
                        spacing: PageLayoutMetrics.spacing
                    ) {
                        ForEach(viewModel.scripts) { script in
                            OverrideScriptCard(
                                script: script,
                                sourceTitle: viewModel.sourceTitle(for: script),
                                usageCount: viewModel.usageCount(for: script),
                                fileSizeText: viewModel.formattedByteSize(script.fileSize),
                                updatedText: viewModel.relativeDate(script.updatedAt),
                                isRefreshing: viewModel.refreshingScriptIDs.contains(script.id),
                                isTesting: viewModel.testingScriptID == script.id,
                                isBusy: viewModel.isBusy
                            )
                            .contextMenu {
                                scriptContextMenu(script)
                            }
                            .onDrag {
                                draggedID = script.id
                                return NSItemProvider(
                                    object: script.id.uuidString as NSString
                                )
                            }
                            .onDrop(
                                of: [.text],
                                delegate: PageReorderDropDelegate(
                                    targetID: script.id,
                                    draggedID: $draggedID,
                                    onMove: viewModel.moveScript,
                                    onCommit: viewModel.commitScriptOrder
                                )
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, PageLayoutMetrics.horizontalPadding)
                    .padding(.bottom, 22)
                }
            }
        }
    }

    @ViewBuilder
    private func scriptContextMenu(_ script: OverrideScript) -> some View {
        Button {
            viewModel.refreshScript(script)
        } label: {
            Label("从来源刷新", systemImage: "arrow.clockwise")
        }
        .disabled(script.source == nil || viewModel.isWorking)

        Button {
            viewModel.testScript(script)
        } label: {
            Label("测试脚本", systemImage: "play.circle")
        }
        .disabled(!viewModel.canTestScripts || viewModel.isWorking)

        Button {
            viewModel.revealScriptInFinder(script)
        } label: {
            Label("在访达中显示", systemImage: "folder")
        }

        Button {
            viewModel.duplicateScript(script)
        } label: {
            Label("复制脚本", systemImage: "plus.square.on.square")
        }
        .disabled(viewModel.isBusy)

        Divider()

        Button {
            viewModel.backupScript(script)
        } label: {
            Label("备份脚本", systemImage: "archivebox")
        }
        .disabled(viewModel.isBusy)

        Button {
            viewModel.openBackupsDirectory()
        } label: {
            Label("打开备份目录", systemImage: "folder.badge.gearshape")
        }

        if !viewModel.backups.isEmpty {
            Menu("从备份恢复") {
                ForEach(viewModel.backups.prefix(10)) { backup in
                    Button(backup.fileName) {
                        viewModel.restoreBackup(backup)
                    }
                }
            }
            .disabled(viewModel.isBusy)
        }

        Divider()

        Button(role: .destructive) {
            viewModel.requestDeleteScript(script)
        } label: {
            Label("删除脚本", systemImage: "trash")
        }
        .disabled(viewModel.isBusy)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "curlybraces")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(Color.appTertiaryText)
                .padding(.bottom, 4)

            Text("还没有覆写脚本")
                .font(.appBody)
                .foregroundStyle(Color.appSecondaryText)

            Text("点右上角的加号，从文件或链接导入。")
                .font(.appSecondaryBody)
                .foregroundStyle(Color.appTertiaryText)

            Text("脚本需定义 function main(config) 并返回配置对象。")
                .font(.appMetadata)
                .foregroundStyle(Color.appTertiaryText)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }

    private func closeAddMenu() {
        withAnimation(.easeOut(duration: 0.14)) {
            isShowingAddMenu = false
        }
    }
}
