import CryptoKit
import Foundation

/// 统一加载「运行时配置 -> 代理组目录」，供仪表盘与代理页共享缓存与生成链路。
///
/// 缓存签名覆盖配置、覆写脚本、DNS 设置与 Geo manifest，避免任一运行时输入变化后
/// 继续复用旧目录；实时节点状态合并仍由各 ViewModel 自行完成。
@MainActor
final class RuntimeCatalogLoader {
    private struct Signature: Equatable, Sendable {
        let activeProfileID: UUID?
        let configPath: String
        let configModifiedAt: TimeInterval
        let scriptID: UUID?
        let scriptModifiedAt: TimeInterval
        let dnsSettingsHash: String
        let geoManifestHash: String
        let geoManifestModifiedAt: TimeInterval
    }

    private struct Plan: Sendable {
        let signature: Signature
        let runtimeURL: URL?
        let sourceURL: URL
    }

    private struct CacheEntry {
        let signature: Signature
        let catalog: RuntimeProxyCatalog
    }

    private let proxyService: ProxyService
    private let profileService: any ProfileManaging
    private let overridesService: OverridesService
    private let runtimeConfigurationResolver: RuntimeConfigurationResolver
    private let inspector: SingBoxRuntimeProxyCatalogInspector
    private let dnsSettingsProvider: DNSOverrideSettingsProvider
    private let geoManifestURL: URL

    private var cachedEntry: CacheEntry?
    private var pendingLoad: Task<RuntimeProxyCatalog, Error>?
    private var cacheGeneration = 0

    init(
        proxyService: ProxyService,
        profileService: any ProfileManaging,
        overridesService: OverridesService,
        runtimeConfigurationResolver: RuntimeConfigurationResolver,
        inspector: SingBoxRuntimeProxyCatalogInspector = SingBoxRuntimeProxyCatalogInspector(),
        dnsSettingsProvider: @escaping DNSOverrideSettingsProvider,
        geoManifestURL: URL
    ) {
        self.proxyService = proxyService
        self.profileService = profileService
        self.overridesService = overridesService
        self.runtimeConfigurationResolver = runtimeConfigurationResolver
        self.inspector = inspector
        self.dnsSettingsProvider = dnsSettingsProvider
        self.geoManifestURL = geoManifestURL
    }

    /// 返回当前配置解析出的代理组目录；签名未变化时复用缓存。
    func catalog(force: Bool = false) async throws -> RuntimeProxyCatalog {
        while true {
            let plan = try makePlan()

            // 尚未选择任何配置时，目录为空属于正常状态，不应作为错误抛给页面。
            if plan.runtimeURL == nil,
               !FileManager.default.fileExists(atPath: plan.sourceURL.path) {
                invalidateCache()
                return .empty
            }

            if !force,
               let cachedEntry,
               cachedEntry.signature == plan.signature {
                return cachedEntry.catalog
            }

            if let pendingLoad {
                _ = try await pendingLoad.value
                continue
            }

            let initialSignature = plan.signature
            let generation = cacheGeneration
            let task = Task { [weak self] () throws -> RuntimeProxyCatalog in
                guard let self else {
                    throw CancellationError()
                }

                do {
                    let catalog = try await self.load(plan: plan)
                    let finalSignature = try? self.makePlan().signature
                    if generation == self.cacheGeneration,
                       let finalSignature,
                       Self.canReuseCache(
                           initial: initialSignature,
                           final: finalSignature
                       ) {
                        self.cachedEntry = CacheEntry(
                            signature: finalSignature,
                            catalog: catalog
                        )
                    }
                    self.pendingLoad = nil
                    return catalog
                } catch {
                    self.pendingLoad = nil
                    throw error
                }
            }
            pendingLoad = task
            return try await task.value
        }
    }

    /// 让下一次读取重新计算签名；用于设置变更后显式失效。
    func invalidateCache() {
        cacheGeneration += 1
        cachedEntry = nil
    }

    // MARK: - Private

