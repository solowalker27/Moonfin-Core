import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum ServerKind: String, Codable, Sendable, CaseIterable {
    case jellyfin, emby, plex

    var name: String {
        switch self {
        case .jellyfin: "Jellyfin"
        case .emby: "Emby"
        case .plex: "Plex"
        }
    }

    var artworkTokenParameter: String { self == .jellyfin ? "ApiKey" : "api_key" }
}

struct ServerSession: Codable, Equatable, Sendable {
    let baseURL: URL
    let serverName: String
    let kind: ServerKind
    let userID: String
    let userName: String
    let token: String
    let deviceID: String
    var plexHome: PlexHomeCredential? = nil

    var authorization: String { authorization(deviceName: nil) }

    func authorization(deviceName: String?) -> String {
        guard kind != .plex else { return "" }
        let scheme = kind == .jellyfin ? "MediaBrowser" : "Emby"
        #if os(tvOS)
        let device = "Apple TV"
        #else
        let device = "iPhone or iPad"
        #endif
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1"
        let fields = [("Client", "Moonfin"), ("Device", deviceName ?? device), ("DeviceId", deviceID), ("Version", version)]
        let authenticated = token.isEmpty ? fields : fields + [("Token", token)]
        let values = authenticated.map { name, value in
            let escaped = value.unicodeScalars.map { scalar in
                (32...126).contains(scalar.value) && scalar != "\"" && scalar != "\\" ? String(scalar) : " "
            }.joined()
            return "\(name)=\"\(escaped)\""
        }
        return "\(scheme) \(values.joined(separator: ", "))"
    }
}

enum MediaServerError: LocalizedError {
    case invalidURL, invalidResponse, http(Int)

    var errorDescription: String? {
        switch self {
        case .invalidURL: "Moonfin couldn’t create the server request."
        case .invalidResponse: "Moonfin couldn’t read the server response."
        case .http(401): "The server rejected the credentials. Check the account and try again."
        case .http(403): "This account doesn’t have permission for that action."
        case .http(404): "The server couldn’t find the requested item or endpoint."
        case .http(let status): "The server returned HTTP \(status)."
        }
    }
}

enum LibrarySort: String, CaseIterable, Identifiable {
    case title = "SortName", newest = "DateCreated", released = "PremiereDate", rating = "CommunityRating"
    case random = "Random"
    case lastPlayed = "DatePlayed,SortName", lastPlayedDescending = "DatePlayed,SortName:Descending"
    case runtime = "Runtime,SortName", runtimeDescending = "Runtime,SortName:Descending"
    case criticRating = "CriticRating,SortName", criticRatingDescending = "CriticRating,SortName:Descending"
    case playCount = "PlayCount,SortName", playCountDescending = "PlayCount,SortName:Descending"
    case dateEpisodeAdded = "DateLastContentAdded,SortName", dateEpisodeAddedDescending = "DateLastContentAdded,SortName:Descending"

    var id: Self { self }

    var isLastPlayed: Bool { self == .lastPlayed || self == .lastPlayedDescending }
    var isCriticRating: Bool { self == .criticRating || self == .criticRatingDescending }
    private var isPlayCount: Bool { self == .playCount || self == .playCountDescending }
    private var isDateEpisodeAdded: Bool { self == .dateEpisodeAdded || self == .dateEpisodeAddedDescending }
    var isDirectional: Bool {
        isLastPlayed || isCriticRating || isPlayCount || isDateEpisodeAdded || self == .runtime || self == .runtimeDescending
    }
    var isDescending: Bool {
        switch self {
        case .title, .random, .lastPlayed, .runtime, .criticRating, .playCount, .dateEpisodeAdded: false
        default: true
        }
    }
    var mediaSortOrder: String { isDescending ? "Descending" : "Ascending" }

    static func supportsCriticRating(for kinds: [ServerKind], genreScope: GenreScope? = nil,
                                     collectionType: String? = nil) -> Bool {
        !kinds.isEmpty && kinds.allSatisfy { $0 != .plex } &&
            genreScope != .albums && genreScope != .songs && collectionType?.lowercased() != "music"
    }

    func limitingCriticRating(to supported: Bool) -> Self {
        isCriticRating && !supported ? .title : self
    }

    func limitingActivity(to scope: GenreScope?) -> Self {
        if isPlayCount && scope != .movies && scope != .shows { return .title }
        if isDateEpisodeAdded && scope != .shows { return .title }
        return self
    }

    func limitingRandom(to supported: Bool) -> Self {
        self == .random && !supported ? .title : self
    }

    var mediaSortKey: String {
        switch self {
        case .lastPlayedDescending: Self.lastPlayed.rawValue
        case .runtimeDescending: Self.runtime.rawValue
        case .criticRatingDescending: Self.criticRating.rawValue
        case .playCountDescending: Self.playCount.rawValue
        case .dateEpisodeAddedDescending: Self.dateEpisodeAdded.rawValue
        default: rawValue
        }
    }

    var browseCardFields: String {
        if isLastPlayed || isPlayCount { return "Overview,Genres,SortName,UserData" }
        return self == .title || isDirectional ? "Overview,Genres,SortName" : "Overview,Genres"
    }

    var title: String {
        switch self {
        case .title: "Title"
        case .newest: "Date Added"
        case .released: "Release Date"
        case .rating: "Rating"
        case .random: "Random"
        case .lastPlayed, .lastPlayedDescending: "Last Played"
        case .runtime, .runtimeDescending: "Runtime"
        case .criticRating, .criticRatingDescending: "Critic Rating"
        case .playCount, .playCountDescending: "Play Count"
        case .dateEpisodeAdded, .dateEpisodeAddedDescending: "Date Episode Added"
        }
    }
}

enum LibraryFilter: String, CaseIterable, Identifiable {
    case all = "All", unplayed = "IsUnplayed", played = "IsPlayed", favorite = "IsFavorite"
    var id: Self { self }
    var title: String {
        switch self {
        case .all: "All Titles"
        case .unplayed: "Unplayed"
        case .played: "Played"
        case .favorite: "Favorites"
        }
    }
}

