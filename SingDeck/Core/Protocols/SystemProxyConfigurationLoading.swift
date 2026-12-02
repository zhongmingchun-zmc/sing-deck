import Foundation

protocol SystemProxyConfigurationLoading: Sendable {
    func load(from configURL: URL) throws -> SystemProxyEndpoint
}
