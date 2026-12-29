import Foundation

enum PlexCatalog {
    private static let sectionPrefix = "plex-section:"
    private static let personPrefix = "plex-person:"
    private static let supportedItems = "1,2,3,4,8,9,10,15,18"
    private static let typeNumbers = ["Movie": "1", "Series": "2", "Season": "3", "Episode": "4",
                                      "MusicArtist": "8", "MusicAlbum": "9", "Audio": "10", "BoxSet": "18"]

    static func itemTypeNumber(_ type: String) -> String? { typeNumbers[type] }

    static func sectionKey(_ id: String) -> String? {
        guard id.hasPrefix(sectionPrefix) else { return nil }
        let key = String(id.dropFirst(sectionPrefix.count))
        return key.isPlexNumber ? key : nil
    }

    struct Route {
        let path: String
        var query: [URLQueryItem] = []
        var method = "GET"
    }

    struct Playable {
        struct Part {
            let key: String
            let offset: Double
            var subtitles: [PlexSubtitleStream] = []
            var preplayAudio: PlexPreplayAudio?
            var selectedAudioID: Int?
            var id: Int?
            var size: Int64?
            var hasPreviewIndex = false
        }

        let sourceID: String?
        var parts: [Part]
        let runtime: Double?
        let mediaIndex: Int
        var indexedPreviewItemID: String?

        var partKey: String { parts[0].key }

        func partIndex(at seconds: Double) -> Int {
            parts.lastIndex { $0.offset <= seconds } ?? 0
        }

        func indexedPreviewPath(itemID: String, sourcePosition: Double) -> String? {
            guard indexedPreviewItemID == itemID, let runtime, sourcePosition.isFinite,
                  sourcePosition >= 0, sourcePosition <= runtime, !parts.isEmpty else { return nil }
            let index = partIndex(at: sourcePosition)
            let part = parts[index]
            let end = parts.indices.contains(index + 1) ? parts[index + 1].offset : runtime
            guard part.hasPreviewIndex, let partID = part.id, partID > 0,
                  let startMilliseconds = Int64(exactly: (part.offset * 1_000).rounded()), startMilliseconds >= 0,
                  let endMilliseconds = Int64(exactly: (end * 1_000).rounded()), endMilliseconds > startMilliseconds,
                  let sourceMilliseconds = Int64(exactly: (sourcePosition * 1_000).rounded()) else { return nil }
            let localMilliseconds = min(endMilliseconds - 1, max(startMilliseconds, sourceMilliseconds)) - startMilliseconds
            return "/library/parts/\(partID)/indexes/sd/\(localMilliseconds)"
        }
    }

    static func supportsNativeTracks(in partKey: String) -> Bool {
        guard let fileExtension = partExtension(partKey) else { return false }
        return ["mp4", "m4v", "mov"].contains(fileExtension)
    }

    static func isMatroskaPart(_ partKey: String) -> Bool {
        partExtension(partKey) == "mkv"
    }

    private static func partExtension(_ partKey: String) -> String? {
        URLComponents(string: partKey).map { ($0.path as NSString).pathExtension.lowercased() }
    }

    enum PlaybackMetadataError: Error {
        case missingPartDurations([String])
    }

