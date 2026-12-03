import Foundation

struct ReaderBookmarkKey: Codable, Hashable {
    let accountID: String
    let itemID: String

    func storageKey(for category: String) -> String? {
        // Encoding an ordered tuple prevents collisions across server/profile IDs.
        guard let data = try? JSONEncoder().encode([accountID, itemID]) else { return nil }
        return "moonfin.reader.\(category)." + data.base64EncodedString()
    }
}

struct ReaderBookmark: Codable, Equatable {
    let section: String
    let scrollFraction: Double
    var savedAt: Date? = nil
    var reportedTicks: Int64? = nil
}

struct ReaderBookmarkStore {
    var defaults: UserDefaults = .standard

    func load(for key: ReaderBookmarkKey) -> ReaderBookmark? {
        guard let key = key.storageKey(for: "bookmark"), let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(ReaderBookmark.self, from: data)
    }

    func save(_ bookmark: ReaderBookmark, for key: ReaderBookmarkKey) {
        guard let key = key.storageKey(for: "bookmark"), let data = try? JSONEncoder().encode(bookmark) else { return }
        defaults.set(data, forKey: key)
    }
}
