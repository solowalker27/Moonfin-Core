import Foundation

struct SiloStartupReference: Codable, Equatable {
    static let lastUsedKey = "lastUsedSiloProfile"
    static let preferredKey = "preferredSiloStartupProfile"

    let savedAccountID: String
    let profileID: String
    let profileName: String

    var id: String { "silo|\(savedAccountID.utf8.count)|\(savedAccountID)|\(profileID)" }

    init(account: SiloSavedAccount, profile: SiloProfile) {
        savedAccountID = account.id
        profileID = profile.id
        profileName = profile.name
    }

    static func load(key: String, from defaults: UserDefaults) -> Self? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    func save(key: String, to defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(self), forKey: key)
    }
}

struct SiloStartupDestination: Equatable {
    enum Selection: Equatable {
        case chooseProfile
        case unlock(SiloProfile)
        case open(SiloProfile)
    }

    let account: SiloSavedAccount
    let reference: SiloStartupReference
    let requiresFreshAuthentication: Bool

    func selection(from profiles: [SiloProfile]) -> Selection {
        guard let profile = profiles.first(where: { $0.id == reference.profileID }) else { return .chooseProfile }
        return profile.hasPIN ? .unlock(profile) : .open(profile)
    }
}
