import Foundation

struct NativeSearchSections: Sendable {
    enum Phase: Hashable, Sendable { case titles, people, channels }

    struct Match: Equatable, Identifiable, Sendable {
        struct ID: Hashable, Sendable {
            let account: String?
            let item: String
        }

        let item: MediaItem
        let session: ServerSession?
        var id: ID { ID(account: session?.accountID, item: item.id) }

        func offersMovieContextPlayback(active: ServerSession?, catalog: ServerSession?, policy: KidsModePolicy) -> Bool {
            guard let session, session.kind == .jellyfin, session == active, session == catalog else { return false }
            return NativeMediaBarActivation.libraryPlayableMovie(item, policy: policy) != nil
        }

        func offersTVTitleContextPlayback(active: ServerSession?, catalog: ServerSession?, policy: KidsModePolicy) -> Bool {
            guard let session, session.kind == .jellyfin, session == active, session == catalog else { return false }
            return NativeMediaBarActivation.searchPlayableTVTitle(item, policy: policy) != nil
        }

        static func hasTVTitlePlaybackProgress(for item: MediaItem) -> Bool {
            guard item.userData?.played != true else { return false }
            if item.type == "Series" {
                guard let total = item.recursiveItemCount, let unwatched = item.userData?.unplayedItemCount else { return false }
                return unwatched > 0 && unwatched < total
            }
            return item.type == "Episode" && (item.userData?.positionTicks ?? 0) > 0
        }
    }

    struct Response: Sendable {
        let matches: [Match]
        var failedServerCount = 0
    }

    enum Category: String, CaseIterable, Identifiable, Sendable {
        case books = "Books", audiobooks = "Audiobooks", movies = "Movies", shows = "TV Shows"
        case seasons = "Seasons", episodes = "Episodes", videos = "Videos", musicVideos = "Music Videos"
        case trailers = "Trailers", programs = "Programs", channels = "Channels", playlists = "Playlists"
        case artists = "Artists", albums = "Albums", songs = "Songs", photoAlbums = "Photo Albums"
        case photos = "Photos", collections = "Collections", people = "People", folders = "Folders", other = "Other Results"

        var id: Self { self }

        init(type: String) {
            self = switch type {
            case "Book": .books
            case "AudioBook", "Audiobook": .audiobooks
            case "Movie": .movies
            case "Series": .shows
            case "Season": .seasons
            case "Episode": .episodes
            case "Video": .videos
            case "MusicVideo": .musicVideos
            case "Trailer": .trailers
            case "Program": .programs
            case "LiveTvChannel", "TvChannel": .channels
            case "Playlist": .playlists
            case "MusicArtist", "AlbumArtist": .artists
            case "MusicAlbum": .albums
            case "Audio": .songs
            case "PhotoAlbum": .photoAlbums
            case "Photo": .photos
            case "BoxSet": .collections
            case "Person": .people
            case "Folder", "CollectionFolder", "UserView": .folders
            default: .other
            }
        }
    }

    struct Group: Identifiable {
        let category: Category
        let matches: [Match]
        var copiesByResult: [Match.ID: [Match]] = [:]
        var id: Category { category }
    }

    typealias Loader = @Sendable (Phase) async throws -> Response

    func run(phases: [Phase], load: @escaping Loader,
             publish: @MainActor (Phase, Result<Response, Error>) -> Void) async {
        await withTaskGroup(of: (Phase, Result<Response, Error>).self) { group in
            for phase in phases {
                group.addTask {
                    do {
                        return (phase, .success(try await load(phase)))
                    } catch {
                        return (phase, .failure(error))
                    }
                }
            }
            for await (phase, response) in group {
                if Task.isCancelled { return }
                await publish(phase, response)
            }
        }
    }

    static func groups(titles: [Match], people: [Match], channels: [Match], foldLinkedJellyfinTitles: Bool = false) -> [Group] {
        var known = Set<Match.ID>()
        var matches: [Category: [Match]] = [:]
        for match in titles + people + channels where known.insert(match.id).inserted {
            matches[Category(type: match.item.type), default: []].append(match)
        }
        return Category.allCases.compactMap { category in
            guard let matches = matches[category] else { return nil }
            if foldLinkedJellyfinTitles, category == .movies || category == .shows {
                return foldLinkedTitles(matches, category: category)
            }
            return Group(category: category, matches: matches)
        }
    }

