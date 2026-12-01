import Foundation

/// 统一生成「覆写脚本 → Geo 绑定 → DNS 覆写」的运行时配置。
struct RuntimeConfigurationService: Sendable {
    private let fileStorage: FileStorage
    private let executionService: OverrideExecutionService
    private let geoResourceProvider: any GeoResourceProviding
    private let dnsSettingsProvider: DNSOverrideSettingsProvider
    private let geoBinder: GeoResourceBinder
    private let dnsBuilder: DNSConfigurationBuilder

    init(
        fileStorage: FileStorage,
        executionService: OverrideExecutionService = OverrideExecutionService(),
        geoResourceProvider: (any GeoResourceProviding)? = nil,
        dnsSettingsProvider: @escaping DNSOverrideSettingsProvider = {
            try DNSOverrideSettingsStore().load()
        },
        geoBinder: GeoResourceBinder = GeoResourceBinder(),
        dnsBuilder: DNSConfigurationBuilder = DNSConfigurationBuilder()
    ) {
        self.fileStorage = fileStorage
        self.executionService = executionService
        self.geoResourceProvider = geoResourceProvider
            ?? GeoResourceService(fileStorage: fileStorage)
        self.dnsSettingsProvider = dnsSettingsProvider
        self.geoBinder = geoBinder
        self.dnsBuilder = dnsBuilder
    }

    /// 没有覆写脚本、Geo 绑定或 DNS 改动时返回 nil，内核继续使用原始配置。
    func prepareRuntimeConfiguration(
        sourceURL: URL,
        script: OverrideScript?
    ) async throws -> URL? {
        let artifact = try await makeArtifact(
            sourceURL: sourceURL,
            script: script
        )
        guard artifact.didTransformConfiguration else {
            return nil
        }

        do {
            try await Task.detached(priority: .userInitiated) {
                try fileStorage.ensureDirectoriesExist()
                try fileStorage.writeDataAtomically(
                    artifact.jsonData,
                    to: fileStorage.runtimeActiveConfigURL
                )
            }.value
        } catch {
            throw OverrideError.storageError(error.localizedDescription)
        }
        return fileStorage.runtimeActiveConfigURL
    }

    /// 预览、脚本测试与启动共用同一个生成函数；结果必须通过 sing-box check。
    func makeArtifact(
        sourceURL: URL,
        script: OverrideScript?,
        dnsSettingsOverride: DNSOverrideSettings? = nil
    ) async throws -> RuntimeConfigurationArtifact {
        // 调用方可能在 MainActor；整条转换链在独立任务中执行，只有 Sendable 产物跨边界。
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return try await makeArtifactInBackground(
                sourceURL: sourceURL, script: script, dnsSettingsOverride: dnsSettingsOverride
            )
        }
        return try await withTaskCancellationHandler {
            let artifact = try await task.value
            try Task.checkCancellation()
            return artifact
        } onCancel: {
            task.cancel()
        }
    }

    private func makeArtifactInBackground(
        sourceURL: URL,
        script: OverrideScript?,
        dnsSettingsOverride: DNSOverrideSettings?
    ) async throws -> RuntimeConfigurationArtifact {
        guard fileStorage.fileExists(at: sourceURL) else {
            throw OverrideError.configurationReadFailed(
                "配置文件不存在：\(sourceURL.path)"
            )
        }

        let sourceData: Data
        do {
            sourceData = try fileStorage.readData(at: sourceURL)
        } catch {
            throw OverrideError.configurationReadFailed(error.localizedDescription)
        }

        let outputData = try await applyOverride(
            sourceData: sourceData,
            script: script
        )
        guard var root = try JSONSerialization.jsonObject(
            with: outputData,
            options: []
        ) as? [String: Any] else {
            throw DNSOverrideError.invalidConfigurationRoot
        }

        let dnsSettings = try dnsSettingsOverride ?? dnsSettingsProvider()
        let requiredRuleSetTags: Set<String>
        if dnsSettings.enabled {
            requiredRuleSetTags = DNSConfigurationBuilder.requiredRuleSetTags
        } else {
            requiredRuleSetTags = []
        }

        let referencedTags = GeoResourceBinder.referencedManagedTags(in: root)
        let resources: [GeoResourceSnapshot]
        if referencedTags.isEmpty, requiredRuleSetTags.isEmpty {
            resources = []
        } else {
            resources = try await geoResourceProvider.prepare()
        }

        let geoResult = try geoBinder.bind(
            config: root,
            resources: resources,
            requiredTags: requiredRuleSetTags
        )
        let dnsResult = try dnsBuilder.build(
            config: geoResult.config,
            settings: dnsSettings,
            boundRuleSetTags: geoResult.boundTags
        )
        let routingResult = normalizeRoutingForInboundMode(
            config: dnsResult.config
        )
        root = routingResult.config

        let jsonData: Data
        let jsonText: String
        do {
            let compactData = try JSONSerialization.data(
                withJSONObject: root,
                options: [.sortedKeys, .withoutEscapingSlashes]
            )
            jsonData = try JSONDocumentFormatter.prettyData(from: compactData)
            jsonText = String(decoding: jsonData, as: UTF8.self)
        } catch {
            throw DNSOverrideError.serializationFailed(
                error.localizedDescription
            )
        }

        try Task.checkCancellation()
        try await validateGeneratedConfiguration(jsonData)
        try Task.checkCancellation()

        return RuntimeConfigurationArtifact(
            sourceURL: sourceURL,
            jsonData: jsonData,
            jsonText: jsonText,
            didApplyOverride: script != nil,
            didApplyGeoBinding: geoResult.didChange,
            didApplyDNSOverride: dnsResult.didChange,
            didApplyRoutingNormalization: routingResult.didChange,
            scriptName: script?.name,
            scriptID: script?.id,
            warnings: geoResult.warnings
                + dnsResult.warnings
                + routingResult.warnings
        )
    }

    /// 非 TUN 模式使用系统路由；自动接口检测可能把出站套接字绑定到系统 VPN 的
    /// utun 接口，导致 DNS 和代理服务器解析报 `network is unreachable`。
    private func normalizeRoutingForInboundMode(
        config: [String: Any]
    ) -> (config: [String: Any], didChange: Bool, warnings: [String]) {
        guard let inbounds = config["inbounds"] as? [[String: Any]],
              !inbounds.contains(where: {
                  ($0["type"] as? String)?
                      .caseInsensitiveCompare("tun") == .orderedSame
              }),
              var route = config["route"] as? [String: Any],
              route["auto_detect_interface"] as? Bool == true else {
            return (config, false, [])
        }

        route["auto_detect_interface"] = false
        var normalized = config
        normalized["route"] = route
        return (
            normalized,
            true,
            [
                "未检测到 TUN 入站，已关闭 route.auto_detect_interface，"
                    + "避免出站连接被绑定到系统 VPN 的 utun 接口。"
            ]
        )
    }

    private func applyOverride(
        sourceData: Data,
        script: OverrideScript?
    ) async throws -> Data {
        guard let script else {
            return sourceData
        }

        let scriptURL = fileStorage.overrideFileURL(fileName: script.fileName)
        guard fileStorage.fileExists(at: scriptURL) else {
            throw OverrideError.scriptNotFound(script.name)
        }
        let scriptData: Data
        do {
            scriptData = try fileStorage.readData(at: scriptURL)
        } catch {
            throw OverrideError.storageError(error.localizedDescription)
        }

        let executionService = self.executionService
        do {
            return try await Task.detached(priority: .userInitiated) {
                try executionService.transform(
                    configData: sourceData,
                    scriptData: scriptData,
                    scriptName: script.name
                )
            }.value
        } catch let error as OverrideError {
            throw error
        } catch {
            throw OverrideError.executionFailed(error.localizedDescription)
        }
    }

    private func validateGeneratedConfiguration(_ data: Data) async throws {
        try fileStorage.ensureDirectoriesExist()
        let temporaryURL = fileStorage.cacheDirectoryURL.appendingPathComponent(
            "runtime-check-\(UUID().uuidString).json",
            isDirectory: false
        )

        do {
            try fileStorage.writeDataAtomically(data, to: temporaryURL)
            let output = try await SingBoxProcess.runOneShot(
                executableURL: fileStorage.singBoxExecutableURL,
                arguments: [
                    "check",
                    "-c", temporaryURL.path,
                    "-D", fileStorage.cacheDirectoryURL.path,
                    "--disable-color"
                ],
                workingDirectoryURL: fileStorage.cacheDirectoryURL
            )
            guard output.exitCode == 0 else {
                throw SingBoxError.validationFailed(
                    exitCode: output.exitCode,
                    message: output.combinedOutput
                )
            }
        } catch {
            try? fileStorage.removeItemIfExists(at: temporaryURL)
            throw error
        }
        try? fileStorage.removeItemIfExists(at: temporaryURL)
    }
}

