import Foundation
import Observation

enum SeerrKind: String, Decodable, Sendable {
    case movie, tv

    var title: String { self == .movie ? "Movie" : "Series" }
}

struct SeerrAccountStatus: Decodable, Equatable, Sendable {
    let enabled: Bool?
    let authenticated: Bool?
    let displayName: String?
    let seerrUserId: Int?
}

struct SeerrSessionResult: Decodable {
    let success: Bool
}

struct SeerrPage: Decodable, Sendable {
    let page: Int?
    let totalPages: Int?
    let media: [SeerrTitle]
    let resultCount: Int

    enum CodingKeys: String, CodingKey { case page, totalPages, results }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        page = try values.decodeIfPresent(Int.self, forKey: .page)
        totalPages = try values.decodeIfPresent(Int.self, forKey: .totalPages)
        let results = try values.decodeIfPresent([SeerrTitle].self, forKey: .results) ?? []
        resultCount = results.count
        media = results.filter { $0.kind != nil }
    }
}

struct SeerrTitle: Decodable, Identifiable, Sendable {
    struct MediaInfo: Decodable, Sendable {
        let id: Int?
        let status: Int?
        let status4k: Int?
        let jellyfinMediaId: String?
        let tvdbId: Int?
        let seasons: [SeerrRequestSeasonAvailability]?
        let requests: [SeerrRequestCoverage]?
        let downloadStatus: [SeerrDownloadItem]?
        let downloadStatus4k: [SeerrDownloadItem]?

        var tracksDownloads: Bool {
            SeerrDownloadProgress.tracksMediaStatus(status) || SeerrDownloadProgress.tracksMediaStatus(status4k)
        }

        func downloadProgress(quality: SeerrRequestQuality) -> SeerrDownloadProgress? {
            let qualityStatus = quality == .ultraHD ? status4k : status
            guard SeerrDownloadProgress.tracksMediaStatus(qualityStatus) else { return nil }
            return SeerrDownloadProgress.summarize(quality == .ultraHD ? downloadStatus4k : downloadStatus)
        }
    }

    struct Season: Decodable, Identifiable, Sendable {
        let seasonNumber: Int
        let name: String?
        let episodeCount: Int?

        var id: Int { seasonNumber }
    }

    private struct ExternalIDs: Decodable {
        let tvdbId: Int?
        let imdbId: String?
    }

    let tmdbID: Int
    let mediaType: String?
    let title: String?
    let seriesName: String?
    let overview: String?
    let releaseDate: String?
    let firstAirDate: String?
    let posterPath: String?
    let backdropPath: String?
    let mediaInfo: MediaInfo?
    let seasons: [Season]?
    let numberOfSeasons: Int?
    let seriesState: String?
    let onUserWatchlist: Bool?
    private(set) var adult: Bool
    private let externalTVDBID: Int?
    let imdbID: String?

    enum CodingKeys: String, CodingKey {
        case tmdbID = "id", mediaType, title, seriesName = "name", overview, releaseDate
        case firstAirDate, posterPath, backdropPath, mediaInfo, seasons, numberOfSeasons, onUserWatchlist, externalIds, imdbId, adult
        case seriesState = "status"
        case watchlistTMDbID = "tmdbId", watchlistMedia = "media"
    }

    init(tmdbID: Int, kind: SeerrKind, name: String, overview: String? = nil, adult: Bool = false,
         mediaInfo: MediaInfo? = nil) {
        self.tmdbID = tmdbID
        mediaType = kind.rawValue
        title = kind == .movie ? name : nil
        seriesName = kind == .tv ? name : nil
        self.overview = overview
        releaseDate = nil
        firstAirDate = nil
        posterPath = nil
        backdropPath = nil
        self.mediaInfo = mediaInfo
        seasons = nil
        numberOfSeasons = nil
        seriesState = nil
        onUserWatchlist = nil
        self.adult = adult
        externalTVDBID = nil
        imdbID = nil
    }

