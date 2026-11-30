import Foundation

enum GeoResourceError: LocalizedError {
    case bundledManifestMissing
    case invalidManifest(String)
    case resourceMissing(String)
    case invalidRemoteURL(String)
    case downloadFailed(String)
    case responseTooLarge(Int64)
    case emptyDownload
    case hashMismatch(expected: String, actual: String)
    case invalidConfiguration(String)
    case ruleSetConflict(tag: String, reason: String)
    case requiredRuleSetMissing([String])

    var errorDescription: String? {
        switch self {
        case .bundledManifestMissing:
            return "应用内缺少 Geo manifest.bundled.json。"
        case .invalidManifest(let message):
            return "Geo manifest 无效：\(message)"
        case .resourceMissing(let tag):
            return "Geo 资源缺失：\(tag)"
        case .invalidRemoteURL(let value):
            return "Geo 下载地址无效：\(value)"
        case .downloadFailed(let message):
            return "Geo 资源下载失败：\(message)"
        case .responseTooLarge(let size):
            return "Geo 资源超过 8 MB 上限（\(size) bytes）。"
        case .emptyDownload:
            return "Geo 下载结果为空。"
        case .hashMismatch(let expected, let actual):
            return "Geo 资源 SHA-256 不匹配，期望 \(expected)，实际 \(actual)。"
        case .invalidConfiguration(let message):
            return "配置中的 Geo 结构无效：\(message)"
        case .ruleSetConflict(let tag, let reason):
            return "Geo rule_set「\(tag)」存在冲突：\(reason)"
        case .requiredRuleSetMissing(let tags):
            return "DNS 覆写需要以下 Geo rule_set，但配置或本地资源缺失：\(tags.joined(separator: ", "))。"
        }
    }
}
