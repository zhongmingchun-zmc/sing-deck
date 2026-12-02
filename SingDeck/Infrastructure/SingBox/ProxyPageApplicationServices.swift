import Foundation

/// 应用侧节点测速：不启动真实内核，直接用指定出站执行一次 HTTP 请求。
@MainActor
protocol ApplicationDelayTesting {
    func measureDelay(
        outboundTag: String,
        sourceConfigURL: URL,
        testURL: URL,
        timeout: TimeInterval
    ) async throws -> Int
}

@MainActor
final class SingBoxApplicationDelayTester: ApplicationDelayTesting {
    private let fileStorage: any FileStoring
    private let runtimeConfigurationResolver: RuntimeConfigurationResolver

    init(
        fileStorage: any FileStoring,
        runtimeConfigurationResolver: RuntimeConfigurationResolver
    ) {
        self.fileStorage = fileStorage
        self.runtimeConfigurationResolver = runtimeConfigurationResolver
    }

    func measureDelay(
        outboundTag: String,
        sourceConfigURL: URL,
        testURL: URL,
        timeout: TimeInterval
    ) async throws -> Int {
        let artifact = try await runtimeConfigurationResolver.makeArtifact(
            sourceURL: sourceConfigURL
        )
        let temporaryURL = fileStorage.cacheDirectoryURL
            .appendingPathComponent(
                "application-delay-\(UUID().uuidString).json",
                isDirectory: false
            )
        try fileStorage.writeDataAtomically(artifact.jsonData, to: temporaryURL)
        defer {
            try? fileStorage.removeItemIfExists(at: temporaryURL)
        }

        let startedAt = Date()
        let output = try await SingBoxProcess.runOneShot(
            executableURL: fileStorage.singBoxExecutableURL,
            arguments: [
                "-c", temporaryURL.path,
                "-D", fileStorage.cacheDirectoryURL.path,
                "--disable-color",
                "tools", "fetch",
                "-o", outboundTag,
                testURL.absoluteString
            ],
            workingDirectoryURL: fileStorage.cacheDirectoryURL,
            timeout: max(0.1, timeout)
        )
        guard output.exitCode == 0 else {
            throw ClashAPIError.delayTestFailed(
                output.combinedOutput.isEmpty
                    ? "sing-box tools fetch 以退出码 \(output.exitCode) 结束。"
                    : output.combinedOutput
            )
        }
        let elapsed = Date().timeIntervalSince(startedAt)
        return max(1, Int((elapsed * 1_000).rounded()))
    }
}

/// 应用层代理组选择持久化，按配置档案隔离。
@MainActor
protocol ProxySelectionStoring {
    func selections(configurationKey: String) -> [String: String]
    func save(_ selections: [String: String], configurationKey: String)
}

@MainActor
final class ProxySelectionStore: ProxySelectionStoring {
    private let fileStorage: any FileStoring

    private var storeURL: URL {
        fileStorage.configsDirectoryURL.appendingPathComponent(
            "proxy-selections.json",
            isDirectory: false
        )
    }

    init(fileStorage: any FileStoring) {
        self.fileStorage = fileStorage
    }

    func selections(configurationKey: String) -> [String: String] {
        loadAll()[configurationKey] ?? [:]
    }

    func save(_ selections: [String: String], configurationKey: String) {
        var all = loadAll()
        if selections.isEmpty {
            all.removeValue(forKey: configurationKey)
        } else {
            all[configurationKey] = selections
        }
        guard let data = try? JSONEncoder().encode(all) else {
            return
        }
        try? fileStorage.writeDataAtomically(data, to: storeURL)
    }

    private func loadAll() -> [String: [String: String]] {
        guard let data = try? fileStorage.readData(at: storeURL),
              let values = try? JSONDecoder().decode(
                  [String: [String: String]].self,
                  from: data
              ) else {
            return [:]
        }
        return values
    }
}
