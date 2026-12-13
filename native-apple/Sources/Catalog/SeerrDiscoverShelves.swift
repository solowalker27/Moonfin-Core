import Foundation

enum SeerrDiscoverShelf: String, CaseIterable, Identifiable, Sendable {
    // Keep each released group of defaults in place when adding more rows.
    case recentRequests, watchlist, recentlyAdded, trending
    case popularMovies, upcomingMovies, popularSeries, upcomingSeries
    case movieGenres, studios, seriesGenres, networks
    case shortcuts

    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .shortcuts: LocalizedStringResource("Seerr Browse")
        case .recentRequests: LocalizedStringResource("Recent Requests")
        case .watchlist: LocalizedStringResource("Your Watchlist")
        case .recentlyAdded: LocalizedStringResource("Recently Added")
        case .trending: LocalizedStringResource("Trending")
        case .popularMovies: LocalizedStringResource("Popular Movies")
        case .upcomingMovies: LocalizedStringResource("Upcoming Movies")
        case .popularSeries: LocalizedStringResource("Popular Series")
        case .upcomingSeries: LocalizedStringResource("Upcoming Series")
        case .movieGenres: LocalizedStringResource("Movie Genres")
        case .studios: LocalizedStringResource("Studios")
        case .seriesGenres: LocalizedStringResource("Series Genres")
        case .networks: LocalizedStringResource("Networks")
        }
    }

    var categorySource: SeerrDiscoverCategorySource? {
        switch self {
        case .movieGenres: .genre(.movie)
        case .seriesGenres: .genre(.tv)
        case .studios: .company(.studio)
        case .networks: .company(.network)
        default: nil
        }
    }

    func isEligible(for user: SeerrIssueUser) -> Bool {
        user.id > 0 && (self != .recentlyAdded || user.canViewRecentlyAdded)
    }

    private var expectedKind: SeerrKind? {
        switch self {
        case .popularMovies, .upcomingMovies: .movie
        case .popularSeries, .upcomingSeries: .tv
        default: nil
        }
    }

    func endpoint(for user: SeerrIssueUser) -> SeerrClient.Endpoint? {
        guard isEligible(for: user) else { return nil }
        switch self {
        case .recentRequests: return .recentDiscovery(.recentRequests, user: user)
        case .watchlist: return .watchlist(page: 1)
        case .recentlyAdded: return .recentDiscovery(.recentlyAdded, user: user)
        case .trending: return .discover(page: 1)
        case .popularMovies: return .popular(kind: .movie, page: 1)
        case .upcomingMovies: return .upcoming(kind: .movie, page: 1)
        case .popularSeries: return .popular(kind: .tv, page: 1)
        case .upcomingSeries: return .upcoming(kind: .tv, page: 1)
        case .shortcuts, .movieGenres, .studios, .seriesGenres, .networks: return nil
        }
    }

    func load(using access: SeerrDiscoverShelfAccess) async throws -> [SeerrTitle] {
        guard let endpoint = endpoint(for: access.user) else { throw MediaServerError.http(403) }
        switch endpoint {
        case .recentDiscovery(let source, let user):
            return try await access.client.recentDiscovery(source, user: user)
        case .watchlist:
            return try await access.client.send(endpoint, as: SeerrWatchlistPage.self).items
        default:
            return try await access.client.send(endpoint, as: SeerrPage.self).media
        }
    }

    func preview(_ items: [SeerrTitle], policy: SeerrDiscoverContentPolicy) -> [SeerrTitle] {
        let kind = expectedKind
        let excludesAvailable = self == .trending || kind != nil
        let visible = policy.visible(items).filter { title in
            (kind == nil || title.kind == kind) && (!excludesAvailable || ![4, 5].contains(title.mediaInfo?.status ?? 0))
        }
        return Array(SeerrManagedShelf.displayTitles(visible).prefix(10))
    }
}

