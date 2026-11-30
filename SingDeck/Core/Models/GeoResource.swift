import Foundation

enum GeoResourceKind: String, Codable, CaseIterable, Sendable {
    case geosite
    case geoip
}

struct GeoResource: Identifiable, Codable, Equatable, Sendable {
    let id: String
    var kind: GeoResourceKind
    var tag: String
    var fileName: String
    var url: URL
    var sha256: String
    var size: Int64
    var etag: String?
    var lastModified: String?
    var updatedAt: Date?
    var lastCheckedAt: Date?
    var lastError: String?
}

struct GeoResourceManifest: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int
    var resources: [GeoResource]
}

enum GeoResourceStatus: String, Equatable, Sendable {
    case ready
    case checksumMismatch
    case missing
    case failed
}

struct GeoResourceSnapshot: Identifiable, Equatable, Sendable {
    let resource: GeoResource
    let fileURL: URL
    let status: GeoResourceStatus
    let actualSize: Int64
    let actualSHA256: String?

    var id: String {
        resource.id
    }

    var isUsable: Bool {
        actualSize > 0 && status != .missing
    }
}

enum GeoResourceUpdateState: String, Equatable, Sendable {
    case updated
    case notModified
    case failed
}

struct GeoResourceUpdateOutcome: Identifiable, Equatable, Sendable {
    let id: String
    let state: GeoResourceUpdateState
    let snapshot: GeoResourceSnapshot?
    let message: String?
}