    private func load(plan: Plan) async throws -> RuntimeProxyCatalog {
        let data: Data
        if let runtimeURL = plan.runtimeURL {
            data = try await Task.detached(priority: .userInitiated) {
                do {
                    return try Data(contentsOf: runtimeURL)
                } catch {
                    throw RuntimeProxyCatalogError.unreadable(
                        error.localizedDescription
                    )
                }
            }.value
        } else {
            data = try await runtimeConfigurationResolver
                .makeArtifact(sourceURL: plan.sourceURL)
                .jsonData
        }

        let inspector = self.inspector
        return try await Task.detached(priority: .userInitiated) {
            try inspector.catalog(data: data)
        }.value
    }

    private func makePlan() throws -> Plan {
        let state = proxyService.processState
        let isCoreActive = state.isRunning || state == .starting
        let sourceURL = proxyService.activeConfigURL

        let runtimeURL: URL?
        let effectiveURL: URL
        if isCoreActive,
           let activeRuntimeURL = proxyService.runtimeConfigURL,
           FileManager.default.fileExists(atPath: activeRuntimeURL.path) {
            runtimeURL = activeRuntimeURL
            effectiveURL = activeRuntimeURL
        } else {
            runtimeURL = nil
            effectiveURL = sourceURL
        }

        // 内核运行中目录来自已生成的运行时配置；脚本缺失不应阻断目录读取。
        let script: OverrideScript?
        if isCoreActive {
            script = try? runtimeConfigurationResolver.associatedScript(
                sourceURL: sourceURL
            )
        } else {
            script = try runtimeConfigurationResolver.associatedScript(
                sourceURL: sourceURL
            )
        }
        let scriptURL = script.map { overridesService.scriptFileURL(for: $0) }
        let dnsFingerprint = dnsSettingsFingerprint()
        let geoFingerprint = geoManifestFingerprint()

        let signature = Signature(
            activeProfileID: profileService.activeProfileID,
            configPath: effectiveURL.path,
            configModifiedAt: modificationDate(of: effectiveURL),
            scriptID: script?.id,
            scriptModifiedAt: scriptURL.map { modificationDate(of: $0) } ?? 0,
            dnsSettingsHash: dnsFingerprint,
            geoManifestHash: geoFingerprint.hash,
            geoManifestModifiedAt: geoFingerprint.modifiedAt
        )

        return Plan(
            signature: signature,
            runtimeURL: runtimeURL,
            sourceURL: sourceURL
        )
    }

    /// 首次生成运行时配置时可能安装 Geo manifest，此时允许只更新 Geo 字段后复用刚加载的目录。
    private static func canReuseCache(
        initial: Signature,
        final: Signature
    ) -> Bool {
        initial.activeProfileID == final.activeProfileID
            && initial.configPath == final.configPath
            && initial.configModifiedAt == final.configModifiedAt
            && initial.scriptID == final.scriptID
            && initial.scriptModifiedAt == final.scriptModifiedAt
            && initial.dnsSettingsHash == final.dnsSettingsHash
    }

    private func dnsSettingsFingerprint() -> String {
        do {
            let settings = try dnsSettingsProvider()
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(settings)
            return Self.sha256Hex(data)
        } catch {
            return "unavailable-\(error.localizedDescription)"
        }
    }

    private func geoManifestFingerprint() -> (hash: String, modifiedAt: TimeInterval) {
        let modifiedAt = modificationDate(of: geoManifestURL)
        guard FileManager.default.fileExists(atPath: geoManifestURL.path) else {
            return ("missing", 0)
        }

        do {
            let data = try Data(contentsOf: geoManifestURL)
            return (Self.sha256Hex(data), modifiedAt)
        } catch {
            return ("unreadable-\(error.localizedDescription)", modifiedAt)
        }
    }

    private func modificationDate(of url: URL) -> TimeInterval {
        guard let attributes = try? FileManager.default.attributesOfItem(
            atPath: url.path
        ),
            let date = attributes[.modificationDate] as? Date else {
            return 0
        }
        return date.timeIntervalSince1970
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data)
            .map { String(format: "%02x", Int($0)) }
            .joined()
    }
}
