import Foundation

enum GeoResourceFetchResult: Sendable {
    case notModified
    case downloaded(data: Data, etag: String?, lastModified: String?)
}

final class GeoResourceDownloader: GeoResourceDownloading, @unchecked Sendable {
    static let maximumResourceSize: Int64 = 8 * 1024 * 1024

    private let session: URLSession

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 30
            configuration.timeoutIntervalForResource = 60
            self.session = URLSession(configuration: configuration)
        }
    }

    func fetch(_ resource: GeoResource) async throws -> GeoResourceFetchResult {
        guard resource.url.scheme?.lowercased() == "https" else {
            throw GeoResourceError.invalidRemoteURL(resource.url.absoluteString)
        }

        var request = URLRequest(url: resource.url)
        request.httpMethod = "GET"
        request.setValue("SingDeck/1.0", forHTTPHeaderField: "User-Agent")
        if let etag = resource.etag {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        if let lastModified = resource.lastModified {
            request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw GeoResourceError.downloadFailed(error.localizedDescription)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw GeoResourceError.downloadFailed("响应不是 HTTP 响应")
        }
        if httpResponse.statusCode == 304 {
            return .notModified
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            throw GeoResourceError.downloadFailed("HTTP \(httpResponse.statusCode)")
        }

        let expectedLength = httpResponse.expectedContentLength
        if expectedLength > Self.maximumResourceSize {
            throw GeoResourceError.responseTooLarge(expectedLength)
        }
        guard !data.isEmpty else {
            throw GeoResourceError.emptyDownload
        }
        guard Int64(data.count) <= Self.maximumResourceSize else {
            throw GeoResourceError.responseTooLarge(Int64(data.count))
        }

        return .downloaded(
            data: data,
            etag: httpResponse.value(forHTTPHeaderField: "ETag"),
            lastModified: httpResponse.value(forHTTPHeaderField: "Last-Modified")
        )
    }
}
