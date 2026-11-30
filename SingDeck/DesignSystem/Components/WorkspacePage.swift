import SwiftUI

/// 所有工作页共用的尺寸规范。
enum WorkspaceMetrics {
    static let horizontalPadding: CGFloat = 22
    static let headerHeight: CGFloat = 88
    static let contentBottomPadding: CGFloat = 22
    static let cardCornerRadius: CGFloat = 22
}

/// 工作页统一骨架：背景、标题栏位置、左右边距与内容区对齐。
struct WorkspacePage<Leading: View, Trailing: View, Content: View>: View {
    private let title: String
    private let leading: Leading
    private let trailing: Trailing
    private let content: Content

    init(
        title: String,
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.leading = leading()
        self.trailing = trailing()
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(title)
                    .font(.appWorkspaceTitle)
                    .foregroundStyle(Color.appPrimaryText)
                    .lineLimit(1)

                leading

                Spacer(minLength: 8)

                trailing
            }
            .padding(.horizontal, WorkspaceMetrics.horizontalPadding)
            .frame(height: WorkspaceMetrics.headerHeight)

            content
                .frame(
                    minWidth: 0,
                    maxWidth: .infinity,
                    minHeight: 0,
                    maxHeight: .infinity,
                    alignment: .topLeading
                )
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.appPageBackground.ignoresSafeArea(edges: .top))
    }
}

extension WorkspacePage where Leading == EmptyView {
    init(
        title: String,
        @ViewBuilder trailing: () -> Trailing,
        @ViewBuilder content: () -> Content
    ) {
        self.init(
            title: title,
            leading: { EmptyView() },
            trailing: trailing,
            content: content
        )
    }
}

extension WorkspacePage where Leading == EmptyView, Trailing == EmptyView {
    init(
        title: String,
        @ViewBuilder content: () -> Content
    ) {
        self.init(
            title: title,
            leading: { EmptyView() },
            trailing: { EmptyView() },
            content: content
        )
    }
}