    init(recentMedia media: SeerrRecentMedia, tmdbID: Int, kind: SeerrKind) {
        self.tmdbID = tmdbID
        mediaType = kind.rawValue
        title = kind == .movie ? media.title ?? media.name : nil
        seriesName = kind == .tv ? media.name ?? media.title : nil
        overview = media.overview
        releaseDate = media.releaseDate
        firstAirDate = media.firstAirDate
        posterPath = media.posterPath
        backdropPath = nil
        mediaInfo = MediaInfo(id: media.id, status: media.status, status4k: media.status4k, jellyfinMediaId: nil,
                              tvdbId: media.tvdbId, seasons: nil, requests: nil, downloadStatus: nil, downloadStatus4k: nil)
        seasons = nil
        numberOfSeasons = nil
        seriesState = nil
        onUserWatchlist = nil
        adult = media.adult == true
        externalTVDBID = nil
        imdbID = nil
    }

    init(from decoder: Decoder) throws { try self.init(from: decoder, watchlistRecord: false) }

    init(from decoder: Decoder, watchlistRecord: Bool) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        if watchlistRecord, values.contains(.watchlistTMDbID) {
            tmdbID = try values.decode(Int.self, forKey: .watchlistTMDbID)
        } else {
            tmdbID = try values.decode(Int.self, forKey: .tmdbID)
        }
        guard !watchlistRecord || tmdbID > 0 else {
            throw DecodingError.dataCorruptedError(forKey: .tmdbID, in: values, debugDescription: "TMDb IDs must be positive.")
        }
        mediaType = try values.decodeIfPresent(String.self, forKey: .mediaType)
        adult = try values.decodeIfPresent(Bool.self, forKey: .adult) ?? false
        title = try values.decodeIfPresent(String.self, forKey: .title)
        seriesName = try values.decodeIfPresent(String.self, forKey: .seriesName)
        overview = try values.decodeIfPresent(String.self, forKey: .overview)
        releaseDate = try values.decodeIfPresent(String.self, forKey: .releaseDate)
        firstAirDate = try values.decodeIfPresent(String.self, forKey: .firstAirDate)
        posterPath = try values.decodeIfPresent(String.self, forKey: .posterPath)
        backdropPath = try? values.decode(String.self, forKey: .backdropPath)
        let externalIDs = try? values.decodeIfPresent(ExternalIDs.self, forKey: .externalIds)
        externalTVDBID = externalIDs?.tvdbId
        imdbID = (externalIDs?.imdbId ?? (try? values.decode(String.self, forKey: .imdbId)))?.lowercased().validIMDbID
        if let info = try values.decodeIfPresent(MediaInfo.self, forKey: .mediaInfo) {
            mediaInfo = info
        } else if watchlistRecord {
            mediaInfo = try values.decodeIfPresent(MediaInfo.self, forKey: .watchlistMedia)
        } else {
            mediaInfo = nil
        }
        seasons = try values.decodeIfPresent([Season].self, forKey: .seasons)
        numberOfSeasons = try values.decodeIfPresent(Int.self, forKey: .numberOfSeasons)
        seriesState = try values.decodeIfPresent(String.self, forKey: .seriesState)
        onUserWatchlist = watchlistRecord ? true : try values.decodeIfPresent(Bool.self, forKey: .onUserWatchlist)
    }

    var kind: SeerrKind? {
        if let mediaType { return SeerrKind(rawValue: mediaType) }
        if title != nil { return .movie }
        if seriesName != nil { return .tv }
        return nil
    }

    func preservingAdultSignal(from prior: Self) -> Self {
        guard !adult, SeerrDiscoverContentPolicy.isAdult(prior) else { return self }
        var title = self
        title.adult = true
        return title
    }

    var id: String { "\(kind?.rawValue ?? "other"):\(tmdbID)" }
    var name: String {
        [title, seriesName].compactMap { $0 }.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            ?? "Untitled"
    }
    var year: String? {
        guard let date = releaseDate ?? firstAirDate, date.count >= 4 else { return nil }
        return String(date.prefix(4))
    }
    var libraryLabel: String? {
        switch mediaInfo?.status {
        case 2: "Requested"
        case 3: "Processing"
        case 4: "Partially Available"
        case 5: "Available"
        case 6: "Blocklisted"
        default: nil
        }
    }

    var arrQueueTarget: SeerrArrTarget? {
        guard SeerrDownloadProgress.tracksMediaStatus(mediaInfo?.status), let kind else { return nil }
        switch kind {
        case .movie:
            return tmdbID > 0 ? .movie(tmdbID: tmdbID) : nil
        case .tv:
            let tvdbID = [mediaInfo?.tvdbId, externalTVDBID].compactMap { $0 }.first { $0 > 0 }
            return tvdbID.map { .series(tvdbID: $0) }
        }
    }

    var mayHaveFutureSeasons: Bool {
        guard kind == .tv, let seriesState else { return false }
        return ["returning series", "in production", "planned"].contains(seriesState.lowercased())
    }

    var canRequest: Bool { ![2, 3, 5, 6].contains(mediaInfo?.status ?? 1) }
    var issueMediaID: Int? {
        guard let mediaInfo, let id = mediaInfo.id, id > 0,
              [4, 5].contains(mediaInfo.status ?? 0) || [4, 5].contains(mediaInfo.status4k ?? 0) else { return nil }
        return id
    }

    var posterURL: URL? {
        guard let posterPath, posterPath.hasPrefix("/"), !posterPath.contains("/..") else { return nil }
        return URL(string: "https://image.tmdb.org/t/p/w342").map {
            $0.appendingPathComponent(String(posterPath.dropFirst()))
        }
    }
}

