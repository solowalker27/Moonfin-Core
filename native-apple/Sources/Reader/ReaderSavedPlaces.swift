import Foundation

struct ReaderSavedPlace: Codable, Equatable, Identifiable {
    let section: String
    let title: String
    let index: Int
    let offset: Double
    var savedAt: Date = .now

    var id: String { section }
}

struct ReaderSavedPlaceStore {
    var defaults: UserDefaults = .standard

    func load(for key: ReaderBookmarkKey) -> [ReaderSavedPlace] {
        guard let name = key.storageKey(for: "savedPlaces"), let data = defaults.data(forKey: name) else { return [] }
        return (try? JSONDecoder().decode([ReaderSavedPlace].self, from: data)) ?? []
    }

    @discardableResult func add(_ place: ReaderSavedPlace, for key: ReaderBookmarkKey) -> Bool {
        var places = load(for: key)
        guard !places.contains(where: { $0.section == place.section }) else { return false }
        places.append(place)
        places.sort { $0.index < $1.index }
        save(places, for: key)
        return true
    }

    func remove(section: String, for key: ReaderBookmarkKey) {
        let places = load(for: key).filter { $0.section != section }
        save(places, for: key)
    }

    private func save(_ places: [ReaderSavedPlace], for key: ReaderBookmarkKey) {
        guard let name = key.storageKey(for: "savedPlaces"), let data = try? JSONEncoder().encode(places) else { return }
        defaults.set(data, forKey: name)
    }
}
