import Foundation
import JavaScriptCore

/// 使用系统 JavaScriptCore 执行用户覆写脚本，不向脚本暴露文件、网络或应用对象。
struct OverrideExecutionService: OverrideExecuting {
    private static let maximumScriptBytes = 8 * 1_024 * 1_024
    private static let maximumConfigBytes = 64 * 1_024 * 1_024

    /// 仅校验脚本语法与入口函数，不执行 `main`。
    func validate(
        scriptData: Data,
        scriptName: String
    ) throws {
        let context = try makeContext(
            scriptData: scriptData,
            scriptName: scriptName
        )
        _ = try entryFunction(in: context)
    }

    /// 将原始配置 JSON 传入 `main(config)`，返回脚本生成的 JSON 数据。
    func transform(
        configData: Data,
        scriptData: Data,
        scriptName: String
    ) throws -> Data {
        guard configData.count <= Self.maximumConfigBytes else {
            throw OverrideError.configurationReadFailed("配置文件超过 64 MB，已拒绝执行。")
        }

        let configObject: Any
        do {
            configObject = try JSONSerialization.jsonObject(with: configData)
        } catch {
            throw OverrideError.configurationReadFailed(error.localizedDescription)
        }
        guard let configDictionary = configObject as? [String: Any] else {
            throw OverrideError.configurationReadFailed("配置根节点不是 JSON Object。")
        }

        let normalizedConfigData: Data
        do {
            normalizedConfigData = try JSONSerialization.data(
                withJSONObject: configDictionary,
                options: []
            )
        } catch {
            throw OverrideError.configurationReadFailed(error.localizedDescription)
        }
        guard let configJSONString = String(
            data: normalizedConfigData,
            encoding: .utf8
        ) else {
            throw OverrideError.configurationReadFailed("配置无法转换为 UTF-8 JSON 文本。")
        }

        let context = try makeContext(
            scriptData: scriptData,
            scriptName: scriptName
        )
        let entry = try entryFunction(in: context)

        context.setObject(
            configJSONString,
            forKeyedSubscript: "__singdeckJSON" as NSString
        )
        _ = try evaluate(
            "var __singdeckConfig = JSON.parse(__singdeckJSON);",
            in: context,
            sourceURL: nil
        )

        guard let configArgument = context.objectForKeyedSubscript("__singdeckConfig"),
              configArgument.isObject else {
            throw OverrideError.executionFailed("无法把原始配置传入脚本。")
        }

        var capturedException: JSValue?
        context.exceptionHandler = { _, exception in
            if let exception, !exception.isUndefined {
                capturedException = exception
            }
        }
        context.exception = nil
        guard let result = entry.call(withArguments: [configArgument]) else {
            if let exception = capturedException ?? context.exception,
               !exception.isUndefined {
                throw OverrideError.executionFailed(exception.toString())
            }
            throw OverrideError.executionFailed("脚本没有返回结果。")
        }
        if let exception = capturedException ?? context.exception,
           !exception.isUndefined {
            throw OverrideError.executionFailed(exception.toString())
        }
        guard !result.isUndefined, !result.isNull, result.isObject else {
            throw OverrideError.invalidReturnValue
        }

        context.setObject(
            result,
            forKeyedSubscript: "__singdeckResult" as NSString
        )
        let thenType = try evaluate(
            "typeof __singdeckResult.then",
            in: context,
            sourceURL: nil
        )?.toString()
        if thenType == "function" {
            throw OverrideError.executionFailed(
                "脚本返回了 Promise。覆写入口必须同步返回配置对象。"
            )
        }
        let stringified = try evaluate(
            "JSON.stringify(__singdeckResult)",
            in: context,
            sourceURL: nil
        )
        guard let jsonString = stringified?.toString(),
              !jsonString.isEmpty,
              jsonString != "undefined" else {
            throw OverrideError.invalidReturnValue
        }
        guard let outputData = jsonString.data(using: .utf8) else {
            throw OverrideError.serializationFailed("返回结果不是 UTF-8 文本。")
        }

        let outputObject: Any
        do {
            outputObject = try JSONSerialization.jsonObject(with: outputData)
        } catch {
            throw OverrideError.serializationFailed(error.localizedDescription)
        }
        guard outputObject is [String: Any] else {
            throw OverrideError.invalidReturnValue
        }

        return outputData
    }

    private func makeContext(
        scriptData: Data,
        scriptName: String
    ) throws -> JSContext {
        guard scriptData.count <= Self.maximumScriptBytes else {
            throw OverrideError.invalidScript("脚本超过 8 MB，已拒绝导入。")
        }
        guard var source = String(data: scriptData, encoding: .utf8) else {
            throw OverrideError.unsupportedEncoding(scriptName)
        }
        if source.first == "\u{FEFF}" {
            source.removeFirst()
        }
        guard let context = JSContext() else {
            throw OverrideError.executionFailed("无法创建 JavaScript 运行环境。")
        }

        context.exception = nil
        _ = try evaluate(
            """
            if (typeof globalThis.module === "undefined") {
              globalThis.module = { exports: {} };
              globalThis.exports = globalThis.module.exports;
            }
            if (typeof globalThis.console === "undefined") {
              globalThis.console = {
                log: function () {},
                info: function () {},
                warn: function () {},
                error: function () {},
                debug: function () {}
              };
            }
            """,
            in: context,
            sourceURL: nil
        )
        _ = try evaluate(
            source,
            in: context,
            sourceURL: URL(fileURLWithPath: scriptName)
        )
        return context
    }

    /// 支持 `main(config)`、`module.exports = function` 与默认导出函数。
    private func entryFunction(in context: JSContext) throws -> JSValue {
        let lookup = """
        (function () {
          if (typeof main === "function") { return main; }
          if (typeof module !== "undefined"
              && module !== null
              && typeof module.exports === "function") {
            return module.exports;
          }
          if (typeof exports === "function") { return exports; }
          if (typeof exports === "object"
              && exports !== null
              && typeof exports.default === "function") {
            return exports.default;
          }
          if (typeof module !== "undefined"
              && module !== null
              && module.exports
              && typeof module.exports.default === "function") {
            return module.exports.default;
          }
          return undefined;
        })()
        """
        let value = try evaluate(lookup, in: context, sourceURL: nil)
        guard let value, value.isObject else {
            throw OverrideError.missingEntryPoint
        }
        return value
    }

    @discardableResult
    private func evaluate(
        _ source: String,
        in context: JSContext,
        sourceURL: URL?
    ) throws -> JSValue? {
        var capturedException: JSValue?
        context.exceptionHandler = { _, exception in
            if let exception, !exception.isUndefined {
                capturedException = exception
            }
        }
        context.exception = nil
        let result: JSValue?
        if let sourceURL {
            result = context.evaluateScript(source, withSourceURL: sourceURL)
        } else {
            result = context.evaluateScript(source)
        }

        if let exception = capturedException ?? context.exception,
           !exception.isUndefined {
            throw executionError(exception, scriptName: sourceURL?.lastPathComponent)
        }
        return result
    }

    private func executionError(
        _ exception: JSValue,
        scriptName: String?
    ) -> OverrideError {
        let message = exception.toString()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = message.isEmpty ? "未知 JavaScript 异常。" : message

        if let scriptName, !scriptName.isEmpty {
            return OverrideError.invalidScript("\(scriptName)：\(detail)")
        }
        return OverrideError.executionFailed(detail)
    }

}
