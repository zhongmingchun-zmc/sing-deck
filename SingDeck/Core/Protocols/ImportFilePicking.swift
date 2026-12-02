import Foundation

enum ImportFileKind: Sendable {
    case profile
    case overrideScript
}

@MainActor
protocol ImportFilePicking {
    func pickFile(kind: ImportFileKind) -> URL?
}
