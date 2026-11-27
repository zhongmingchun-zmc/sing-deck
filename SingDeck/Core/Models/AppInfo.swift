import Foundation

/// 应用自身的基础信息，来源于应用 Bundle。
struct AppInfo: Equatable {
    let name: String
    let version: String
    let buildNumber: String
    let bundleIdentifier: String

    /// 形如 `0.1.0 (1)` 的展示文本。
    var versionDisplay: String {
        buildNumber.isEmpty ? version : "\(version) (\(buildNumber))"
    }

    static let current = AppInfo(bundle: .main)

    init(bundle: Bundle) {
        name = bundle.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "SingDeck"
        version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        buildNumber = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        bundleIdentifier = bundle.bundleIdentifier ?? "—"
    }
}
