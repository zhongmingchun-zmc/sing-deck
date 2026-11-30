import Foundation

typealias DNSOverrideSettingsProvider =
    @Sendable () throws -> DNSOverrideSettings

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