    static func route(for endpoint: MediaServer.Endpoint) throws -> Route {
        func route(_ path: String, _ parameters: (String, String?)...) -> Route {
            Route(path: path, query: parameters.compactMap { name, value in value.map { URLQueryItem(name: name, value: $0) } })
        }
        func metadata(_ id: String, suffix: String = "") throws -> String {
            guard id.isPlexNumber else { throw MediaServerError.invalidURL }
            return "/library/metadata/\(id)\(suffix)"
        }
        func paged(_ input: Route, offset: Int = 0, limit: Int = MediaServer.pageSize) -> Route {
            var result = input
            result.query += [
                URLQueryItem(name: "X-Plex-Container-Start", value: String(max(0, offset))),
                URLQueryItem(name: "X-Plex-Container-Size", value: String(limit))
            ]
            return result
        }
        switch endpoint {
        case .libraries, .latestLibraries:
            return route("/library/sections")
        case .items(let parentID, let offset, let sort, let filter, let browseFilters):
            let path: String
            var parameters: [URLQueryItem] = []
            if let parentID, parentID.hasPrefix(sectionPrefix) {
                let section = String(parentID.dropFirst(sectionPrefix.count))
                guard section.isPlexNumber else { throw MediaServerError.invalidURL }
                path = "/library/sections/\(section)/all"
            } else if let parentID {
                path = try metadata(parentID, suffix: "/children")
            } else {
                path = "/library/all"
                parameters.append(URLQueryItem(name: "type", value: supportedItems))
            }
            let order = switch sort {
            case .title: "titleSort"
            case .newest: "addedAt:desc"
            case .released: "originallyAvailableAt:desc"
            case .rating: "audienceRating:desc"
            case .lastPlayed: "lastViewedAt,titleSort"
            case .lastPlayedDescending: "lastViewedAt:desc,titleSort:desc"
            case .runtime: "duration,titleSort"
            case .runtimeDescending: "duration:desc,titleSort:desc"
            case .criticRating, .criticRatingDescending, .random, .playCount, .playCountDescending,
                 .dateEpisodeAdded, .dateEpisodeAddedDescending: throw MediaServerError.invalidURL
            }
            if path.hasSuffix("/all") {
                parameters.append(URLQueryItem(name: "sort", value: order))
            }
            parameters += filter.queryItems(for: .plex, browseFilters: browseFilters)
            return paged(Route(path: path, query: parameters), offset: offset)
        case .search(let raw):
            guard let term = CatalogSearchTerm(raw) else { throw MediaServerError.invalidURL }
            switch term {
            case .title(let name):
                return route("/hubs/search", ("query", name), ("includeCollections", "1"), ("limit", "60"))
            case .studio(let name):
                let types = MediaServer.searchItemTypes.compactMap { typeNumbers[$0] }.joined(separator: ",")
                return paged(route("/library/all", ("type", types), ("studio", name)))
            }
        case .jellyfinSearch, .jellyfinSearchSuggestions, .jellyfinSeriesNextUp:
            throw MediaServerError.invalidURL
        case .librarySearch(let raw, let scope, let itemTypes, _):
            guard let section = sectionKey(scope.id), let term = CatalogSearchTerm(raw) else { throw MediaServerError.invalidURL }
            let types = itemTypes.compactMap { typeNumbers[$0] }
            return paged(route("/library/sections/\(section)/all", term.parameter(title: "title", studio: "studio"),
                               ("type", types.isEmpty ? nil : types.joined(separator: ","))), limit: scope.limit)
        case .peopleSearch(let term):
            return route("/hubs/search", ("query", term), ("limit", "24"))
        case .detail(let id):
            if id.hasPrefix(personPrefix) {
                let person = String(id.dropFirst(personPrefix.count))
                guard person.isPlexNumber else { throw MediaServerError.invalidURL }
                return route("/library/people/\(person)/media")
            }
            return try route(metadata(id), ("includeGuids", "1"), ("includeChapters", "1"))
        case .resumeAudio:
            throw MediaServerError.invalidURL
        case .resume, .nextUp:
            // Plex supplies both shelves in one hub. Page only after splitting the rows.
            return route("/hubs/continueWatching/items")
        case .recentlyPlayedEpisodes:
            return paged(route("/library/all", ("type", "4"), ("unwatched", "0"), ("sort", "lastViewedAt:desc")), limit: 100)
        case .seriesPlaybackHistory(let ids):
            guard !ids.isEmpty, ids.count <= 100, ids.allSatisfy(\.isPlexNumber) else { throw MediaServerError.invalidURL }
            return route("/library/metadata/\(ids.joined(separator: ","))")
        case .latest(let parentID):
            guard let parentID else {
                return paged(route("/library/recentlyAdded"), limit: 18)
            }
            guard parentID.hasPrefix(sectionPrefix) else { throw MediaServerError.invalidURL }
            let key = String(parentID.dropFirst(sectionPrefix.count))
            guard key.isPlexNumber else { throw MediaServerError.invalidURL }
            return paged(route("/library/sections/\(key)/recentlyAdded"), limit: 18)
        case .latestForHome(let parentID, let limit, let includeProviderIDs):
            guard let key = sectionKey(parentID) else { throw MediaServerError.invalidURL }
            return paged(route("/library/sections/\(key)/recentlyAdded", ("includeGuids", includeProviderIDs ? "1" : nil)), limit: limit)
        case .mediaBar(let query):
            switch query {
            case .titles(let parent, let types, let source, _, let hidesWatched):
                if case .collection(let id) = parent {
                    let sort = switch source {
                    case .random: "random"
                    case .recentlyAdded: "addedAt:desc"
                    case .recentlyReleased: "originallyAvailableAt:desc"
                    case .newReleases: throw MediaServerError.invalidURL
                    }
                    return try paged(route(metadata(id, suffix: "/children"), ("sort", sort),
                                           ("unwatched", source.isDated && hidesWatched ? "1" : nil)),
                                     limit: NativeMediaBarQuery.titleLimit)
                }
                guard let section = sectionKey(parent.id) else { throw MediaServerError.invalidURL }
                let numericTypes = types.compactMap { typeNumbers[$0] }.joined(separator: ",")
                let path = "/library/sections/\(section)"
                switch source {
                case .random:
                    return paged(route(path + "/all", ("type", numericTypes), ("sort", "random")),
                                 limit: NativeMediaBarQuery.titleLimit)
                case .recentlyAdded:
                    return paged(route(path + "/recentlyAdded"), limit: NativeMediaBarQuery.titleLimit)
                case .recentlyReleased:
                    return paged(route(path + "/all", ("type", numericTypes), ("sort", "originallyAvailableAt:desc"),
                                       ("unwatched", hidesWatched ? "1" : nil)), limit: NativeMediaBarQuery.titleLimit)
                case .newReleases:
                    throw MediaServerError.invalidURL
                }
            case .episodes(let parent, _):
                if case .collection(let id) = parent {
                    return try route(metadata(id, suffix: "/allLeaves"), ("sort", "originallyAvailableAt:desc"))
                }
                guard let section = sectionKey(parent.id) else { throw MediaServerError.invalidURL }
                return paged(route("/library/sections/\(section)/all", ("type", "4"), ("sort", "originallyAvailableAt:desc")),
                             limit: NativeMediaBarQuery.episodeLimit)
            case .releaseEpisodes(let target):
                switch target {
                case .series(let id, _):
                    return try route(metadata(id, suffix: "/allLeaves"), ("sort", "originallyAvailableAt:desc"))
                case .season(let id):
                    return try paged(route(metadata(id, suffix: "/children")), limit: 200)
                }
            case .series(let ids):
                guard !ids.isEmpty, ids.count <= NativeMediaBarQuery.titleLimit, ids.allSatisfy(\.isPlexNumber) else {
                    throw MediaServerError.invalidURL
                }
                return route("/library/metadata/\(ids.joined(separator: ","))")
            }
        case .recentlyReleasedForHome(let query):
            guard let section = sectionKey(query.library.id) else { throw MediaServerError.invalidURL }
            let types = query.itemTypes?.compactMap { typeNumbers[$0] } ?? []
            return paged(route("/library/sections/\(section)/all",
                               ("type", types.isEmpty ? nil : types.joined(separator: ",")),
                               ("sort", "originallyAvailableAt:desc"), ("unwatched", query.hidesWatched ? "1" : nil),
                               ("includeGuids", query.includesProviderIDs ? "1" : nil)), limit: query.limit)
        case .seasons(let id), .artistItems(let id), .albumTracks(let id):
            return try route(metadata(id, suffix: "/children"))
        case .episodes(let seriesID, let seasonID):
            return try route(metadata(seasonID ?? seriesID, suffix: seasonID == nil ? "/allLeaves" : "/children"))
        case .similar(let id, let limit, _):
            return try paged(route(metadata(id, suffix: "/similar")), limit: limit)
        case .recommendationSeeds(let options, _):
            let types = recommendationTypes(options.scope, episodes: options.seed == .recent)
            return paged(route("/library/all", ("type", types), ("unwatched", "0"),
                               ("userRating", options.seed == .favorites ? "10" : nil),
                               ("sort", options.seed == .random ? "random" : "lastViewedAt:desc")), limit: 30)
        case .recommendationCandidates(let scope, let genres, _):
            return paged(route("/library/all", ("type", recommendationTypes(scope)), ("sort", "originallyAvailableAt:desc"),
                               ("genre", genres.isEmpty ? nil : genres.joined(separator: ","))), limit: 100)
        case .specialFeatures(let id):
            return try route(metadata(id), ("includeExtras", "1"))
        case .localTrailers(let id):
            return try route(metadata(id), ("includeExtras", "1"))
        case .cinemaPrerolls:
            throw MediaServerError.invalidURL
        case .favorite(let id, let enabled):
            guard id.isPlexNumber else { throw MediaServerError.invalidURL }
            var result = route("/:/rate", ("key", id), ("identifier", "com.plexapp.plugins.library"), ("rating", enabled ? "10" : "-1"))
            result.method = "PUT"
            return result
        case .played(let id, let enabled):
            guard id.isPlexNumber else { throw MediaServerError.invalidURL }
            return route(enabled ? "/:/scrobble" : "/:/unscrobble", ("key", id), ("identifier", "com.plexapp.plugins.library"))
        case .playlist(let id):
            guard id.isPlexNumber else { throw MediaServerError.invalidURL }
            return route("/playlists/\(id)/items")
        case .person(let id):
            let key = id.hasPrefix(personPrefix) ? String(id.dropFirst(personPrefix.count)) : id
            guard key.isPlexNumber else { throw MediaServerError.invalidURL }
            return route("/library/people/\(key)/media")
        }
    }

