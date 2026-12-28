import Foundation

struct FederatedHomeGenres: Sendable {
    static let pageSize = 15

    struct Options: Codable, Equatable, Sendable {
        var scope: GenreScope = .moviesAndShows
        var descending = false
        var sort: HomeStudioShelf.Sort?

        var rowSort: HomeStudioShelf.Sort { sort ?? .name }
        var sortOrder: String { descending ? "Descending" : "Ascending" }

        static let videoScopes: [GenreScope] = [.moviesAndShows, .movies, .shows]
        var videoScope: GenreScope { Self.videoScopes.contains(scope) ? scope : .moviesAndShows }
    }

    struct Card: Identifiable, Equatable, Sendable {
        let genre: GenreCategory
        let session: ServerSession
        var artworkURL: URL?

        var id: FederatedSearch.Hit.ID { .init(account: session.accountID, item: genre.id) }
    }

    struct Page: Sendable {
        let genres: [GenreCategory]
        let nextOffset: Int?
    }

    struct Snapshot: Sendable {
        var cards: [Card]
        fileprivate var cursors: [Cursor]
        fileprivate let options: Options

        var canLoadMore: Bool { cursors.contains { !$0.pending.isEmpty || $0.nextOffset != nil } }
    }

    fileprivate struct Cursor: Sendable {
        let source: ServerSession
        var pending: [Card] = []
        var nextOffset: Int? = 0
    }

    typealias Loader = @Sendable (ServerSession, Options, Int, Int) async throws -> Page
    typealias ArtworkLoader = @Sendable (Card, Options) async throws -> URL?
    let load: Loader
    private let loadArtwork: ArtworkLoader

    init() {
        self.init(artwork: { card, options in
            await GenreBrowser(server: MediaServer(session: card.session))
                .homeGenreArtwork(for: card.genre, scope: options.videoScope)
        }) { session, options, offset, limit in
            let server = MediaServer(session: session)
            let browser = GenreBrowser(server: server)
            if session.kind == .plex {
                let libraries = try await server.page(.libraries).items
                let genres = try await browser.allGenres(libraries: libraries, scope: options.videoScope)
                return Page(genres: genres, nextOffset: nil)
            }
            return try await browser.homeGenrePage(options: options, offset: offset, limit: limit)
        }
    }

    init(artwork: @escaping ArtworkLoader = { _, _ in nil }, load: @escaping Loader) {
        self.load = load
        self.loadArtwork = artwork
    }

    func snapshot(sources: [ServerSession], options: Options) async throws -> Snapshot {
        let initial = sources.map { Cursor(source: $0) }
        let fetched = try await fetch(initial, options: options, limit: Self.pageSize * 3)
        return try await resolveArtwork(consume(Snapshot(cards: [], cursors: fetched, options: options)), startingAt: 0)
    }

    func extend(_ snapshot: Snapshot, authorized: [ServerSession]) async throws -> Snapshot {
        let active = snapshot.cursors.filter { authorized.contains($0.source) }
        let fetched = try await fetch(active, options: snapshot.options, limit: Self.pageSize)
        let cards = snapshot.cards.filter { authorized.contains($0.session) }
        let next = consume(Snapshot(cards: cards, cursors: fetched, options: snapshot.options))
        return try await resolveArtwork(next, startingAt: cards.count)
    }

    private func fetch(_ cursors: [Cursor], options: Options, limit: Int) async throws -> [Cursor] {
        let cursors = await withTaskGroup(of: (Int, Page?).self, returning: [Cursor].self) { group in
            for (index, cursor) in cursors.enumerated() {
                guard let offset = cursor.nextOffset, cursor.pending.count < Self.pageSize else { continue }
                group.addTask {
                    (index, try? await load(cursor.source, options, offset, limit))
                }
            }
            var updated = cursors
            for await (index, page) in group {
                guard let page else { continue }
                let source = updated[index].source
                updated[index].pending += page.genres.filter { $0.count != 0 }.map { Card(genre: $0, session: source) }
                updated[index].nextOffset = page.nextOffset
            }
            return updated
        }
        try Task.checkCancellation()
        return cursors
    }

