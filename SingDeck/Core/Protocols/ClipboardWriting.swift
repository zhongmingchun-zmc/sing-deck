import Foundation

@MainActor
protocol ClipboardWriting {
    func writeString(_ text: String)
}
