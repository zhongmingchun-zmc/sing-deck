import Foundation

/// 从当前生效的 sing-box JSON 配置中解析 `experimental.clash_api`。
struct ClashAPIConfigurationLoader: ClashAPIConfigurationLoading {
    let fileStorage: any FileStoring

    func load(from configURL: URL) throws -> ClashAPIConfiguration {
        guard fileStorage.fileExists(at: configURL) else {
            throw ClashAPIError.invalidConfiguration("配置文件不存在：\(configURL.path)")
        }

        let data: Data
        do {
            data = try fileStorage.readData(at: configURL)
        } catch {
            throw ClashAPIError.invalidConfiguration(error.localizedDescription)
        }

        guard let root = try? JSONSerialization.jsonObject(with: data, options: []),
              let rootDictionary = root as? [String: Any] else {
            throw ClashAPIError.invalidConfiguration("配置不是有效的 JSON 对象")
        }

        guard let experimental = rootDictionary["experimental"] as? [String: Any] else {
            throw ClashAPIError.notConfigured("配置中没有 experimental 字段")
        }

        guard let clashAPI = experimental["clash_api"] as? [String: Any] else {
            throw ClashAPIError.notConfigured("配置中没有 experimental.clash_api 字段")
        }

        guard let controller = clashAPI["external_controller"] as? String,
              !controller.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ClashAPIError.notConfigured("experimental.clash_api 未设置 external_controller")
        }

        let secret = (clashAPI["secret"] as? String) ?? ""
        let endpoint = try Self.parseEndpoint(controller)
        return ClashAPIConfiguration(host: endpoint.host, port: endpoint.port, secret: secret)
    }

    /// 支持 `127.0.0.1:9090`、`http://127.0.0.1:9090`、`[::1]:9090` 三种写法。
    private static func parseEndpoint(_ raw: String) throws -> (host: String, port: Int) {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("http://") {
            value = String(value.dropFirst("http://".count))
        } else if value.hasPrefix("https://") {
            value = String(value.dropFirst("https://".count))
        }
        if let slashIndex = value.firstIndex(of: "/") {
            value = String(value[..<slashIndex])
        }

        let host: String
        let portText: String
        if value.hasPrefix("[") {
            guard let closingBracket = value.firstIndex(of: "]") else {
                throw ClashAPIError.invalidConfiguration("external_controller 地址无效：\(raw)")
            }
            host = String(value[value.index(after: value.startIndex)..<closingBracket])
            let remainder = value[value.index(after: closingBracket)...]
            guard remainder.hasPrefix(":"), remainder.count > 1 else {
                throw ClashAPIError.invalidConfiguration("external_controller 缺少端口：\(raw)")
            }
            portText = String(remainder.dropFirst())
        } else {
            guard let colonIndex = value.lastIndex(of: ":") else {
                throw ClashAPIError.invalidConfiguration("external_controller 缺少端口：\(raw)")
            }
            host = String(value[..<colonIndex])
            portText = String(value[value.index(after: colonIndex)...])
        }

        guard !host.isEmpty, let port = Int(portText), (1...65_535).contains(port) else {
            throw ClashAPIError.invalidConfiguration("external_controller 地址或端口无效：\(raw)")
        }
        return (host, port)
    }
}