struct MediaServer: Sendable {
    enum Endpoint {
        case libraries
        case latestLibraries
        case items(parentID: String?, startIndex: Int, sort: LibrarySort, filter: LibraryFilter,
                   browseFilters: LibraryBrowseFilters? = nil)
        case search(String)
        case jellyfinSearch(CatalogSearchTerm, page: JellyfinGlobalSearch.Page,
                            includingSeriesProgress: Bool = false, includingProviderIDs: Bool = false)
        case jellyfinSearchSuggestions(String, parentID: String?)
        case librarySearch(String, scope: CatalogSearchLibrary, itemTypes: [String], includingSeriesProgress: Bool = false)
        case peopleSearch(String)
        case detail(String)
        case resume(startIndex: Int?, limit: Int = 18)
        case resumeAudio(startIndex: Int, limit: Int = HomeListeningPage.pageSize, compact: Bool = false)
        case nextUp(startIndex: Int?, limit: Int = 18, excludesResumable: Bool = false, cutoff: Date? = nil)
        case jellyfinSeriesNextUp(String)
        case recentlyPlayedEpisodes
        case seriesPlaybackHistory([String])
        case latest(parentID: String?)
        case latestForHome(parentID: String, limit: Int, includeProviderIDs: Bool)
        case mediaBar(NativeMediaBarQuery)
        case recentlyReleasedForHome(HomeRecentlyReleasedQuery)
        case seasons(String)
        case episodes(seriesID: String, seasonID: String?)
        case similar(String, limit: Int = 12, bypassPlugin: Bool = false)
        case recommendationSeeds(HomeRecommendationOptions, parentID: String? = nil)
        case recommendationCandidates(HomeRecommendationOptions.Scope, genres: [String], parentID: String? = nil)
        case specialFeatures(String)
        case localTrailers(String)
        case cinemaPrerolls(String)
        case artistItems(String)
        case albumTracks(String)
        case favorite(String, enabled: Bool)
        case played(String, enabled: Bool)
        case playlist(String)
        case person(String)
    }

    static let pageSize = 60
    static let searchItemTypes = ["Movie", "Series", "Season", "Episode", "Video", "MusicAlbum", "MusicArtist", "MusicVideo",
                                  "Audio", "AudioBook", "Book", "BoxSet", "Trailer", "Program", "Playlist", "Photo", "PhotoAlbum", "Folder"]
    static let jellyfinSuggestionTypes = ["Movie", "Series", "Person"]
    static let jellyfinSuggestionLimit = 5
    let session: ServerSession

    private static let ordinaryTransport = ServerHTTPTransport(session: makeTransport(delegate: ServerRedirects()))

    private static func makeTransport(delegate: ServerRedirects) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 25
        if delegate.hasClientIdentity { configuration.urlCredentialStorage = nil }
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    private static func transport(for request: URLRequest) -> ServerHTTPTransport {
        (try? clientCertificateTransport(for: request)) ?? ordinaryTransport
    }

    static func clientCertificateTransport(for request: URLRequest) throws -> ServerHTTPTransport? {
        try ServerClientCertificateStore.shared.transport(for: request) { origin, credential in
            makeTransport(delegate: ServerRedirects(origin: origin, credential: credential))
        }
    }

    static func signIn(baseURL: URL, kind: ServerKind, username: String, password: String, deviceID: String,
                       transport: @Sendable (URLRequest) async throws -> Data = { try await MediaServer.sendRequest($0) })
        async throws -> ServerSession {
        guard kind != .plex else { throw MediaServerError.invalidResponse }
        struct PublicInfo: Decodable {
            let serverName: String
            enum CodingKeys: String, CodingKey { case serverName = "ServerName" }
        }
        struct Authentication: Decodable {
            struct User: Decodable {
                let id: String
                let name: String
                enum CodingKeys: String, CodingKey { case id = "Id", name = "Name" }
            }
            let user: User
            let accessToken: String
            enum CodingKeys: String, CodingKey { case user = "User", accessToken = "AccessToken" }
        }
        func anonymous(at url: URL) -> MediaServer {
            MediaServer(session: ServerSession(baseURL: url, serverName: kind.name, kind: kind,
                userID: "", userName: username, token: "", deviceID: deviceID))
        }
        let body = try JSONEncoder().encode(["Username": username, "Pw": password])
        let connection = anonymous(at: baseURL)
        var endpoint = connection
        let authenticate = ["Users", "AuthenticateByName"]
        let data: Data
        do {
            data = try await transport(connection.request(path: authenticate, method: "POST", body: body))
        } catch MediaServerError.http(404) where kind == .emby && baseURL.lastPathComponent.lowercased() != "emby" {
            endpoint = anonymous(at: baseURL.appendingPathComponent("emby"))
            data = try await transport(endpoint.request(path: authenticate, method: "POST", body: body))
        }
        let result = try JSONDecoder().decode(Authentication.self, from: data)
        guard !result.accessToken.isEmpty, !result.user.id.isEmpty else { throw MediaServerError.invalidResponse }
        let info = try? await transport(endpoint.request(path: ["System", "Info", "Public"]))
        let serverName = info.flatMap { try? JSONDecoder().decode(PublicInfo.self, from: $0).serverName }
        return ServerSession(baseURL: endpoint.session.baseURL, serverName: serverName ?? baseURL.host ?? kind.name,
            kind: kind, userID: result.user.id, userName: result.user.name, token: result.accessToken, deviceID: deviceID)
    }

    func request(path: [String], query: [URLQueryItem] = [], method: String = "GET", body: Data? = nil) throws -> URLRequest {
        var request = URLRequest(url: try url(path: path, query: query))
        request.httpMethod = method
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        authorize(&request)
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return request
    }

    func send(_ request: URLRequest) async throws -> Data {
        try await Self.sendRequest(request)
    }

    static func sendRequest(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await response(for: request)
        guard (200..<300).contains(response.statusCode) else { throw MediaServerError.http(response.statusCode) }
        return data
    }

    static func response(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await transport(for: request).data(for: request)
        guard let response = response as? HTTPURLResponse else { throw MediaServerError.invalidResponse }
        return (data, response)
    }

    static func stream(for request: URLRequest, allowsRedirects: Bool = true) async throws -> (URLSession.AsyncBytes, HTTPURLResponse) {
        let (bytes, response) = try await transport(for: request).bytes(for: request, allowsRedirects: allowsRedirects)
        guard let response = response as? HTTPURLResponse else { throw MediaServerError.invalidResponse }
        return (bytes, response)
    }

    static func readBoundedBody<Bytes: AsyncSequence>(_ bytes: Bytes, expectedLength: Int64, limit: Int,
                                                       oversizedError: any Error) async throws -> Data where Bytes.Element == UInt8 {
        guard expectedLength <= Int64(limit) else { throw oversizedError }
        var data = Data()
        if expectedLength > 0 { data.reserveCapacity(Int(expectedLength)) }
        for try await byte in bytes {
            guard data.count < limit else { throw oversizedError }
            data.append(byte)
        }
        return data
    }

    func authorize(_ request: inout URLRequest) {
        if session.kind == .plex {
            PlexLinkClient.configure(&request, deviceID: session.deviceID, token: session.token)
        } else {
            request.setValue(session.authorization, forHTTPHeaderField: "Authorization")
        }
    }

