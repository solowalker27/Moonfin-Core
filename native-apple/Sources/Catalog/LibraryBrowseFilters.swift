import Foundation

struct LibraryBrowseFilters: Codable, Equatable, Sendable {
    enum PlayedStatus: String, CaseIterable, Codable, Identifiable, Sendable {
        case all, unplayed, played, inProgress

        var id: Self { self }

        var title: String {
            switch self {
            case .all: "All Titles"
            case .unplayed: "Unplayed"
            case .played: "Played"
            case .inProgress: "In Progress"
            }
        }

        fileprivate var mediaParameter: String? {
            switch self {
            case .all: nil
            case .unplayed: "IsUnplayed"
            case .played: "IsPlayed"
            case .inProgress: "IsResumable"
            }
        }

        fileprivate var plexParameter: URLQueryItem? {
            switch self {
            case .all: nil
            case .unplayed: URLQueryItem(name: "unwatched", value: "1")
            case .played: URLQueryItem(name: "unwatched", value: "0")
            case .inProgress: URLQueryItem(name: "inProgress", value: "1")
            }
        }
    }

    var playedStatus: PlayedStatus = .all
    var favoritesOnly = false

    init(playedStatus: PlayedStatus = .all, favoritesOnly: Bool = false) {
        self.playedStatus = playedStatus
        self.favoritesOnly = favoritesOnly
    }

    init(legacy filter: LibraryFilter) {
        switch filter {
        case .all: self.init()
        case .unplayed: self.init(playedStatus: .unplayed)
        case .played: self.init(playedStatus: .played)
        case .favorite: self.init(favoritesOnly: true)
        }
    }

    var legacy: LibraryFilter {
        switch playedStatus {
        case .unplayed: .unplayed
        case .played: .played
        case .all, .inProgress: favoritesOnly ? .favorite : .all
        }
    }

    func requests(for kind: ServerKind) -> [URLQueryItem] {
        var query: [URLQueryItem] = []
        if kind == .plex {
            if let played = playedStatus.plexParameter { query.append(played) }
            if favoritesOnly { query.append(URLQueryItem(name: "userRating", value: "10")) }
        } else {
            if let played = playedStatus.mediaParameter { query.append(URLQueryItem(name: "Filters", value: played)) }
            if favoritesOnly { query.append(URLQueryItem(name: "IsFavorite", value: "true")) }
        }
        return query
    }

    func includes(_ item: MediaItem) -> Bool {
        guard !favoritesOnly || item.userData?.isFavorite == true else { return false }
        switch playedStatus {
        case .all: return true
        case .unplayed: return item.userData?.played != true
        case .played: return item.userData?.played == true
        case .inProgress: return (item.userData?.positionTicks ?? 0) > 0 && item.userData?.played != true
        }
    }
}

extension LibraryFilter {
    func queryItems(for kind: ServerKind, browseFilters: LibraryBrowseFilters?) -> [URLQueryItem] {
        if let browseFilters { return browseFilters.requests(for: kind) }
        if kind == .plex { return LibraryBrowseFilters(legacy: self).requests(for: kind) }
        return self == .all ? [] : [URLQueryItem(name: "Filters", value: rawValue)]
    }
}
