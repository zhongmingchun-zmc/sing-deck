import Foundation

typealias DNSOverrideSettingsProvider =
    @Sendable () throws -> DNSOverrideSettings

// UserDefaults 的单次读/写由 Foundation 保证线程安全；此 store 只保存不可变引用。
// 每次调用独立创建 encoder/decoder，整份设置作为单个 Data 写入，不共享可变编解码器。
// 并发 save 采用最后一次写入获胜，不保证跨 load/save 的读改写事务或立即落盘。
struct DNSOverrideSettingsStore: @unchecked Sendable {
    static let userDefaultsKey = "SingDeck.DNSOverride"

    private let userDefaults: UserDefaults

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
    }

    func load() throws -> DNSOverrideSettings {
        guard let data = userDefaults.data(forKey: Self.userDefaultsKey) else {
            return .defaults
        }

        do {
            return try JSONDecoder().decode(DNSOverrideSettings.self, from: data)
        } catch {
            throw DNSOverrideError.invalidSettings(error.localizedDescription)
        }
    }

    func save(_ settings: DNSOverrideSettings) throws {
        do {
            let data = try JSONEncoder().encode(settings)
            userDefaults.set(data, forKey: Self.userDefaultsKey)
        } catch {
            throw DNSOverrideError.invalidSettings(error.localizedDescription)
        }
    }
}