    private func resolveArtwork(_ snapshot: Snapshot, startingAt firstIndex: Int) async throws -> Snapshot {
        let enriched = await withTaskGroup(of: (Int, URL?).self) { group in
            var indices = snapshot.cards.indices.dropFirst(firstIndex).makeIterator()
            func queueNext() {
                guard !Task.isCancelled, let index = indices.next() else { return }
                let card = snapshot.cards[index]
                group.addTask { (index, try? await loadArtwork(card, snapshot.options)) }
            }
            for _ in 0..<6 { queueNext() }
            var result = snapshot
            for await (index, url) in group {
                result.cards[index].artworkURL = url
                queueNext()
            }
            return result
        }
        try Task.checkCancellation()
        return enriched
    }

    private func consume(_ snapshot: Snapshot) -> Snapshot {
        var next = snapshot
        var seen = Set(snapshot.cards.map(\.id))
        let unique = snapshot.cursors.flatMap(\.pending).filter { seen.insert($0.id).inserted }
        let sorted: [Card]
        if snapshot.cursors.count == 1 && snapshot.options.rowSort != .name {
            sorted = unique
        } else if snapshot.options.rowSort == .random {
            sorted = unique.shuffled()
        } else {
            sorted = unique.enumerated().sorted { left, right in
                let leftValue = left.element.genre.sortValue ?? -.infinity
                let rightValue = right.element.genre.sortValue ?? -.infinity
                if leftValue != rightValue {
                    return snapshot.options.descending ? leftValue > rightValue : leftValue < rightValue
                }
                let leftName = left.element.genre.name.lowercased()
                let rightName = right.element.genre.name.lowercased()
                if leftName == rightName { return left.offset < right.offset }
                return snapshot.options.descending ? leftName > rightName : leftName < rightName
            }.map(\.element)
        }
        next.cards += sorted.prefix(Self.pageSize)
        let shown = Set(next.cards.map(\.id))
        for index in next.cursors.indices {
            next.cursors[index].pending.removeAll { shown.contains($0.id) }
        }
        return next
    }
}

struct HomeGenreShelfScope: Equatable, Sendable {
    let session: ServerSession
    let profileRevision: UUID
    let genreID: String
    let options: FederatedHomeGenres.Options
}

typealias HomeGenreShelfPaging = HomeFocusedShelfPaging<HomeGenreShelfScope>

struct HomeFocusedShelfPaging<Owner: Equatable & Sendable> {
    typealias Scope = Owner

    private static var focusLookAhead: Int { 8 }
    private static var itemLimit: Int { 100 }

    struct Request: Equatable, Sendable {
        let scope: Scope
        let offset: Int
        let id = UUID()
    }

    let scope: Scope
    private(set) var items: [MediaItem] = []
    private(set) var request: Request?
    private(set) var hasFailure = false
    private var sawNoNewItems = false
    private var cursor: HomeShelfPageCursor

    init(scope: Scope, firstPage: MediaPage, pageSize: Int) {
        self.scope = scope
        cursor = HomeShelfPageCursor(pageSize: pageSize, firstPage: firstPage)
        append(firstPage.items)
    }

    func shouldLoad(near focusedID: String) -> Bool {
        !hasFailure && items.suffix(Self.focusLookAhead).contains { $0.id == focusedID }
    }

    mutating func start() -> Request? {
        guard request == nil, !sawNoNewItems, items.count < Self.itemLimit, let offset = cursor.nextOffset else {
            return nil
        }
        let request = Request(scope: scope, offset: offset)
        self.request = request
        return request
    }

    mutating func cancel() { request = nil }

    mutating func removeLoadedItem(_ id: String) -> String? {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        cancel()
        if items.count == Self.itemLimit { sawNoNewItems = true }
        items.remove(at: index)
        cursor.removeConsumedItem(id)
        return items.isEmpty ? nil : items[min(index, items.count - 1)].id
    }

    mutating func finish(_ request: Request, page: MediaPage?, currentScope: Scope?) {
        guard self.request == request, scope == currentScope else { return }
        self.request = nil
        hasFailure = page == nil
        guard let page else { return }
        cursor.consume(page, offset: request.offset)
        let previousCount = items.count
        append(page.items)
        sawNoNewItems = previousCount == items.count
    }

    private mutating func append(_ page: [MediaItem]) {
        var seen = Set(items.map(\.id))
        let additions = page.filter { seen.insert($0.id).inserted }
        items.append(contentsOf: additions.prefix(Self.itemLimit - items.count))
    }
}
