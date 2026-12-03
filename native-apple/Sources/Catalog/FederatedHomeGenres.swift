import Foundation

struct FederatedHomeGenres: Sendable {
    static let pageSize = 15

    struct Options: Codable, Equatable, Sendable {
        var scope: GenreScope = .moviesAndShows
        var descending = false

        static let videoScopes: [GenreScope] = [.moviesAndShows, .movies, .shows]
        var videoScope: GenreScope { Self.videoScopes.contains(scope) ? scope : .moviesAndShows }
    }

    struct Card: Identifiable, Equatable, Sendable {
        let genre: GenreCategory
        let session: ServerSession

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
    let load: Loader

    init(load: @escaping Loader = { session, options, offset, limit in
        let server = MediaServer(session: session)
        let browser = GenreBrowser(server: server)
        if session.kind == .plex {
            let libraries = try await server.page(.libraries).items
            return Page(genres: try await browser.allGenres(libraries: libraries, scope: options.videoScope), nextOffset: nil)
        }
        return try await browser.homeGenrePage(options: options, offset: offset, limit: limit)
    }) {
        self.load = load
    }

    func snapshot(sources: [ServerSession], options: Options) async throws -> Snapshot {
        let initial = sources.map { Cursor(source: $0) }
        let fetched = try await fetch(initial, options: options, limit: Self.pageSize * 3)
        return consume(Snapshot(cards: [], cursors: fetched, options: options))
    }

    func extend(_ snapshot: Snapshot, authorized: [ServerSession]) async throws -> Snapshot {
        let active = snapshot.cursors.filter { authorized.contains($0.source) }
        let fetched = try await fetch(active, options: snapshot.options, limit: Self.pageSize)
        let cards = snapshot.cards.filter { authorized.contains($0.session) }
        return consume(Snapshot(cards: cards, cursors: fetched, options: snapshot.options))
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

    private func consume(_ snapshot: Snapshot) -> Snapshot {
        var next = snapshot
        var seen = Set(snapshot.cards.map(\.id))
        let unique = snapshot.cursors.flatMap(\.pending).filter { seen.insert($0.id).inserted }
        let sorted = unique.enumerated().sorted { left, right in
            let leftName = left.element.genre.name.lowercased()
            let rightName = right.element.genre.name.lowercased()
            if leftName == rightName { return left.offset < right.offset }
            return snapshot.options.descending ? leftName > rightName : leftName < rightName
        }
        next.cards += sorted.prefix(Self.pageSize).map(\.element)
        let shown = Set(next.cards.map(\.id))
        for index in next.cursors.indices {
            next.cursors[index].pending.removeAll { shown.contains($0.id) }
        }
        return next
    }
}
