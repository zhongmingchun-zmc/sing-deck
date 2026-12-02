import Combine
import Foundation
import XCTest

/// 每个用例独占临时目录，禁止使用应用的真实数据目录。
final class TemporaryTestStorage {
    let storage: FileStorage

    init() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SingDeckTests-\(UUID().uuidString)", isDirectory: true)
        storage = FileStorage(rootDirectoryURL: root)
        try storage.ensureDirectoriesExist()
    }

    func remove() {
        XCTAssertNoThrow(try FileManager.default.removeItem(at: storage.rootDirectoryURL))
    }
}

/// 只在测试模块中模拟状态与动作，不启动内核进程。
@MainActor
final class FakeSingBoxManager: ObservableObject, SingBoxManaging {
    @Published var state: SingBoxProcessState = .stopped
    @Published var isBootstrapMode = false
    @Published var binaryInfo: SingBoxBinaryInfo
    @Published var activeConfigURL: URL
    @Published var effectiveConfigURL: URL
    @Published var runtimeConfigURL: URL?
    var logs: [SingBoxLogEntry] = [] {
        didSet {
            logUpdatesSubject.send(logs)
        }
    }
    private let logUpdatesSubject = PassthroughSubject<[SingBoxLogEntry], Never>()
    var logStorageErrorMessage: String?
    @Published var lastCheckResult: SingBoxCheckResult?

    let defaultConfigURL: URL
    let bootstrapConfigURL: URL
    let logFileURL: URL
    let appSupportDirectoryURL: URL
    var refreshCount = 0
    var startCount = 0
    var stopCount = 0
    var terminateCount = 0
    var validatedURLs: [URL?] = []
    var startError: SingBoxError?
    /// 让 start() 先失败指定次数再恢复成功，模拟「新配置启动失败 → 回滚后旧内核恢复」。
    var startFailuresRemaining = 0

    init(storage: FileStorage) {
        defaultConfigURL = storage.defaultActiveConfigURL
        bootstrapConfigURL = storage.bootstrapConfigURL
        activeConfigURL = storage.defaultActiveConfigURL
        effectiveConfigURL = storage.defaultActiveConfigURL
        logFileURL = storage.singBoxLogFileURL
        appSupportDirectoryURL = storage.rootDirectoryURL
        binaryInfo = SingBoxBinaryInfo(
            executableURL: storage.singBoxExecutableURL,
            exists: false,
            isExecutable: false,
            version: nil,
            rawVersionOutput: nil,
            errorMessage: nil
        )
    }

    var statePublisher: AnyPublisher<SingBoxProcessState, Never> {
        $state.eraseToAnyPublisher()
    }

    var activeConfigURLPublisher: AnyPublisher<URL, Never> {
        $activeConfigURL.eraseToAnyPublisher()
    }

    var effectiveConfigURLPublisher: AnyPublisher<URL, Never> {
        $effectiveConfigURL.eraseToAnyPublisher()
    }

    var runtimeConfigURLPublisher: AnyPublisher<URL?, Never> {
        $runtimeConfigURL.eraseToAnyPublisher()
    }

    var logUpdatesPublisher: AnyPublisher<[SingBoxLogEntry], Never> {
        logUpdatesSubject.eraseToAnyPublisher()
    }

    var objectWillChangePublisher: AnyPublisher<Void, Never> {
        objectWillChange.eraseToAnyPublisher()
    }

    func refreshBinaryInfo() async {
        refreshCount += 1
    }

    func verifyBinaryInfo() async {
        refreshCount += 1
    }

    func setActiveConfigURL(_ url: URL) {
        activeConfigURL = url
        effectiveConfigURL = url
        runtimeConfigURL = nil
        lastCheckResult = nil
    }

    func resetActiveConfigURLToDefault() {
        setActiveConfigURL(defaultConfigURL)
    }

    func validateConfiguration(at url: URL?) async throws -> SingBoxCheckResult {
        validatedURLs.append(url)
        let result = SingBoxCheckResult(
            isValid: true,
            exitCode: 0,
            configPath: (url ?? activeConfigURL).path,
            output: "测试校验结果"
        )
        lastCheckResult = result
        return result
    }

    func start() async throws {
        startCount += 1
        isBootstrapMode = false
        if startFailuresRemaining > 0 {
            startFailuresRemaining -= 1
            state = .failed("模拟内核启动失败")
            throw SingBoxError.launchFailed("模拟内核启动失败")
        }
        state = .starting
        if let startError {
            state = .failed(startError.localizedDescription)
            throw startError
        }
        state = .running(pid: 42, startedAt: Date(timeIntervalSince1970: 1))
    }

