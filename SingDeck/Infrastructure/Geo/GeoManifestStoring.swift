import Foundation

protocol GeoManifestStoring: Sendable {
    func loadBundledManifest() throws -> GeoResourceManifest
    func loadInstalledManifest() throws -> GeoResourceManifest?
    func save(_ manifest: GeoResourceManifest) throws
    func copyBundledResource(fileName: String) throws
    func bundledResourceURL(fileName: String) -> URL?
}
