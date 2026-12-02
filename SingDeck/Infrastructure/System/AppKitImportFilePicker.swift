import AppKit
import UniformTypeIdentifiers

@MainActor
struct AppKitImportFilePicker: ImportFilePicking {
    func pickFile(kind: ImportFileKind) -> URL? {
        let panel = NSOpenPanel()

        switch kind {
        case .profile:
            panel.title = "导入 sing-box 配置"
            panel.message = "导入时会校验 JSON 格式与 sing-box 配置有效性，不会修改原文件。"

            var allowedTypes: [UTType] = [.json, .plainText]
            if let yaml = UTType(filenameExtension: "yaml") {
                allowedTypes.append(yaml)
            }
            if let yml = UTType(filenameExtension: "yml") {
                allowedTypes.append(yml)
            }
            panel.allowedContentTypes = allowedTypes

        case .overrideScript:
            panel.title = "导入覆写脚本"
            panel.message = "脚本需定义 main(config) 或导出函数，原始配置会作为参数传入。"

            var allowedTypes: [UTType] = [.plainText]
            if let javascript = UTType(filenameExtension: "js") {
                allowedTypes.append(javascript)
            }
            if let javascript = UTType(filenameExtension: "javascript") {
                allowedTypes.append(javascript)
            }
            panel.allowedContentTypes = allowedTypes
        }

        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true

        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }
}
