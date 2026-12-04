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
    var audioLanguages: Set<String> = []
    var subtitleLanguages: Set<String> = []
    var tags: Set<String> = []
    var genres: Set<String> = []
    var videoQuality: Set<LibraryVideoQuality> = []
    var videoFeatures: Set<LibraryVideoFeature> = []
    var videoSources: Set<LibraryVideoSource> = []
    var seriesStatus: LibrarySeriesStatus = .all
    var myRating: LibraryMyRating = .all

    private enum CodingKeys: String, CodingKey {
        case playedStatus, favoritesOnly, years, contentRatings, audioLanguages, subtitleLanguages
        case tags, genres, videoQuality, videoFeatures, videoSources, seriesStatus, myRating
    }

    init(playedStatus: PlayedStatus = .all, favoritesOnly: Bool = false, years: Set<Int> = [],
         contentRatings: Set<String> = [], audioLanguages: Set<String> = [], subtitleLanguages: Set<String> = [],
         tags: Set<String> = [], genres: Set<String> = [], videoQuality: Set<LibraryVideoQuality> = [],
         videoFeatures: Set<LibraryVideoFeature> = [], videoSources: Set<LibraryVideoSource> = [],
         seriesStatus: LibrarySeriesStatus = .all, myRating: LibraryMyRating = .all) {
        self.playedStatus = playedStatus
        self.favoritesOnly = favoritesOnly
        self.years = years
        self.contentRatings = contentRatings
        self.audioLanguages = audioLanguages
        self.subtitleLanguages = subtitleLanguages
        self.tags = tags
        self.genres = genres
        self.videoQuality = videoQuality
        self.videoFeatures = videoFeatures
        self.videoSources = videoSources
        self.seriesStatus = seriesStatus
        self.myRating = myRating
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        playedStatus = try values.decodeIfPresent(PlayedStatus.self, forKey: .playedStatus) ?? .all
        favoritesOnly = try values.decodeIfPresent(Bool.self, forKey: .favoritesOnly) ?? false
        years = try values.decodeIfPresent(Set<Int>.self, forKey: .years) ?? []
        contentRatings = try values.decodeIfPresent(Set<String>.self, forKey: .contentRatings) ?? []
        audioLanguages = try values.decodeIfPresent(Set<String>.self, forKey: .audioLanguages) ?? []
        subtitleLanguages = try values.decodeIfPresent(Set<String>.self, forKey: .subtitleLanguages) ?? []
        tags = try values.decodeIfPresent(Set<String>.self, forKey: .tags) ?? []
        genres = try values.decodeIfPresent(Set<String>.self, forKey: .genres) ?? []
        videoQuality = try values.decodeIfPresent(Set<LibraryVideoQuality>.self, forKey: .videoQuality) ?? []
        videoFeatures = try values.decodeIfPresent(Set<LibraryVideoFeature>.self, forKey: .videoFeatures) ?? []
        videoSources = try values.decodeIfPresent(Set<LibraryVideoSource>.self, forKey: .videoSources) ?? []
        seriesStatus = try values.decodeIfPresent(LibrarySeriesStatus.self, forKey: .seriesStatus) ?? .all
        myRating = try values.decodeIfPresent(LibraryMyRating.self, forKey: .myRating) ?? .all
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

    func restrictingVideoQuality(to options: [LibraryVideoQuality]) -> Self {
        var filters = self
        filters.videoQuality.formIntersection(options)
        return filters
    }

    func restrictingVideoFeatures(to options: [LibraryVideoFeature]) -> Self {
        var filters = self
        filters.videoFeatures.formIntersection(options)
        return filters
    }

    func restrictingVideoSources(to options: [LibraryVideoSource]) -> Self {
        var filters = self
        filters.videoSources.formIntersection(options)
        return filters
    }

    func restrictingSeriesStatus(to options: [LibrarySeriesStatus]) -> Self {
        var filters = self
        filters.seriesStatus = seriesStatus.limited(to: options)
        return filters
    }

    func restrictingMyRating(to options: [LibraryMyRating]) -> Self {
        var filters = self
        filters.myRating = myRating.limited(to: options)
        return filters
    }

    func requests(for kind: ServerKind) -> [URLQueryItem] {
        var query: [URLQueryItem] = []
        if kind == .plex {
            if let played = playedStatus.plexParameter { query.append(played) }
            if favoritesOnly { query.append(URLQueryItem(name: "userRating", value: "10")) }
        } else {
            let mediaFilters = [playedStatus.mediaParameter, myRating.mediaParameter].compactMap { $0 }
            if !mediaFilters.isEmpty {
                query.append(URLQueryItem(name: "Filters", value: mediaFilters.joined(separator: ",")))
            }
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
        let languageParameters = [
            (kind == .plex ? "audioLanguage" : "AudioLanguages", audioLanguages),
            (kind == .plex ? "subtitleLanguage" : "SubtitleLanguages", subtitleLanguages),
        ]
        for (name, languages) in languageParameters {
            let selected = languages.filter { !$0.isEmpty }.sorted()
            if !selected.isEmpty { query.append(URLQueryItem(name: name, value: selected.joined(separator: ","))) }
        }
        let selectedTags = tags.filter { !$0.isEmpty }.sorted()
        if !selectedTags.isEmpty {
            query.append(URLQueryItem(name: kind == .plex ? "label" : "Tags",
                                      value: selectedTags.joined(separator: kind == .plex ? "," : "|")))
        }
        let selectedGenres = genres.filter { !$0.isEmpty }.sorted()
        if !selectedGenres.isEmpty {
            query.append(URLQueryItem(name: kind == .plex ? "genre" : "Genres",
                                      value: selectedGenres.joined(separator: kind == .plex ? "," : "|")))
        }
        query += LibraryVideoQuality.query(for: kind, selection: videoQuality)
        query += LibraryVideoFeature.query(for: kind, selection: videoFeatures)
        query += LibraryVideoSource.query(for: kind, selection: videoSources)
        if let status = seriesStatus.parameter(for: kind) { query.append(status) }
        return query
    }

    func includes(_ item: MediaItem) -> Bool {
        guard !favoritesOnly || item.userData?.isFavorite == true else { return false }
        guard myRating.includes(item.userData?.likes) else { return false }
        guard years.isEmpty || item.productionYear.map(years.contains) == true else { return false }
        guard contentRatings.isEmpty || item.officialRating.map(contentRatings.contains) == true else { return false }
        guard tags.isEmpty || !tags.isDisjoint(with: item.tags ?? []) else { return false }
        guard genres.isEmpty || !genres.isDisjoint(with: item.genres ?? []) else { return false }
        guard seriesStatus == .all || (item.type == "Series" && item.status == seriesStatus.rawValue) else { return false }
        if !audioLanguages.isEmpty || !subtitleLanguages.isEmpty {
            let tracks = (item.mediaStreams?.tracks ?? []) + (item.mediaSources ?? []).flatMap { $0.mediaInformation?.tracks ?? [] }
            let audio = tracks.filter { $0.kind == .audio }.compactMap(\.language)
            let subtitles = tracks.filter { $0.kind == .subtitle }.compactMap(\.language)
            guard audioLanguages.isEmpty || !audioLanguages.isDisjoint(with: audio) else { return false }
            guard subtitleLanguages.isEmpty || !subtitleLanguages.isDisjoint(with: subtitles) else { return false }
        }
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
