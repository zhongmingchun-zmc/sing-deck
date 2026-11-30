import Foundation

/// 内核生命周期管理协议，隔离服务层与底层进程管理实现。
@MainActor
protocol SingBoxManaging: AnyObject {
    var state: SingBoxProcessState { get }
    var binaryInfo: SingBoxBinaryInfo { get }
    var activeConfigURL: URL { get }
    var defaultConfigURL: URL { get }
    var logFileURL: URL { get }
    var appSupportDirectoryURL: URL { get }
    var logs: [SingBoxLogEntry] { get }
    var lastCheckResult: SingBoxCheckResult? { get }

    func refreshBinaryInfo() async
    func setActiveConfigURL(_ url: URL)
    func resetActiveConfigURLToDefault()
    func validateConfiguration(at url: URL?) async throws -> SingBoxCheckResult
    func start() async throws
    func stop() async throws
    func clearLogs()
    func terminateSynchronouslyIfNeeded()
}
