import Foundation

struct ReaderBookmarkKey: Codable, Hashable {
    let accountID: String
    let itemID: String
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
        guard let key = storageKey(for: key), let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(ReaderBookmark.self, from: data)
    }

    func save(_ bookmark: ReaderBookmark, for key: ReaderBookmarkKey) {
        guard let key = storageKey(for: key), let data = try? JSONEncoder().encode(bookmark) else { return }
        defaults.set(data, forKey: key)
    }

    private func storageKey(for key: ReaderBookmarkKey) -> String? {
        // Encoding an ordered tuple prevents collisions across server/profile IDs.
        let parts = [key.accountID, key.itemID]
        guard let data = try? JSONEncoder().encode(parts) else { return nil }
        return "moonfin.reader.bookmark." + data.base64EncodedString()
    }
}
