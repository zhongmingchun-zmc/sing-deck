import Combine
import Foundation

typealias RuntimeConfigurationProvider =
    @MainActor (URL) async throws -> URL?

/// 统一管理 sing-box 内核进程生命周期、配置校验、状态流转与日志收集。
@MainActor
final class SingBoxManager: ObservableObject, SingBoxManaging {
    @Published private(set) var state: SingBoxProcessState = .stopped
    @Published private(set) var isBootstrapMode = false
    @Published private(set) var binaryInfo: SingBoxBinaryInfo
    @Published private(set) var activeConfigURL: URL
    @Published private(set) var effectiveConfigURL: URL
    @Published private(set) var runtimeConfigURL: URL?
    @Published private(set) var lastCheckResult: SingBoxCheckResult?

    private let fileStorage: FileStorage
    private let configManager: SingBoxConfig
    private let logReader: SingBoxLogReader
    private let logUpdatesSubject = PassthroughSubject<[SingBoxLogEntry], Never>()
    private let bundle: Bundle
    private let startupGraceIntervalNanoseconds: UInt64
    private let minimumStopDisplayIntervalNanoseconds: UInt64

    private var activeProcess: SingBoxProcess?
    private var activeGenerationID: UUID?
    private var startupMonitorTask: Task<Void, Never>?
    private var runtimeConfigurationProvider: RuntimeConfigurationProvider?
    private var isTerminating = false

    var defaultConfigURL: URL {
        configManager.defaultConfigURL
    }

    /// 错误事实源在日志读取器；日志变更事件同步驱动页面读取。
    var logStorageErrorMessage: String? {
        logReader.storageErrorMessage
    }

    var logFileURL: URL {
        logReader.logFileURL
    }

    var logs: [SingBoxLogEntry] {
        logReader.snapshot()
    }

    var logUpdatesPublisher: AnyPublisher<[SingBoxLogEntry], Never> {
        logUpdatesSubject.eraseToAnyPublisher()
    }

    var appSupportDirectoryURL: URL {
        fileStorage.rootDirectoryURL
    }

    var statePublisher: AnyPublisher<SingBoxProcessState, Never> {
        $state.eraseToAnyPublisher()
    }

    var activeConfigURLPublisher: AnyPublisher<URL, Never> {
        $activeConfigURL.eraseToAnyPublisher()
    }

    var effectiveConfigURLPublisher: AnyPublisher<URL, Never> {
        $effectiveConfigURL.eraseToAnyPublisher()
    }

    var runtimeConfigURLPublisher: AnyPublisher<URL?, Never> {
        $runtimeConfigURL.eraseToAnyPublisher()
    }

    var objectWillChangePublisher: AnyPublisher<Void, Never> {
        objectWillChange.eraseToAnyPublisher()
    }

    init(
        fileStorage: FileStorage = FileStorage(),
        userDefaults: UserDefaults = .standard,
        bundle: Bundle = .main,
        startupGraceIntervalNanoseconds: UInt64 = 500_000_000,
        minimumStopDisplayIntervalNanoseconds: UInt64 = 800_000_000
    ) {
        self.fileStorage = fileStorage
        self.configManager = SingBoxConfig(fileStorage: fileStorage, userDefaults: userDefaults)
        self.logReader = SingBoxLogReader(fileStorage: fileStorage)
        self.bundle = bundle
        self.startupGraceIntervalNanoseconds = startupGraceIntervalNanoseconds
        self.minimumStopDisplayIntervalNanoseconds = minimumStopDisplayIntervalNanoseconds

        let executableURL = fileStorage.singBoxExecutableURL
        self.binaryInfo = SingBoxBinaryInfo(
            executableURL: executableURL,
            exists: fileStorage.fileExists(at: executableURL),
            isExecutable: fileStorage.isExecutable(at: executableURL),
            version: nil,
            rawVersionOutput: nil,
            errorMessage: nil
        )
        self.activeConfigURL = configManager.activeConfigURL
        self.effectiveConfigURL = configManager.activeConfigURL
    }

    /// 检查 `core/sing-box` 是否存在、可执行，并读取真实版本信息。
    func refreshBinaryInfo() async {
        await refreshBinaryInfo(installBundledIfNeeded: true)
    }

    /// 只检查现有内核文件，不自动安装或覆盖。
    func verifyBinaryInfo() async {
        await refreshBinaryInfo(installBundledIfNeeded: false)
    }

