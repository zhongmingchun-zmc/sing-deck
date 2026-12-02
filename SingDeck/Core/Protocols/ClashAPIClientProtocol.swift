import Foundation

/// Clash API 客户端工厂，测试时可注入 fake 实现。
typealias ClashAPIClientFactory = (ClashAPIConfiguration) -> any ClashAPIClientProtocol

/// Clash API HTTP 客户端契约，便于测试与替换。
protocol ClashAPIClientProtocol: Sendable {
    func fetchVersion() async throws -> ClashVersionInfo
    func fetchRuntimeConfig() async throws -> ClashRuntimeConfig
    func updateRuntimeMode(_ mode: String) async throws
    func fetchProxies() async throws -> [ProxyNode]
    func selectProxy(group: String, member: String) async throws
    func measureDelay(proxyName: String, testURL: URL, timeoutMilliseconds: Int) async throws -> Int
    func measureGroupDelay(groupName: String, timeoutMilliseconds: Int) async throws -> [String: Int]
    func fetchConnections() async throws -> ConnectionsSnapshot
    func closeConnection(id: String) async throws
    func closeAllConnections() async throws
}
