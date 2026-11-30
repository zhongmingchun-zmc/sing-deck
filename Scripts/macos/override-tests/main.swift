import Darwin
import Foundation

@main
enum OverrideSmokeTests {
    static func main() {
        check("main(config) transforms JSON") {
            let service = OverrideExecutionService()
            let output = try service.transform(
                configData: configData,
                scriptData: Data(
                    """
                    function main(config) {
                      config.inbounds[0].listen_port = 7890;
                      config.experimental = { cache_file: { enabled: true } };
                      return config;
                    }
                    """.utf8
                ),
                scriptName: "main.js"
            )
            let root = try jsonObject(output)
            let inbounds = root["inbounds"] as? [[String: Any]]
            let experimental = root["experimental"] as? [String: Any]
            let cacheFile = experimental?["cache_file"] as? [String: Any]
            guard inbounds?.first?["listen_port"] as? Int == 7890 else {
                throw TestFailure("listen_port was not updated")
            }
            guard cacheFile?["enabled"] as? Bool == true else {
                throw TestFailure("new experimental object was not preserved")
            }
        }

        check("module.exports is supported") {
            let service = OverrideExecutionService()
            let output = try service.transform(
                configData: configData,
                scriptData: Data(
                    """
                    module.exports = function (config) {
                      config.log.level = "debug";
                      return config;
                    };
                    """.utf8
                ),
                scriptName: "module.js"
            )
            let root = try jsonObject(output)
            let log = root["log"] as? [String: Any]
            guard log?["level"] as? String == "debug" else {
                throw TestFailure("module.exports did not execute")
            }
        }

        check("missing entry point is rejected") {
            let service = OverrideExecutionService()
            do {
                try service.validate(
                    scriptData: Data("var value = 1;".utf8),
                    scriptName: "missing.js"
                )
                throw TestFailure("missing main was accepted")
            } catch OverrideError.missingEntryPoint {
                return
            }
        }

        check("top-level syntax error is rejected") {
            let service = OverrideExecutionService()
            do {
                try service.validate(
                    scriptData: Data("function main(config) {".utf8),
                    scriptName: "syntax.js"
                )
                throw TestFailure("syntax error was accepted")
            } catch OverrideError.invalidScript {
                return
            }
        }

        check("thrown script error is surfaced") {
            let service = OverrideExecutionService()
            do {
                _ = try service.transform(
                    configData: configData,
                    scriptData: Data(
                        """
                        function main(config) {
                          throw new Error("boom");
                        }
                        """.utf8
                    ),
                    scriptName: "throw.js"
                )
                throw TestFailure("script exception was ignored")
            } catch let error as OverrideError {
                guard error.localizedDescription.contains("boom") else {
                    throw TestFailure("exception text was not preserved")
                }
            }
        }

        check("missing return value is rejected") {
            let service = OverrideExecutionService()
            do {
                _ = try service.transform(
                    configData: configData,
                    scriptData: Data(
                        """
                        function main(config) {
                          config.log.level = "warn";
                        }
                        """.utf8
                    ),
                    scriptName: "no-return.js"
                )
                throw TestFailure("undefined return was accepted")
            } catch OverrideError.invalidReturnValue {
                return
            }
        }

        check("exports.default and console are supported") {
            let service = OverrideExecutionService()
            let output = try service.transform(
                configData: configData,
                scriptData: Data(
                    """
                    console.log("ignored");
                    exports.default = function (config) {
                      config.log.level = "trace";
                      return config;
                    };
                    """.utf8
                ),
                scriptName: "default.js"
            )
            let root = try jsonObject(output)
            let log = root["log"] as? [String: Any]
            guard log?["level"] as? String == "trace" else {
                throw TestFailure("exports.default did not execute")
            }
        }

        check("async return value is rejected") {
            let service = OverrideExecutionService()
            do {
                _ = try service.transform(
                    configData: configData,
                    scriptData: Data(
                        """
                        function main(config) {
                          return Promise.resolve(config);
                        }
                        """.utf8
                    ),
                    scriptName: "promise.js"
                )
                throw TestFailure("Promise return was accepted")
            } catch let error as OverrideError {
                guard error.localizedDescription.contains("Promise") else {
                    throw TestFailure("Promise error was not explained")
                }
            }
        }

        if failures == 0 {
            print("All override smoke tests passed.")
        } else {
            print("\(failures) override smoke test(s) failed.")
            exit(1)
        }
    }

    private static let configData = Data(
        """
        {
          "log": { "level": "info" },
          "inbounds": [
            {
              "type": "mixed",
              "tag": "mixed-in",
              "listen": "127.0.0.1",
              "listen_port": 65535
            }
          ],
          "outbounds": [
            { "type": "direct", "tag": "direct" }
          ]
        }
        """.utf8
    )

    private static var failures = 0

    private static func jsonObject(_ data: Data) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TestFailure("output is not a JSON object")
        }
        return object
    }

    private static func check(
        _ name: String,
        _ body: () throws -> Void
    ) {
        do {
            try body()
            print("PASS  \(name)")
        } catch {
            failures += 1
            print("FAIL  \(name): \(error)")
        }
    }
}

private enum TestFailure: Error, CustomStringConvertible {
    case message(String)

    init(_ message: String) {
        self = .message(message)
    }

    var description: String {
        switch self {
        case .message(let message):
            return message
        }
    }
}
