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
    @Published var binaryInfo: SingBoxBinaryInfo
    @Published var activeConfigURL: URL
    @Published var effectiveConfigURL: URL
    @Published var runtimeConfigURL: URL?
    @Published var logs: [SingBoxLogEntry] = []
    @Published var lastCheckResult: SingBoxCheckResult?

    let defaultConfigURL: URL
    let logFileURL: URL
    let appSupportDirectoryURL: URL
    var refreshCount = 0
    var startCount = 0
    var stopCount = 0
    var terminateCount = 0
    var validatedURLs: [URL?] = []
    var startError: SingBoxError?

    init(storage: FileStorage) {
        defaultConfigURL = storage.defaultActiveConfigURL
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

    var objectWillChangePublisher: AnyPublisher<Void, Never> {
        objectWillChange.eraseToAnyPublisher()
    }

    func refreshBinaryInfo() async {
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
        state = .starting
        if let startError {
            state = .failed(startError.localizedDescription)
            throw startError
        }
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

    func terminateSynchronouslyIfNeeded() {
        terminateCount += 1
        state = .stopped
    }
}

/// 握手返回认证失败，阻止服务创建真实 WebSocket；HTTP 动作全部由 actor fake 执行。
actor FakeClashAPIClient: ClashAPIClientProtocol {
    private(set) var versionFetchCount = 0
    private(set) var proxyFetchCount = 0
    private(set) var selectedMembers: [String: String] = [:]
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
