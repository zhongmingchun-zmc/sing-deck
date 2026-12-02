import Foundation

protocol ProxyGroupOrderInspecting: Sendable {
    func groupTags(configURL: URL) -> [String]
}