    private func refreshBinaryInfo(installBundledIfNeeded: Bool) async {
        do {
            try fileStorage.ensureDirectoriesExist()
        } catch {
            binaryInfo = SingBoxBinaryInfo(
                executableURL: fileStorage.singBoxExecutableURL,
                exists: fileStorage.fileExists(at: fileStorage.singBoxExecutableURL),
                isExecutable: fileStorage.isExecutable(at: fileStorage.singBoxExecutableURL),
                version: nil, rawVersionOutput: nil,
                errorMessage: "创建内核运行目录失败：\(error.localizedDescription)"
            )
            recordSystemLog("创建内核运行目录失败：\(error.localizedDescription)")
            return
        }

        if installBundledIfNeeded {
            // 运行时目录缺少可用内核时，从 App Bundle 内置副本自动安装。
            switch await installBundledCoreIfNeeded() {
            case .alreadyInstalled:
                break
            case .installedFromBundle:
                recordSystemLog("已从应用内置副本安装 sing-box 内核。")
            case .bundleMissing:
                recordSystemLog("应用内未找到内置 sing-box 内核副本。")
            case .failed(let message):
                recordSystemLog("内置 sing-box 内核安装失败：\(message)")
            }
        }

        let executableURL = fileStorage.singBoxExecutableURL
        let exists = fileStorage.fileExists(at: executableURL)
        let executable = fileStorage.isExecutable(at: executableURL)

        guard exists else {
            binaryInfo = SingBoxBinaryInfo(
                executableURL: executableURL,
                exists: false,
                isExecutable: false,
                version: nil,
                rawVersionOutput: nil,
                errorMessage: SingBoxError.binaryNotFound(executableURL.path).localizedDescription
            )
            return
        }

        guard executable else {
            binaryInfo = SingBoxBinaryInfo(
                executableURL: executableURL,
                exists: true,
                isExecutable: false,
                version: nil,
                rawVersionOutput: nil,
                errorMessage: SingBoxError.binaryNotExecutable(executableURL.path).localizedDescription
            )
            return
        }

        do {
            let output = try await SingBoxProcess.runOneShot(
                executableURL: executableURL,
                arguments: ["version"],
                workingDirectoryURL: fileStorage.cacheDirectoryURL,
                timeout: 10.0
            )
            let combined = output.combinedOutput
            guard output.exitCode == 0 else {
                binaryInfo = SingBoxBinaryInfo(
                    executableURL: executableURL,
                    exists: true,
                    isExecutable: true,
                    version: nil,
                    rawVersionOutput: combined,
                    errorMessage: SingBoxError.versionCheckFailed(combined).localizedDescription
                )
                return
            }

            let parsedVersion = Self.parseVersion(from: combined)
            binaryInfo = SingBoxBinaryInfo(
                executableURL: executableURL,
                exists: true,
                isExecutable: true,
                version: parsedVersion,
                rawVersionOutput: combined,
                errorMessage: nil
            )
        } catch {
            binaryInfo = SingBoxBinaryInfo(
                executableURL: executableURL,
                exists: true,
                isExecutable: true,
                version: nil,
                rawVersionOutput: nil,
                errorMessage: error.localizedDescription
            )
        }
    }

    /// 内置内核安装结果。
    private enum CoreInstallOutcome {
        case alreadyInstalled
        case installedFromBundle
        case bundleMissing
        case failed(String)
    }

    /// App Bundle 内置的内核副本位置（`Contents/Resources/Core/sing-box`）。
    private func bundledCoreExecutableURL() -> URL? {
        [
            bundle.url(forResource: "sing-box", withExtension: nil, subdirectory: "Core"),
            bundle.url(forResource: "sing-box", withExtension: nil)
        ].compactMap { $0 }.first
    }

