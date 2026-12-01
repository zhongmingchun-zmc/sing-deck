import Foundation
import XCTest

final class RuntimeConfigurationPipelineTests: XCTestCase {
    @MainActor
    func testLargeConfigurationKeepsMainActorResponsiveAndPassesRealCheck() async throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        try installTestCore(in: files.storage)
        let source = files.storage.defaultActiveConfigURL
        let data = try JSONSerialization.data(withJSONObject: [
            "outbounds": [["type": "direct", "tag": "direct"]],
            "route": ["final": "direct", "rules": [[
                "domain_suffix": Array(repeating: "example.test", count: 700_000),
                "outbound": "direct"
            ]]]
        ])
        XCTAssertGreaterThanOrEqual(data.count, 10 * 1024 * 1024)
        try files.storage.writeDataAtomically(data, to: source)
        let service = RuntimeConfigurationService(fileStorage: files.storage, dnsSettingsProvider: {
            XCTAssertFalse(Thread.isMainThread, "配置转换链不应占用主线程")
            return .defaults
        })
        var heartbeats = 0
        let heartbeat = Task { @MainActor in
            while !Task.isCancelled {
                heartbeats += 1
                do { try await Task.sleep(nanoseconds: 10_000_000) } catch { return }
            }
        }
        defer { heartbeat.cancel() }
        let artifact = try await service.makeArtifact(sourceURL: source, script: nil)
        XCTAssertGreaterThan(heartbeats, 1, "大配置生成与 check 等待期间 MainActor 应继续调度")
        XCTAssertEqual(artifact.sourceURL, source)
        XCTAssertFalse(artifact.didTransformConfiguration)
        XCTAssertGreaterThanOrEqual(artifact.jsonData.count, data.count)
        XCTAssertEqual(try files.storage.readData(at: source), data)
        let cached = try FileManager.default.contentsOfDirectory(at: files.storage.cacheDirectoryURL, includingPropertiesForKeys: nil)
        XCTAssertFalse(cached.contains { $0.lastPathComponent.hasPrefix("runtime-check-") })
    }

    @MainActor
    func testOverridePreviewAndStartupUseSameArtifact() async throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        try installTestCore(in: files.storage)
        let source = files.storage.defaultActiveConfigURL
        let original = Data(#"{"log":{"level":"info"},"outbounds":[{"type":"direct","tag":"direct"}]}"#.utf8)
        try files.storage.writeDataAtomically(original, to: source)
        let script = OverrideScript(name: "测试覆写", fileName: "test.js")
        try files.storage.writeDataAtomically(
            Data("function main(config) { config.log.level = 'debug'; return config; }".utf8),
            to: files.storage.overrideFileURL(fileName: script.fileName)
        )
        let service = RuntimeConfigurationService(fileStorage: files.storage, dnsSettingsProvider: { .defaults })
        let preview = try await service.makeArtifact(sourceURL: source, script: script)
        let preparedURL = try await service.prepareRuntimeConfiguration(sourceURL: source, script: script)
        let url = try XCTUnwrap(preparedURL)
        XCTAssertTrue(preview.didApplyOverride)
        XCTAssertEqual(try files.storage.readData(at: url), preview.jsonData)
        XCTAssertEqual(try files.storage.readData(at: source), original)
    }

    @MainActor
    func testMalformedConfigurationDoesNotWriteRuntimeOutput() async throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        let source = files.storage.defaultActiveConfigURL
        try files.storage.writeDataAtomically(Data("{broken".utf8), to: source)
        let service = RuntimeConfigurationService(fileStorage: files.storage, dnsSettingsProvider: { .defaults })
        do {
            _ = try await service.makeArtifact(sourceURL: source, script: nil)
            XCTFail("非法 JSON 必须失败")
        } catch {
            XCTAssertFalse(files.storage.fileExists(at: files.storage.runtimeActiveConfigURL))
        }
    }

    @MainActor
    func testNonTunConfigurationDisablesAutoDetectInterface() async throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        try installTestCore(in: files.storage)
        let source = files.storage.defaultActiveConfigURL
        let data = try JSONSerialization.data(withJSONObject: [
            "inbounds": [[
                "type": "mixed",
                "tag": "mixed-in",
                "listen": "127.0.0.1",
                "listen_port": 65535
            ]],
            "outbounds": [["type": "direct", "tag": "direct"]],
            "route": [
                "final": "direct",
                "auto_detect_interface": true
            ]
        ])
        try files.storage.writeDataAtomically(data, to: source)
        let service = RuntimeConfigurationService(
            fileStorage: files.storage,
            dnsSettingsProvider: { .defaults }
        )

        let artifact = try await service.makeArtifact(sourceURL: source, script: nil)
        let root = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: artifact.jsonData)
                as? [String: Any]
        )
        let route = try XCTUnwrap(root["route"] as? [String: Any])
        XCTAssertEqual(route["auto_detect_interface"] as? Bool, false)
        XCTAssertTrue(artifact.didApplyRoutingNormalization)
        XCTAssertTrue(artifact.didTransformConfiguration)

        let preparedURL = try await service.prepareRuntimeConfiguration(
            sourceURL: source,
            script: nil
        )
        XCTAssertEqual(preparedURL, files.storage.runtimeActiveConfigURL)
    }

    @MainActor
    func testTunConfigurationPreservesAutoDetectInterface() async throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        try installTestCore(in: files.storage)
        let source = files.storage.defaultActiveConfigURL
        let data = try JSONSerialization.data(withJSONObject: [
            "inbounds": [[
                "type": "tun",
                "tag": "tun-in",
                "address": ["172.19.0.1/30"],
                "auto_route": true
            ]],
            "outbounds": [["type": "direct", "tag": "direct"]],
            "route": [
                "final": "direct",
                "auto_detect_interface": true
            ]
        ])
        try files.storage.writeDataAtomically(data, to: source)
        let service = RuntimeConfigurationService(
            fileStorage: files.storage,
            dnsSettingsProvider: { .defaults }
        )

        let artifact = try await service.makeArtifact(sourceURL: source, script: nil)
        let root = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: artifact.jsonData)
                as? [String: Any]
        )
        let route = try XCTUnwrap(root["route"] as? [String: Any])
        XCTAssertEqual(route["auto_detect_interface"] as? Bool, true)
        XCTAssertFalse(artifact.didApplyRoutingNormalization)
    }

    func testBackgroundFileSnapshotRetainsSummaryAndMetadata() async throws {
        let files = try TemporaryTestStorage()
        defer { files.remove() }
        let source = files.storage.defaultActiveConfigURL
        let data = Data(#"{"inbounds":[{"type":"tun","tag":"test-tun"}]}"#.utf8)
        try files.storage.writeDataAtomically(data, to: source)
        let storage = files.storage
        let snapshot = await Task.detached {
            XCTAssertFalse(Thread.isMainThread)
            return ConfigurationFileSnapshot.read(at: source, storage: storage)
        }.value
        XCTAssertTrue(snapshot.summary.isReadable)
        XCTAssertEqual(snapshot.summary.tunTag, "test-tun")
        XCTAssertEqual(snapshot.sizeBytes, Int64(data.count))
        XCTAssertNotNil(snapshot.modifiedAt)
    }

    private func installTestCore(in storage: FileStorage) throws {
        // 仅复制仓库随包内核到本用例临时目录，运行 check，不启动代理进程。
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let core = root.appendingPathComponent("SingDeck/Resources/Core/sing-box")
        try FileManager.default.copyItem(at: core, to: storage.singBoxExecutableURL)
    }
}