    private static func foldLinkedTitles(_ matches: [Match], category: Category) -> Group {
        var index = FederatedLibrary.CardIndex()
        for match in matches {
            if let session = match.session, session.kind == .jellyfin {
                index.insert(.init(session: session, item: match.item))
            }
        }

        var copies: [Match.ID: [Match]] = [:]
        var folded = Set<Match.ID>()
        for card in index.cards where card.copies.count > 1 {
            let sessions = Set(card.copies.map(\.session.accountID))
            guard sessions.count == card.copies.count else { continue }
            let alternatives = card.copies.map { Match(item: $0.item, session: $0.session) }
            if let first = alternatives.first {
                copies[first.id] = alternatives
                folded.formUnion(alternatives.dropFirst().map(\.id))
            }
        }
        let visible = Array(matches.lazy.filter { !folded.contains($0.id) }.prefix(JellyfinGlobalSearch.visibleGroupLimit))
        return Group(category: category, matches: visible, copiesByResult: copies)
    }

    static func channelMatches(_ term: String, in lineup: [Match]) -> [Match] {
        guard case .title(let word)? = CatalogSearchTerm(term) else { return [] }
        return lineup.filter {
            Category(type: $0.item.type) == .channels && $0.item.name.localizedStandardContains(word)
        }
    }
}

actor SearchChannelLineups {
    private struct Lineup {
        let session: ServerSession
        let items: [MediaItem]
    }

    private var cached: [String: Lineup] = [:]

    func retain(_ sources: [ServerSession]) {
        cached = cached.filter { sources.contains($0.value.session) }
    }

    func channels(for session: ServerSession) async throws -> [MediaItem] {
        if let lineup = cached[session.accountID], lineup.session == session { return lineup.items }
        let channels = try await LiveTVClient(session: session).channels()
        try Task.checkCancellation()
        let items = channels.map {
            MediaItem(id: $0.id, name: $0.name, type: "TvChannel", overview: $0.currentProgram?.title,
                      runtimeTicks: $0.runtimeTicks)
        }
        cached[session.accountID] = Lineup(session: session, items: items)
        return items
    }
}

struct JellyfinSearchCopySummary: Equatable, Sendable {
    enum Activity: Equatable, Sendable {
        case watched
        case progress(Int)
    }

    let video: String?
    let audio: String?
    let size: Int64?
    let activity: Activity?

    private struct Details: Decodable {
        struct UserData: Decodable {
            let played: Bool?
            let playedPercentage: Double?

            enum CodingKeys: String, CodingKey {
                case played = "Played", playedPercentage = "PlayedPercentage"
            }
        }

        let id: String
        let type: String
        let mediaSources: [PlaybackInformation.Source]?
        let userData: UserData?

        enum CodingKeys: String, CodingKey {
            case id = "Id", type = "Type", mediaSources = "MediaSources", userData = "UserData"
        }
    }

    static func request(for match: NativeSearchSections.Match) throws -> URLRequest {
        guard let session = match.session, session.kind == .jellyfin, !session.userID.isEmpty, !session.token.isEmpty,
              !match.item.id.isEmpty, match.item.type == "Movie" || match.item.type == "Series" else {
            throw MediaServerError.invalidURL
        }
        var request = try MediaServer(session: session).request(path: ["Users", session.userID, "Items", match.item.id],
                                                               query: [URLQueryItem(name: "Fields", value: "MediaSources")])
        request.timeoutInterval = 4
        request.cachePolicy = .reloadIgnoringLocalCacheData
        return request
    }

    static func load(for match: NativeSearchSections.Match) async throws -> JellyfinSearchCopySummary {
        let request = try request(for: match)
        let (bytes, response) = try await MediaServer.stream(for: request, allowsRedirects: false)
        guard (200..<300).contains(response.statusCode) else { throw MediaServerError.http(response.statusCode) }
        let data = try await MediaServer.readBoundedBody(bytes, expectedLength: response.expectedContentLength,
                                                        limit: 1024 * 1024, oversizedError: MediaServerError.invalidResponse)
        try Task.checkCancellation()
        return try decode(data, for: match)
    }

    static func decode(_ data: Data, for match: NativeSearchSections.Match) throws -> JellyfinSearchCopySummary {
        let details = try JSONDecoder().decode(Details.self, from: data)
        guard details.id == match.item.id, details.type == match.item.type,
              details.type == "Movie" || details.type == "Series" else { throw MediaServerError.invalidResponse }
        let source = details.mediaSources?.first
        let activity: Activity?
        if details.userData?.played == true {
            activity = .watched
        } else if let percentage = details.userData?.playedPercentage, percentage > 0, percentage <= 100 {
            activity = .progress(Int(percentage.rounded()))
        } else {
            activity = nil
        }
        return .init(video: source?.tracks.first(where: { $0.kind == .video })?.displayTitle,
                     audio: source?.tracks.first(where: { $0.kind == .audio })?.displayTitle,
                     size: source?.size, activity: activity)
    }
}
