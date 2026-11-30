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
    private let lock = NSLock()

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
        lock.lock()
        guard !isCancelled else {
            lock.unlock()
            return
        }
        if reconnectAttempt > 0 {
            continuation.yield(.reconnecting(attempt: reconnectAttempt))
        }
        lock.unlock()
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
        guard let url = configuration.webSocketURL(forPath: path) else {
            finishWithFailure("无法构造 WebSocket 地址")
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

        lock.lock()
        guard !isCancelled else {
            lock.unlock()
            newSession.invalidateAndCancel()
            return
        }
        session = newSession
        task = newTask
        lock.unlock()

        newTask.resume()
        receiveNext(on: newTask)
    }

    private func receiveNext(on task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self else { return }

            self.lock.lock()
            let cancelled = self.isCancelled
            self.lock.unlock()
            guard !cancelled else { return }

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
                self.receiveNext(on: task)
            case .failure(let error):
                self.handleFailure(error.localizedDescription)
            }
        }
    }

    private func handleFailure(_ reason: String) {
        lock.lock()
        if isCancelled {
            lock.unlock()
            return
        }
        hasEmittedConnected = false
        reconnectAttempt += 1
        let attempt = reconnectAttempt
        let delay = Self.backoffDelay(forAttempt: attempt)
        lock.unlock()

        continuation.yield(.disconnected(reason: reason))

        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let cancelled = self.isCancelled
            self.lock.unlock()
            guard !cancelled else { return }
            self.openSocket()
        }

        lock.lock()
        reconnectWorkItem?.cancel()
        reconnectWorkItem = workItem
        lock.unlock()

        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    private func finishWithFailure(_ reason: String) {
        lock.lock()
        guard !isCancelled else {
            lock.unlock()
            return
        }
        isCancelled = true
        lock.unlock()
        continuation.yield(.disconnected(reason: reason))
        continuation.finish()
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
        guard !isCancelled else {
            lock.unlock()
            return
        }
        reconnectAttempt = 0
        let shouldEmit = !hasEmittedConnected
        hasEmittedConnected = true
        lock.unlock()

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
        handleFailure(reasonText)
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