    private static func recommendationTypes(_ scope: HomeRecommendationOptions.Scope, episodes: Bool = false) -> String {
        scope.itemTypes(episodes: episodes).compactMap { ["Movie": "1", "Series": "2", "Episode": "4"][$0] }.joined(separator: ",")
    }

    static func decodeMachineIdentifier(_ data: Data) throws -> String {
        guard let machineID = try JSONDecoder().decode(Response.self, from: data).container?.machineIdentifier else {
            throw MediaServerError.invalidResponse
        }
        return machineID
    }

    static func libraryItemURI(_ id: String, machineID: String?) throws -> String {
        guard let machineID, !machineID.isEmpty, machineID.utf8.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45
        }) else { throw MediaServerError.invalidResponse }
        guard id.isPlexNumber else { throw MediaServerError.invalidURL }
        return "server://\(machineID)/com.plexapp.plugins.library/library/metadata/\(id)"
    }

    static func decodeCinemaPrerolls(_ data: Data, before featureID: String) throws -> [MediaItem] {
        let entries = try JSONDecoder().decode(Response.self, from: data).container?.metadata ?? []
        guard let feature = entries.firstIndex(where: { $0.ratingKey == featureID }) else { return [] }
        return entries[..<feature].compactMap(\.mediaItem)
    }

    static func decodePage(_ data: Data, endpoint: MediaServer.Endpoint) throws -> MediaPage {
        let container = try JSONDecoder().decode(Response.self, from: data).container
        guard let container else { throw MediaServerError.invalidResponse }
        switch endpoint {
        case .libraries, .latestLibraries:
            let items = (container.directories ?? []).compactMap { $0.library }
            return MediaPage(items: items, total: items.count)
        default:
            break
        }
        if case .peopleSearch = endpoint {
            let roles = ["actor", "director", "writer"]
            let entries = (container.hubs ?? []).filter { roles.contains($0.type ?? "") }.flatMap { $0.directories ?? [] }
            var names = Set<String>()
            let people = entries.compactMap(\.person).filter { names.insert($0.name.lowercased()).inserted }
            return MediaPage(items: people, total: people.count)
        }
        let entries: [Entry]
        let metadata = container.metadata ?? []
        switch endpoint {
        case .search(let raw) where CatalogSearchTerm(raw)?.isTitleSearch == true:
            entries = (container.hubs ?? []).flatMap { $0.metadata ?? [] }.filter { $0.reason == nil }
        case .specialFeatures:
            entries = metadata.flatMap { $0.extras?.metadata ?? [] }.filter { !$0.isTrailer }
        case .localTrailers:
            entries = metadata.flatMap { $0.extras?.metadata ?? [] }.filter(\.isTrailer)
        case .resume:
            entries = metadata.filter { $0.viewOffset != nil }
        case .nextUp:
            entries = metadata.filter { $0.viewOffset == nil }
        default:
            entries = metadata
        }
        let decoded = entries.compactMap(\.mediaItem)
        if case .playlist = endpoint { return MediaPage(items: decoded, total: container.totalSize) }
        var seen = Set<String>()
        let items = decoded.filter { seen.insert($0.id).inserted }
        switch endpoint {
        case .resume(let offset, let limit), .nextUp(let offset, let limit, _, _):
            let start = min(max(0, offset ?? 0), items.count)
            return MediaPage(items: Array(items.dropFirst(start).prefix(max(0, limit))), total: items.count)
        default:
            return MediaPage(items: items, total: container.totalSize)
        }
    }

    static func decodeOwnedItem(from decoder: any Decoder) -> MediaItem? {
        (try? Entry(from: decoder))?.mediaItem
    }

    static func decodeSmartSearchItem(from decoder: Decoder) -> MediaItem? {
        if let role = try? Directory(from: decoder), role.type == "person" {
            return role.person
        }
        return decodeOwnedItem(from: decoder)
    }

    static func collectionSection(_ data: Data) throws -> String? {
        let container = try JSONDecoder().decode(Response.self, from: data).container
        return (container?.metadata?.first?.librarySectionID ?? container?.librarySectionID)?.value
    }

    static func decodeCalendarSeriesProgress(_ data: Data) throws -> [String: ReleaseCalendarSeriesProgress] {
        let response = try JSONDecoder().decode(Response.self, from: data)
        return (response.container?.metadata ?? []).reduce(into: [:]) { progress, entry in
            guard entry.type == "show", let id = entry.ratingKey, id.isPlexNumber else { return }
            let total = max(0, entry.leafCount ?? 0)
            let viewed = max(0, entry.viewedLeafCount ?? 0)
            progress[id] = ReleaseCalendarSeriesProgress(
                favorite: entry.userRating == 10,
                started: viewed > 0 || (entry.viewCount ?? 0) > 0 || (entry.viewOffset ?? 0) > 0 || entry.lastViewedAt != nil,
                unplayed: max(0, total - viewed)
            )
        }
    }

    static func decodeExternalSubtitles(_ data: Data, itemID: String, sourceID: String, partID: Int,
                                        baseURL: URL) throws -> [PlaybackSubtitleTrack]? {
        let items = try JSONDecoder().decode(Response.self, from: data).container?.metadata
        guard let version = items?.first(where: { $0.ratingKey == itemID })?.media?.first(where: {
            $0.id.map(String.init) == sourceID
        }), let part = version.parts?.first(where: { $0.id == partID }) else { return nil }
        return PlexSubtitleStream.externalTracks(part.subtitles, baseURL: baseURL)
    }

    static func decodePlayback(_ data: Data, preferredID: String?, partDurations: [String: Int64] = [:],
                               castItemID: String? = nil, preplayItemID: String? = nil,
                               multipartFiles: [PlexPreplayFile] = [], episodeSeriesID: String? = nil) throws -> Playable {
        let entries = try JSONDecoder().decode(Response.self, from: data).container?.metadata
        guard let item = entries?.first,
              let versions = item.media, !versions.isEmpty else { throw MediaServerError.invalidResponse }
        if let expected = castItemID ?? preplayItemID {
            guard entries?.count == 1, item.ratingKey == expected, item.type == "movie" || item.type == "episode" else {
                throw PlaybackFailure("Plex did not return the selected movie or episode.")
            }
        }
        if let episodeSeriesID, item.type != "episode" || item.grandparentRatingKey != episodeSeriesID
            || (!multipartFiles.isEmpty && versions.count != 1) {
            throw MediaServerError.invalidResponse
        }
        let index: Int
        if let preferredID {
            guard let selected = versions.firstIndex(where: { $0.id.map(String.init) == preferredID }) else {
                throw MediaServerError.invalidResponse
            }
            if preplayItemID != nil, versions.filter({ $0.id.map(String.init) == preferredID }).count != 1 {
                throw PlaybackFailure("Plex did not confirm the selected version.")
            }
            index = selected
        } else {
            index = 0
        }
        let source = versions[index]
        guard let parts = source.parts, let first = parts.first else { throw MediaServerError.invalidResponse }
        if castItemID != nil, parts.count != 1 {
            throw PlaybackFailure("Chromecast supports Plex titles stored in one media file.")
        }
        if preplayItemID != nil, parts.count != 1, multipartFiles.isEmpty {
            throw PlaybackFailure("Plex pre-play track choices require one media file.")
        }
        if !multipartFiles.isEmpty {
            guard preplayItemID != nil, parts.count > 1, parts.count == multipartFiles.count,
                  parts.compactMap({ PlexPreplayFile(partID: $0.id, key: $0.key) }) == multipartFiles else {
                throw PlaybackFailure(String(localized: "The Plex files changed. Reopen the title and choose tracks again."))
            }
        }
        let indexedPreviewItemID: String?
        if entries?.count == 1, let itemID = item.ratingKey, itemID.isPlexNumber,
           item.type == "movie" || item.type == "episode",
           let sourceID = source.id, versions.filter({ $0.id == sourceID }).count == 1,
           parts.contains(where: \.hasPreviewIndex), Set(parts.compactMap(\.id)).count == parts.count,
           parts.allSatisfy({ PlexPreplayFile(partID: $0.id, key: $0.key) != nil }) {
            indexedPreviewItemID = itemID
        } else {
            indexedPreviewItemID = nil
        }
        if parts.count == 1 {
            let runtime = (source.duration ?? item.duration ?? first.duration).map { Double($0) / 1_000 }
            let part = Playable.Part(key: first.key, offset: 0, subtitles: first.subtitles, preplayAudio: first.preplayAudio,
                                     selectedAudioID: first.selectedAudioID, id: first.id, size: first.size,
                                     hasPreviewIndex: first.hasPreviewIndex)
            return Playable(sourceID: source.id.map(String.init), parts: [part], runtime: runtime,
                            mediaIndex: index, indexedPreviewItemID: indexedPreviewItemID)
        }

        let durations = parts.map { part -> Int64? in
            if let duration = part.duration, duration > 0 { return duration }
            return partDurations[part.key].flatMap { $0 > 0 ? $0 : nil }
        }
        let missing = zip(parts, durations).compactMap { part, duration in duration == nil ? part.key : nil }
        guard missing.isEmpty else { throw PlaybackMetadataError.missingPartDurations(missing) }

        var offset: Int64 = 0
        var playableParts: [Playable.Part] = []
        for (part, duration) in zip(parts, durations.compactMap { $0 }) {
            let total = offset.addingReportingOverflow(duration)
            guard !total.overflow else { throw MediaServerError.invalidResponse }
            playableParts.append(Playable.Part(key: part.key, offset: Double(offset) / 1_000,
                                               subtitles: part.subtitles, preplayAudio: part.preplayAudio,
                                               selectedAudioID: part.selectedAudioID, id: part.id, size: part.size,
                                               hasPreviewIndex: part.hasPreviewIndex))
            offset = total.partialValue
        }
        return Playable(sourceID: source.id.map(String.init), parts: playableParts,
                        runtime: Double(offset) / 1_000, mediaIndex: index, indexedPreviewItemID: indexedPreviewItemID)
    }

    static func url(base: URL, path: String, query: [URLQueryItem] = [], token: String? = nil) throws -> URL {
        guard path.hasPrefix("/"), !path.hasPrefix("//"), !path.contains("\\"),
              let address = URLComponents(string: path),
              address.host == nil, address.scheme == nil, address.fragment == nil,
              let decoded = address.percentEncodedPath.removingPercentEncoding,
              !decoded.contains("\\"), !decoded.hasPrefix("//"),
              !decoded.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              var result = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            throw MediaServerError.invalidURL
        }
        let basePath = result.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        result.percentEncodedPath = basePath.isEmpty ? address.percentEncodedPath : "/" + basePath + address.percentEncodedPath
        var fields = (address.queryItems ?? []) + query
        fields.removeAll { $0.name.caseInsensitiveCompare("X-Plex-Token") == .orderedSame }
        if let token, !token.isEmpty { fields.append(URLQueryItem(name: "X-Plex-Token", value: token)) }
        result.queryItems = fields.isEmpty ? nil : fields
        result.percentEncodedQuery = result.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = result.url else { throw MediaServerError.invalidURL }
        return url
    }

    static func timeline(itemID: String, state: String, seconds: Double, runtime: Double?, sessionID: String?) -> [URLQueryItem] {
        func milliseconds(_ seconds: Double) -> Int64 {
            Int64(exactly: (max(0, seconds) * 1_000).rounded(.down)) ?? 0
        }
        let limit = runtime.map(milliseconds)
        let position = milliseconds(seconds)
        let values = [
            ("ratingKey", itemID), ("key", "/library/metadata/\(itemID)"), ("state", state),
            ("time", String(min(position, limit ?? position))), ("duration", limit.map(String.init)),
            ("X-Plex-Session-Identifier", sessionID)
        ]
        return values.compactMap { name, value in value.map { URLQueryItem(name: name, value: $0) } }
    }

    private struct Response: Decodable {
        let container: Container?
        enum CodingKeys: String, CodingKey { case container = "MediaContainer" }
    }

    private struct Container: Decodable {
        let metadata: [Entry]?
        let directories: [Directory]?
        let hubs: [Container]?
        let type: String?
        let totalSize: Int?
        let librarySectionID: NumericID?
        let machineIdentifier: String?
        enum CodingKeys: String, CodingKey {
            case metadata = "Metadata", directories = "Directory", hubs = "Hub", totalSize, librarySectionID, type, machineIdentifier
        }
    }

    private struct Directory: Decodable {
        let key: String?
        let title: String?
        let type: String?
        let id: NumericID?
        let tag: String?
        let thumb: String?

        var person: MediaItem? {
            guard let id = id?.value, id.isPlexNumber, let tag else { return nil }
            return MediaItem(id: PlexCatalog.personPrefix + id, name: tag, type: "Person", imageTags: thumb.map { ["Primary": $0] })
        }

        var library: MediaItem? {
            guard let key, key.isPlexNumber, let title else { return nil }
            let collection = switch type {
            case "movie": "movies"
            case "show": "tvshows"
            case "artist": "music"
            case "photo": "photos"
            default: "folders"
            }
            return MediaItem(id: PlexCatalog.sectionPrefix + key, name: title, type: "CollectionFolder", collectionType: collection)
        }
    }

    private struct Chapter: Decodable {
        let startTimeOffset: Int64?
        let tag: String?
        let thumb: String?

        var mediaChapter: MediaChapterEntry? {
            let (ticks, overflow) = max(0, startTimeOffset ?? 0).multipliedReportingOverflow(by: 10_000)
            guard !overflow else { return nil }
            return MediaChapterEntry(name: tag, ticks: ticks, imageTag: thumb)
        }
    }

    private struct Entry: Decodable {
        struct Artwork: Decodable {
            let type: String?
            let url: String?
        }

        let ratingKey: String?
        let playlistItemID: NumericID?
        let librarySectionID: NumericID?
        let title: String?
        let type: String?
        let summary: String?
        let reason: String?
        let thumb: String?
        let art: String?
        let parentThumb: String?
        let grandparentArt: String?
        let year: Int?
        let contentRating: String?
        let audienceRating: Double?
        let rating: Double?
        let userRating: Double?
        let duration: Int64?
        let viewOffset: Int64?
        let viewCount: Int?
        let lastViewedAt: Int64?
        let leafCount: Int?
        let viewedLeafCount: Int?
        let index: Int?
        let parentIndex: Int?
        let grandparentTitle: String?
        let grandparentRatingKey: String?
        let parentRatingKey: String?
        let originallyAvailableAt: String?
        let addedAt: Int64?
        let titleSort: String?
        let originalTitle: String?
        let guid: [Guid]?
        let parentTitle: String?
        let childCount: Int?
        let subtype: String?
        let extraType: Int?
        let media: [Version]?
        let extras: Extras?
        let genre: [Tag]?
        let role: [Tag]?
        let director: [Tag]?
        let writer: [Tag]?
        let label: [Tag]?
        let studio: String?
        let chapters: [Chapter]?
        let images: [Artwork]?

        enum CodingKeys: String, CodingKey {
            case ratingKey, title, type, summary, reason, thumb, art, parentThumb, grandparentArt, year
            case playlistItemID, librarySectionID, lastViewedAt, leafCount, viewedLeafCount
            case contentRating, audienceRating, rating, userRating, duration, viewOffset, viewCount, index, parentIndex
            case grandparentTitle, grandparentRatingKey, parentRatingKey, originallyAvailableAt, parentTitle, childCount, subtype, extraType
            case addedAt, titleSort, originalTitle, guid = "Guid"
            case media = "Media", extras = "Extras", genre = "Genre", role = "Role"
            case director = "Director", writer = "Writer", label = "Label", studio, chapters = "Chapter"
            case images = "Image"
        }

        var isTrailer: Bool { subtype == "trailer" || extraType == 1 }

        var mediaItem: MediaItem? {
            guard let id = ratingKey, id.isPlexNumber, let title else { return nil }
            let itemType = switch type {
            case "movie": "Movie"
            case "show": "Series"
            case "season": "Season"
            case "episode": "Episode"
            case "artist": "MusicArtist"
            case "album": "MusicAlbum"
            case "track": "Audio"
            case "playlist": "Playlist"
            case "collection": "BoxSet"
            case "clip": isTrailer ? "Trailer" : "Video"
            case "photo": "Photo"
            case "photoalbum": "PhotoAlbum"
            case "folder": "Folder"
            default: "Video"
            }
            var imageTags: [String: String] = [:]
            imageTags["Primary"] = thumb ?? parentThumb
            let inheritsArtwork = itemType == "Season" || itemType == "Episode"
            if let logo = images?.first(where: { $0.type == "clearLogo" })?.url,
               !inheritsArtwork || logo.hasPrefix("/library/metadata/\(id)/") {
                imageTags["Logo"] = logo
            }
            let backdrop = art ?? grandparentArt
            let credits = people(role, kind: "Actor") + people(director, kind: "Director") + people(writer, kind: "Writer")
            let watched = if itemType == "Series", let leafCount, leafCount > 0, let viewedLeafCount {
                viewedLeafCount >= leafCount
            } else {
                (viewCount ?? 0) > 0
            }
            let watchDate = lastViewedAt.map { Date(timeIntervalSince1970: Double($0)).ISO8601Format() }
            return MediaItem(id: id, name: title, type: itemType, overview: summary, productionYear: year,
                officialRating: contentRating, communityRating: audienceRating ?? rating, runtimeTicks: ticks(duration),
                indexNumber: index, parentIndexNumber: parentIndex, seriesName: itemType == "Episode" ? grandparentTitle : nil,
                seriesID: grandparentRatingKey, seasonID: itemType == "Episode" ? parentRatingKey : nil,
                premiereDate: originallyAvailableAt, album: itemType == "Audio" ? parentTitle : nil,
                artists: (itemType == "Audio" ? grandparentTitle : itemType == "MusicAlbum" ? parentTitle : nil).map { [$0] },
                genres: genre?.compactMap(\.tag), tags: label?.compactMap(\.tag),
                studios: studio.map { [MediaItem.Studio(name: $0)] }, chapters: chapters?.compactMap(\.mediaChapter),
                people: credits.isEmpty ? nil : credits, childCount: childCount,
                imageTags: imageTags.isEmpty ? nil : imageTags, backdropImageTags: backdrop.map { [$0] },
                userData: MediaItem.UserData(positionTicks: ticks(viewOffset), isFavorite: userRating == 10,
                                             played: watched, rating: userRating, lastPlayedDate: watchDate),
                mediaSources: media?.compactMap { source in
                    guard let id = source.id else { return nil }
                    var mapped = MediaItem.Source(id: String(id), name: source.videoResolution, container: source.container,
                                                  runtimeTicks: ticks(source.duration))
                    if ["Movie", "Episode"].contains(itemType), media?.filter({ $0.id == id }).count == 1,
                       let parts = source.parts {
                        if parts.count == 1, let part = parts.first, let partID = part.id, partID > 0 {
                            if itemType == "Episode", media?.count == 1 {
                                mapped.plexDirectEpisodeFile = PlexDirectEpisodeFile(sourceID: mapped.id, partID: partID, key: part.key)
                            }
                            mapped.plexPreplayCaptions = PlexSubtitleStream.preplayCaptions(partID: partID, partKey: part.key,
                                                                                         streams: part.subtitles)
                            if part.preplayAudio?.hasMultipleTracks == true { mapped.plexPreplayAudio = part.preplayAudio }
                        } else {
                            if itemType == "Episode", media?.count == 1 {
                                let files = parts.compactMap { PlexPreplayFile(partID: $0.id, key: $0.key) }
                                if files.count == parts.count {
                                    mapped.plexSplitEpisode = PlexSplitEpisode(sourceID: mapped.id, files: files)
                                }
                            }
                            mapped.plexPreplayAudio = PlexPreplayAudio.splitVersion(parts.map {
                                (PlexPreplayFile(partID: $0.id, key: $0.key), $0.preplayAudio)
                            })
                            mapped.plexPreplayCaptions = PlexPreplayCaptions.splitVersion(parts.map {
                                (PlexPreplayFile(partID: $0.id, key: $0.key), $0.subtitles)
                            })
                        }
                    }
                    return mapped
                }, playlistEntryID: playlistItemID?.value, parentID: parentRatingKey,
                providerIDs: providerIDs, sortName: titleSort, originalTitle: originalTitle,
                dateCreated: addedAt.map { Date(timeIntervalSince1970: Double($0)).ISO8601Format() })
        }

        private var providerIDs: [String: String]? {
            guard let guid else { return nil }
            var result: [String: String] = [:]
            for identifier in guid {
                guard let id = identifier.id, let delimiter = id.range(of: "://") else { continue }
                let provider = String(id[..<delimiter.lowerBound])
                let value = String(id[delimiter.upperBound...])
                if !value.isEmpty { result[provider] = value }
            }
            return result.isEmpty ? nil : result
        }

        struct Guid: Decodable { let id: String? }

        private func people(_ tags: [Tag]?, kind: String) -> [MediaItem.Person] {
            (tags ?? []).compactMap { person in
                guard let id = person.id, let name = person.tag else { return nil }
                return MediaItem.Person(id: PlexCatalog.personPrefix + String(id), name: name, role: person.role,
                                        type: kind, primaryImageTag: person.thumb)
            }
        }

        private func ticks(_ value: Int64?) -> Int64? {
            guard let value, (0...Int64.max / 10_000).contains(value) else { return nil }
            return value * 10_000
        }
    }

    private struct NumericID: Decodable {
        let value: String

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let number = try? container.decode(Int.self) {
                value = String(number)
            } else {
                value = try container.decode(String.self)
            }
        }
    }

    private struct Extras: Decodable {
        let metadata: [Entry]?
        enum CodingKeys: String, CodingKey { case metadata = "Metadata" }
    }

    private struct Version: Decodable {
        let id: Int?
        let duration: Int64?
        let container: String?
        let videoResolution: String?
        let parts: [Part]?
        enum CodingKeys: String, CodingKey { case id, duration, container, videoResolution, parts = "Part" }
    }

    private struct Part: Decodable {
        let id: Int?
        let key: String
        let duration: Int64?
        let size: Int64?
        let subtitles: [PlexSubtitleStream]
        let preplayAudio: PlexPreplayAudio?
        let selectedAudioID: Int?
        let hasPreviewIndex: Bool

        enum CodingKeys: String, CodingKey {
            case id, key, duration, size, indexes
            case streams = "Stream"
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            id = (try? fields.decode(Int.self, forKey: .id)) ?? (try? fields.decode(String.self, forKey: .id)).flatMap(Int.init)
            key = try fields.decode(String.self, forKey: .key)
            duration = try? fields.decode(Int64.self, forKey: .duration)
            hasPreviewIndex = (try? fields.decode(String.self, forKey: .indexes)) == "sd"
            let bytes = (try? fields.decode(Int64.self, forKey: .size))
                ?? (try? fields.decode(String.self, forKey: .size)).flatMap(Int64.init)
            size = bytes.flatMap { $0 > 0 ? $0 : nil }
            subtitles = (try? fields.decode([PlexSubtitleStream].self, forKey: .streams)) ?? []
            let audioStreams = (try? fields.decode([PlexAudioStream].self, forKey: .streams)) ?? []
            selectedAudioID = PlexAudioStream.selectedID(in: audioStreams)
            if let id, id > 0, PlexCatalog.supportsNativeTracks(in: key) {
                preplayAudio = PlexAudioStream.preplayAudio(partID: id, streams: audioStreams)
            } else {
                preplayAudio = nil
            }
        }
    }

    private struct Tag: Decodable {
        let id: Int?
        let tag: String?
        let role: String?
        let thumb: String?
    }
}

