import Foundation

enum LibraryAlphabet {
    static let letters = ["#"] + "ABCDEFGHIJKLMNOPQRSTUVWXYZ".map(String.init)
    static let all = "ALL"

    static func applies(sort: LibrarySort, genreScope: GenreScope?) -> Bool {
        sort == .title && genreScope != .songs
    }

    static func bucket(for item: MediaItem) -> String? {
        let title = (item.sortName ?? item.name).trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = title.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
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
        var scannedCount = 0
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(15)
        while !Task.isCancelled, isCurrent(), clock.now < deadline {
            let visibleItems = items()
            if letter == all { return visibleItems.first?.id }
            if let match = visibleItems.dropFirst(scannedCount).first(where: { bucket(for: $0) == letter }) {
                return match.id
            }
            scannedCount = visibleItems.count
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
