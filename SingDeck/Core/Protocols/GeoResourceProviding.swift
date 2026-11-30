import Foundation

/// 为运行时配置生成提供已安装的 Geo 资源状态，便于测试替换与依赖注入。
protocol GeoResourceProviding: Sendable {
    func prepare() async throws -> [GeoResourceSnapshot]
}