private extension String {
    var isPlexNumber: Bool { !isEmpty && utf8.allSatisfy { (48...57).contains($0) } }
}

struct PlexPreplayFile: Hashable, Sendable {
    let partID: Int
    let key: String

    init?(partID: Int?, key: String) {
        guard let partID, partID > 0, key.hasPrefix("/library/parts/\(partID)/"),
              let address = URLComponents(string: key), address.query == nil, address.fragment == nil else { return nil }
        self.partID = partID
        self.key = key
    }
}

struct PlexDirectEpisodeFile: Hashable, Sendable {
    let sourceID: String
    let part: PlexPreplayFile

    init?(sourceID: String?, partID: Int?, key: String) {
        guard let sourceID, let version = Int(sourceID), version > 0, String(version) == sourceID,
              let part = PlexPreplayFile(partID: partID, key: key), PlexCatalog.supportsNativeTracks(in: key) else { return nil }
        self.sourceID = sourceID
        self.part = part
    }

    init?(media: PlexCatalog.Playable) {
        guard media.parts.count == 1, let part = media.parts.first else { return nil }
        self.init(sourceID: media.sourceID, partID: part.id, key: part.key)
    }
}

struct PlexSplitEpisode: Hashable, Sendable {
    let sourceID: String
    let files: [PlexPreplayFile]