struct SeerrAccountScope: Codable, Hashable, Sendable {
    let accountID: String
    let companionURL: URL?

    init(session: ServerSession, companion: PlexMoonbaseEndpoint?) {
        accountID = session.accountID
        companionURL = session.kind == .plex ? companion?.baseURL : nil
    }
}

@MainActor
@Observable
final class SeerrAccountState {
    static let shared = SeerrAccountState()

    private struct Entry: Codable {
        let authorizationID: UUID
        var signedOut: Bool
    }

    private static let key = "seerr.accountSessions"
    private var entries: [SeerrAccountScope: Entry]
    private var signingOut: Set<SeerrAccountScope> = []

    private init() {
        let data = UserDefaults.standard.data(forKey: Self.key)
        entries = data.flatMap { try? JSONDecoder().decode([SeerrAccountScope: Entry].self, from: $0) } ?? [:]
    }

    func isSignedOut(_ scope: SeerrAccountScope) -> Bool { entries[scope]?.signedOut == true }

    func isSigningOut(_ scope: SeerrAccountScope) -> Bool { signingOut.contains(scope) }

    func blocks(_ scope: SeerrAccountScope) -> Bool { isSignedOut(scope) || isSigningOut(scope) }

    func authorizationID(for scope: SeerrAccountScope) -> UUID? { entries[scope]?.authorizationID }

    func beginSignOut(_ scope: SeerrAccountScope) -> Bool {
        guard !blocks(scope) else { return false }
        return signingOut.insert(scope).inserted
    }

    func finishSignOut(_ scope: SeerrAccountScope, succeeded: Bool) {
        if succeeded {
            entries[scope] = Entry(authorizationID: UUID(), signedOut: true)
            save()
        }
        signingOut.remove(scope)
    }

    func didSignIn(_ scope: SeerrAccountScope) {
        guard var entry = entries[scope], entry.signedOut else { return }
        entry.signedOut = false
        entries[scope] = entry
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}

struct SeerrClient: Sendable {
    enum LoginMode: String, CaseIterable, Identifiable, Sendable {
        case jellyfin, local
        var id: Self { self }
        var title: String { self == .jellyfin ? "Media Server" : "Email and Password" }
    }