enum SeerrDiscoverShortcut: String, CaseIterable, Identifiable {
    case movies, series, requests, issues

    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .movies: LocalizedStringResource("Movies")
        case .series: LocalizedStringResource("Series")
        case .requests: LocalizedStringResource("Requests")
        case .issues: LocalizedStringResource("Issues")
        }
    }

    var symbol: String {
        switch self {
        case .movies: "film"
        case .series: "tv"
        case .requests: "list.bullet"
        case .issues: "exclamationmark.bubble"
        }
    }

    static func available(for user: SeerrIssueUser) -> [Self] {
        guard user.id > 0 else { return [] }
        return allCases.filter { $0 != .issues || user.canAccessIssues }
    }

    static func artwork(for shortcuts: [Self], in titles: [SeerrTitle], policy: SeerrDiscoverContentPolicy) -> [Self: URL] {
        let eligible = policy.visible(titles).filter { ![4, 5].contains($0.mediaInfo?.status ?? 0) }
        func backdrops(for kind: SeerrKind) -> [URL] {
            eligible.compactMap { $0.kind == kind ? seerrArtworkURL($0.backdropPath, size: "w342") : nil }
        }
        let movies = backdrops(for: .movie)
        let series = backdrops(for: .tv)
        var used: Set<URL> = []
        func take(_ preferred: [URL], fallback: [URL] = []) -> URL? {
            preferred.first { used.insert($0).inserted } ?? fallback.first { used.insert($0).inserted }
        }
        var result: [Self: URL] = [:]
        if shortcuts.contains(.movies) { result[.movies] = take(movies, fallback: series) }
        if shortcuts.contains(.series) { result[.series] = take(series, fallback: movies) }
        var mixed: [URL] = []
        for index in 0..<max(series.count, movies.count) {
            if series.indices.contains(index) { mixed.append(series[index]) }
            if movies.indices.contains(index) { mixed.append(movies[index]) }
        }
        for shortcut in shortcuts where result[shortcut] == nil {
            result[shortcut] = take(mixed)
        }
        return result
    }
}

enum SeerrDiscoverCategorySource: Equatable, Sendable {
    case genre(SeerrKind)
    case company(SeerrCompanyKind)

    func load(using access: SeerrDiscoverShelfAccess) async throws -> [SeerrDiscoverCategory] {
        switch self {
        case .genre(let kind):
            let genres = try await access.client.send(.genreSlider(kind: kind), as: [SeerrDiscoveryGenre].self)
            return SeerrDiscoverCategory.genres(genres, kind: kind)
        case .company(let kind):
            return SeerrDiscoverCategory.companies(kind)
        }
    }
}

enum SeerrDiscoverCategoryFilter: Equatable, Sendable {
    case genre(kind: SeerrKind, id: Int)
    case company(kind: SeerrCompanyKind, id: Int)

    var mediaKind: SeerrKind {
        switch self {
        case .genre(let kind, _): kind
        case .company(let kind, _): kind.mediaKind
        }
    }

    var symbol: String {
        switch self {
        case .genre: "square.grid.2x2"
        case .company(let kind, _): kind.symbol
        }
    }

    var queryItem: URLQueryItem? {
        let field: String
        let id: Int
        switch self {
        case .genre(_, let value):
            field = "genre"
            id = value
        case .company(let kind, let value):
            field = kind.rawValue
            id = value
        }
        guard id > 0 else { return nil }
        return URLQueryItem(name: field, value: String(id))
    }
}

struct SeerrDiscoverCategory: Identifiable, Sendable {
    let id: Int
    let name: String
    let artwork: URL?
    let filter: SeerrDiscoverCategoryFilter

    static func genres(_ genres: [SeerrDiscoveryGenre], kind: SeerrKind) -> [Self] {
        var seen: Set<Int> = []
        return genres.compactMap { genre in
            let name = genre.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard genre.id > 0, !name.isEmpty, seen.insert(genre.id).inserted else { return nil }
            let artwork = genre.backdrops?.lazy.compactMap { seerrArtworkURL($0, size: "w342") }.first
            return Self(id: genre.id, name: name, artwork: artwork, filter: .genre(kind: kind, id: genre.id))
        }
    }

    static func companies(_ kind: SeerrCompanyKind) -> [Self] {
        kind.companies.map { company in
            Self(id: company.providerID, name: company.name, artwork: company.logoURL,
                 filter: .company(kind: kind, id: company.providerID))
        }
    }
}