    var supportsNativeTracks: Bool {
        files.allSatisfy { PlexCatalog.supportsNativeTracks(in: $0.key) }
    }

    init?(sourceID: String, files: [PlexPreplayFile]) {
        guard let version = Int(sourceID), version > 0, String(version) == sourceID,
              files.count > 1, Set(files.map(\.partID)).count == files.count else { return nil }
        self.sourceID = sourceID
        self.files = files
    }
}

struct PlexPreplayAudio: Hashable, Sendable {
    struct Choice: Identifiable, Hashable, Sendable {
        let id: Int
        let title: String
        let language: String
    }

    let partID: Int
    let choices: [Choice]
    var hasMultipleTracks: Bool = true
    var files: [PlexPreplayFile] = []

    static func splitVersion(_ parts: [(PlexPreplayFile?, Self?)]) -> Self? {
        let resolved = parts.compactMap { (file, audio) -> (PlexPreplayFile, Self)? in
            guard let file, let audio, file.partID == audio.partID else { return nil }
            return (file, audio)
        }
        guard resolved.count > 1, resolved.count == parts.count,
              Set(resolved.map { $0.0.partID }).count == resolved.count,
              resolved.contains(where: { $0.1.hasMultipleTracks }), let first = resolved.first else { return nil }
        let choices = first.1.choices.filter { choice in
            resolved.dropFirst().allSatisfy { part in
                part.1.choices.contains { $0.language == choice.language }
            }
        }
        return choices.isEmpty ? nil : Self(partID: first.0.partID, choices: choices, files: resolved.map { $0.0 })
    }
}

