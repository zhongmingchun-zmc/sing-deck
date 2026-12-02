protocol GeoResourceDownloading: Sendable {
    func fetch(_ resource: GeoResource) async throws -> GeoResourceFetchResult
}