/// 统一解析「当前选中配置 + 关联覆写脚本」，供内核启动与代理页共用。
@MainActor
final class RuntimeConfigurationResolver {
    private let fileStorage: FileStorage
    private let profileService: any ProfileManaging
    private let overridesService: OverridesService
    private let runtimeConfigurationService: RuntimeConfigurationService

    init(
        fileStorage: FileStorage,
        profileService: any ProfileManaging,
        overridesService: OverridesService,
        runtimeConfigurationService: RuntimeConfigurationService
    ) {
        self.fileStorage = fileStorage
        self.profileService = profileService
        self.overridesService = overridesService
        self.runtimeConfigurationService = runtimeConfigurationService
    }

    /// 只有受管的 `active.json` 才会跟随当前配置档案关联覆写脚本。
    func associatedScript(sourceURL: URL) throws -> OverrideScript? {
        guard sourceURL.standardizedFileURL
            == fileStorage.defaultActiveConfigURL.standardizedFileURL,
            let profile = profileService.activeProfile,
            let scriptID = profile.overrideScriptID else {
            return nil
        }

        guard let script = overridesService.script(id: scriptID) else {
            throw OverrideError.scriptNotFound(
                "配置「\(profile.name)」关联的覆写脚本已不存在"
            )
        }
        return script
    }

    /// 生成不落盘的只读运行时产物，代理页可直接解析其中的最终代理组。
    func makeArtifact(
        sourceURL: URL,
        dnsSettingsOverride: DNSOverrideSettings? = nil
    ) async throws -> RuntimeConfigurationArtifact {
        let script = try associatedScript(sourceURL: sourceURL)
        return try await runtimeConfigurationService.makeArtifact(
            sourceURL: sourceURL,
            script: script,
            dnsSettingsOverride: dnsSettingsOverride
        )
    }

    /// 启动内核前把覆写结果写入运行时目录；没有关联脚本时返回 nil。
    func prepareRuntimeConfiguration(sourceURL: URL) async throws -> URL? {
        let script = try associatedScript(sourceURL: sourceURL)
        return try await runtimeConfigurationService.prepareRuntimeConfiguration(
            sourceURL: sourceURL,
            script: script
        )
    }
}
