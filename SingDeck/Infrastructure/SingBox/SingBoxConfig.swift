import Foundation

/// 管理 sing-box 配置路径、JSON 基础格式校验与内核 `sing-box check` 校验。
final class SingBoxConfig {
    private static let activeConfigPathKey = "SingDeck.activeConfigPath"

    private let fileStorage: FileStorage
    private let userDefaults: UserDefaults

    init(fileStorage: FileStorage, userDefaults: UserDefaults = .standard) {
        self.fileStorage = fileStorage
        self.userDefaults = userDefaults
    }

    var defaultConfigURL: URL {
        fileStorage.defaultActiveConfigURL
    }

    /// 当前生效的配置文件路径，默认指向 `~/Library/Application Support/SingDeck/configs/active.json`。
    var activeConfigURL: URL {
        if let savedPath = userDefaults.string(forKey: Self.activeConfigPathKey),
           !savedPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return URL(fileURLWithPath: savedPath, isDirectory: false)
        }
        return defaultConfigURL
    }

    func setActiveConfigURL(_ url: URL) {
        userDefaults.set(url.standardizedFileURL.path, forKey: Self.activeConfigPathKey)
    }

    func resetToDefaultConfigURL() {
        userDefaults.removeObject(forKey: Self.activeConfigPathKey)
    }

    /// 执行两步校验：先做本地 JSON 格式检查，再调用真实 `sing-box check` 校验配置。
    func validate(
        configURL: URL,
        executableURL: URL,
        workingDirectoryURL: URL
    ) async throws -> SingBoxCheckResult {
        guard fileStorage.fileExists(at: executableURL) else {
            throw SingBoxError.binaryNotFound(executableURL.path)
        }
        guard fileStorage.isExecutable(at: executableURL) else {
            throw SingBoxError.binaryNotExecutable(executableURL.path)
        }
        guard fileStorage.fileExists(at: configURL) else {
            throw SingBoxError.configNotFound(configURL.path)
        }

        let data = try fileStorage.readData(at: configURL)
        do {
            _ = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw SingBoxError.invalidJSON(error.localizedDescription)
        }

        let commandOutput = try await SingBoxProcess.runOneShot(
            executableURL: executableURL,
            arguments: [
                "check",
                "-c", configURL.path,
                "-D", workingDirectoryURL.path,
                "--disable-color"
            ],
            workingDirectoryURL: workingDirectoryURL
        )

        let result = SingBoxCheckResult(
            isValid: commandOutput.exitCode == 0,
            exitCode: commandOutput.exitCode,
            configPath: configURL.path,
            output: commandOutput.combinedOutput
        )

        if !result.isValid {
            throw SingBoxError.validationFailed(exitCode: result.exitCode, message: result.output)
        }

        return result
    }
}
