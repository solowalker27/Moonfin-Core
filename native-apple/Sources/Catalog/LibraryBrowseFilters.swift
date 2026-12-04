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
    var years: Set<Int> = []
    var contentRatings: Set<String> = []

    private enum CodingKeys: String, CodingKey {
        case playedStatus, favoritesOnly, years, contentRatings
    }

    init(playedStatus: PlayedStatus = .all, favoritesOnly: Bool = false, years: Set<Int> = [],
         contentRatings: Set<String> = []) {
        self.playedStatus = playedStatus
        self.favoritesOnly = favoritesOnly
        self.years = years
        self.contentRatings = contentRatings
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        playedStatus = try values.decodeIfPresent(PlayedStatus.self, forKey: .playedStatus) ?? .all
        favoritesOnly = try values.decodeIfPresent(Bool.self, forKey: .favoritesOnly) ?? false
        years = try values.decodeIfPresent(Set<Int>.self, forKey: .years) ?? []
        contentRatings = try values.decodeIfPresent(Set<String>.self, forKey: .contentRatings) ?? []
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
        let selectedYears = years.filter(LibraryBrowseFacets.isYear).sorted().map(String.init)
        if !selectedYears.isEmpty {
            query.append(URLQueryItem(name: kind == .plex ? "year" : "Years", value: selectedYears.joined(separator: ",")))
        }
        let selectedRatings = contentRatings.filter { !$0.isEmpty }.sorted()
        if !selectedRatings.isEmpty {
            query.append(URLQueryItem(name: kind == .plex ? "contentRating" : "OfficialRatings",
                                      value: selectedRatings.joined(separator: kind == .plex ? "," : "|")))
        }
        return query
    }

    func includes(_ item: MediaItem) -> Bool {
        guard !favoritesOnly || item.userData?.isFavorite == true else { return false }
        guard years.isEmpty || item.productionYear.map(years.contains) == true else { return false }
        guard contentRatings.isEmpty || item.officialRating.map(contentRatings.contains) == true else { return false }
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
