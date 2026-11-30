import Foundation

/// 统一 JSON 格式化选项，供运行时预览、覆写测试与脚本输出使用。
enum JSONDocumentFormatter {
    static func prettyData(from data: Data) throws -> Data {
        let object = try JSONSerialization.jsonObject(with: data)
        return try JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
    }

    static func prettyString(from data: Data) throws -> String {
        let prettyData = try prettyData(from: data)
        return String(decoding: prettyData, as: UTF8.self)
    }
}
