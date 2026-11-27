import SwiftUI

@main
struct SingDeckApp: App {
    @StateObject private var appState = AppState()

    var body: some Scene {
        WindowGroup("SingDeck") {
            MainWindowView()
                .environmentObject(appState)
        }
        .defaultSize(width: 1080, height: 720)
        .windowToolbarStyle(.unified)
    }
}
