import Foundation

struct HomeVisibility {
    static let storageKey = "hiddenHomeTitles"

    private var hiddenByAccount: [String: Set<String>]

    init(data: Data = Data()) {
        hiddenByAccount = (try? JSONDecoder().decode([String: Set<String>].self, from: data)) ?? [:]
    }

    var data: Data {
        (try? JSONEncoder().encode(hiddenByAccount)) ?? Data()
    }

    func hasHidden(accountID: String) -> Bool {
        hiddenByAccount[accountID]?.isEmpty == false
    }

    func continueWatching(_ items: [MediaItem], accountID: String) -> [MediaItem] {
        guard let hidden = hiddenByAccount[accountID], !hidden.isEmpty else { return items }
        return items.filter { !hidden.contains(key(for: $0)) }
    }

    static func hasResumeBookmark(_ item: MediaItem) -> Bool {
        (item.userData?.positionTicks ?? 0) > 0 && item.userData?.played != true
    }

    func showsInContinueWatching(_ item: MediaItem, accountID: String) -> Bool {
        hiddenByAccount[accountID]?.contains(key(for: item)) != true
    }

    mutating func hide(_ item: MediaItem, accountID: String) {
        hiddenByAccount[accountID, default: []].insert(key(for: item))
    }

    static func canHideFromNextUp(_ item: MediaItem) -> Bool {
        nextUpKey(for: item) != nil
    }

    func showsInNextUp(_ item: MediaItem, accountID: String) -> Bool {
        guard let key = Self.nextUpKey(for: item) else { return true }
        return hiddenByAccount[accountID]?.contains(key) != true
    }

    mutating func hideFromNextUp(_ item: MediaItem, accountID: String) {
        guard let key = Self.nextUpKey(for: item) else { return }
        hide(item, accountID: accountID)
        hiddenByAccount[accountID, default: []].insert(key)
    }

    mutating func restore(accountID: String) {
        hiddenByAccount[accountID] = nil
    }

    private func key(for item: MediaItem) -> String {
        if item.type == "Episode", let seriesID = item.seriesID, !seriesID.isEmpty {
            return "series:\(seriesID)"
        }
        return "item:\(item.id)"
    }

    private static func nextUpKey(for item: MediaItem) -> String? {
        guard item.type == "Episode", let seriesID = item.seriesID, !seriesID.isEmpty else { return nil }
        return "nextUp:series:\(seriesID)"
    }
}
