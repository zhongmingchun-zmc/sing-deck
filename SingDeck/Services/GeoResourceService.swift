import CryptoKit
import Foundation

actor GeoResourceService: GeoResourceProviding {
    private let fileStorage: any FileStoring
    private let manifestStore: any GeoManifestStoring
    private let downloader: any GeoResourceDownloading
    private let fileManager = FileManager.default

    init(
        fileStorage: any FileStoring,
        bundle: Bundle = .main,
        manifestStore: (any GeoManifestStoring)? = nil,
        downloader: any GeoResourceDownloading = GeoResourceDownloader()
    ) {
        self.fileStorage = fileStorage
        self.manifestStore = manifestStore
            ?? GeoResourceManifestStore(fileStorage: fileStorage, bundle: bundle)
        self.downloader = downloader
    }

    func prepare() async throws -> [GeoResourceSnapshot] {
        try prepareDirectories()

        var manifest = try loadOrInstallManifest()
        var didChangeManifest = false

        for index in manifest.resources.indices {
            var resource = manifest.resources[index]
            let targetURL = fileStorage.geoResourceURL(fileName: resource.fileName)
            let targetData = fileManager.fileExists(atPath: targetURL.path)
                ? try? Data(contentsOf: targetURL)
                : nil

            guard let data = targetData, !data.isEmpty else {
                do {
                    try manifestStore.copyBundledResource(fileName: resource.fileName)
                    let installedData = try Data(contentsOf: targetURL)
                    resource.sha256 = Self.sha256Hex(installedData)
                    resource.size = Int64(installedData.count)
                    resource.updatedAt = Date()
                    resource.lastError = nil
                    manifest.resources[index] = resource
                    didChangeManifest = true
                } catch {
                    resource.lastError = error.localizedDescription
                    manifest.resources[index] = resource
                    didChangeManifest = true
                }
                continue
            }
        }

        if didChangeManifest {
            try manifestStore.save(manifest)
        }
        return try snapshots(for: manifest)
    }

    func updateResource(id: String) async throws -> GeoResourceUpdateOutcome {
        try Task.checkCancellation()
        _ = try await prepare()
        guard let currentManifest = try manifestStore.loadInstalledManifest(),
              let resource = currentManifest.resources.first(where: { $0.id == id }) else {
            throw GeoResourceError.resourceMissing(id)
        }

        do {
            let result = try await downloader.fetch(resource)
            switch result {
            case .notModified:
                let snapshot = try updateManifestForNotModified(resourceID: id)
                return GeoResourceUpdateOutcome(
                    id: id,
                    state: .notModified,
                    snapshot: snapshot,
                    message: nil
                )

            case .downloaded(let data, let etag, let lastModified):
                let snapshot = try installDownloadedResource(
                    id: id,
                    data: data,
                    etag: etag,
                    lastModified: lastModified
                )
                return GeoResourceUpdateOutcome(
                    id: id,
                    state: .updated,
                    snapshot: snapshot,
                    message: nil
                )
            }
        } catch {
            try? recordFailure(resourceID: id, message: error.localizedDescription)
            throw error
        }
    }

    func updateAll() async -> [GeoResourceUpdateOutcome] {
        _ = try? await prepare()
        guard let manifest = try? manifestStore.loadInstalledManifest() else {
            return []
        }

        var outcomesByID: [String: GeoResourceUpdateOutcome] = [:]
        var pending = manifest.resources

        while !pending.isEmpty {
            if Task.isCancelled {
                for resource in pending {
                    outcomesByID[resource.id] = GeoResourceUpdateOutcome(
                        id: resource.id,
                        state: .failed,
                        snapshot: nil,
                        message: "操作已取消"
                    )
                }
                break
            }

            let batch = Array(pending.prefix(2))
            pending.removeFirst(batch.count)
            let downloader = self.downloader
            let attempts = await withTaskGroup(
                of: GeoResourceFetchAttempt.self,
                returning: [GeoResourceFetchAttempt].self
            ) { group in
                for resource in batch {
                    group.addTask {
                        do {
                            let result = try await downloader.fetch(resource)
                            return .fetched(id: resource.id, result: result)
                        } catch {
                            return .failed(
                                id: resource.id,
                                message: error.localizedDescription
                            )
                        }
                    }
                }

                var results: [GeoResourceFetchAttempt] = []
                for await attempt in group {
                    results.append(attempt)
                }
                return results
            }

            let attemptsByID = Dictionary(
                uniqueKeysWithValues: attempts.map { attempt in
                    (attempt.id, attempt)
                }
            )
            for resource in batch {
                guard let attempt = attemptsByID[resource.id] else {
                    continue
                }
                do {
                    switch attempt {
                    case .fetched(let id, .notModified):
                        let snapshot = try updateManifestForNotModified(resourceID: id)
                        outcomesByID[id] = GeoResourceUpdateOutcome(
                            id: id,
                            state: .notModified,
                            snapshot: snapshot,
                            message: nil
                        )
                    case .fetched(let id, .downloaded(let data, let etag, let lastModified)):
                        let snapshot = try installDownloadedResource(
                            id: id,
                            data: data,
                            etag: etag,
                            lastModified: lastModified
                        )
                        outcomesByID[id] = GeoResourceUpdateOutcome(
                            id: id,
                            state: .updated,
                            snapshot: snapshot,
                            message: nil
                        )
                    case .failed(let id, let message):
                        try? recordFailure(resourceID: id, message: message)
                        let latestManifest = (try? manifestStore.loadInstalledManifest())
                            ?? manifest
                        outcomesByID[id] = GeoResourceUpdateOutcome(
                            id: id,
                            state: .failed,
                            snapshot: try? snapshots(for: latestManifest)
                                .first(where: { $0.id == id }),
                            message: message
                        )
                    }
                } catch {
                    try? recordFailure(
                        resourceID: resource.id,
                        message: error.localizedDescription
                    )
                    outcomesByID[resource.id] = GeoResourceUpdateOutcome(
                        id: resource.id,
                        state: .failed,
                        snapshot: nil,
                        message: error.localizedDescription
                    )
                }
            }
        }

        return manifest.resources.compactMap { outcomesByID[$0.id] }
    }

    private func prepareDirectories() throws {
        do {
            try fileStorage.ensureDirectoriesExist()
        } catch {
            throw GeoResourceError.invalidManifest(error.localizedDescription)
        }
    }

    private func loadOrInstallManifest() throws -> GeoResourceManifest {
        if let installed = try manifestStore.loadInstalledManifest() {
            return installed
        }

        let bundled = try manifestStore.loadBundledManifest()
        try manifestStore.save(bundled)
        return bundled
    }

    private func snapshots(
        for manifest: GeoResourceManifest
    ) throws -> [GeoResourceSnapshot] {
        manifest.resources.map { resource in
            let fileURL = fileStorage.geoResourceURL(fileName: resource.fileName)
            guard fileManager.fileExists(atPath: fileURL.path),
                  let data = try? Data(contentsOf: fileURL),
                  !data.isEmpty else {
                return GeoResourceSnapshot(
                    resource: resource,
                    fileURL: fileURL,
                    status: .missing,
                    actualSize: 0,
                    actualSHA256: nil
                )
            }

            let actualHash = Self.sha256Hex(data)
            let status: GeoResourceStatus
            if resource.lastError != nil {
                status = .failed
            } else if actualHash.caseInsensitiveCompare(resource.sha256) != .orderedSame {
                status = .checksumMismatch
            } else {
                status = .ready
            }

            return GeoResourceSnapshot(
                resource: resource,
                fileURL: fileURL,
                status: status,
                actualSize: Int64(data.count),
                actualSHA256: actualHash
            )
        }
    }

    private func updateManifestForNotModified(
        resourceID: String
    ) throws -> GeoResourceSnapshot {
        guard var manifest = try manifestStore.loadInstalledManifest(),
              let index = manifest.resources.firstIndex(where: { $0.id == resourceID }) else {
            throw GeoResourceError.resourceMissing(resourceID)
        }
        manifest.resources[index].lastCheckedAt = Date()
        manifest.resources[index].lastError = nil
        try manifestStore.save(manifest)
        return try snapshots(for: manifest).first { $0.id == resourceID }
            ?? GeoResourceSnapshot(
                resource: manifest.resources[index],
                fileURL: fileStorage.geoResourceURL(
                    fileName: manifest.resources[index].fileName
                ),
                status: .missing,
                actualSize: 0,
                actualSHA256: nil
            )
    }

    private func installDownloadedResource(
        id: String,
        data: Data,
        etag: String?,
        lastModified: String?
    ) throws -> GeoResourceSnapshot {
        guard var manifest = try manifestStore.loadInstalledManifest(),
              let index = manifest.resources.firstIndex(where: { $0.id == id }) else {
            throw GeoResourceError.resourceMissing(id)
        }

        var resource = manifest.resources[index]
        let targetURL = fileStorage.geoResourceURL(fileName: resource.fileName)
        let previousData = fileManager.fileExists(atPath: targetURL.path)
            ? try Data(contentsOf: targetURL)
            : nil
        let hash = Self.sha256Hex(data)
        let tempURL = fileStorage.geoDownloadsDirectoryURL
            .appendingPathComponent("\(UUID().uuidString).tmp")

        do {
            try fileStorage.writeDataAtomically(data, to: tempURL)
            if fileManager.fileExists(atPath: targetURL.path) {
                _ = try fileManager.replaceItemAt(
                    targetURL,
                    withItemAt: tempURL,
                    backupItemName: nil,
                    options: []
                )
            } else {
                try fileManager.moveItem(at: tempURL, to: targetURL)
            }

            resource.sha256 = hash
            resource.size = Int64(data.count)
            resource.etag = etag
            resource.lastModified = lastModified
            resource.updatedAt = Date()
            resource.lastCheckedAt = resource.updatedAt
            resource.lastError = nil
            manifest.resources[index] = resource
            try manifestStore.save(manifest)
        } catch {
            var message = error.localizedDescription
            if let previousData {
                do {
                    try fileStorage.writeDataAtomically(previousData, to: targetURL)
                } catch {
                    message += "；恢复旧 Geo 资源失败：\(error.localizedDescription)"
                }
            }
            // 仅清理本次临时下载文件，失败不会改变配置或已有资源。
            try? fileStorage.removeItemIfExists(at: tempURL)
            throw GeoResourceError.downloadFailed(message)
        }

        try? fileStorage.removeItemIfExists(at: tempURL)
        return GeoResourceSnapshot(
            resource: resource,
            fileURL: targetURL,
            status: .ready,
            actualSize: Int64(data.count),
            actualSHA256: hash
        )
    }

    private func recordFailure(resourceID: String, message: String) throws {
        guard var manifest = try manifestStore.loadInstalledManifest(),
              let index = manifest.resources.firstIndex(where: { $0.id == resourceID }) else {
            return
        }
        manifest.resources[index].lastError = message
        try manifestStore.save(manifest)
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }
            .joined()
    }
}

private enum GeoResourceFetchAttempt: Sendable {
    case fetched(id: String, result: GeoResourceFetchResult)
    case failed(id: String, message: String)

    var id: String {
        switch self {
        case .fetched(let id, _), .failed(let id, _):
            return id
        }
    }
}
