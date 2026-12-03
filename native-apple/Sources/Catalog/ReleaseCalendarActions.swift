import Foundation

enum ReleaseCalendarSelectionAction: String, Codable {
    case details, play
}

struct ReleaseCalendarActionPolicy {
    struct SeerrTarget: Equatable {
        enum Action { case details, request }

        let kind: SeerrKind
        let tmdbID: Int
        let action: Action
    }

    let entry: ReleaseCalendarEntry

    var playableID: String? { entry.playableID.flatMap { $0.isEmpty ? nil : $0 } }

    var libraryIDs: [String] {
        let item = entry.itemID.flatMap { $0.isEmpty ? nil : $0 }
        return [playableID, item == playableID ? nil : item].compactMap { $0 }
    }

    func matchesLibraryItem(_ item: MediaItem, id: String) -> Bool {
        item.id == id && item.isMissing != true && item.isVirtualItem != true
            && item.isPlaceholder != true && item.locationType?.lowercased() != "virtual"
    }

    func canPlay(_ item: MediaItem, kidsMode: KidsModePolicy) -> Bool {
        guard let playableID, kidsMode.allows(.calendar), kidsMode.allows(.play), kidsMode.allows(item),
              matchesLibraryItem(item, id: playableID), item.isPlayable else { return false }
        return item.type == (entry.isEpisode ? "Episode" : "Movie")
    }

    func seerrCandidate(hasLibraryItem: Bool, offersRequests: Bool) -> SeerrTarget? {
        guard let tmdbID = entry.tmdbID, tmdbID > 0 else { return nil }
        let kind: SeerrKind = entry.isEpisode ? .tv : .movie
        if !entry.monitored && playableID == nil && offersRequests {
            return .init(kind: kind, tmdbID: tmdbID, action: .request)
        }
        return hasLibraryItem ? nil : .init(kind: kind, tmdbID: tmdbID, action: .details)
    }

    func seerrTarget(hasLibraryItem: Bool, status: SeerrAccountStatus?, kidsMode: KidsModePolicy,
                     offersRequests: Bool) -> SeerrTarget? {
        guard kidsMode.allows(.calendar), kidsMode.allows(.requests),
              status?.enabled == true, status?.authenticated == true else { return nil }
        return seerrCandidate(hasLibraryItem: hasLibraryItem, offersRequests: offersRequests)
    }
}

extension ReleaseCalendarClient {
    var seerrClient: SeerrClient { SeerrClient(server: server, companion: companion) }
}
