import Foundation
import XCTest
@testable import MoonfinNative

final class MergedLibraryAlphabetTests: XCTestCase {
    @MainActor
    func testJumpKeepsTheReachableProviderAndReturnsItsExactCardIdentity() async throws {
        let alpha = session("alpha")
        let beta = session("beta")
        var pager = FederatedLibrary.Pager(group: group(alpha, beta), sort: .title, filter: .all, pageSize: 1) {
            member, offset, sort, filter in
            XCTAssertEqual(sort, .title)
            XCTAssertEqual(filter, .all)
            XCTAssertEqual(member.libraryID, "movies")
            guard member.session == alpha else { throw MediaServerError.http(503) }
            let item = offset == 0 ? MediaItem(id: "first", name: "Alfa", type: "Movie")
                : MediaItem(id: "shared", name: "A Later Film", type: "Movie", sortName: "Žebra")
            return MediaPage(items: [item], total: 2)
        }
        var snapshot = try await pager.next(limit: 1)
        XCTAssertTrue(snapshot.hasMore)
        XCTAssertEqual(snapshot.failedServerCount, 1)

        let target = await LibraryAlphabet.findTarget("Z", rows: { snapshot.cards }, item: { $0.primary.item },
            loadNextPage: {
                guard let next = try? await pager.next(limit: 1) else { return false }
                snapshot = next
                return true
            }, isCurrent: { true })
        XCTAssertEqual(target?.primary.session, alpha)
        XCTAssertEqual(target?.primary.item.id, "shared")
        XCTAssertEqual(snapshot.failedServerCount, 1)
        XCTAssertFalse(snapshot.allSourcesUnavailable)
    }

    @MainActor
    func testBucketUsesTheOrderedPrimaryCopyAndRetainsDistinctAccountIDs() async {
        let movie = MediaItem(id: "shared", name: "A Film", type: "Movie", providerIDs: ["Tmdb": "1"], sortName: "Álfa")
        let alias = MediaItem(id: "copy", name: "Zorro Alias", type: "Movie", providerIDs: ["Tmdb": "1"], sortName: "Zorro")
        let other = MediaItem(id: "shared", name: "A Later Film", type: "Movie", providerIDs: ["Tmdb": "2"], sortName: "Žebra")
        let alpha = session("alpha")
        let beta = session("beta")
        var cards = FederatedLibrary.CardIndex()
        cards.insert(.init(session: alpha, item: movie))
        cards.insert(.init(session: beta, item: alias))
        cards.insert(.init(session: beta, item: other))

        let target = await LibraryAlphabet.findTarget("Z", rows: { cards.cards }, item: { $0.primary.item },
            loadNextPage: { false }, isCurrent: { true })
        XCTAssertEqual(cards.cards.first?.copies.count, 2)
        XCTAssertEqual(cards.cards.count, 2)
        XCTAssertEqual(target?.id, FederatedSearch.Hit(session: beta, item: other).id)
        XCTAssertNotEqual(target?.id, cards.cards.first?.id)
    }

    @MainActor
    func testLaterCopyCanRevealAnEarlierMergedCardInTheCurrentSearch() async {
        let alpha = session("alpha")
        let beta = session("beta")
        let target = MediaItem(id: "target", name: "A Film", type: "Movie", providerIDs: ["Tmdb": "1"], sortName: "Žebra")
        var cards = FederatedLibrary.CardIndex()
        cards.insert(.init(session: alpha, item: target))
        cards.insert(.init(session: beta, item: .init(id: "later", name: "Lookup", type: "Movie")))

        var pageCount = 0
        let found = await LibraryAlphabet.findTarget("Z", rows: { cards.cards.filter { $0.matches("Lookup") } },
            item: { $0.primary.item }, loadNextPage: {
                guard pageCount == 0 else { return false }
                pageCount += 1
                cards.insert(.init(session: beta, item: .init(id: "copy", name: "Lookup Alias", type: "Movie",
                                                              providerIDs: ["Tmdb": "1"])))
                return true
            }, isCurrent: { true })
        XCTAssertEqual(found?.id, FederatedSearch.Hit(session: alpha, item: target).id)
        XCTAssertEqual(pageCount, 1)
    }

    @MainActor
    func testPendingJumpCannotSelectAStaleCardAfterContextChanges() async {
        let alpha = session("alpha")
        let beta = session("beta")
        let initial = query(alpha, beta)
        let changes = [
            query(alpha, beta, authorized: false),
            query(alpha, session("new-beta")),
            query(alpha, beta, search: "Fresh"),
            query(alpha, beta, filters: .init(legacy: .favorite)),
            query(alpha, beta, sort: .released),
        ]
        let stale = FederatedLibrary.Card(.init(session: alpha, item: .init(id: "old", name: "Zulu", type: "Movie")))
        for change in changes {
            var ready: [FederatedLibrary.Card] = []
            var current = initial
            let result = await LibraryAlphabet.findTarget("Z", rows: { ready }, item: { $0.primary.item },
                loadNextPage: {
                    current = change
                    await Task.yield()
                    ready = [stale]
                    return true
                }, isCurrent: { current == initial })
            XCTAssertNil(result)
        }
    }

    private func query(_ alpha: ServerSession, _ beta: ServerSession, authorized: Bool = true, search: String = "",
                       filters: LibraryBrowseFilters = .init(), sort: LibrarySort = .title) -> FederatedLibraryBrowseView.Query {
        .init(allowed: authorized, options: .init(group: group(alpha, beta), filters: filters, sort: sort, retryRequest: 0),
              search: search, pageRequest: 0)
    }

    private func group(_ alpha: ServerSession, _ beta: ServerSession) -> FederatedLibrary.Group {
        .init(kind: .movies, members: [.init(session: alpha, libraryID: "movies"), .init(session: beta, libraryID: "movies")])
    }

    private func session(_ name: String) -> ServerSession {
        .init(baseURL: URL(string: "https://\(name).example.com/media")!, serverName: name, kind: .jellyfin,
              userID: "viewer", userName: "Viewer", token: name, deviceID: "device")
    }
}
