import Foundation

enum LibraryAlphabet {
    static let letters = ["#"] + "ABCDEFGHIJKLMNOPQRSTUVWXYZ".map(String.init)
    static let all = "ALL"

    static func applies(sort: LibrarySort, genreScope: GenreScope?) -> Bool {
        sort == .title && genreScope != .songs
    }

    static func bucket(for item: MediaItem) -> String? {
        bucket(forTitle: item.sortName ?? item.name)
    }

    static func bucket(forTitle title: String) -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = trimmed.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        guard let initial = normalized.uppercased().unicodeScalars.first else { return nil }
        switch initial {
        case "A"..."Z": return String(initial)
        case "Æ": return "A"
        case "Ð", "Đ": return "D"
        case "Ł": return "L"
        case "Ø": return "O"
        case "Þ": return "T"
        default: return "#"
        }
    }

    @MainActor
    static func find(_ letter: String, items: () -> [MediaItem], loadNextPage: () async -> Bool,
                     isCurrent: () -> Bool) async -> String? {
        await findTarget(letter, rows: items, item: { $0 }, loadNextPage: loadNextPage, isCurrent: isCurrent)?.id
    }

    @MainActor
    static func findTarget<Row: Identifiable>(_ letter: String, rows: () -> [Row], item: (Row) -> MediaItem,
                                              loadNextPage: () async -> Bool, isCurrent: () -> Bool) async -> Row? {
        await findTarget(letter, rows: rows, bucket: { bucket(for: item($0)) },
                         loadNextPage: loadNextPage, isCurrent: isCurrent)
    }

    @MainActor
    static func findTarget<Row: Identifiable>(_ letter: String, rows: () -> [Row], bucket: (Row) -> String?,
                                              loadNextPage: () async -> Bool, isCurrent: () -> Bool) async -> Row? {
        var checked = Set<Row.ID>()
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(15)
        while !Task.isCancelled, isCurrent(), clock.now < deadline {
            let visible = rows()
            if letter == all { return visible.first }
            if let match = visible.first(where: { checked.insert($0.id).inserted && bucket($0) == letter }) {
                return match
            }
            guard await loadNextPage() else { return nil }
        }
        return nil
    }

    static func label(for letter: String) -> String {
        switch letter {
        case all: "First Title"
        case "#": "Numbers and Symbols"
        default: letter
        }
    }
}
