import Combine
import Foundation

/// 代理与内核控制应用服务层，隔离 ViewModel 与底层 SingBoxManager。
@MainActor
final class ProxyService: ObservableObject {
    @Published private(set) var processState: SingBoxProcessState
    @Published private(set) var binaryInfo: SingBoxBinaryInfo
    @Published private(set) var activeConfigURL: URL
    @Published private(set) var effectiveConfigURL: URL
    @Published private(set) var runtimeConfigURL: URL?
    @Published private(set) var logs: [SingBoxLogEntry]
    @Published private(set) var lastCheckResult: SingBoxCheckResult?

    private let manager: SingBoxManager
    private var cancellables: Set<AnyCancellable> = []

    var defaultConfigURL: URL {
        manager.defaultConfigURL
    }

    var logFileURL: URL {
        manager.logFileURL
    }

    var appSupportDirectoryURL: URL {
        manager.appSupportDirectoryURL
    }

    init(manager: SingBoxManager) {
        self.manager = manager
        self.processState = manager.state
        self.binaryInfo = manager.binaryInfo
        self.activeConfigURL = manager.activeConfigURL
        self.effectiveConfigURL = manager.effectiveConfigURL
        self.runtimeConfigURL = manager.runtimeConfigURL
        self.logs = manager.logs
        self.lastCheckResult = manager.lastCheckResult

        bindManager()
    }

    func refreshCoreInfo() async {
        await manager.refreshBinaryInfo()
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

    func stopCore() async throws {
        try await manager.stop()
    }

    func clearLogs() {
        manager.clearLogs()
    }

    func terminateCoreSynchronouslyIfNeeded() {
        manager.terminateSynchronouslyIfNeeded()
    }

    private func bindManager() {
        manager.$state
            .sink { [weak self] newState in
                self?.processState = newState
            }
            .store(in: &cancellables)

        manager.$binaryInfo
            .sink { [weak self] newInfo in
                self?.binaryInfo = newInfo
            }
            .store(in: &cancellables)

        manager.$activeConfigURL
            .sink { [weak self] newURL in
                self?.activeConfigURL = newURL
            }
            .store(in: &cancellables)

        manager.$effectiveConfigURL
            .sink { [weak self] newURL in
                self?.effectiveConfigURL = newURL
            }
            .store(in: &cancellables)

        manager.$runtimeConfigURL
            .sink { [weak self] newURL in
                self?.runtimeConfigURL = newURL
            }
            .store(in: &cancellables)

        manager.$logs
            .sink { [weak self] newLogs in
                self?.logs = newLogs
            }
            .store(in: &cancellables)

        manager.$lastCheckResult
            .sink { [weak self] newResult in
                self?.lastCheckResult = newResult
            }
            .store(in: &cancellables)
    }
}