    func request(for endpoint: Endpoint) throws -> URLRequest {
        if case .librarySearch(_, let scope, let itemTypes, _) = endpoint {
            guard scope.accountID == session.accountID, !session.token.isEmpty else { throw MediaServerError.http(401) }
            guard scope.itemTypeBatches.contains(itemTypes) else { throw MediaServerError.invalidURL }
        }
        if session.kind == .plex {
            let route = try PlexCatalog.route(for: endpoint)
            var request = URLRequest(url: try PlexCatalog.url(base: session.baseURL, path: route.path, query: route.query))
            request.httpMethod = route.method
            authorize(&request)
            return request
        }
        let user = ["Users", session.userID]
        let items = user + ["Items"]
        let isEmby = session.kind == .emby
        let cardFields = "Overview,Genres"
        func get(_ path: [String], _ values: (String, String?)..., extra: [URLQueryItem] = []) throws -> URLRequest {
            let query = values.compactMap { name, value in value.map { URLQueryItem(name: name, value: $0) } }
            return try request(path: path, query: query + extra)
        }
        switch endpoint {
        case .libraries:
            return try get(user + ["Views"])
        case .latestLibraries:
            return try get(user + ["Views"], ("IncludeHidden", isEmby ? nil : "true"))
        case .items(let parentID, let offset, let sort, let filter, let browseFilters):
            var fields = sort.browseCardFields
            if session.kind == .jellyfin, parentID != nil, !fields.split(separator: ",").contains("SortName") {
                fields += ",SortName"
            }
            return try get(items, ("ParentId", parentID), ("Recursive", parentID == nil ? "true" : nil),
                ("StartIndex", String(offset)), ("Limit", String(Self.pageSize)), ("SortBy", sort.mediaSortKey),
                ("SortOrder", sort.mediaSortOrder), ("Fields", fields),
                ("EnableTotalRecordCount", "true"), extra: filter.queryItems(for: session.kind, browseFilters: browseFilters))
        case .search(let raw):
            guard let term = CatalogSearchTerm(raw) else { throw MediaServerError.invalidURL }
            return try get(items, term.parameter(title: "SearchTerm", studio: "Studios"),
                ("Recursive", "true"), ("Limit", "60"), ("Fields", cardFields),
                ("IncludeItemTypes", Self.searchItemTypes.joined(separator: ",")))
        case .jellyfinSearch(let term, let page, let includesSeriesProgress, let includesProviderIDs):
            guard session.kind == .jellyfin else { throw MediaServerError.invalidURL }
            let fields = cardFields + (includesSeriesProgress ? ",RecursiveItemCount" : "") + (includesProviderIDs ? ",ProviderIds" : "")
            return try get(items, term.parameter(title: "SearchTerm", studio: "Studios"),
                           ("Recursive", "true"), ("Limit", String(page.limit)), ("Fields", fields),
                           ("IncludeItemTypes", page.includedTypes), ("ExcludeItemTypes", page.excludedTypes))
        case .jellyfinSearchSuggestions(let raw, let parentID):
            guard session.kind == .jellyfin, !session.userID.isEmpty, !session.token.isEmpty,
                  case .title(let term)? = CatalogSearchTerm(raw) else {
                throw MediaServerError.invalidURL
            }
            return try get(items, ("SearchTerm", term), ("ParentId", parentID), ("Recursive", "true"),
                           ("Limit", String(Self.jellyfinSuggestionLimit)), ("Fields", "Type,OfficialRating"),
                           ("IncludeItemTypes", Self.jellyfinSuggestionTypes.joined(separator: ",")))
        case .librarySearch(let raw, let scope, let itemTypes, let includesSeriesProgress):
            guard let term = CatalogSearchTerm(raw) else { throw MediaServerError.invalidURL }
            let fields = session.kind == .jellyfin && includesSeriesProgress && itemTypes.contains("Series")
                ? cardFields + ",RecursiveItemCount" : cardFields
            return try get(items, term.parameter(title: "SearchTerm", studio: "Studios"), ("ParentId", scope.id), ("Recursive", "true"),
                           ("Limit", String(scope.limit)), ("Fields", fields), ("IncludeItemTypes", itemTypes.joined(separator: ",")))
        case .peopleSearch(let term):
            return try get(["Persons"], ("UserId", session.userID), ("SearchTerm", term), ("Limit", "24"),
                           ("EnableImageTypes", "Primary"))
        case .detail(let id):
            return try get(items + [id], ("Fields", "Overview,People,Genres,ChildCount,UserData,MediaSources,MediaStreams,Studios,Chapters,ParentId,ProviderIds,Tags"))
        case .resume(let offset, let limit):
            return try get(isEmby ? items + ["Resume"] : ["UserItems", "Resume"], ("MediaTypes", "Video"),
                ("StartIndex", offset.map(String.init)), ("Limit", String(limit)), ("Fields", cardFields + ",UserData"))
        case .resumeAudio(let offset, let limit, let compact):
            guard HomeListeningPage.supports(session.kind), offset >= 0, (1...60).contains(limit) else {
                throw MediaServerError.invalidURL
            }
            guard !session.token.isEmpty else { throw MediaServerError.http(401) }
            let audioFields = "UserData,Artists,AlbumArtist"
            return try get(isEmby ? items + ["Resume"] : ["UserItems", "Resume"], ("MediaTypes", "Audio"),
                ("StartIndex", String(offset)), ("Limit", String(limit)),
                ("Fields", compact ? audioFields : cardFields + "," + audioFields),
                ("EnableImageTypes", "Primary"), ("ImageTypeLimit", "1"))
        case .nextUp(let offset, let limit, let excludesResumable, let cutoff):
            let fields = excludesResumable ? cardFields + ",UserData,SeriesId,DateCreated" : cardFields
            return try get(["Shows", "NextUp"], ("UserId", session.userID), ("StartIndex", offset.map(String.init)),
                ("Limit", String(limit)), ("Fields", fields), ("LegacyNextUp", isEmby ? "true" : nil),
                ("EnableResumable", excludesResumable ? "false" : nil), ("NextUpDateCutoff", isEmby ? nil : cutoff?.ISO8601Format()))
        case .jellyfinSeriesNextUp(let seriesID):
            guard session.kind == .jellyfin, !seriesID.isEmpty, !session.userID.isEmpty, !session.token.isEmpty else {
                throw MediaServerError.invalidURL
            }
            return try get(["Shows", "NextUp"], ("UserId", session.userID), ("SeriesId", seriesID), ("Limit", "1"),
                           ("EnableResumable", "true"))
        case .recentlyPlayedEpisodes:
            return try get(items, ("IncludeItemTypes", "Episode"), ("Filters", "IsPlayed"), ("Recursive", "true"),
                           ("SortBy", "DatePlayed"), ("SortOrder", "Descending"), ("Limit", "100"), ("Fields", "UserData,SeriesId"))
        case .seriesPlaybackHistory(let ids):
            guard !ids.isEmpty, ids.count <= 100, ids.allSatisfy({ !$0.isEmpty && !$0.contains(",") }) else {
                throw MediaServerError.invalidURL
            }
            return try get(items, ("Ids", ids.joined(separator: ",")), ("Limit", String(ids.count)), ("Fields", "UserData"))
        case .latest(let parentID):
            let path = session.userID.isEmpty ? ["Items", "Latest"] : items + ["Latest"]
            return try get(path, ("ParentId", parentID), ("Limit", "18"), ("Fields", cardFields + ",ProviderIds"))
        case .latestForHome(let parentID, let limit, let includeProviderIDs):
            let details = "Overview,Genres,UserData,DateCreated,SeriesId,SeriesName,SeriesPrimaryImageTag,ChildCount,ParentBackdropItemId,ParentBackdropImageTags"
            let fields = includeProviderIDs ? details + ",ProviderIds" : details
            return try get(items + ["Latest"], ("ParentId", parentID), ("Limit", String(limit)), ("Fields", fields),
                           ("EnableImageTypes", "Primary,Backdrop,Thumb,Banner,Logo"), ("ImageTypeLimit", "1"))
        case .mediaBar(let query):
            let fields = "Overview,Genres,UserData,ProviderIds"
            let imageTypes = "Primary,Backdrop,Logo,Banner"
            switch query {
            case .titles(let parent, let types, let source, let now, let hidesWatched):
                let common = [
                    URLQueryItem(name: "ParentId", value: parent.id),
                    URLQueryItem(name: "IncludeItemTypes", value: types.joined(separator: ",")),
                    URLQueryItem(name: "Limit", value: String(NativeMediaBarQuery.titleLimit)),
                    URLQueryItem(name: "Fields", value: fields),
                    URLQueryItem(name: "EnableImageTypes", value: imageTypes),
                    URLQueryItem(name: "ImageTypeLimit", value: "1")
                ]
                switch source {
                case .recentlyAdded:
                    return try get(items + ["Latest"], extra: common)
                case .recentlyReleased:
                    return try get(items, ("Recursive", "true"), ("SortBy", "PremiereDate"), ("SortOrder", "Descending"),
                                   ("MaxPremiereDate", now.ISO8601Format()),
                                   ("Filters", hidesWatched ? "IsUnplayed" : nil), extra: common)
                case .random:
                    return try get(items, ("Recursive", "true"), ("SortBy", "Random"), ("SortOrder", "Ascending"),
                                   ("EnableTotalRecordCount", "false"), extra: common)
                case .newReleases:
                    throw MediaServerError.invalidURL
                }
            case .episodes(let parent, let since):
                return try get(items, ("ParentId", parent.id), ("IncludeItemTypes", "Episode"),
                               ("Recursive", "true"), ("SortBy", "PremiereDate"), ("SortOrder", "Descending"),
                               ("MinPremiereDate", since.ISO8601Format()), ("Limit", String(NativeMediaBarQuery.episodeLimit)),
                               ("EnableTotalRecordCount", "false"))
            case .releaseEpisodes(let target):
                let details: (id: String, limit: String, since: Date?)
                switch target {
                case .series(let id, let since): details = (id, "100", since)
                case .season(let id): details = (id, "200", nil)
                }
                guard !details.id.isEmpty else { throw MediaServerError.invalidURL }
                return try get(items, ("ParentId", details.id), ("IncludeItemTypes", "Episode"),
                               ("Recursive", "true"), ("EnableTotalRecordCount", "false"), ("Limit", details.limit),
                               ("MinPremiereDate", details.since?.ISO8601Format()),
                               ("SortBy", details.since == nil ? nil : "PremiereDate"),
                               ("SortOrder", details.since == nil ? nil : "Descending"))
            case .series(let ids):
                guard !ids.isEmpty, ids.count <= NativeMediaBarQuery.titleLimit,
                      ids.allSatisfy({ !$0.isEmpty && !$0.contains(",") }) else { throw MediaServerError.invalidURL }
                return try get(items, ("Ids", ids.joined(separator: ",")), ("Fields", fields),
                               ("EnableTotalRecordCount", "false"), ("EnableImageTypes", imageTypes), ("ImageTypeLimit", "1"))
            }
        case .recentlyReleasedForHome(let query):
            let types = query.itemTypes
            let details = query.compactFields ? "UserData,SeriesId,SeriesName,SeriesPrimaryImageTag,ChildCount"
                : "Overview,Genres,UserData,SeriesId,SeriesName,SeriesPrimaryImageTag,ChildCount,ParentBackdropItemId,ParentBackdropImageTags"
            let fields = query.includesProviderIDs ? details + ",ProviderIds" : details
            return try get(items, ("ParentId", query.library.id), ("Recursive", types == nil ? nil : "true"),
                           ("IncludeItemTypes", types?.joined(separator: ",")), ("Filters", query.hidesWatched ? "IsUnplayed" : nil),
                           ("Limit", String(query.limit)), ("Fields", fields), ("SortBy", "PremiereDate"), ("SortOrder", "Descending"),
                           ("MaxPremiereDate", query.before.ISO8601Format()),
                           ("EnableImageTypes", "Primary,Backdrop,Thumb,Banner,Logo"), ("ImageTypeLimit", "1"))
        case .seasons(let series):
            return try get(["Shows", series, "Seasons"], ("UserId", session.userID), ("Fields", "ChildCount"))
        case .episodes(let series, let season):
            return try get(["Shows", series, "Episodes"], ("UserId", session.userID), ("SeasonId", season), ("Fields", cardFields))
        case .similar(let id, let limit, let bypassPlugin):
            return try get(["Items", id, "Similar"], ("UserId", session.userID), ("Limit", String(limit)),
                           ("bypass", bypassPlugin ? "moonfin" : nil),
                           ("Fields", limit > 12 ? "Overview,Genres,Tags,People,Studios" : cardFields))
        case .recommendationSeeds(let options, let parentID):
            return try get(items, ("IncludeItemTypes", options.scope.itemTypes(episodes: options.seed == .recent).joined(separator: ",")),
                           ("ParentId", parentID), ("Recursive", "true"), ("Filters", "IsPlayed"), ("IsFavorite", options.seed == .favorites ? "true" : nil),
                           ("SortBy", options.seed == .random ? "Random" : "DatePlayed"), ("SortOrder", "Descending"),
                           ("Limit", "30"), ("Fields", "Overview,Genres,Tags,People,Studios,SeriesId"))
        case .recommendationCandidates(let scope, let genres, let parentID):
            return try get(items, ("IncludeItemTypes", scope.itemTypes().joined(separator: ",")),
                           ("ParentId", parentID), ("Recursive", "true"),
                           ("Genres", genres.isEmpty ? nil : genres.joined(separator: "|")), ("SortBy", "PremiereDate"),
                           ("SortOrder", "Descending"), ("Limit", "100"), ("Fields", "Overview,Genres,Tags,People,Studios"))
        case .specialFeatures(let id):
            return try get(["Items", id, "SpecialFeatures"], ("UserId", session.userID))
        case .localTrailers(let id):
            return try get(items + [id, "LocalTrailers"])
        case .cinemaPrerolls(let id):
            return try get(items + [id, "Intros"])
        case .artistItems(let id):
            return try get(items, ("ArtistIds", id), ("IncludeItemTypes", "MusicAlbum"), ("Recursive", "true"),
                ("SortBy", "PremiereDate,SortName"), ("SortOrder", "Descending"), ("Fields", cardFields))
        case .albumTracks(let id):
            return try get(items, ("ParentId", id), ("IncludeItemTypes", "Audio"), ("Recursive", "true"),
                ("SortBy", "ParentIndexNumber,IndexNumber,SortName"), ("SortOrder", "Ascending"), ("Fields", cardFields))
        case .favorite(let id, let enabled):
            return try request(path: isEmby ? user + ["FavoriteItems", id] : ["UserFavoriteItems", id], method: enabled ? "POST" : "DELETE")
        case .played(let id, let enabled):
            return try request(path: isEmby ? user + ["PlayedItems", id] : ["UserPlayedItems", id], method: enabled ? "POST" : "DELETE")
        case .playlist(let id):
            return try get(["Playlists", id, "Items"], ("UserId", session.userID), ("Fields", cardFields))
        case .person(let id):
            return try get(items, ("PersonIds", id), ("Recursive", "true"), ("Limit", "60"), ("Fields", cardFields))
        }
    }

