import AppKit

@MainActor
struct SystemClipboardWriter: ClipboardWriting {
    func writeString(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
