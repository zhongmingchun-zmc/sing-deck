import Combine
import Foundation

/// 代理与内核控制应用服务层，隔离 ViewModel 与底层 SingBoxManager。
///
/// 服务本身不复制内核状态，只转发 `SingBoxManager` 的变更；页面通过计算属性读取
/// 当前值，避免同一状态在多层重复存储。
@MainActor
final class ProxyService: ObservableObject {
    private let manager: any SingBoxManaging
    private var cancellables: Set<AnyCancellable> = []

    var processState: SingBoxProcessState {
        manager.state
    }

    var isBootstrapMode: Bool {
        manager.isBootstrapMode
    }

    var binaryInfo: SingBoxBinaryInfo {
        manager.binaryInfo
    }

    var activeConfigURL: URL {
        manager.activeConfigURL
    }

    var effectiveConfigURL: URL {
        manager.effectiveConfigURL
    }

    var runtimeConfigURL: URL? {
        manager.runtimeConfigURL
    }

    var logStorageErrorMessage: String? {
        manager.logStorageErrorMessage
    }

    var logs: [SingBoxLogEntry] {
        manager.logs
    }

    var logUpdatesPublisher: AnyPublisher<[SingBoxLogEntry], Never> {
        manager.logUpdatesPublisher
    }

    var lastCheckResult: SingBoxCheckResult? {
        manager.lastCheckResult
    }

    var defaultConfigURL: URL {
        manager.defaultConfigURL
    }

    var logFileURL: URL {
        manager.logFileURL
    }

    var appSupportDirectoryURL: URL {
        manager.appSupportDirectoryURL
    }

    /// 供确实需要 Combine 事件流的调用方使用；不额外持有状态副本。
    var statePublisher: AnyPublisher<SingBoxProcessState, Never> {
        manager.statePublisher
    }

    var activeConfigURLPublisher: AnyPublisher<URL, Never> {
        manager.activeConfigURLPublisher
    }

    var effectiveConfigURLPublisher: AnyPublisher<URL, Never> {
        manager.effectiveConfigURLPublisher
    }

    init(manager: any SingBoxManaging) {
        self.manager = manager
        manager.objectWillChangePublisher
            .sink { [weak self] in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
    }

    func refreshCoreInfo() async {
        await manager.refreshBinaryInfo()
    }

    func verifyCoreInfo() async {
        await manager.verifyBinaryInfo()
    }

    func updateActiveConfigURL(_ url: URL) {
        manager.setActiveConfigURL(url)
    }

    func resetActiveConfigURLToDefault() {
        manager.resetActiveConfigURLToDefault()
    }

    @discardableResult
    func validateCurrentConfiguration() async throws -> SingBoxCheckResult {
        try await manager.validateConfiguration(at: nil)
    }

    func startCore() async throws {
        try await manager.start()
    }

    func restartWithActiveRuntimeConfiguration() async throws {
        if manager.state.canStop {
            try await manager.stop()
        }
        do {
            try await manager.start()
        } catch {
            try? await manager.startBootstrap()
            throw error
        }
    }

    func restartWithBootstrapConfiguration() async throws {
        if manager.state.canStop {
            try await manager.stop()
        }
        try await manager.startBootstrap()
    }

    func restartWithCurrentConfiguration() async throws {
        let wasBootstrapMode = manager.isBootstrapMode
        if manager.state.canStop {
            try await manager.stop()
        }
        if wasBootstrapMode {
            try await manager.startBootstrap()
        } else {
            try await manager.start()
        }
    }

    func stopCore() async throws {
        try await manager.stop()
    }

    func clearLogs() {
        manager.clearLogs()
    }

    func terminateCoreSynchronouslyIfNeeded() {
        manager.terminateSynchronouslyIfNeeded()
    }
}
