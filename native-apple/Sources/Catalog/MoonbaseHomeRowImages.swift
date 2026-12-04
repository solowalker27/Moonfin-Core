import Foundation

struct MoonbaseHomeRowImages: Equatable, Sendable {
    enum Change: Codable, Equatable, Sendable {
        case `default`
        case image(NativeHomeRowImageType)

        var type: NativeHomeRowImageType? {
            if case .image(let type) = self { return type }
            return nil
        }
    }

    static let field = "homeRowImageTypes"

    private static let rowKeys = [
        HomeLayout.nextUp: "nextup",
        HomeLayout.latest: "latestmedia",
        HomeLayout.recentlyReleased: "recentlyreleased",
        HomeLayout.rewatch: "rewatch",
        HomeLayout.seasonal: "seasonal",
        HomeSupplement.favoriteMovies.id: "favoritemovies",
        HomeSupplement.favoriteShows.id: "favoriteseries",
        HomeSupplement.playlists.id: "playlists",
        HomeSupplement.collections.id: "collections"
    ]

    let wire: String

    static func supports(_ row: String) -> Bool { rowKeys[row] != nil }

    static func fromProfile(_ profile: [String: Any]) throws -> Self? {
        guard let value = MoonbaseHomeJSON.value(field, in: profile), !(value is NSNull) else { return nil }
        guard let wire = value as? String else { throw MediaServerError.invalidResponse }
        return Self(wire: wire)
    }

    func type(for row: String) -> NativeHomeRowImageType? {
        guard let key = Self.rowKeys[row] else { return nil }
        return wire.split(separator: ",").reversed().lazy.compactMap { pair in
            let parts = pair.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, Self.normalized(parts[0]) == key else { return nil }
            return NativeHomeRowImageType(rawValue: Self.normalized(parts[1]))
        }.first
    }

    func updating(_ changes: [String: Change]) -> Self {
        let updated = changes.compactMap { row, change in Self.rowKeys[row].map { ($0, change) } }
            .sorted { $0.0 < $1.0 }
        let keys = Set(updated.map(\.0))
        let unchanged = wire.split(separator: ",").filter { pair in
            let parts = pair.split(separator: ":", omittingEmptySubsequences: false)
            return parts.count != 2 || !keys.contains(Self.normalized(parts[0]))
        }.map(String.init)
        let added = updated.compactMap { key, change in change.type.map { "\(key):\($0.rawValue)" } }
        return Self(wire: (unchanged + added).joined(separator: ","))
    }

    private static func normalized(_ text: Substring) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

struct MoonbaseHomeRowImageSnapshot: Equatable {
    let profile: MoonbaseHomeDeviceProfile
    let revision: Int64?
    let device: MoonbaseHomeRowImages?
    let global: MoonbaseHomeRowImages?

    init(envelope: Data, profile: MoonbaseHomeDeviceProfile) throws {
        self.profile = profile
        let settings = try MoonbaseHomeJSON.object(envelope)
        revision = MoonbaseHomeJSON.value("lastUpdated", in: settings) as? Int64
        device = try Self.images(for: profile.rawValue, in: settings)
        global = try Self.images(for: "global", in: settings)
    }

    private static func images(for profile: String, in settings: [String: Any]) throws -> MoonbaseHomeRowImages? {
        guard let values = MoonbaseHomeJSON.value(profile, in: settings), !(values is NSNull) else { return nil }
        guard let values = values as? [String: Any] else { throw MediaServerError.invalidResponse }
        return try MoonbaseHomeRowImages.fromProfile(values)
    }
}
