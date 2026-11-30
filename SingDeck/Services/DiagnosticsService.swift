import Combine
import Foundation

/// Dashboard 服务状态卡片支持的真实 HTTP 探测目标。
enum DiagnosticServiceKind: String, CaseIterable, Identifiable, Sendable {
    case google
    case github

    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .google:
            return "Google"
        case .github:
            return "GitHub"
        }
    }

    var systemImage: String {
        switch self {
        case .google:
            return "globe"
        case .github:
            return "chevron.left.forwardslash.chevron.right"
        }
    }

    var requestURL: URL {
        switch self {
        case .google:
            return URL(string: "https://www.gstatic.com/generate_204")!
        case .github:
            return URL(string: "https://github.com")!
        }
    }
}

enum ServiceProbeState: Equatable, Sendable {
    case idle
    case checking
    case success(latencyMilliseconds: Int)
    case failure(String)
}

struct ServiceProbeResult: Identifiable, Equatable, Sendable {
    let service: DiagnosticServiceKind
    let state: ServiceProbeState
    let checkedAt: Date?

    var id: String {
        service.id
    }

    static func idle(_ service: DiagnosticServiceKind) -> ServiceProbeResult {
        ServiceProbeResult(service: service, state: .idle, checkedAt: nil)
    }
}

/// 独立的外部服务连通性检测；只返回真实 HTTP 请求结果，不伪造延迟。
@MainActor
final class DiagnosticsService: ObservableObject {
    @Published private(set) var results: [ServiceProbeResult]
    @Published private(set) var isChecking = false
    @Published private(set) var errorMessage: String?

    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 6
        configuration.timeoutIntervalForResource = 8
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpMaximumConnectionsPerHost = 1
        session = URLSession(configuration: configuration)
        results = DiagnosticServiceKind.allCases.map(ServiceProbeResult.idle)
    }

    func checkAll() async {
        guard !isChecking else { return }
        isChecking = true
        errorMessage = nil
        results = DiagnosticServiceKind.allCases.map {
            ServiceProbeResult(service: $0, state: .checking, checkedAt: nil)
        }

        async let google = probe(.google)
        async let github = probe(.github)
        let googleResult = await google
        let githubResult = await github

        results = [googleResult, githubResult]
        isChecking = false
    }

    private func probe(_ service: DiagnosticServiceKind) async -> ServiceProbeResult {
        var request = URLRequest(url: service.requestURL)
        request.httpMethod = "HEAD"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue("SingDeck/1.0", forHTTPHeaderField: "User-Agent")

        let startedAt = Date()
        do {
            let (_, response) = try await session.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                return ServiceProbeResult(
                    service: service,
                    state: .failure("返回了非 HTTP 响应"),
                    checkedAt: Date()
                )
            }
            guard (200...399).contains(httpResponse.statusCode) else {
                return ServiceProbeResult(
                    service: service,
                    state: .failure("HTTP \(httpResponse.statusCode)"),
                    checkedAt: Date()
                )
            }

            let latency = max(1, Int(Date().timeIntervalSince(startedAt) * 1_000))
            return ServiceProbeResult(
                service: service,
                state: .success(latencyMilliseconds: latency),
                checkedAt: Date()
            )
        } catch {
            return ServiceProbeResult(
                service: service,
                state: .failure(Self.failureMessage(for: error)),
                checkedAt: Date()
            )
        }
    }

    private static func failureMessage(for error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut:
                return "连接超时"
            case .cannotFindHost, .dnsLookupFailed:
                return "DNS 解析失败"
            case .notConnectedToInternet, .networkConnectionLost:
                return "网络不可用"
            default:
                return urlError.localizedDescription
            }
        }
        return error.localizedDescription
    }
}