    /// 运行时目录没有可用内核时，从 App Bundle 内置副本自动安装；
    /// 已存在可执行内核时不覆盖，尊重用户手动放置或升级的版本。
    private func installBundledCoreIfNeeded() async -> CoreInstallOutcome {
        let targetURL = fileStorage.singBoxExecutableURL
        if fileStorage.isExecutable(at: targetURL) {
            return .alreadyInstalled
        }

        guard let sourceURL = bundledCoreExecutableURL(),
              fileStorage.fileExists(at: sourceURL) else {
            return .bundleMissing
        }

        let temporaryURL = fileStorage.coreDirectoryURL
            .appendingPathComponent(".sing-box-install-\(UUID().uuidString)")
        do {
            try fileStorage.ensureDirectoriesExist()
            try await Task.detached(priority: .userInitiated) {
                try FileManager.default.copyItem(at: sourceURL, to: temporaryURL)
                try FileManager.default.setAttributes(
                    [.posixPermissions: 0o755],
                    ofItemAtPath: temporaryURL.path
                )
            }.value
            try fileStorage.removeItemIfExists(at: targetURL)
            try FileManager.default.moveItem(at: temporaryURL, to: targetURL)
            guard fileStorage.isExecutable(at: targetURL) else {
                return .failed("安装后校验失败：目标文件不可执行")
            }
            return .installedFromBundle
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    func setActiveConfigURL(_ url: URL) {
        configManager.setActiveConfigURL(url)
        activeConfigURL = configManager.activeConfigURL
        runtimeConfigURL = nil
        effectiveConfigURL = activeConfigURL
        lastCheckResult = nil
    }

    func resetActiveConfigURLToDefault() {
        configManager.resetToDefaultConfigURL()
        activeConfigURL = configManager.activeConfigURL
        runtimeConfigURL = nil
        effectiveConfigURL = activeConfigURL
        lastCheckResult = nil
    }

    func setRuntimeConfigurationProvider(
        _ provider: RuntimeConfigurationProvider?
    ) {
        runtimeConfigurationProvider = provider
    }

    /// 使用当前 sing-box 内核校验配置，返回详细校验结果。
    @discardableResult
    func validateConfiguration(at url: URL? = nil) async throws -> SingBoxCheckResult {
        try fileStorage.ensureDirectoriesExist()
        let targetURL = url ?? activeConfigURL

        do {
            let result = try await configManager.validate(
                configURL: targetURL,
                executableURL: fileStorage.singBoxExecutableURL,
                workingDirectoryURL: fileStorage.cacheDirectoryURL
            )
            lastCheckResult = result
            recordSystemLog("配置校验通过：\(targetURL.path)")
            return result
        } catch let error as SingBoxError {
            let failedOutput: String
            let failedExitCode: Int32
            switch error {
            case .validationFailed(let exitCode, let message):
                failedExitCode = exitCode
                failedOutput = message
            default:
                failedExitCode = -1
                failedOutput = error.localizedDescription
            }

            lastCheckResult = SingBoxCheckResult(
                isValid: false,
                exitCode: failedExitCode,
                configPath: targetURL.path,
                output: failedOutput
            )
            recordSystemLog("配置校验失败：\(error.localizedDescription)")
            throw error
        }
    }

    /// 校验配置并启动受管的 sing-box 实例，保证同一时间只运行一个受管进程。
    func start() async throws {
        try await start(
            configURL: activeConfigURL,
            isBootstrap: false,
            applyRuntimeConfiguration: true
        )
    }

    /// 使用独立的空配置启动引导内核，不覆盖用户的 active 配置。
    func startBootstrap() async throws {
        try fileStorage.ensureDirectoriesExist()
        let url = fileStorage.bootstrapConfigURL
        try fileStorage.writeDataAtomically(Data("{}".utf8), to: url)
        try await start(
            configURL: url,
            isBootstrap: true,
            applyRuntimeConfiguration: false
        )
    }

    private func start(
        configURL sourceConfigURL: URL,
        isBootstrap: Bool,
        applyRuntimeConfiguration: Bool
    ) async throws {
        guard !isTerminating else {
            throw SingBoxError.invalidStateTransition(current: "应用正在退出", action: "启动内核")
        }
        guard activeProcess == nil else {
            throw SingBoxError.alreadyRunning
        }

        switch state {
        case .running:
            throw SingBoxError.alreadyRunning
        case .starting, .stopping:
            throw SingBoxError.invalidStateTransition(current: state.displayLabel, action: "启动内核")
        case .stopped, .failed, .unexpectedExit:
            break
        }

        try fileStorage.ensureDirectoriesExist()
        await cleanUpResidualManagedProcesses()

        let executableURL = fileStorage.singBoxExecutableURL
        let workingDirectoryURL = fileStorage.cacheDirectoryURL

        isBootstrapMode = isBootstrap
        state = .starting
        recordSystemLog(
            isBootstrap
                ? "准备启动 sing-box 引导内核（空配置）：\(sourceConfigURL.path)"
                : "准备启动 sing-box，配置文件：\(sourceConfigURL.path)"
        )

        var configURL = sourceConfigURL
        do {
            if applyRuntimeConfiguration,
               let runtimeConfigurationProvider {
                if let generatedURL = try await runtimeConfigurationProvider(sourceConfigURL) {
                    runtimeConfigURL = generatedURL
                    effectiveConfigURL = generatedURL
                    recordSystemLog(
                        "已应用配置覆写，运行时配置：\(generatedURL.path)"
                    )
                    configURL = generatedURL
                } else {
                    runtimeConfigURL = nil
                    effectiveConfigURL = sourceConfigURL
                    configURL = sourceConfigURL
                }
            } else {
                runtimeConfigURL = nil
                effectiveConfigURL = sourceConfigURL
                configURL = sourceConfigURL
            }
            _ = try await validateConfiguration(at: configURL)
        } catch {
            runtimeConfigURL = nil
            effectiveConfigURL = sourceConfigURL
            state = .failed(error.localizedDescription)
            recordSystemLog("启动前配置准备失败：\(error.localizedDescription)")
            throw error
        }

        guard state == .starting else {
            return
        }

        let generationID = UUID()
        let reader = logReader

        let managedProcess = SingBoxProcess(
            executableURL: executableURL,
            arguments: [
                "run",
                "-c", configURL.path,
                "-D", workingDirectoryURL.path,
                "--disable-color"
            ],
            workingDirectoryURL: workingDirectoryURL,
            onOutput: { [weak self] stream, line in
                let updatedLogs = reader.append(stream: stream, message: line)
                Task { @MainActor [weak self] in
                    self?.publishLogUpdates(updatedLogs)
                }
            },
            onExit: { [weak self] exit in
                let preferErrorKeywordsOnly = (exit.terminationReason == .uncaughtSignal)
                let recentError = reader.recentErrorSummary(
                    limit: 4,
                    preferErrorKeywordsOnly: preferErrorKeywordsOnly
                )
                Task { @MainActor [weak self] in
                    self?.handleProcessExit(exit, generationID: generationID, recentError: recentError)
                }
            }
        )

        do {
            let pid = try managedProcess.launch()
            activeProcess = managedProcess
            activeGenerationID = generationID
            recordSystemLog("sing-box 进程已启动（PID: \(pid)）")

            startupMonitorTask?.cancel()
            let monitorTask = Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try await Task.sleep(nanoseconds: self.startupGraceIntervalNanoseconds)
                } catch {
                    return
                }

                guard self.activeGenerationID == generationID,
                      self.state == .starting,
                      let runningProcess = self.activeProcess,
                      runningProcess.isRunning else {
                    return
                }

                self.state = .running(pid: pid, startedAt: Date())
            }
            startupMonitorTask = monitorTask
            await monitorTask.value

            if case .failed(let message) = state {
                throw SingBoxError.launchFailed(message)
            }
        } catch let error as SingBoxError {
            if activeGenerationID == generationID {
                activeProcess = nil
                activeGenerationID = nil
            }
            if case .failed = state {
                // 已在退出回调中写入更具体的失败原因。
            } else {
                state = .failed(error.localizedDescription)
                recordSystemLog("启动失败：\(error.localizedDescription)")
            }
            throw error
        } catch {
            activeProcess = nil
            activeGenerationID = nil
            state = .failed(error.localizedDescription)
            recordSystemLog("启动失败：\(error.localizedDescription)")
            throw SingBoxError.launchFailed(error.localizedDescription)
        }
    }

