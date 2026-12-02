import Foundation

struct GeoResourceManifestStore: GeoManifestStoring {
    private let fileStorage: any FileStoring
    private let bundle: Bundle

    init(fileStorage: any FileStoring, bundle: Bundle = .main) {
        self.fileStorage = fileStorage
        self.bundle = bundle
    }

    func loadBundledManifest() throws -> GeoResourceManifest {
        let urls = [
            bundle.url(
                forResource: "manifest.bundled",
                withExtension: "json",
                subdirectory: "Geo"
            ),
            bundle.url(
                forResource: "manifest.bundled",
                withExtension: "json"
            )
        ].compactMap { $0 }

        guard let url = urls.first else {
            throw GeoResourceError.bundledManifestMissing
        }
        return try decodeManifest(at: url)
    }

    func loadInstalledManifest() throws -> GeoResourceManifest? {
        guard fileStorage.fileExists(at: fileStorage.geoManifestURL) else {
            return nil
        }
        return try decodeManifest(at: fileStorage.geoManifestURL)
    }

    func save(_ manifest: GeoResourceManifest) throws {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(manifest)
            try fileStorage.writeDataAtomically(data, to: fileStorage.geoManifestURL)
        } catch let error as GeoResourceError {
            throw error
        } catch {
            throw GeoResourceError.invalidManifest(error.localizedDescription)
        }
    }

    func copyBundledResource(fileName: String) throws {
        guard let sourceURL = bundledResourceURL(fileName: fileName) else {
            throw GeoResourceError.resourceMissing(fileName)
        }
        let data: Data
        do {
            data = try Data(contentsOf: sourceURL)
        } catch {
            throw GeoResourceError.resourceMissing("\(fileName)：\(error.localizedDescription)")
        }
        guard !data.isEmpty else {
            throw GeoResourceError.resourceMissing(fileName)
        }

        do {
            try fileStorage.writeDataAtomically(
                data,
                to: fileStorage.geoResourceURL(fileName: fileName)
            )
        } catch {
            throw GeoResourceError.downloadFailed(error.localizedDescription)
        }
    }

    func bundledResourceURL(fileName: String) -> URL? {
        bundle.url(
            forResource: (fileName as NSString).deletingPathExtension,
            withExtension: (fileName as NSString).pathExtension,
            subdirectory: "Geo"
        ) ?? bundle.url(
            forResource: (fileName as NSString).deletingPathExtension,
            withExtension: (fileName as NSString).pathExtension
        )
    }

    private func decodeManifest(at url: URL) throws -> GeoResourceManifest {
        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let manifest = try decoder.decode(GeoResourceManifest.self, from: data)
            guard manifest.schemaVersion == GeoResourceManifest.currentSchemaVersion else {
                throw GeoResourceError.invalidManifest(
                    "不支持的 schemaVersion \(manifest.schemaVersion)"
                )
            }
            try validate(manifest)
            return manifest
        } catch let error as GeoResourceError {
            throw error
        } catch {
            throw GeoResourceError.invalidManifest(error.localizedDescription)
        }
    }

    private func validate(_ manifest: GeoResourceManifest) throws {
        var ids = Set<String>()
        var tags = Set<String>()
        var fileNames = Set<String>()

        for resource in manifest.resources {
            let id = resource.id.trimmingCharacters(in: .whitespacesAndNewlines)
            let tag = resource.tag.trimmingCharacters(in: .whitespacesAndNewlines)
            let fileName = resource.fileName.trimmingCharacters(in: .whitespacesAndNewlines)

            guard !id.isEmpty, !tag.isEmpty, !fileName.isEmpty else {
                throw GeoResourceError.invalidManifest("资源 id、tag 和 fileName 不能为空")
            }
            guard fileName == (fileName as NSString).lastPathComponent,
                  fileName != ".",
                  fileName != ".." else {
                throw GeoResourceError.invalidManifest(
                    "资源「\(id)」的 fileName 不能包含路径"
                )
            }
            guard resource.url.scheme?.lowercased() == "https" else {
                throw GeoResourceError.invalidManifest(
                    "资源「\(id)」必须使用 HTTPS 下载地址"
                )
            }
            guard resource.size >= 0 else {
                throw GeoResourceError.invalidManifest(
                    "资源「\(id)」的 size 不能为负数"
                )
            }
            guard resource.sha256.count == 64,
                  resource.sha256.allSatisfy(\.isHexDigit) else {
                throw GeoResourceError.invalidManifest(
                    "资源「\(id)」的 SHA-256 格式无效"
                )
            }
            guard ids.insert(id).inserted else {
                throw GeoResourceError.invalidManifest("资源 id「\(id)」重复")
            }
            guard tags.insert(tag).inserted else {
                throw GeoResourceError.invalidManifest("资源 tag「\(tag)」重复")
            }
            guard fileNames.insert(fileName).inserted else {
                throw GeoResourceError.invalidManifest("资源文件名「\(fileName)」重复")
            }
        }
    }
}
