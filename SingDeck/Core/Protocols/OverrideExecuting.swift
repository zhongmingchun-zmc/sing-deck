import Foundation

protocol OverrideExecuting: Sendable {
    func validate(scriptData: Data, scriptName: String) throws
    func transform(configData: Data, scriptData: Data, scriptName: String) throws -> Data
}