    /// 优雅停止并回收当前受管的 sing-box 进程。
    func stop() async throws {
        defer {
            flushLogs()
            isBootstrapMode = false
        }
        startupMonitorTask?.cancel()
        startupMonitorTask = nil

        guard let processToStop = activeProcess else {
            if state == .starting || state == .stopping {
                state = .stopped
            }
            return
        }

        guard state != .stopping else {
            return
        }

        let generationID = activeGenerationID
        state = .stopping
        let stoppingStartedAt = Date()
        recordSystemLog("正在停止 sing-box（PID: \(processToStop.processIdentifier)）…")

        let exit = await processToStop.stop(gracefulTimeout: 3.0)

        let elapsedNanoseconds = UInt64(
            max(0, Date().timeIntervalSince(stoppingStartedAt)) * 1_000_000_000
        )
        if elapsedNanoseconds < minimumStopDisplayIntervalNanoseconds {
            try? await Task.sleep(
                nanoseconds: minimumStopDisplayIntervalNanoseconds - elapsedNanoseconds
            )
        }

        if activeGenerationID == generationID {
            activeProcess = nil
            activeGenerationID = nil
            state = .stopped
            recordSystemLog("sing-box 已停止（退出码: \(exit.exitCode)）")
        }
    }

    func clearLogs() {
        logReader.clearInMemory()
        publishLogUpdates([])
    }

