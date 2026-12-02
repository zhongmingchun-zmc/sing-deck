import Foundation

protocol ClashAPIConfigurationLoading: Sendable {
    func load(from configURL: URL) throws -> ClashAPIConfiguration
}
