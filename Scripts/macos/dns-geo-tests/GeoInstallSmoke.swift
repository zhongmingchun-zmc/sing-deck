import Foundation

@main
struct GeoInstallSmoke {
    static func main() async {
        do {
            guard CommandLine.arguments.count == 2 else {
                throw SmokeError.message(
                    "用法：geo-install-smoke <SingDeck.app>"
                )
            }
            let appURL = URL(
                fileURLWithPath: CommandLine.arguments[1],
                isDirectory: true
            )
            guard let bundle = Bundle(path: appURL.path) else {
                throw SmokeError.message("无法读取 app bundle：\(appURL.path)")
            }

            let temporaryRoot = URL(
                fileURLWithPath: NSTemporaryDirectory(),
                isDirectory: true
            ).appendingPathComponent(
                "singdeck-geo-install-\(UUID().uuidString)",
                isDirectory: true
            )
            let storage = FileStorage(rootDirectoryURL: temporaryRoot)
            let service = GeoResourceService(
                fileStorage: storage,
                bundle: bundle
            )
            let snapshots = try await service.prepare()

            guard snapshots.count == 4 else {
                throw SmokeError.message(
                    "预期安装 4 个 Geo 资源，实际 \(snapshots.count)"
                )
            }
            for snapshot in snapshots {
                guard snapshot.status == .ready,
                      snapshot.actualSize > 0,
                      FileManager.default.fileExists(
                        atPath: snapshot.fileURL.path
                      ) else {
                    throw SmokeError.message(
                        "Geo 资源安装失败：\(snapshot.id) / \(snapshot.status.rawValue)"
                    )
                }
                print(
                    "PASS  install \(snapshot.id) \(snapshot.actualSize) bytes"
                )
            }
            print("PASS  geo-install \(temporaryRoot.path)")
        } catch {
            fputs("FAIL  \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}

private enum SmokeError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let value):
            return value
        }
    }
}
