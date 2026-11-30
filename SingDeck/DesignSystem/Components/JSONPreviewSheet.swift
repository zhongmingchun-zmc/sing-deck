import AppKit
import SwiftUI

/// JSON 预览弹窗内容，供配置运行时查看与覆写测试复用。
struct JSONPreviewContent: Identifiable {
    let id = UUID()
    let title: String
    let subtitle: String
    let jsonText: String
    var badge: String?
}

/// 使用 AppKit 原生文本视图展示只读、可搜索、可复制的格式化 JSON。
struct JSONPreviewSheet: View {
    let content: JSONPreviewContent

    @Environment(\.dismiss) private var dismiss
    @State private var didCopy = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            JSONTextView(text: content.jsonText)
                .background(Color(nsColor: .textBackgroundColor))
        }
        .frame(minWidth: 720, idealWidth: 860, minHeight: 500, idealHeight: 640)
        .background(Color.appPageBackground)
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(content.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.appPrimaryText)
                        .lineLimit(1)

                    if let badge = content.badge {
                        Text(badge)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(Color.appAccent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(
                                Capsule()
                                    .fill(Color.appAccent.opacity(0.1))
                            )
                    }
                }

                Text(content.subtitle)
                    .font(.appSecondaryBody)
                    .foregroundStyle(Color.appSecondaryText)
                    .lineLimit(1)
            }

            Spacer(minLength: 12)

            Button {
                copyAll()
            } label: {
                Label(
                    didCopy ? "已复制" : "复制全部",
                    systemImage: didCopy ? "checkmark" : "doc.on.doc"
                )
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])

            Button("关闭") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 18)
        .frame(height: 58)
    }

    private func copyAll() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(content.jsonText, forType: .string)
        withAnimation(.easeOut(duration: 0.15)) {
            didCopy = true
        }

        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            withAnimation(.easeOut(duration: 0.15)) {
                didCopy = false
            }
        }
    }
}

/// 只读 NSTextView 包装，支持横向滚动、查找和原生文本选择。
private struct JSONTextView: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor

        guard let textView = scrollView.documentView as? NSTextView else {
            return scrollView
        }
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.usesFindBar = true
        textView.allowsUndo = false
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.textColor = .labelColor
        textView.backgroundColor = .textBackgroundColor
        textView.textContainerInset = NSSize(width: 14, height: 12)
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.isHorizontallyResizable = true
        textView.textContainer?.containerSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.textContainer?.widthTracksTextView = false
        textView.string = text

        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView,
              textView.string != text else {
            return
        }
        textView.string = text
    }
}
