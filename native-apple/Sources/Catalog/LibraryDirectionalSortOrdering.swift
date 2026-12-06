import Foundation

enum LibraryDirectionalSortOrdering {
    static func compare(_ lhs: MediaItem, _ rhs: MediaItem, sort: LibrarySort) -> ComparisonResult {
        sort.isDescending ? ascending(rhs, lhs, sort: sort) : ascending(lhs, rhs, sort: sort)
    }

    private static func ascending(_ lhs: MediaItem, _ rhs: MediaItem, sort: LibrarySort) -> ComparisonResult {
        let order = switch sort {
        case .lastPlayed, .lastPlayedDescending: compareValues(date(lhs), date(rhs))
        case .runtime, .runtimeDescending: compareValues(lhs.runtimeTicks, rhs.runtimeTicks)
        case .criticRating, .criticRatingDescending: compareValues(criticRating(lhs), criticRating(rhs))
        default: ComparisonResult.orderedSame
        }
        if order != .orderedSame { return order }
        let locale = Locale(identifier: "en_US_POSIX")
        let lhsName = (lhs.sortName ?? lhs.name).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
        let rhsName = (rhs.sortName ?? rhs.name).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
        if lhsName == rhsName { return .orderedSame }
        return lhsName < rhsName ? .orderedAscending : .orderedDescending
    }

    private static func compareValues<Value: Comparable>(_ lhs: Value?, _ rhs: Value?) -> ComparisonResult {
        if lhs == rhs { return .orderedSame }
        if let lhs, let rhs { return lhs < rhs ? .orderedAscending : .orderedDescending }
        return lhs == nil ? .orderedAscending : .orderedDescending
    }

    private static func criticRating(_ item: MediaItem) -> Double? {
        guard let value = item.criticRating, value.isFinite else { return nil }
        return value
    }

    private static func date(_ item: MediaItem) -> Date? {
        guard let userData = item.userData, let value = userData.lastPlayedDate,
              let year = Int(value.prefix(4)), year > 1 else { return nil }
        return userData.lastPlayed
    }
}