    enum Endpoint {
        case status
        case logout
        case login(username: String, password: String, mode: LoginMode)
        case plexLogin(token: String)
        case discover(page: Int)
        case recentDiscovery(SeerrRecentDiscovery, user: SeerrIssueUser)
        case managedShelves
        case managedShelf(SeerrManagedShelf, page: Int)
        case companyBrowse(kind: SeerrCompanyKind, providerID: Int, page: Int)
        case genreSlider(kind: SeerrKind)
        case categoryBrowse(SeerrDiscoverCategoryFilter, page: Int)
        case popular(kind: SeerrKind, page: Int)
        case browse(kind: SeerrKind, options: SeerrBrowseOptions, page: Int)
        case upcoming(kind: SeerrKind, page: Int)
        case discoveryGenres(kind: SeerrKind)
        case discoveryLanguages
        case watchlist(page: Int)
        case addWatchlist(kind: SeerrKind, id: Int, title: String)
        case removeWatchlist(kind: SeerrKind, id: Int)
        case search(String, page: Int)
        case detail(kind: SeerrKind, id: Int)
        case collection(id: Int)
        case managedRequests(offset: Int, filter: SeerrRequestFilter, requestedBy: Int?, sort: SeerrRequestSort = .newest)
        case requestDetails(id: Int)
        case requestAction(id: Int, action: SeerrRequestAction)
        case create(kind: SeerrKind, id: Int, seasons: [Int]?, ultraHD: Bool)
        case related(kind: SeerrKind, id: Int, group: SeerrRelatedGroup, page: Int)
        case publicSettings
        case quota(userID: Int)
        case person(id: Int)
        case personCredits(id: Int)
        case issueUser, issueCounts
        case issues(filter: SeerrIssueFilter, offset: Int)
        case issue(id: Int)
        case reportIssue(SeerrIssueReport)
        case comment(issueID: Int, message: String)
        case issueStatus(issueID: Int, status: SeerrIssueStatus)
        case deleteIssue(id: Int)

        var requiresLinkedAccount: Bool {
            switch self {
            case .status, .logout, .login, .plexLogin: return false
            default: return true
            }
        }
    }

    let server: MediaServer
    var companion: PlexMoonbaseEndpoint? = nil

    var accountScope: SeerrAccountScope { SeerrAccountScope(session: server.session, companion: companion) }

    private var connection: MoonbaseFeatureConnection { MoonbaseFeatureConnection(server: server, companion: companion) }
    var arrQueueClient: SeerrArrQueueClient { SeerrArrQueueClient(server: server, companion: companion) }