    func federatedLibraryItems(libraryID: String, itemType: String, offset: Int,
                               sort: LibrarySort, filter: LibraryFilter, browseFilters: LibraryBrowseFilters? = nil,
                               includesGroupingMetadata: Bool = false) async throws -> MediaPage {
        if session.kind == .plex {
            let endpoint = Endpoint.items(parentID: libraryID, startIndex: offset, sort: sort, filter: filter, browseFilters: browseFilters)
            let route = try PlexCatalog.route(for: endpoint)
            let query = route.query + [URLQueryItem(name: "includeGuids", value: "1"),
                                       URLQueryItem(name: "type", value: itemType == "Movie" ? "1" : "2")]
            var request = URLRequest(url: try PlexCatalog.url(base: session.baseURL, path: route.path, query: query))
            authorize(&request)
            let data = try await send(request)
            return try PlexCatalog.decodePage(data, endpoint: endpoint)
        }
        let request = try federatedLibraryRequest(libraryID: libraryID, itemType: itemType, offset: offset, sort: sort,
                                                  filter: filter, browseFilters: browseFilters,
                                                  includesGroupingMetadata: includesGroupingMetadata)
        return try JSONDecoder().decode(MediaPage.self, from: await send(request))
    }

    func federatedLibraryRequest(libraryID: String, itemType: String, offset: Int, sort: LibrarySort,
                                 filter: LibraryFilter, browseFilters: LibraryBrowseFilters? = nil,
                                 includesGroupingMetadata: Bool = false) throws -> URLRequest {
        var fields = "Overview,Genres,ProviderIds,SortName,OriginalTitle,DateCreated"
        if sort.isLastPlayed { fields += ",UserData" }
        if includesGroupingMetadata, session.kind == .jellyfin, ["Movie", "Series"].contains(itemType) {
            fields += ",Studios"
        }
        let parameters: [(String, String?)] = [
            ("ParentId", libraryID), ("Recursive", "true"), ("IncludeItemTypes", itemType), ("Fields", fields),
            ("StartIndex", String(offset)), ("Limit", String(Self.pageSize)), ("EnableTotalRecordCount", "true"),
            ("SortBy", sort.mediaSortKey), ("SortOrder", sort.mediaSortOrder),
        ]
        let query = parameters.compactMap { name, value in value.map { URLQueryItem(name: name, value: $0) } }
        return try request(path: ["Users", session.userID, "Items"],
                           query: query + filter.queryItems(for: session.kind, browseFilters: browseFilters))
    }

