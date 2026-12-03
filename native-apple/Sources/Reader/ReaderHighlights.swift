import Foundation

struct ReaderHighlight: Codable, Identifiable {
    let id: UUID
    let chapter: String
    let text: String

    static func snippet(from selection: String) -> String? {
        let normalized = selection.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !normalized.isEmpty else { return nil }
        return normalized.count > 280 ? String(normalized.prefix(280)) + "…" : normalized
    }
}

struct ReaderHighlightStore {
    var defaults: UserDefaults = .standard

    func load(for key: ReaderBookmarkKey) -> [ReaderHighlight] {
        guard let name = key.storageKey(for: "highlights"), let data = defaults.data(forKey: name) else { return [] }
        return (try? JSONDecoder().decode([ReaderHighlight].self, from: data)) ?? []
    }

    @discardableResult func add(selection: String, chapter: String, for key: ReaderBookmarkKey) -> Bool {
        guard let text = ReaderHighlight.snippet(from: selection) else { return false }
        var highlights = load(for: key)
        guard !highlights.contains(where: { $0.chapter == chapter && $0.text == text }) else { return false }
        highlights.insert(ReaderHighlight(id: UUID(), chapter: chapter, text: text), at: 0)
        save(highlights, for: key)
        return true
    }

    func remove(id: UUID, for key: ReaderBookmarkKey) {
        save(load(for: key).filter { $0.id != id }, for: key)
    }

    private func save(_ highlights: [ReaderHighlight], for key: ReaderBookmarkKey) {
        guard let name = key.storageKey(for: "highlights"), let data = try? JSONEncoder().encode(highlights) else { return }
        defaults.set(data, forKey: name)
    }
}
