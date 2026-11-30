import Foundation

enum DNSOverrideError: LocalizedError {
    case invalidConfigurationRoot
    case invalidDNSObject
    case invalidRouteObject
    case invalidExperimentalObject
    case invalidCacheFileObject
    case unsupportedDetourPolicy
    case emptyDefaultServer
    case invalidServer(String)
    case invalidPort(Int)
    case invalidFakeIPRange(String)
    case privateFakeIPRange(String)
    case managedServerTagConflict(String)
    case missingDomainResolver(String)
    case unknownDetourTag(String)
    case requiredRuleSetNotBound([String])
    case invalidSettings(String)
    case serializationFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidConfigurationRoot:
            return "运行时配置根节点必须是 JSON Object。"
        case .invalidDNSObject:
            return "配置中的 dns 字段不是 JSON Object，无法安全合并 DNS 覆写。"
        case .invalidRouteObject:
            return "配置中的 route 字段不是 JSON Object，无法更新默认域名解析器。"
        case .invalidExperimentalObject:
            return "配置中的 experimental 字段不是 JSON Object，无法安全启用 FakeIP 缓存。"
        case .invalidCacheFileObject:
            return "配置中的 experimental.cache_file 不是 JSON Object，无法安全启用 FakeIP 缓存。"
        case .unsupportedDetourPolicy:
            return "当前阶段只支持自动 DNS 出站策略。"
        case .emptyDefaultServer:
            return "默认 DNS 服务器不能为空。"
        case .invalidServer(let message):
            return "DNS 服务器配置无效：\(message)"
        case .invalidPort(let port):
            return "DNS 端口超出范围：\(port)"
        case .invalidFakeIPRange(let message):
            return "FakeIP 网段无效：\(message)"
        case .privateFakeIPRange(let message):
            return message
        case .managedServerTagConflict(let tag):
            return "配置已使用保留 DNS 服务器 tag「\(tag)」，DNS 覆写不会覆盖现有设置。"
        case .missingDomainResolver(let host):
            return "DNS 服务器主机名「\(host)」必须配置 domain_resolver。"
        case .unknownDetourTag(let tag):
            return "DNS detour 指定的出站「\(tag)」不存在。"
        case .requiredRuleSetNotBound(let tags):
            return "DNS 覆写依赖的 rule_set 尚未绑定到本地 Geo 资源：\(tags.joined(separator: ", "))。"
        case .invalidSettings(let message):
            return "DNS 覆写设置无法读取：\(message)"
        case .serializationFailed(let message):
            return "运行时配置序列化失败：\(message)"
        }
    }
}
