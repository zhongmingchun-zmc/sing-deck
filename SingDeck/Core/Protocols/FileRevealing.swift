import Foundation

@MainActor
protocol FileRevealing {
    func revealInFinder(_ url: URL)
    func open(_ url: URL)
}
