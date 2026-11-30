import Foundation

/// 覆写脚本导入、执行与运行时配置生成相关错误。
enum OverrideError: LocalizedError, Equatable, Sendable {
    case scriptNotFound(String)
    case sourceFileNotFound(String)
    case invalidRemoteURL
    case downloadFailed(String)
    case unsupportedEncoding(String)
    case invalidScript(String)
    case missingEntryPoint
    case executionFailed(String)
    case invalidReturnValue
    case serializationFailed(String)
    case storageError(String)
    case noActiveProfile
    case configurationReadFailed(String)

    var errorDescription: String? {
        switch self {
        case .scriptNotFound(let detail):
            return "未找到覆写脚本：\(detail)"
        case .sourceFileNotFound(let path):
            return "未找到覆写脚本来源文件：\(path)"
        case .invalidRemoteURL:
            return "覆写脚本链接无效，仅支持 http 或 https。"
        case .downloadFailed(let detail):
            return "下载覆写脚本失败：\n\(detail)"
        case .unsupportedEncoding(let name):
            return "覆写脚本「\(name)」不是有效的 UTF-8 文本。"
        case .invalidScript(let detail):
            return "JavaScript 语法错误：\n\(detail)"
        case .missingEntryPoint:
            return "脚本未导出入口函数。请定义 function main(config) { ... return config; }。"
        case .executionFailed(let detail):
            return "覆写脚本执行失败：\n\(detail)"
        case .invalidReturnValue:
            return "脚本必须返回一个 sing-box 配置对象（JSON Object）。"
        case .serializationFailed(let detail):
            return "覆写结果无法序列化为 JSON：\n\(detail)"
        case .storageError(let detail):
            return "覆写文件存储失败：\(detail)"
        case .noActiveProfile:
            return "当前没有生效配置，无法运行覆写测试。请先在配置页切换一个配置。"
        case .configurationReadFailed(let detail):
            return "读取原始配置失败：\n\(detail)"
        }
    }
}
