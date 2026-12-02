import Foundation

/// 基于 URLSession 的 sing-box Clash API HTTP 客户端。
actor SingBoxAPIClient: ClashAPIClientProtocol {
    private var configuration: ClashAPIConfiguration
    private let session: URLSession

    init(configuration: ClashAPIConfiguration) {
        self.configuration = configuration

        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.timeoutIntervalForRequest = 8
        sessionConfiguration.timeoutIntervalForResource = 15
        sessionConfiguration.requestCachePolicy = .reloadIgnoringLocalCacheData
        sessionConfiguration.httpMaximumConnectionsPerHost = 4
        self.session = URLSession(configuration: sessionConfiguration)
    }

    func updateConfiguration(_ configuration: ClashAPIConfiguration) {
        self.configuration = configuration
    }

    // MARK: - ClashAPIClientProtocol

    func fetchVersion() async throws -> ClashVersionInfo {
        let data = try await perform(path: "/version", method: "GET")
        return try decode(ClashVersionInfo.self, from: data)
    }

    func fetchRuntimeConfig() async throws -> ClashRuntimeConfig {
        let data = try await perform(path: "/configs", method: "GET")
        return try decode(ClashRuntimeConfig.self, from: data)
    }

    func updateRuntimeMode(_ mode: String) async throws {
        let payload = try JSONEncoder().encode(["mode": mode])
        do {
            _ = try await perform(
                path: "/configs",
                method: "PATCH",
                body: payload
            )
        } catch let error as ClashAPIError {
            throw mapModeUpdateError(error)
        }
    }

    func fetchProxies() async throws -> [ProxyNode] {
        let data = try await perform(path: "/proxies", method: "GET")
        let response = try decode(ClashProxiesResponse.self, from: data)
        return response.proxies.values.sorted { lhs, rhs in
            lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    func selectProxy(group: String, member: String) async throws {
        let payload = try JSONEncoder().encode(["name": member])
        do {
            _ = try await perform(
                path: "/proxies/\(encodedSegment(group))",
                method: "PUT",
                body: payload
            )
        } catch let error as ClashAPIError {
            throw mapSelectionError(error)
        }
    }

    func measureDelay(proxyName: String, testURL: URL, timeoutMilliseconds: Int) async throws -> Int {
        let clampedTimeout = max(100, min(timeoutMilliseconds, 60_000))
        do {
            let data = try await perform(
                path: "/proxies/\(encodedSegment(proxyName))/delay",
                method: "GET",
                query: [
                    URLQueryItem(name: "url", value: testURL.absoluteString),
                    URLQueryItem(name: "timeout", value: String(clampedTimeout))
                ]
            )
            let response = try decode(ProxyDelayResponse.self, from: data)
            return response.delay
        } catch let error as ClashAPIError {
            throw mapDelayError(error)
        }
    }

    func measureGroupDelay(groupName: String, timeoutMilliseconds: Int) async throws -> [String: Int] {
        let clampedTimeout = max(100, min(timeoutMilliseconds, 60_000))
        do {
            let data = try await perform(
                path: "/group/\(encodedSegment(groupName))/delay",
                method: "GET",
                query: [
                    URLQueryItem(name: "timeout", value: String(clampedTimeout))
                ]
            )
            return try decode([String: Int].self, from: data)
        } catch let error as ClashAPIError {
            throw mapDelayError(error)
        }
    }

    func fetchConnections() async throws -> ConnectionsSnapshot {
        let data = try await perform(path: "/connections", method: "GET")
        return try decode(ConnectionsSnapshot.self, from: data)
    }

    func closeConnection(id: String) async throws {
        _ = try await perform(path: "/connections/\(encodedSegment(id))", method: "DELETE")
    }

    func closeAllConnections() async throws {
        _ = try await perform(path: "/connections", method: "DELETE")
    }

    // MARK: - Request helpers

    private func perform(
        path: String,
        method: String,
        query: [URLQueryItem] = [],
        body: Data? = nil
    ) async throws -> Data {
        guard let url = configuration.url(forPath: path, query: query) else {
            throw ClashAPIError.invalidConfiguration("无法根据 \(configuration.address) 构造请求地址")
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if !configuration.secret.isEmpty {
            request.setValue("Bearer \(configuration.secret)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        do {
            let (data, response) = try await session.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                throw ClashAPIError.invalidResponse("响应不是 HTTP 响应")
            }

            switch httpResponse.statusCode {
            case 200...299:
                return data
            case 401:
                throw ClashAPIError.unauthorized
            case 404:
                throw ClashAPIError.resourceNotFound(errorMessage(from: data) ?? path)
            default:
                throw ClashAPIError.httpStatus(
                    code: httpResponse.statusCode,
                    message: errorMessage(from: data) ?? ""
                )
            }
        } catch let error as ClashAPIError {
            throw error
        } catch let error as URLError {
            switch error.code {
            case .cancelled:
                throw CancellationError()
            case .timedOut:
                throw ClashAPIError.timeout("\(method) \(path)")
            case .cannotConnectToHost, .cannotFindHost, .networkConnectionLost,
                 .notConnectedToInternet, .dnsLookupFailed, .cannotLoadFromNetwork:
                throw ClashAPIError.network(error.localizedDescription)
            default:
                throw ClashAPIError.network(error.localizedDescription)
            }
        } catch {
            throw ClashAPIError.network(error.localizedDescription)
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw ClashAPIError.decodingFailed(error.localizedDescription)
        }
    }

    private func errorMessage(from data: Data) -> String? {
        guard !data.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: data, options: []),
              let dictionary = object as? [String: Any] else {
            return nil
        }
        if let message = dictionary["message"] as? String, !message.isEmpty {
            return message
        }
        return nil
    }

    private func encodedSegment(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private func mapSelectionError(_ error: ClashAPIError) -> ClashAPIError {
        switch error {
        case .httpStatus(_, let message):
            return .proxySelectionFailed(message)
        case .resourceNotFound(let message):
            return .proxySelectionFailed(message)
        default:
            return error
        }
    }

    private func mapDelayError(_ error: ClashAPIError) -> ClashAPIError {
        switch error {
        case .httpStatus(_, let message):
            return .delayTestFailed(message)
        case .resourceNotFound(let message):
            return .delayTestFailed(message)
        default:
            return error
        }
    }

    private func mapModeUpdateError(_ error: ClashAPIError) -> ClashAPIError {
        switch error {
        case .httpStatus(_, let message):
            return .modeUpdateFailed(message)
        case .resourceNotFound(let message):
            return .modeUpdateFailed(message)
        default:
            return error
        }
    }
}