    func startBootstrap() async throws {
        startCount += 1
        isBootstrapMode = true
        runtimeConfigURL = nil
        effectiveConfigURL = bootstrapConfigURL
        state = .starting
        state = .running(pid: 42, startedAt: Date(timeIntervalSince1970: 1))
    }

    func stop() async throws {
        stopCount += 1
        state = .stopping
        state = .stopped
    }

    func clearLogs() {
        logs = []
    }

    func emitLog(_ entry: SingBoxLogEntry) {
        logs.append(entry)
    }

    func terminateSynchronouslyIfNeeded() {
        terminateCount += 1
        state = .stopped
    }
}

/// 记录内核重启协调调用次数，验证 ProfileService 正确划分事务边界。
@MainActor
final class FakeSystemProxyCoordinator: SystemProxyCoordinating {
    private(set) var beginCount = 0
    private(set) var endCount = 0

    func beginCoreRestart() {
        beginCount += 1
    }

    func endCoreRestartAndReapply() async {
        endCount += 1
    }
}

/// 主Actor 轮询等待异步回调（如 publisher 驱动的恢复逻辑）完成。
@MainActor
func waitUntil(
    timeoutSeconds: TimeInterval = 2,
    _ condition: () -> Bool
) async -> Bool {
    let deadline = Date().addingTimeInterval(timeoutSeconds)
    while Date() < deadline {
        if condition() {
            return true
        }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return condition()
}

/// 内存版 systemsetup 客户端：记录 apply/restore 调用，验证系统代理在切换期间的行为。
final class FakeSystemProxyClient: SystemProxyClientProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var states: [String: SystemProxyServiceState]
    private var serviceList: [SystemProxyNetworkService]
    private var shouldFailApply = false
    private var appliedEndpointList: [SystemProxyEndpoint] = []
    private var restoredStateBatches: [[SystemProxyServiceState]] = []
    private var networkServicesCallCount = 0

    init(services: [SystemProxyServiceState]) {
        states = Dictionary(uniqueKeysWithValues: services.map { ($0.serviceName, $0) })
        serviceList = services.map { SystemProxyNetworkService(name: $0.serviceName, isEnabled: true) }
    }

    var appliedEndpoints: [SystemProxyEndpoint] {
        lock.lock(); defer { lock.unlock() }
        return appliedEndpointList
    }

    var restoredBatches: [[SystemProxyServiceState]] {
        lock.lock(); defer { lock.unlock() }
        return restoredStateBatches
    }

    var applyShouldFail: Bool {
        get { lock.lock(); defer { lock.unlock() }; return shouldFailApply }
        set { lock.lock(); defer { lock.unlock() }; shouldFailApply = newValue }
    }

    var networkServicesCalls: Int {
        lock.lock(); defer { lock.unlock() }
        return networkServicesCallCount
    }

    func networkServices() async throws -> [SystemProxyNetworkService] {
        lock.lock(); defer { lock.unlock() }
        networkServicesCallCount += 1
        return serviceList
    }

    func networkServicesSynchronously() throws -> [SystemProxyNetworkService] {
        lock.lock(); defer { lock.unlock() }
        return serviceList
    }

    func readServiceState(named serviceName: String) async throws -> SystemProxyServiceState {
        try readServiceStateSynchronously(named: serviceName)
    }

    func readServiceStateSynchronously(named serviceName: String) throws -> SystemProxyServiceState {
        lock.lock(); defer { lock.unlock() }
        if let state = states[serviceName] {
            return state
        }
        throw SystemProxyError.commandFailed(
            command: "networksetup",
            exitCode: 1,
            output: "测试中未配置网络服务 \(serviceName)"
        )
    }

    func apply(_ endpoint: SystemProxyEndpoint, to serviceNames: [String]) async throws {
        lock.lock()
        defer { lock.unlock() }
        if shouldFailApply {
            throw SystemProxyError.commandFailed(
                command: "networksetup",
                exitCode: 1,
                output: "测试注入的 apply 失败"
            )
        }
        appliedEndpointList.append(endpoint)
        for name in serviceNames {
            let base = states[name] ?? Self.disabledState(name)
            states[name] = Self.managedState(from: base, endpoint: endpoint)
        }
    }

    func restore(_ restoredStates: [SystemProxyServiceState]) async throws {
        lock.lock()
        restoredStateBatches.append(restoredStates)
        for state in restoredStates {
            states[state.serviceName] = state
        }
        lock.unlock()
    }

    func restoreSynchronously(_ restoredStates: [SystemProxyServiceState]) throws {
        lock.lock()
        restoredStateBatches.append(restoredStates)
        for state in restoredStates {
            states[state.serviceName] = state
        }
        lock.unlock()
    }

    private static func disabledState(_ name: String) -> SystemProxyServiceState {
        SystemProxyServiceState(
            serviceName: name,
            web: SystemProxyProtocolState(isEnabled: false, server: nil, port: nil, requiresAuthentication: false),
            secureWeb: SystemProxyProtocolState(isEnabled: false, server: nil, port: nil, requiresAuthentication: false),
            socks: SystemProxyProtocolState(isEnabled: false, server: nil, port: nil, requiresAuthentication: false),
            autoProxyURL: nil,
            autoProxyEnabled: false,
            autoDiscoveryEnabled: false
        )
    }

    private static func managedState(
        from base: SystemProxyServiceState,
        endpoint: SystemProxyEndpoint
    ) -> SystemProxyServiceState {
        var web = base.web
        var secureWeb = base.secureWeb
        var socks = base.socks
        if endpoint.supportsHTTP {
            web = SystemProxyProtocolState(isEnabled: true, server: endpoint.host, port: endpoint.port, requiresAuthentication: false)
            secureWeb = SystemProxyProtocolState(isEnabled: true, server: endpoint.host, port: endpoint.port, requiresAuthentication: false)
        }
        if endpoint.supportsSOCKS {
            socks = SystemProxyProtocolState(isEnabled: true, server: endpoint.host, port: endpoint.port, requiresAuthentication: false)
        }
        return SystemProxyServiceState(
            serviceName: base.serviceName,
            web: web,
            secureWeb: secureWeb,
            socks: socks,
            autoProxyURL: base.autoProxyURL,
            autoProxyEnabled: false,
            autoDiscoveryEnabled: false
        )
    }
}

