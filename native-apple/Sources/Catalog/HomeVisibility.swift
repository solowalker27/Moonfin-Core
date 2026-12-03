import Foundation

struct HomeVisibility {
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

    func showsInContinueWatching(_ item: MediaItem, accountID: String) -> Bool {
        hiddenByAccount[accountID]?.contains(key(for: item)) != true
    }

    mutating func hide(_ item: MediaItem, accountID: String) {
        hiddenByAccount[accountID, default: []].insert(key(for: item))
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
}
