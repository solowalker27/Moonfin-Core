import Foundation

enum LibraryLastPlayedOrdering {
    static func compare(_ lhs: MediaItem, _ rhs: MediaItem, descending: Bool) -> ComparisonResult {
        descending ? ascending(rhs, lhs) : ascending(lhs, rhs)
    }

    private static func ascending(_ lhs: MediaItem, _ rhs: MediaItem) -> ComparisonResult {
        let lhsDate = date(lhs)
        let rhsDate = date(rhs)
        if lhsDate != rhsDate {
            guard let lhsDate else { return .orderedAscending }
            guard let rhsDate else { return .orderedDescending }
            return lhsDate.compare(rhsDate)
        }
        let locale = Locale(identifier: "en_US_POSIX")
        let lhsName = (lhs.sortName ?? lhs.name).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
        let rhsName = (rhs.sortName ?? rhs.name).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
        if lhsName == rhsName { return .orderedSame }
        return lhsName < rhsName ? .orderedAscending : .orderedDescending
    }

    private static func date(_ item: MediaItem) -> Date? {
        guard let userData = item.userData, let value = userData.lastPlayedDate,
              let year = Int(value.prefix(4)), year > 1 else { return nil }
        return userData.lastPlayed
    }
}