    func request(_ endpoint: Endpoint) throws -> URLRequest {
        let root = ["Moonfin", "Seerr"]
        let api = root + ["Api"]
        func read(_ path: [String], query: [URLQueryItem] = []) throws -> URLRequest {
            try connection.request(path: path, query: query)
        }
        func post(_ path: [String], values: [String: Any]) throws -> URLRequest {
            try connection.request(path: path, method: "POST", body: JSONSerialization.data(withJSONObject: values))
        }

        switch endpoint {
        case .status:
            return try read(root + ["Status"])
        case .logout:
            return try connection.request(path: root + ["Logout"], method: "DELETE")
        case .login(let username, let password, let mode):
            return try post(root + ["Login"], values: ["username": username, "password": password, "authType": mode.rawValue])
        case .plexLogin(let token):
            return try post(root + ["Login"], values: ["authType": "plex", "authToken": token])
        case .discover(let page):
            return try read(api + ["discover", "trending"], query: [URLQueryItem(name: "page", value: String(max(1, page)))])
        case .recentDiscovery(let source, let user):
            guard user.id > 0 else { throw MediaServerError.invalidURL }
            let limit = URLQueryItem(name: "take", value: String(SeerrRecentDiscovery.limit))
            switch source {
            case .recentlyAdded:
                guard user.canViewRecentlyAdded else { throw MediaServerError.http(403) }
                return try read(api + ["media"], query: [
                    URLQueryItem(name: "filter", value: "allavailable"),
                    URLQueryItem(name: "sort", value: "mediaAdded"),
                    limit,
                ])
            case .recentRequests:
                var query = [URLQueryItem(name: "skip", value: "0"), limit]
                if let owner = user.requestOwnerScope {
                    query.append(URLQueryItem(name: "requestedBy", value: String(owner)))
                }
                return try read(api + ["request"], query: query)
            }
        case .managedShelves:
            return try read(api + ["settings", "discover"])
        case .managedShelf(let shelf, let page):
            guard shelf.isSupported, let route = shelf.route else { throw MediaServerError.invalidURL }
            if shelf.kind == .search { return try request(.search(shelf.data, page: page)) }
            return try read(api + route.path, query: route.query + [URLQueryItem(name: "page", value: String(max(1, page)))])
        case .companyBrowse(let kind, let providerID, let page):
            guard let path = kind.path(providerID: providerID) else { throw MediaServerError.invalidURL }
            return try read(api + path, query: [URLQueryItem(name: "page", value: String(max(1, page)))])
        case .genreSlider(let kind):
            return try read(api + ["discover", "genreslider", kind.rawValue])
        case .categoryBrowse(let filter, let page):
            guard let filterItem = filter.queryItem else { throw MediaServerError.invalidURL }
            let kind = filter.mediaKind
            let category = kind == .tv ? "tv" : "movies"
            let query = SeerrBrowseOptions().query(kind: kind, page: page) + [filterItem]
            return try read(api + ["discover", category], query: query)
        case .popular(let kind, let page):
            let category = kind == .tv ? "tv" : "movies"
            return try read(api + ["discover", category], query: [URLQueryItem(name: "page", value: String(max(1, page)))])
        case .browse(let kind, let options, let page):
            let category = kind == .tv ? "tv" : "movies"
            return try read(api + ["discover", category], query: options.query(kind: kind, page: page))
        case .upcoming(let kind, let page):
            let category = kind == .tv ? "tv" : "movies"
            return try read(api + ["discover", category, "upcoming"], query: [URLQueryItem(name: "page", value: String(max(1, page)))])
        case .discoveryGenres(let kind):
            return try read(api + ["genres", kind.rawValue])
        case .discoveryLanguages:
            return try read(api + ["languages"])
        case .watchlist(let page):
            return try read(api + ["discover", "watchlist"], query: [URLQueryItem(name: "page", value: String(max(1, page)))])
        case .addWatchlist(let kind, let id, let title):
            guard id > 0 else { throw MediaServerError.invalidURL }
            return try post(api + ["watchlist"], values: ["tmdbId": id, "mediaType": kind.rawValue, "title": title])
        case .removeWatchlist(let kind, let id):
            guard id > 0 else { throw MediaServerError.invalidURL }
            return try connection.request(path: api + ["watchlist", String(id)],
                                      query: [URLQueryItem(name: "mediaType", value: kind.rawValue)], method: "DELETE")
        case .search(let term, let page):
            var request = try read(api + ["search"], query: [
                URLQueryItem(name: "query", value: term), URLQueryItem(name: "page", value: String(max(1, page)))
            ])
            guard let url = request.url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
                throw MediaServerError.invalidURL
            }
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "'", with: "%27")
            request.url = components.url
            return request
        case .detail(let kind, let id):
            guard id > 0 else { throw MediaServerError.invalidURL }
            return try read(api + [kind.rawValue, String(id)])
        case .collection(let id):
            guard id > 0 else { throw MediaServerError.invalidURL }
            return try read(api + ["collection", String(id)])
        case .managedRequests(let offset, let filter, let requester, let sort):
            var query = [
                URLQueryItem(name: "skip", value: String(max(0, offset))),
                URLQueryItem(name: "take", value: String(SeerrRequestPage.pageSize)),
                URLQueryItem(name: "sort", value: sort.rawValue)
            ]
            if filter != .all { query.append(URLQueryItem(name: "filter", value: filter.rawValue)) }
            if let requester { query.append(URLQueryItem(name: "requestedBy", value: String(requester))) }
            return try read(api + ["request"], query: query)
        case .requestDetails(let id):
            guard id > 0 else { throw MediaServerError.invalidURL }
            return try read(api + ["request", String(id)])
        case .requestAction(let id, let action):
            guard id > 0 else { throw MediaServerError.invalidURL }
            let path = api + ["request", String(id)]
            if action == .cancel { return try connection.request(path: path, method: "DELETE") }
            return try post(path + [action.rawValue], values: [:])
        case .create(let kind, let id, let seasons, let ultraHD):
            guard id > 0 else { throw MediaServerError.invalidURL }
            var body: [String: Any] = ["mediaId": id, "mediaType": kind.rawValue, "is4k": ultraHD]
            if kind == .tv {
                if let seasons {
                    guard !seasons.isEmpty, seasons.allSatisfy({ $0 > 0 }) else { throw SeerrServiceError.pickSeasons }
                    body["seasons"] = Set(seasons).sorted()
                } else {
                    body["seasons"] = "all"
                }
            }
            return try post(api + ["request"], values: body)
        case .related(let kind, let id, let group, let page):
            guard id > 0 else { throw MediaServerError.invalidURL }
            return try read(api + [kind.rawValue, String(id), group.rawValue],
                            query: [URLQueryItem(name: "page", value: String(max(1, page)))])
        case .publicSettings:
            return try read(api + ["settings", "public"])
        case .quota(let userID):
            guard userID > 0 else { throw MediaServerError.invalidURL }
            return try read(api + ["user", String(userID), "quota"])
        case .person(let id):
            guard id > 0 else { throw MediaServerError.invalidURL }
            return try read(api + ["person", String(id)])
        case .personCredits(let id):
            guard id > 0 else { throw MediaServerError.invalidURL }
            return try read(api + ["person", String(id), "combined_credits"])
        case .issueUser:
            return try read(api + ["auth", "me"])
        case .issueCounts:
            return try read(api + ["issue", "count"])
        case .issues(let filter, let offset):
            return try read(api + ["issue"], query: [
                URLQueryItem(name: "filter", value: filter.rawValue),
                URLQueryItem(name: "skip", value: String(max(0, offset))),
                URLQueryItem(name: "take", value: String(SeerrIssuePage.pageSize))
            ])
        case .issue(let id):
            guard id > 0 else { throw MediaServerError.invalidURL }
            return try read(api + ["issue", String(id)])
        case .reportIssue(let issue):
            return try post(api + ["issue"], values: issue.payload())
        case .comment(let id, let message):
            guard id > 0 else { throw MediaServerError.invalidURL }
            return try post(api + ["issue", String(id), "comment"], values: ["message": validatedSeerrIssueMessage(message)])
        case .issueStatus(let id, let status):
            guard id > 0 else { throw MediaServerError.invalidURL }
            return try connection.request(path: api + ["issue", String(id), status.route], method: "POST")
        case .deleteIssue(let id):
            guard id > 0 else { throw MediaServerError.invalidURL }
            return try connection.request(path: api + ["issue", String(id)], method: "DELETE")
        }
    }

    func plexSignInRequest(ifNeeded status: SeerrAccountStatus) throws -> URLRequest? {
        guard server.session.kind == .plex, status.enabled == true, status.authenticated != true,
              let token = server.session.plexHome?.cloudToken, !token.isEmpty else { return nil }
        return try request(.plexLogin(token: token))
    }

    func establishAccount() async throws -> SeerrAccountStatus {
        let status = if server.session.kind == .plex {
            try await PlexSeerrAccountChecks.shared.establish(for: self)
        } else {
            try await send(.status, as: SeerrAccountStatus.self)
        }
        if await SeerrAccountState.shared.blocks(accountScope) {
            return SeerrAccountStatus(enabled: status.enabled, authenticated: false, displayName: nil, seerrUserId: nil)
        }
        return status
    }

    @MainActor
    func confirmedJellyfinSeerrUser(isCurrent: @MainActor () -> Bool) async throws -> SeerrIssueUser? {
        guard server.session.kind == .jellyfin, isCurrent() else { return nil }
        let status = try await establishAccount()
        guard isCurrent(), status.enabled == true, status.authenticated == true,
              let userID = status.seerrUserId, userID > 0 else { return nil }
        let user = try await send(.issueUser, as: SeerrIssueUser.self)
        guard isCurrent(), user.id == userID else { return nil }
        return user
    }

    func signOut(authorized: @escaping @MainActor @Sendable () -> Bool) async throws {
        guard await authorized(), await SeerrAccountState.shared.beginSignOut(accountScope) else {
            throw CancellationError()
        }
        do {
            if server.session.kind == .plex {
                await PlexSeerrAccountChecks.shared.cancel(for: self)
            }
            try Task.checkCancellation()
            guard await authorized() else { throw CancellationError() }
            _ = try await send(.logout)
            await SeerrAccountState.shared.finishSignOut(accountScope, succeeded: true)
        } catch {
            await SeerrAccountState.shared.finishSignOut(accountScope, succeeded: false)
            throw error
        }
    }

    func signIn(username: String, password: String, mode: LoginMode) async throws {
        guard await !SeerrAccountState.shared.isSigningOut(accountScope) else { throw CancellationError() }
        let result = try await send(.login(username: username, password: password, mode: mode), as: SeerrSessionResult.self)
        guard result.success else { throw SeerrServiceError.rejected }
        await SeerrAccountState.shared.didSignIn(accountScope)
    }

    func signInWithPlex() async throws -> SeerrAccountStatus {
        guard await !SeerrAccountState.shared.isSigningOut(accountScope) else { throw CancellationError() }
        if await !SeerrAccountState.shared.isSignedOut(accountScope) { return try await establishAccount() }
        let status = try await establishPlexAccount(explicit: true)
        if status.authenticated == true {
            await SeerrAccountState.shared.didSignIn(accountScope)
        }
        return status
    }

    fileprivate func establishPlexAccount(explicit: Bool = false) async throws -> SeerrAccountStatus {
        let status = try await send(.status, as: SeerrAccountStatus.self)
        let blocked = await SeerrAccountState.shared.blocks(accountScope)
        guard (explicit || !blocked), let login = try plexSignInRequest(ifNeeded: status) else { return status }
        try Task.checkCancellation()
        guard let data = try? await connection.send(login),
              let result = try? decode(SeerrSessionResult.self, data: data), result.success else {
            try Task.checkCancellation()
            return status
        }
        return try await send(.status, as: SeerrAccountStatus.self)
    }

    func loadManagedShelves() async -> [SeerrManagedShelf] {
        (try? await send(.managedShelves, as: SeerrManagedShelves.self))?.shelves ?? []
    }

    func send<Value: Decodable>(_ endpoint: Endpoint, as type: Value.Type) async throws -> Value {
        let data = try await send(endpoint)
        return try decode(type, data: data)
    }

    func send(_ endpoint: Endpoint) async throws -> Data {
        try await checkLinkedAccount(for: endpoint)
        return try await connection.send(request(endpoint))
    }

    func response(for endpoint: Endpoint) async throws -> (Data, HTTPURLResponse) {
        try await checkLinkedAccount(for: endpoint)
        return try await connection.response(for: request(endpoint))
    }

    private func checkLinkedAccount(for endpoint: Endpoint) async throws {
        guard endpoint.requiresLinkedAccount else { return }
        if await SeerrAccountState.shared.blocks(accountScope) { throw SeerrServiceError.signedOut }
    }

    func decode<Value: Decodable>(_ type: Value.Type, data: Data) throws -> Value {
        let decoder = JSONDecoder()
        if let contents = try? decoder.decode(Envelope.self, from: data).fileContents,
           let body = Data(base64Encoded: contents) {
            return try decoder.decode(type, from: body)
        }
        return try decoder.decode(type, from: data)
    }

    private struct Envelope: Decodable {
        let fileContents: String
        enum CodingKeys: String, CodingKey { case fileContents = "FileContents" }
    }
}

