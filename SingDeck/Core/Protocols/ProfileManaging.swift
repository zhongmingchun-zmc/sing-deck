import Foundation

/// 配置管理服务协议，定义导入、校验、切换、删除与备份契约。
@MainActor
protocol ProfileManaging: AnyObject {
    var profiles: [ConfigProfile] { get }
    var activeProfileID: UUID? { get }
    var activeProfile: ConfigProfile? { get }
    var backups: [ConfigBackupRecord] { get }

    func reload()
    func profileFileURL(for profile: ConfigProfile) -> URL
    func importProfile(
        from sourceURL: URL,
        customName: String?,
        conflictResolution: ProfileImportConflictResolution
    ) async throws -> ConfigProfile
    func importRemoteProfile(
        from remoteURL: URL,
        customName: String?,
        userAgent: String?,
        conflictResolution: ProfileImportConflictResolution
    ) async throws -> ConfigProfile
    func refreshProfile(_ profile: ConfigProfile) async throws -> ConfigProfile
    func reorderProfiles(byIDs orderedIDs: [UUID]) throws
    func validateProfile(_ profile: ConfigProfile) async throws -> SingBoxCheckResult
    func switchProfile(_ profile: ConfigProfile) async throws -> ProfileSwitchResult
    func deleteProfile(_ profile: ConfigProfile) throws -> URL?
    func createBackupOfActiveConfig(prefix: String) throws -> ConfigBackupRecord
    func restoreBackupAsProfile(_ backup: ConfigBackupRecord) async throws -> ConfigProfile
}