    #if os(tvOS)
    func favoriteTitlePage(type: TVFavoriteLibraryType, offset: Int, sort: LibrarySort,
                           filters: LibraryBrowseFilters) async throws -> MediaPage {
        guard session.kind == .jellyfin, let itemType = type.mediaType, offset >= 0 else {
            throw MediaServerError.invalidURL
        }
        guard !session.userID.isEmpty, !session.token.isEmpty else { throw MediaServerError.http(401) }
        var filters = filters
        filters.favoritesOnly = true
        var request = try request(for: .items(parentID: nil, startIndex: offset, sort: sort,
                                              filter: .favorite, browseFilters: filters))
        guard let url = request.url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw MediaServerError.invalidURL
        }
        var query = (components.queryItems ?? []).filter { $0.name != "Limit" }
        query += [URLQueryItem(name: "Limit", value: String(TVFavoriteLibraryType.pageSize)),
                  URLQueryItem(name: "IncludeItemTypes", value: itemType),
                  URLQueryItem(name: "EnableUserData", value: "true")]
        components.queryItems = query
        guard let target = components.url else { throw MediaServerError.invalidURL }
        request.url = target
        let page = try JSONDecoder().decode(MediaPage.self, from: await send(request))
        guard page.items.allSatisfy({ $0.type == itemType && $0.userData?.isFavorite == true }) else {
            throw MediaServerError.invalidResponse
        }
        return page
    }
    #endif

    func page(_ endpoint: Endpoint, timeout: TimeInterval? = nil) async throws -> MediaPage {
        var request = try request(for: endpoint)
        if let timeout { request.timeoutInterval = timeout }
        let data = try await send(request)
        if session.kind == .plex { return try PlexCatalog.decodePage(data, endpoint: endpoint) }
        let decoder = JSONDecoder()
        if case .peopleSearch = endpoint {
            let result = try decoder.decode(PeopleSearchPage.self, from: data)
            return MediaPage(items: result.items.map(\.mediaItem), total: result.total)
        }
        if let items = try? decoder.decode([MediaItem].self, from: data) {
            return MediaPage(items: items, total: items.count)
        }
        return try decoder.decode(MediaPage.self, from: data)
    }

    private struct PeopleSearchPage: Decodable {
        struct Person: Decodable {
            let id: String
            let name: String
            let imageTags: [String: String]?
            enum CodingKeys: String, CodingKey { case id = "Id", name = "Name", imageTags = "ImageTags" }
            var mediaItem: MediaItem { MediaItem(id: id, name: name, type: "Person", imageTags: imageTags) }
        }

        let items: [Person]
        let total: Int?
        enum CodingKeys: String, CodingKey { case items = "Items", total = "TotalRecordCount" }
    }

    func item(_ id: String) async throws -> MediaItem {
        let route = Endpoint.detail(id)
        if session.kind == .plex {
            guard !id.hasPrefix("plex-person:") else { throw MediaServerError.invalidResponse }
            guard let item = try await page(route).items.first else { throw MediaServerError.invalidResponse }
            return item
        }
        let data = try await send(request(for: route))
        return try JSONDecoder().decode(MediaItem.self, from: data)
    }

    static func download(_ request: URLRequest, progress: (@Sendable (Int64, Int64) -> Void)? = nil)
        async throws -> (URL, URLResponse) {
        try await transport(for: request).download(for: request, progress: progress)
    }

    func downloadRequest(for itemID: String, mediaSourceID: String? = nil, quality: OfflineDownloadQuality = .original,
                         downloadFileItemID: String? = nil, jellyfinMobileSubtitlesSeparate: Bool = false,
                         jellyfinMobileMovieAudio: JellyfinMobileMovieAudio? = nil) throws -> URLRequest {
        guard session.kind != .plex else { throw MediaServerError.invalidResponse }
        var query = mediaSourceID.map { [URLQueryItem(name: "MediaSourceId", value: $0)] } ?? []
        let path: [String]
        if let conversion = quality.conversion {
            path = ["Videos", itemID, "stream.mp4"]
            query += [
                URLQueryItem(name: "Static", value: "false"),
                URLQueryItem(name: "VideoCodec", value: "h264"),
                URLQueryItem(name: "AudioCodec", value: "aac"),
                URLQueryItem(name: "Container", value: "mp4"),
                URLQueryItem(name: "VideoBitRate", value: String(conversion.videoBitRate)),
                URLQueryItem(name: "AudioBitRate", value: String(conversion.audioBitRate)),
                URLQueryItem(name: "MaxWidth", value: String(conversion.width)),
                URLQueryItem(name: "AudioChannels", value: "2"),
                URLQueryItem(name: "PlaySessionId", value: UUID().uuidString),
                URLQueryItem(name: "DeviceId", value: session.deviceID)
            ]
        } else {
            path = ["Items", downloadFileItemID ?? itemID, "Download"]
        }
        if let audio = jellyfinMobileMovieAudio {
            guard session.kind == .jellyfin, quality == .mobile360p, !jellyfinMobileSubtitlesSeparate,
                  audio.itemID == itemID, audio.sourceID == itemID, mediaSourceID == audio.sourceID,
                  audio.track.index >= 0 else { throw MediaServerError.invalidResponse }
            query.append(URLQueryItem(name: "AudioStreamIndex", value: String(audio.track.index)))
        }
        if jellyfinMobileSubtitlesSeparate {
            guard session.kind == .jellyfin, quality == .mobile360p, mediaSourceID == itemID else {
                throw MediaServerError.invalidResponse
            }
            query.append(URLQueryItem(name: "SubtitleStreamIndex", value: "-1"))
        }
        var request = try request(path: path, query: query)
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        return request
    }

    func artwork(for item: MediaItem, wide: Bool) -> URL? {
        if session.kind == .plex {
            guard let path = (wide ? item.taggedBackdrop?.tag : nil) ?? item.imageTags?["Primary"] else { return nil }
            if let url = URL(string: path), url.scheme == "https" {
                return url
            }
            return try? PlexCatalog.url(base: session.baseURL, path: path, token: session.token)
        }
        let path: [String]
        let tag: String?
        if wide, let backdrop = item.taggedBackdrop {
            path = ["Items", backdrop.ownerID, "Images", "Backdrop", "0"]
            tag = backdrop.tag
        } else if let primary = item.imageTags?["Primary"] {
            path = ["Items", item.id, "Images", "Primary"]
            tag = primary
        } else if let series = item.seriesID {
            path = ["Items", series, "Images", "Primary"]
            tag = nil
        } else {
            return nil
        }
        var query = [URLQueryItem(name: "maxWidth", value: wide ? "1200" : "440"),
            URLQueryItem(name: "quality", value: "88"),
            URLQueryItem(name: session.kind.artworkTokenParameter, value: session.token)]
        if let tag { query.append(URLQueryItem(name: "tag", value: tag)) }
        return try? url(path: path, query: query)
    }

    func homeRowArtwork(for item: MediaItem, type: NativeHomeRowImageType) -> URL? {
        if type == .poster { return artwork(for: item, wide: false) }
        if type == .thumb, ["Episode", "Video", "MusicVideo"].contains(item.type), item.imageTags?["Primary"] != nil {
            return artwork(for: item, wide: false)
        }
        if session.kind == .plex { return artwork(for: item, wide: true) }
        let kinds = type == .banner ? ["Banner", "Thumb"] : ["Thumb"]
        if let kind = kinds.first(where: { item.imageTags?[$0]?.isEmpty == false }), let tag = item.imageTags?[kind] {
            return try? url(path: ["Items", item.id, "Images", kind], query: [
                URLQueryItem(name: "maxWidth", value: type == .banner ? "1600" : "1200"),
                URLQueryItem(name: "quality", value: "88"), URLQueryItem(name: "tag", value: tag),
                URLQueryItem(name: session.kind.artworkTokenParameter, value: session.token),
            ])
        }
        return artwork(for: item, wide: type == .thumb || item.backdropImageTags?.isEmpty == false)
    }

    func titleLogoArtwork(for item: MediaItem) -> URL? {
        guard let tag = item.imageTags?["Logo"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !tag.isEmpty else { return nil }
        if session.kind == .plex {
            return try? PlexCatalog.url(base: session.baseURL, path: tag, token: session.token)
        }
        return try? url(path: ["Items", item.id, "Images", "Logo"], query: [
            URLQueryItem(name: "maxWidth", value: "600"), URLQueryItem(name: "tag", value: tag),
            URLQueryItem(name: session.kind.artworkTokenParameter, value: session.token),
        ])
    }

    func audiobookArtwork(for item: MediaItem) -> URL? {
        if session.kind == .plex { return artwork(for: item, wide: false) }
        let owner: String
        let tag: String
        if let primary = item.imageTags?["Primary"], !primary.isEmpty {
            owner = item.id
            tag = primary
        } else if let albumID = item.albumID, !albumID.isEmpty, let albumTag = item.albumArtworkTag, !albumTag.isEmpty {
            owner = albumID
            tag = albumTag
        } else {
            return nil
        }
        return taggedPrimaryArtwork(owner: owner, tag: tag, maxHeight: 720)
    }

    func jellyfinAlbumPlaybackArtwork(for item: MediaItem) -> URL? {
        guard session.kind == .jellyfin, !session.token.isEmpty, item.type == "Audio" else { return nil }
        if let albumID = item.albumID, !albumID.isEmpty, let tag = item.albumArtworkTag, !tag.isEmpty {
            return taggedPrimaryArtwork(owner: albumID, tag: tag, maxHeight: 120)
        }
        guard !item.id.isEmpty, let tag = item.imageTags?["Primary"], !tag.isEmpty else { return nil }
        return taggedPrimaryArtwork(owner: item.id, tag: tag, maxHeight: 120)
    }

    private func taggedPrimaryArtwork(owner: String, tag: String, maxHeight: Int) -> URL? {
        return try? url(path: ["Items", owner, "Images", "Primary"], query: [
            URLQueryItem(name: "maxHeight", value: String(maxHeight)), URLQueryItem(name: "quality", value: "88"),
            URLQueryItem(name: "tag", value: tag), URLQueryItem(name: session.kind.artworkTokenParameter, value: session.token),
        ])
    }

    func photoArtwork(for item: MediaItem) -> URL? {
        if session.kind == .plex { return artwork(for: item, wide: false) }
        let query = [URLQueryItem(name: "maxWidth", value: "2400"),
                     URLQueryItem(name: "quality", value: "90"),
                     URLQueryItem(name: session.kind.artworkTokenParameter, value: session.token)]
        return try? url(path: ["Items", item.id, "Images", "Primary"], query: query)
    }

    private func url(path: [String], query: [URLQueryItem]) throws -> URL {
        guard var components = URLComponents(url: session.baseURL, resolvingAgainstBaseURL: false) else {
            throw MediaServerError.invalidURL
        }
        let segmentCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let base = components.percentEncodedPath.hasSuffix("/") ? String(components.percentEncodedPath.dropLast()) : components.percentEncodedPath
        let segments = try path.map { part in
            guard part != ".", part != "..", let encoded = part.addingPercentEncoding(withAllowedCharacters: segmentCharacters) else {
                throw MediaServerError.invalidURL
            }
            return encoded
        }
        components.percentEncodedPath = base + "/" + segments.joined(separator: "/")
        components.queryItems = query.isEmpty ? nil : query
        // Form-style query decoders treat a literal plus as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let result = components.url else { throw MediaServerError.invalidURL }
        return result
    }
}

