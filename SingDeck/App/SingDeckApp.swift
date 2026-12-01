import AppKit
import SwiftUI

@main
struct SingDeckApp: App {
    @NSApplicationDelegateAdaptor(SingDeckAppDelegate.self)
    private var appDelegate

    @StateObject private var appState = AppState()

    var body: some Scene {
        WindowGroup("SingDeck") {
            MainWindowView()
                .environmentObject(appState)
                .onAppear {
                    appDelegate.attach(appState)
                }
        }
        .defaultSize(width: 1130, height: 800)
        .windowResizability(.contentSize)
        .windowToolbarStyle(.unified)
    }
}

@MainActor
private final class SingDeckAppDelegate: NSObject, NSApplicationDelegate {
    private weak var appState: AppState?
    private var isTerminationInProgress = false

    func attach(_ appState: AppState) {
        self.appState = appState
    }

    func applicationShouldTerminate(
        _ sender: NSApplication
    ) -> NSApplication.TerminateReply {
        guard !isTerminationInProgress else {
            return .terminateLater
        }
        guard let appState else {
            return .terminateNow
        }

        isTerminationInProgress = true
        Task { @MainActor [weak self] in
            appState.systemProxyService.beginTermination()
            await appState.systemProxyService.waitForPendingOperations()
            appState.prepareForTermination()
            sender.reply(toApplicationShouldTerminate: true)
            self?.isTerminationInProgress = false
        }
        return .terminateLater
    }
}
