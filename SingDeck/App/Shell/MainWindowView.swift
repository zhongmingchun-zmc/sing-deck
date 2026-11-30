import AppKit
import SwiftUI

/// 应用主窗口：左侧导航 + 右侧详情。
struct MainWindowView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        NavigationSplitView {
            SidebarView(selection: $appState.selection)
                .navigationSplitViewColumnWidth(min: 192, ideal: 208, max: 260)
        } detail: {
            AppRouter.destination(for: appState.selection ?? .dashboard, appState: appState)
        }
        .navigationSplitViewStyle(.balanced)
        .toolbarBackground(.hidden, for: .windowToolbar)
        .toolbar(.visible, for: .windowToolbar)
        .frame(width: 1130, height: 800)
        .background {
            WindowChromeConfigurator()
        }
    }
}

/// 统一窗口顶部与内容区域，移除系统标题栏分隔线。
private struct WindowChromeConfigurator: NSViewRepresentable {
    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.attach(to: nsView)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class Coordinator {
        private weak var hostView: NSView?
        private weak var window: NSWindow?
        private weak var lockedWindow: NSWindow?
        private weak var splitView: NSSplitView?
        private let dividerMask = SplitDividerMaskView()
        private var observers: [NSObjectProtocol] = []

        private static let defaultContentSize = NSSize(
            width: 1130,
            height: 800
        )

        func attach(to view: NSView) {
            hostView = view
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let window = view?.window else { return }
                self.configure(window)
            }
        }

        func detach() {
            observers.forEach {
                NotificationCenter.default.removeObserver($0)
            }
            observers = []
            dividerMask.removeFromSuperview()
            hostView = nil
            lockedWindow = nil
            splitView = nil
            window = nil
        }

        private func configure(_ window: NSWindow) {
            self.window = window
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            window.titleVisibility = .hidden
            lockWindowSizeIfNeeded(window)

            guard let contentView = window.contentView,
                  let splitView = findSplitView(in: contentView) else {
                return
            }

            if self.splitView !== splitView {
                observers.forEach {
                    NotificationCenter.default.removeObserver($0)
                }
                observers = []
                self.splitView = splitView

                splitView.postsFrameChangedNotifications = true
                splitView.arrangedSubviews.forEach {
                    $0.postsFrameChangedNotifications = true
                }

                let center = NotificationCenter.default
                observers = [
                    center.addObserver(
                        forName: NSWindow.didResizeNotification,
                        object: window,
                        queue: .main
                    ) { [weak self] _ in
                        self?.updateDividerMask()
                    },
                    center.addObserver(
                        forName: NSView.frameDidChangeNotification,
                        object: splitView,
                        queue: .main
                    ) { [weak self] _ in
                        self?.updateDividerMask()
                    },
                    center.addObserver(
                        forName: NSSplitView.didResizeSubviewsNotification,
                        object: splitView,
                        queue: .main
                    ) { [weak self] _ in
                        self?.updateDividerMask()
                    }
                ]
                observers += splitView.arrangedSubviews.map { subview in
                    center.addObserver(
                        forName: NSView.frameDidChangeNotification,
                        object: subview,
                        queue: .main
                    ) { [weak self] _ in
                        self?.updateDividerMask()
                    }
                }
            }

            if dividerMask.superview !== contentView {
                contentView.addSubview(
                    dividerMask,
                    positioned: .above,
                    relativeTo: nil
                )
            }

            updateDividerMask()
        }

        private func lockWindowSizeIfNeeded(_ window: NSWindow) {
            window.styleMask.remove(.resizable)
            window.collectionBehavior.remove(.fullScreenPrimary)
            window.standardWindowButton(.zoomButton)?.isEnabled = false

            guard lockedWindow !== window else { return }
            lockedWindow = window

            guard let screen = window.screen ?? NSScreen.main else {
                return
            }

            let target = Self.defaultWindowFrame(
                for: window,
                on: screen
            )
            window.minSize = target.size
            window.maxSize = target.size
            window.setFrame(target, display: true, animate: false)
        }

        private static func defaultWindowFrame(
            for window: NSWindow,
            on screen: NSScreen
        ) -> NSRect {
            let contentSize = window.contentLayoutRect.size
            let chromeWidth = window.frame.width - contentSize.width
            let chromeHeight = window.frame.height - contentSize.height
            let size = NSSize(
                width: defaultContentSize.width + chromeWidth,
                height: defaultContentSize.height + chromeHeight
            )
            let visibleFrame = screen.visibleFrame
            return NSRect(
                x: visibleFrame.midX - size.width / 2,
                y: visibleFrame.midY - size.height / 2,
                width: size.width,
                height: size.height
            )
        }

        private func updateDividerMask() {
            guard let splitView,
                  let contentView = window?.contentView,
                  let sidebar = splitView.arrangedSubviews.first,
                  splitView.arrangedSubviews.count > 1 else {
                dividerMask.isHidden = true
                return
            }

            let isSidebarCollapsed =
                sidebar.isHidden
                || splitView.isSubviewCollapsed(sidebar)
                || sidebar.frame.width < 1
            guard !isSidebarCollapsed else {
                dividerMask.isHidden = true
                return
            }

            let dividerX = splitView.convert(
                NSPoint(x: sidebar.frame.maxX, y: 0),
                to: contentView
            ).x
            guard dividerX > 1,
                  dividerX < contentView.bounds.width - 1 else {
                dividerMask.isHidden = true
                return
            }

            dividerMask.isHidden = false
            dividerMask.frame = NSRect(
                x: dividerX - 1,
                y: 0,
                width: 3,
                height: contentView.bounds.height
            )
            dividerMask.needsDisplay = true
        }

        private func findSplitView(in view: NSView) -> NSSplitView? {
            if let splitView = view as? NSSplitView {
                return splitView
            }
            for subview in view.subviews {
                if let splitView = findSplitView(in: subview) {
                    return splitView
                }
            }
            return nil
        }
    }
}

private final class SplitDividerMaskView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        let gradient = NSGradient(
            colors: [
                NSColor.windowBackgroundColor,
                NSColor.textBackgroundColor
            ]
        )
        gradient?.draw(in: bounds, angle: 0)
    }
}

struct MainWindowView_Previews: PreviewProvider {
    static var previews: some View {
        MainWindowView()
            .environmentObject(AppState())
    }
}