private struct PlexAudioStream: Decodable {
    private let isAudio: Bool
    private let isSelected: Bool
    private let id: Int?
    private let language: String?
    private let title: String?

    private enum CodingKeys: String, CodingKey {
        case streamType, id, selected, languageTag, languageCode, displayTitle, title, language, key, embeddedInVideo
    }

    init(from decoder: Decoder) throws {
        let fields = try? decoder.container(keyedBy: CodingKeys.self)
        func integer(_ key: CodingKeys) -> Int? {
            guard let fields else { return nil }
            return (try? fields.decode(Int.self, forKey: key)) ?? (try? fields.decode(String.self, forKey: key)).flatMap(Int.init)
        }
        func string(_ key: CodingKeys) -> String? {
            guard let fields, let value = try? fields.decode(String.self, forKey: key)
                .trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
            return value
        }
        isAudio = integer(.streamType) == 2 && fields?.contains(.key) == false && fields?.contains(.embeddedInVideo) == false
        isSelected = (try? fields?.decode(Bool.self, forKey: .selected)) == true || integer(.selected) == 1
        id = integer(.id).flatMap { $0 > 0 ? $0 : nil }
        language = [string(.languageTag), string(.languageCode)].lazy.compactMap {
            PlaybackEpisodeTrackIdentity(language: $0, title: nil)?.language
        }.first
        title = string(.displayTitle) ?? string(.title) ?? string(.language)
    }

    static func selectedID(in streams: [Self]) -> Int? {
        let selected = streams.filter { $0.isAudio && $0.isSelected }
        return selected.count == 1 ? selected.first?.id : nil
    }

    static func preplayAudio(partID: Int, streams: [Self]) -> PlexPreplayAudio? {
        let audio = streams.filter(\.isAudio)
        let languages = Dictionary(grouping: audio.compactMap(\.language), by: { $0 }).mapValues(\.count)
        let ids = Dictionary(grouping: audio.compactMap(\.id), by: { $0 }).mapValues(\.count)
        let choices = audio.compactMap { stream -> PlexPreplayAudio.Choice? in
            guard let id = stream.id, ids[id] == 1, let language = stream.language, languages[language] == 1 else { return nil }
            let title = stream.title ?? Locale.current.localizedString(forLanguageCode: language) ?? language
            return .init(id: id, title: title, language: language)
        }
        return choices.isEmpty ? nil : PlexPreplayAudio(partID: partID, choices: choices, hasMultipleTracks: audio.count > 1)
    }
}