class ServerRedirects: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private struct Download {
        let progress: @Sendable (Int64, Int64) -> Void
        let continuation: CheckedContinuation<(URL, URLResponse), Error>
        var lastUpdate: ContinuousClock.Instant?
    }

    private let downloadLock = NSLock()
    private var downloads: [Int: Download] = [:]
    private let origin: ServerClientCertificateOrigin?
    private let credential: URLCredential?

    var hasClientIdentity: Bool { origin != nil && credential != nil }

    init(origin: ServerClientCertificateOrigin? = nil, credential: URLCredential? = nil) {
        self.origin = origin
        self.credential = credential
    }

    func trackDownload(_ task: URLSessionDownloadTask, progress: @escaping @Sendable (Int64, Int64) -> Void,
                       continuation: CheckedContinuation<(URL, URLResponse), Error>) {
        downloadLock.withLock {
            downloads[task.taskIdentifier] = Download(progress: progress, continuation: continuation)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard bytesWritten > 0, let response = downloadTask.response as? HTTPURLResponse,
              (200..<300).contains(response.statusCode) else { return }
        let now = ContinuousClock.now
        let progress = downloadLock.withLock {
            let id = downloadTask.taskIdentifier
            guard var download = downloads[id],
                  download.lastUpdate.map({ $0.duration(to: now) >= .milliseconds(200) }) ?? true else {
                return nil as (@Sendable (Int64, Int64) -> Void)?
            }
            download.lastUpdate = now
            downloads[id] = download
            return download.progress
        }
        progress?(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let download = downloadLock.withLock({ downloads.removeValue(forKey: downloadTask.taskIdentifier) }) else { return }
        do {
            guard let response = downloadTask.response else { throw URLError(.badServerResponse) }
            let directory = FileManager.default.temporaryDirectory
            let retained = directory.appendingPathComponent("moonfin-download-\(UUID())")
            // Foundation removes its own temporary file after returning to the session.
            try FileManager.default.moveItem(at: location, to: retained)
            download.continuation.resume(returning: (retained, response))
        } catch {
            download.continuation.resume(throwing: error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let download = downloadLock.withLock({ downloads.removeValue(forKey: task.taskIdentifier) }) else { return }
        download.continuation.resume(throwing: error ?? URLError(.badServerResponse))
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodClientCertificate else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        guard let origin, let credential, challenge.previousFailureCount == 0,
              ServerClientCertificateOrigin(protectionSpace: space) == origin else {
            completionHandler(.rejectProtectionSpace, nil)
            return
        }
        completionHandler(.useCredential, credential)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        urlSession(session, didReceive: challenge, completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let original = task.originalRequest, let from = task.currentRequest?.url ?? original.url, let to = request.url,
              from.host?.lowercased() == to.host?.lowercased() else {
            completionHandler(nil)
            return
        }
        let fromPort = from.port ?? (from.scheme == "https" ? 443 : 80)
        let toPort = to.port ?? (to.scheme == "https" ? 443 : 80)
        let sameOrigin = from.scheme == to.scheme && fromPort == toPort
        let upgrade = from.scheme == "http" && to.scheme == "https" && (toPort == 443 || fromPort == toPort)
        guard sameOrigin || upgrade else {
            completionHandler(nil)
            return
        }
        var redirected = original
        redirected.url = to
        completionHandler(redirected)
    }
}
#if os(iOS) || os(tvOS)
extension MediaServer {
    func jellyfinMusicArtist(_ artistID: String) async throws -> MediaItem {
        guard session.kind == .jellyfin, !session.userID.isEmpty, !session.token.isEmpty, !artistID.isEmpty else {
            throw MediaServerError.invalidResponse
        }
        let query = [
            URLQueryItem(name: "Ids", value: artistID),
            URLQueryItem(name: "IncludeItemTypes", value: "MusicArtist"),
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "Fields", value: "Overview,Genres,UserData"),
            URLQueryItem(name: "EnableTotalRecordCount", value: "true"),
            URLQueryItem(name: "Limit", value: "2"),
        ]
        let search = try request(path: ["Users", session.userID, "Items"], query: query)
        let page = try JSONDecoder().decode(MediaPage.self, from: try await send(search))
        guard page.total == 1, page.items.count == 1, let artist = page.items.first, artist.type == "MusicArtist",
              artist.id.caseInsensitiveCompare(artistID) == .orderedSame else {
            throw MediaServerError.invalidResponse
        }
        return artist
    }

    @MainActor
    func jellyfinMusicTracks(for artistID: String, checksShuffleAvailability: Bool = false,
                             whileCurrent: @MainActor () -> Bool) async throws -> [MediaItem] {
        func checkScope() throws {
            try Task.checkCancellation()
            guard whileCurrent() else { throw CancellationError() }
        }

        try checkScope()
        let artist = try await jellyfinMusicArtist(artistID)
        try checkScope()
        let pageSize = checksShuffleAvailability ? 2 : Self.pageSize
        var offset = 0
        var expectedTotal: Int?
        var seen = Set<String>()
        var tracks: [MediaItem] = []
        repeat {
            let query = [
                URLQueryItem(name: "ArtistIds", value: artist.id),
                URLQueryItem(name: "IncludeItemTypes", value: "Audio"),
                URLQueryItem(name: "Recursive", value: "true"),
                URLQueryItem(name: "SortBy", value: "Album,ParentIndexNumber,IndexNumber,SortName"),
                URLQueryItem(name: "SortOrder", value: "Ascending"),
                URLQueryItem(name: "Fields", value: "MediaSources,UserData"),
                URLQueryItem(name: "StartIndex", value: String(offset)),
                URLQueryItem(name: "Limit", value: String(pageSize)),
                URLQueryItem(name: "EnableTotalRecordCount", value: "true"),
            ]
            let listing = try request(path: ["Users", session.userID, "Items"], query: query)
            let page = try JSONDecoder().decode(JellyfinArtistTrackPage.self, from: try await send(listing))
            try checkScope()
            guard expectedTotal == nil || expectedTotal == page.total, page.start == offset, page.total >= offset,
                  page.items.count <= min(pageSize, page.total - offset),
                  !page.items.isEmpty || offset == page.total else { throw MediaServerError.invalidResponse }
            expectedTotal = page.total
            offset += page.items.count
            for row in page.items {
                let track = row.item
                guard track.type == "Audio", !track.id.isEmpty, seen.insert(track.id.lowercased()).inserted else {
                    throw MediaServerError.invalidResponse
                }
                // Jellyfin ArtistIds can also match the album artist. Require an explicit track credit.
                guard row.artistIDs.contains(where: { $0.caseInsensitiveCompare(artist.id) == .orderedSame }),
                      track.mediaType == "Audio", !track.hasChildren, !track.isAudiobook, track.locationType == "FileSystem",
                      track.mediaSources?.contains(where: { !$0.id.isEmpty }) == true,
                      EpisodeQueuePlanner.hasAvailableMedia(track) else { continue }
                tracks.append(track)
                if checksShuffleAvailability, tracks.count == pageSize { return tracks }
            }
        } while offset < (expectedTotal ?? 0)
        return tracks
    }
}

private struct JellyfinArtistTrackPage: Decodable {
    struct Row: Decodable {
        let item: MediaItem
        let artistIDs: [String]

        private struct Credit: Decodable {
            let id: String
            enum CodingKeys: String, CodingKey { case id = "Id" }
        }

        enum CodingKeys: String, CodingKey { case credits = "ArtistItems" }

        init(from decoder: Decoder) throws {
            item = try MediaItem(from: decoder)
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            artistIDs = try fields.decodeIfPresent([Credit].self, forKey: .credits)?.map(\.id) ?? []
        }
    }

    let items: [Row]
    let start: Int
    let total: Int

    enum CodingKeys: String, CodingKey {
        case items = "Items", start = "StartIndex", total = "TotalRecordCount"
    }
}
#endif
#if os(iOS) || os(tvOS)
extension MediaServer {
    @MainActor
    func jellyfinAlbumRadioTracks(seedID: String, excluding itemIDs: Set<String>,
                                 whileCurrent: () -> Bool) async throws -> [MediaItem] {
        let limit = 25
        guard session.kind == .jellyfin, !session.userID.isEmpty, !session.token.isEmpty,
              Self.validAlbumRadioID(seedID) else { return [] }
        let mix = try request(path: ["Items", seedID, "InstantMix"], query: [
            URLQueryItem(name: "Limit", value: String(limit)), URLQueryItem(name: "UserId", value: session.userID)
        ])
        let data = try await readJellyfinAlbumRadio(mix, whileCurrent: whileCurrent)
        let page = try JSONDecoder().decode(MediaPage.self, from: data)
        guard page.items.count <= limit else { throw MediaServerError.invalidResponse }
        var seen = itemIDs
        var verified: [MediaItem] = []
        for candidate in page.items {
            guard candidate.type == "Audio", Self.validAlbumRadioID(candidate.id),
                  seen.insert(candidate.id.lowercased()).inserted else { continue }
            let details = try request(path: ["Users", session.userID, "Items", candidate.id], query: [
                URLQueryItem(name: "Fields", value: "MediaSources,MediaStreams,ParentId")
            ])
            do {
                let detailsData = try await readJellyfinAlbumRadio(details, whileCurrent: whileCurrent)
                var track = try JSONDecoder().decode(MediaItem.self, from: detailsData)
                guard track.id.caseInsensitiveCompare(candidate.id) == .orderedSame, track.type == "Audio",
                      track.mediaType == "Audio", !track.isAudiobook, (track.runtimeTicks ?? 0) > 0,
                      let sources = track.mediaSources, sources.count == 1, let source = sources.first,
                      source.id.caseInsensitiveCompare(track.id) == .orderedSame, source.container?.lowercased() == "m4a",
                      let streams = source.mediaInformation?.tracks, streams.count == 1, let audio = streams.first,
                      audio.kind == .audio, audio.codec?.lowercased() == "aac",
                      let channels = audio.channels, (1...2).contains(channels) else { continue }
                track.preferredMediaSourceID = source.id
                verified.append(track)
            } catch MediaServerError.http(let status) where status == 403 || status == 404 {
                continue
            }
        }
        return verified
    }

    private static func validAlbumRadioID(_ id: String) -> Bool {
        id.utf8.count == 32 && id.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }
    }

    @MainActor
    private func readJellyfinAlbumRadio(_ prepared: URLRequest, whileCurrent: () -> Bool) async throws -> Data {
        try Task.checkCancellation()
        guard whileCurrent(), let url = prepared.url, PlaybackHTTP.sameOrigin(url, session.baseURL) else {
            throw CancellationError()
        }
        var request = prepared
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpShouldHandleCookies = false
        let (bytes, response) = try await Self.stream(for: request, allowsRedirects: false)
        defer { bytes.task.cancel() }
        guard response.url == url else { throw MediaServerError.invalidResponse }
        guard response.statusCode == 200 else { throw MediaServerError.http(response.statusCode) }
        let data = try await Self.readBoundedBody(bytes, expectedLength: response.expectedContentLength,
                                                   limit: 1_024 * 1_024, oversizedError: MediaServerError.invalidResponse)
        try Task.checkCancellation()
        guard whileCurrent() else { throw CancellationError() }
        return data
    }
}
#endif
