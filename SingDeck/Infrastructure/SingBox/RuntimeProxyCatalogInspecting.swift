import Foundation

protocol RuntimeProxyCatalogInspecting: Sendable {
    func catalog(data: Data) throws -> RuntimeProxyCatalog
}
