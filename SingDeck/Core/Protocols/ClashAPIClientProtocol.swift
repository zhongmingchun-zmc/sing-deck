import Foundation

/// Clash API HTTP 客户端契约，便于测试与替换。
protocol ClashAPIClientProtocol: Sendable {
    func fetchVersion() async throws -> ClashVersionInfo
    func fetchRuntimeConfig() async throws -> ClashRuntimeConfig
    func updateRuntimeMode(_ mode: String) async throws
    func fetchProxies() async throws -> [ProxyNode]
    func selectProxy(group: String, member: String) async throws
    func measureDelay(proxyName: String, testURL: URL, timeoutMilliseconds: Int) async throws -> Int
    func fetchConnections() async throws -> ConnectionsSnapshot
    func closeConnection(id: String) async throws
    func closeAllConnections() async throws
}