    /// 清理上次异常退出后遗留、且确实由 SingDeck 受管路径启动的内核进程。
    func cleanUpResidualManagedProcesses() async {
        guard activeProcess == nil else {
            return
        }

        let result = await SingBoxResidualProcessDetector.cleanUp(
            executableURL: fileStorage.singBoxExecutableURL
        )

        if let errorMessage = result.errorMessage {
            recordSystemLog("残留内核进程检测失败：\(errorMessage)")
            return
        }

        if !result.terminatedPIDs.isEmpty {
            let pids = result.terminatedPIDs.map(String.init).joined(separator: ", ")
            recordSystemLog("已清理上次运行遗留的 sing-box 进程（PID: \(pids)）")
        }

        if !result.remainingPIDs.isEmpty {
            let pids = result.remainingPIDs.map(String.init).joined(separator: ", ")
            recordSystemLog("部分残留 sing-box 进程无法终止（PID: \(pids)）")
        }
    }

    /// 应用退出时同步清理子进程，确保不残留后台 sing-box。
    func terminateSynchronouslyIfNeeded() {
        isTerminating = true
        defer { flushLogs() }
        startupMonitorTask?.cancel()
        startupMonitorTask = nil

        guard let runningProcess = activeProcess else {
            return
        }

        runningProcess.stopSynchronouslyForAppTermination()
        activeProcess = nil
        activeGenerationID = nil
        state = .stopped
        isBootstrapMode = false
    }

    private func handleProcessExit(
        _ exit: SingBoxProcessExit,
        generationID: UUID,
        recentError: String
    ) {
        guard activeGenerationID == generationID else {
            return
        }
        defer { flushLogs() }

        startupMonitorTask?.cancel()
        startupMonitorTask = nil
        activeProcess = nil

        // stop() 负责在最短展示时间结束后收尾，确保“停止中”状态不会被
        // 进程的快速退出回调提前覆盖。
        if state == .stopping {
            return
        }

        activeGenerationID = nil

        if exit.wasStopRequested {
            state = .stopped
            return
        }

        let reasonText = recentError.isEmpty ? terminationReasonText(exit) : recentError

        if state == .starting {
            let message = "sing-box 启动后立即退出（退出码: \(exit.exitCode)）：\(reasonText)"
            state = .failed(message)
            recordSystemLog(message)
        } else {
            state = .unexpectedExit(exitCode: exit.exitCode, reason: reasonText)
            recordSystemLog("检测到 sing-box 异常退出（退出码: \(exit.exitCode)）")
        }
    }

    private func flushLogs() {
        logReader.flushAndClose()
        publishLogUpdates(logReader.snapshot())
    }

    func recordTerminationRecovery(_ message: String) {
        recordSystemLog("退出恢复：\(message)")
        flushLogs()
    }

    private func recordSystemLog(_ message: String) {
        publishLogUpdates(logReader.append(stream: .system, message: message))
    }

    private func publishLogUpdates(_ entries: [SingBoxLogEntry]) {
        logUpdatesSubject.send(entries)
    }

    private func terminationReasonText(_ exit: SingBoxProcessExit) -> String {
        switch exit.terminationReason {
        case .exit:
            return "进程自行退出"
        case .uncaughtSignal:
            return "进程被外部信号终止（信号 \(exit.exitCode)）"
        @unknown default:
            return "未知退出原因"
        }
    }

    private static func parseVersion(from output: String) -> String? {
        let firstLine = output
            .split(whereSeparator: \.isNewline)
            .first
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }

        guard let firstLine, !firstLine.isEmpty else {
            return nil
        }

        let prefix = "sing-box version "
        if firstLine.hasPrefix(prefix) {
            return String(firstLine.dropFirst(prefix.count))
        }
        return firstLine
    }
}