private actor PlexSeerrAccountChecks {
    static let shared = PlexSeerrAccountChecks()

    private struct Key: Hashable {
        let endpoint: URL?
        let userID: String
        let resourceToken: String
    }

    private var checks: [Key: Task<SeerrAccountStatus, Error>] = [:]

    func cancel(for client: SeerrClient) async {
        guard let task = checks[key(for: client)] else { return }
        task.cancel()
        _ = await task.result
    }

    private func key(for client: SeerrClient) -> Key {
        Key(endpoint: client.companion?.baseURL, userID: client.server.session.userID,
            resourceToken: client.server.session.token)
    }

    func establish(for client: SeerrClient) async throws -> SeerrAccountStatus {
        try Task.checkCancellation()
        let key = key(for: client)
        if let existing = checks[key] { return try await existing.value }
        let task = Task { try await client.establishPlexAccount() }
        checks[key] = task
        defer { checks[key] = nil }
        return try await task.value
    }
}

enum SeerrServiceError: LocalizedError {
    case pickSeasons, rejected, unavailable, signedOut

    var errorDescription: String? {
        switch self {
        case .pickSeasons: "Choose at least one season."
        case .rejected: "Seerr couldn’t sign in with these credentials."
        case .unavailable: "Media requests are unavailable on this server."
        case .signedOut: "Sign in to Seerr to continue."
        }
    }
}
