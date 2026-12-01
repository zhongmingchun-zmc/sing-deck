import Foundation

/// WebSocket 实时通道事件。
enum ClashAPIStreamEvent: Equatable, Sendable {
    case reconnecting(attempt: Int)
    case connected
    case message(Data)
    case disconnected(reason: String)
}

/// 针对单条 Clash API WebSocket 通道的连接管理器，断线后按指数退避自动重连。
final class ClashAPIWebSocketConnection: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let path: String
    private let configuration: ClashAPIConfiguration
    private let continuation: AsyncStream<ClashAPIStreamEvent>.Continuation
    // 所有 mutable 属性、当前 task 身份校验及事件发布均由此锁保护。
    // yield 可能同步触发流的终止回调并重入 cancel，因此使用递归锁；finish 在锁外执行。
    private let lock = NSRecursiveLock()
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var reconnectWorkItem: DispatchWorkItem?
    private var isCancelled = false
    private var reconnectAttempt = 0
    private var hasEmittedConnected = false

    init(
        path: String,
        configuration: ClashAPIConfiguration,
        continuation: AsyncStream<ClashAPIStreamEvent>.Continuation
    ) {
        self.path = path
        self.configuration = configuration
        self.continuation = continuation
        super.init()
    }

    func start() {
        openSocket()
    }

    func cancel() {
        lock.lock()
        guard !isCancelled else {
            lock.unlock()
            return
        }
        isCancelled = true
        let workItem = reconnectWorkItem
        reconnectWorkItem = nil
        let currentTask = task
        let currentSession = session
        task = nil
        session = nil
        lock.unlock()

        workItem?.cancel()
        currentTask?.cancel(with: .goingAway, reason: nil)
        currentSession?.invalidateAndCancel()
        continuation.finish()
    }

    // MARK: - Socket lifecycle

    private func openSocket() {
        lock.lock()
        // 创建和安装 session/task 是同一临界区，重复 start 或已取消的重连不能覆盖连接。
        guard !isCancelled, task == nil, reconnectWorkItem == nil else {
            lock.unlock()
            return
        }
        guard let url = configuration.webSocketURL(forPath: path) else {
            isCancelled = true
            continuation.yield(.disconnected(reason: "无法构造 WebSocket 地址"))
            lock.unlock()
            continuation.finish()
            return
        }
        if reconnectAttempt > 0 {
            continuation.yield(.reconnecting(attempt: reconnectAttempt))
        }
        guard !isCancelled else {
            lock.unlock()
            return
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        if !configuration.secret.isEmpty {
            request.setValue("Bearer \(configuration.secret)", forHTTPHeaderField: "Authorization")
        }
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.timeoutIntervalForRequest = 10
        let delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1
        delegateQueue.name = "com.zhongmingchun.SingDeck.ClashAPIWebSocket.\(path)"
        let newSession = URLSession(
            configuration: sessionConfiguration,
            delegate: self,
            delegateQueue: delegateQueue
        )
        let newTask = newSession.webSocketTask(with: request)
        session = newSession
        task = newTask
        // resume 与 cancel 串行，避免取消先完成而旧 task 随后又被启动。
        newTask.resume()
        lock.unlock()
        receiveNext(on: newTask)
    }

    private func receiveNext(on receivingTask: URLSessionWebSocketTask) {
        lock.lock()
        guard !isCancelled, task === receivingTask else {
            lock.unlock()
            return
        }
        receivingTask.receive { [weak self] result in
            guard let self else { return }
            self.lock.lock()
            guard !self.isCancelled, self.task === receivingTask else {
                self.lock.unlock()
                return
            }
            switch result {
            case .success(let message):
                switch message {
                case .string(let text):
                    if let data = text.data(using: .utf8) {
                        self.continuation.yield(.message(data))
                    }
                case .data(let data):
                    self.continuation.yield(.message(data))
                @unknown default:
                    break
                }
                self.lock.unlock()
                self.receiveNext(on: receivingTask)
            case .failure(let error):
                self.lock.unlock()
                self.handleFailure(error.localizedDescription, on: receivingTask)
            }
        }
        lock.unlock()
    }

    private func handleFailure(_ reason: String, on failedTask: URLSessionWebSocketTask) {
        lock.lock()
        // receive、didClose、didComplete 可能重复报告失败；摘除身份即为一次性完成门闩。
        guard !isCancelled, task === failedTask else {
            lock.unlock()
            return
        }
        let failedSession = session
        task = nil
        session = nil
        hasEmittedConnected = false
        reconnectAttempt += 1
        let delay = Self.backoffDelay(forAttempt: reconnectAttempt)
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            guard !self.isCancelled, self.task == nil else {
                self.lock.unlock()
                return
            }
            self.reconnectWorkItem = nil
            self.lock.unlock()
            self.openSocket()
        }
        reconnectWorkItem = workItem
        continuation.yield(.disconnected(reason: reason))
        // 安装与取消由同一锁保护，cancel 后不会补装无人清理的重连任务。
        if !isCancelled {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay, execute: workItem)
        }
        lock.unlock()
        failedTask.cancel(with: .goingAway, reason: nil)
        failedSession?.invalidateAndCancel()
    }

    private static func backoffDelay(forAttempt attempt: Int) -> TimeInterval {
        let exponential = 0.5 * pow(2.0, Double(max(0, attempt - 1)))
        return min(exponential, 5.0)
    }

    // MARK: - URLSessionWebSocketDelegate

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        lock.lock()
        defer { lock.unlock() }
        guard !isCancelled, self.session === session, task === webSocketTask else { return }
        reconnectAttempt = 0
        let shouldEmit = !hasEmittedConnected
        hasEmittedConnected = true
        if shouldEmit {
            continuation.yield(.connected)
        }
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        let reasonText = reason.flatMap { String(data: $0, encoding: .utf8) } ?? "关闭码 \(closeCode.rawValue)"
        handleFailure(reasonText, on: webSocketTask)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let webSocketTask = task as? URLSessionWebSocketTask else { return }
        handleFailure(error?.localizedDescription ?? "WebSocket 任务已结束", on: webSocketTask)
    }
}

/// 创建带自动重连能力的 Clash API WebSocket 事件流。
enum ClashAPIWebSocketFactory {
    static func makeStream(
        path: String,
        configuration: ClashAPIConfiguration
    ) -> AsyncStream<ClashAPIStreamEvent> {
        AsyncStream { continuation in
            let connection = ClashAPIWebSocketConnection(
                path: path,
                configuration: configuration,
                continuation: continuation
            )
            continuation.onTermination = { _ in
                connection.cancel()
            }
            connection.start()
        }
    }
}
