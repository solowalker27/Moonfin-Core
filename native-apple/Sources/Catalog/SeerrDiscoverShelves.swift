import Foundation

enum SeerrDiscoverShelf: String, CaseIterable, Identifiable, Sendable {
    // Relative order of the supported rows on Flutter's Discover page.
    case recentRequests, watchlist, recentlyAdded, trending
    case popularMovies, upcomingMovies, popularSeries, upcomingSeries

    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .recentRequests: LocalizedStringResource("Recent Requests")
        case .watchlist: LocalizedStringResource("Your Watchlist")
        case .recentlyAdded: LocalizedStringResource("Recently Added")
        case .trending: LocalizedStringResource("Trending")
        case .popularMovies: LocalizedStringResource("Popular Movies")
        case .upcomingMovies: LocalizedStringResource("Upcoming Movies")
        case .popularSeries: LocalizedStringResource("Popular Series")
        case .upcomingSeries: LocalizedStringResource("Upcoming Series")
        }
    }

    private var expectedKind: SeerrKind? {
        switch self {
        case .popularMovies, .upcomingMovies: .movie
        case .popularSeries, .upcomingSeries: .tv
        default: nil
        }
    }

    func endpoint(for user: SeerrIssueUser) -> SeerrClient.Endpoint? {
        guard user.id > 0 else { return nil }
        switch self {
        case .recentRequests: return .recentDiscovery(.recentRequests, user: user)
        case .watchlist: return .watchlist(page: 1)
        case .recentlyAdded: return user.canViewRecentlyAdded ? .recentDiscovery(.recentlyAdded, user: user) : nil
        case .trending: return .discover(page: 1)
        case .popularMovies: return .popular(kind: .movie, page: 1)
        case .upcomingMovies: return .upcoming(kind: .movie, page: 1)
        case .popularSeries: return .popular(kind: .tv, page: 1)
        case .upcomingSeries: return .upcoming(kind: .tv, page: 1)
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
        let saved = (records[scope] ?? []).compactMap { record -> Row? in
            guard let shelf = SeerrDiscoverShelf(rawValue: record.id), seen.insert(shelf).inserted else { return nil }
            return Row(shelf: shelf, enabled: record.enabled)
        }
        let missing = SeerrDiscoverShelf.allCases.filter { !seen.contains($0) }
        return saved + missing.map { Row(shelf: $0, enabled: true) }
    }

    func eligibleRows(for access: SeerrDiscoverShelfAccess) -> [Row] {
        rows(for: access.scope).filter { $0.shelf.endpoint(for: access.user) != nil }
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