struct SeerrDiscoverShelfScope: Codable, Hashable, Sendable {
    let account: SeerrAccountScope
    let userID: Int

    init?(account: SeerrAccountScope, userID: Int) {
        guard userID > 0 else { return nil }
        self.account = account
        self.userID = userID
    }
}

struct SeerrDiscoverShelfAccess: Equatable, Sendable {
    let client: SeerrClient
    let user: SeerrIssueUser
    let scope: SeerrDiscoverShelfScope
    let revision: UUID?

    init?(client: SeerrClient, user: SeerrIssueUser, revision: UUID?) {
        guard !client.server.session.token.isEmpty,
              let scope = SeerrDiscoverShelfScope(account: client.accountScope, userID: user.id) else { return nil }
        self.client = client
        self.user = user
        self.scope = scope
        self.revision = revision
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.scope == rhs.scope && lhs.client.server.session == rhs.client.server.session
            && lhs.revision == rhs.revision && lhs.user.permissions == rhs.user.permissions
    }

    @MainActor
    func isCurrent(_ accountIsCurrent: @MainActor () -> Bool) -> Bool {
        let state = SeerrAccountState.shared
        return accountIsCurrent() && !state.blocks(scope.account) && state.authorizationID(for: scope.account) == revision
    }
}

struct SeerrDiscoverShelfPreferences {
    static let storageKey = "seerrDiscoverShelvesByProfile"

    struct Row: Identifiable {
        let shelf: SeerrDiscoverShelf
        var enabled: Bool
        var id: SeerrDiscoverShelf { shelf }
    }

    private struct StoredRow: Codable {
        let id: String
        let enabled: Bool
    }

    private var records: [SeerrDiscoverShelfScope: [StoredRow]]

    init(data: Data = Data()) {
        records = (try? JSONDecoder().decode([SeerrDiscoverShelfScope: [StoredRow]].self, from: data)) ?? [:]
    }

    var data: Data { (try? JSONEncoder().encode(records)) ?? Data() }

    func rows(for scope: SeerrDiscoverShelfScope) -> [Row] {
        var seen: Set<SeerrDiscoverShelf> = []
        let stored = records[scope]
        let saved = (stored ?? []).compactMap { record -> Row? in
            guard let shelf = SeerrDiscoverShelf(rawValue: record.id), seen.insert(shelf).inserted else { return nil }
            return Row(shelf: shelf, enabled: record.enabled)
        }
        var missing = SeerrDiscoverShelf.allCases.filter { !seen.contains($0) }
        if stored == nil {
            // Fresh profiles follow Discover's order; existing profiles keep their order on upgrade.
            missing.removeAll { $0 == .shortcuts }
            missing.insert(.shortcuts, at: 0)
        }
        return saved + missing.map { Row(shelf: $0, enabled: true) }
    }

    func eligibleRows(for access: SeerrDiscoverShelfAccess) -> [Row] {
        rows(for: access.scope).filter { $0.shelf.isEligible(for: access.user) }
    }

    mutating func setEnabled(_ enabled: Bool, shelf: SeerrDiscoverShelf, for scope: SeerrDiscoverShelfScope) {
        var updated = rows(for: scope)
        guard let index = updated.firstIndex(where: { $0.shelf == shelf }) else { return }
        updated[index].enabled = enabled
        save(updated.filter(\.enabled) + updated.filter { !$0.enabled }, for: scope)
    }

    mutating func move(_ shelf: SeerrDiscoverShelf, beside neighbor: SeerrDiscoverShelf, for scope: SeerrDiscoverShelfScope) {
        var updated = rows(for: scope)
        guard let from = updated.firstIndex(where: { $0.shelf == shelf }),
              let to = updated.firstIndex(where: { $0.shelf == neighbor }) else { return }
        updated.swapAt(from, to)
        save(updated, for: scope)
    }

    mutating func reset(for scope: SeerrDiscoverShelfScope) { records[scope] = nil }

    private mutating func save(_ rows: [Row], for scope: SeerrDiscoverShelfScope) {
        records[scope] = rows.map { StoredRow(id: $0.shelf.rawValue, enabled: $0.enabled) }
    }
}
