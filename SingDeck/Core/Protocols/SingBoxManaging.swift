import Combine
import Foundation

/// 内核生命周期管理协议，隔离服务层与底层进程管理实现。
///
/// 服务层只依赖本协议读取只读状态、按需订阅状态变化并触发生命周期动作；
/// 具体的 `SingBoxManager` 只在组合根中创建。
@MainActor
protocol SingBoxManaging: AnyObject {
    var state: SingBoxProcessState { get }
    var isBootstrapMode: Bool { get }
    var binaryInfo: SingBoxBinaryInfo { get }
    var activeConfigURL: URL { get }
    var effectiveConfigURL: URL { get }
    var runtimeConfigURL: URL? { get }
    var defaultConfigURL: URL { get }
    var logFileURL: URL { get }
    var appSupportDirectoryURL: URL { get }
    var logs: [SingBoxLogEntry] { get }
    var logUpdatesPublisher: AnyPublisher<[SingBoxLogEntry], Never> { get }
    var logStorageErrorMessage: String? { get }
    var lastCheckResult: SingBoxCheckResult? { get }

    var statePublisher: AnyPublisher<SingBoxProcessState, Never> { get }
    var activeConfigURLPublisher: AnyPublisher<URL, Never> { get }
    var effectiveConfigURLPublisher: AnyPublisher<URL, Never> { get }
    var runtimeConfigURLPublisher: AnyPublisher<URL?, Never> { get }
    var objectWillChangePublisher: AnyPublisher<Void, Never> { get }

    func refreshBinaryInfo() async
    func verifyBinaryInfo() async
    func setActiveConfigURL(_ url: URL)
    func resetActiveConfigURLToDefault()
    func validateConfiguration(at url: URL?) async throws -> SingBoxCheckResult
    func start() async throws
    func startBootstrap() async throws
    func stop() async throws
    func clearLogs()
    func terminateSynchronouslyIfNeeded()
}
