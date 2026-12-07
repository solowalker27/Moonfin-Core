import Foundation

enum CombinedHomeActivity {
    static let title = LocalizedStringResource("Continue Watching & Next Up")

    static func titles(resume: [MediaItem], nextUp: [MediaItem], appendingTo existing: [MediaItem] = []) -> [MediaItem] {
        let displayed = Set(existing.map(\.id))
        let arrivals = (resume + nextUp).filter { !displayed.contains($0.id) }
        return existing + merge(arrivals, identity: \.id, lastPlayed: { $0.userData?.lastPlayed })
    }

    static func hits(resume: [FederatedSearch.Hit], nextUp: [FederatedSearch.Hit]) -> [FederatedSearch.Hit] {
        merge(resume + nextUp, identity: \.id, lastPlayed: { $0.item.userData?.lastPlayed })
    }

    private static func merge<Item, ID: Hashable>(_ items: [Item], identity: (Item) -> ID,
                                                  lastPlayed: (Item) -> Date?) -> [Item] {
        var positions: [ID: Int] = [:]
        var unique: [(item: Item, date: Date?)] = []
        for item in items {
            let id = identity(item)
            let date = lastPlayed(item)
            if let position = positions[id] {
                // Emby can put an undated Next Up episode into Resume too.
                if unique[position].date == nil, date != nil { unique[position] = (item, date) }
            } else {
                positions[id] = unique.count
                unique.append((item, date))
            }
        }
        return unique.enumerated().sorted { left, right in
            let leftDate = left.element.date ?? .distantPast
            let rightDate = right.element.date ?? .distantPast
            return leftDate == rightDate ? left.offset < right.offset : leftDate > rightDate
        }.map(\.element.item)
    }
}