/// 握手返回认证失败，阻止服务创建真实 WebSocket；HTTP 动作全部由 actor fake 执行。
actor FakeClashAPIClient: ClashAPIClientProtocol {
    private(set) var versionFetchCount = 0
    private(set) var proxyFetchCount = 0
    private(set) var selectedMembers: [String: String] = [:]
    private(set) var groupDelayRequests: [(String, Int)] = []
    private(set) var closedConnectionIDs: [String] = []
    private(set) var closeAllCount = 0
    private var delayShouldFail = false
    private var mode = "rule"
    private var nodes: [ProxyNode] = [
        ProxyNode(name: "测试组", type: "Selector", now: "测试节点", all: ["测试节点"]),
        ProxyNode(name: "测试节点", type: "Direct")
    ]

    func fetchVersion() async throws -> ClashVersionInfo {
        versionFetchCount += 1
        throw ClashAPIError.unauthorized
    }

    func fetchRuntimeConfig() async throws -> ClashRuntimeConfig {
        ClashRuntimeConfig(
            mode: mode, modeList: ["rule", "global"], logLevel: nil,
            port: nil, mixedPort: nil, allowLan: nil
        )
    }

    func updateRuntimeMode(_ mode: String) async throws {
        self.mode = mode
    }

    func fetchProxies() async throws -> [ProxyNode] {
        proxyFetchCount += 1
        return nodes
    }

    func selectProxy(group: String, member: String) async throws {
        selectedMembers[group] = member
        nodes = nodes.map { node in
            guard node.name == group else { return node }
            return ProxyNode(name: node.name, type: node.type, now: member, all: node.all)
        }
    }

    func setDelayShouldFail(_ value: Bool) {
        delayShouldFail = value
    }

    func measureDelay(proxyName: String, testURL: URL, timeoutMilliseconds: Int) async throws -> Int {
        if delayShouldFail {
            throw ClashAPIError.unauthorized
        }
        return 123
    }

    func measureGroupDelay(groupName: String, timeoutMilliseconds: Int) async throws -> [String: Int] {
        if delayShouldFail {
            throw ClashAPIError.unauthorized
        }
        groupDelayRequests.append((groupName, timeoutMilliseconds))
        return ["测试节点": 123]
    }

    func fetchConnections() async throws -> ConnectionsSnapshot {
        try JSONDecoder().decode(
            ConnectionsSnapshot.self,
            from: Data(#"{"uploadTotal":10,"downloadTotal":20,"connections":[]}"#.utf8)
        )
    }

    func closeConnection(id: String) async throws {
        closedConnectionIDs.append(id)
    }

    func closeAllConnections() async throws {
        closeAllCount += 1
    }
}
