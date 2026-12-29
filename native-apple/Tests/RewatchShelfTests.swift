import Foundation
import XCTest
@testable import MoonfinNative

final class RewatchShelfTests: XCTestCase {
    // Flutter's Rewatch shelf only resolves a series when every real episode is watched.
    func testACompletedSeriesOpensItsFirstRealEpisode() throws {
        let first = episode("first", season: 1, number: 1, played: true)
        let later = episode("later", season: 2, number: 1, played: true)
        let incomplete = episode("unseen", season: 1, number: 2, played: false)
        var missing = episode("missing", season: 1, number: 0, played: false)
        missing.isVirtualItem = true
        XCTAssertNil(RewatchSelection.firstEpisode(in: [later, incomplete, first]))
        XCTAssertEqual(RewatchSelection.firstEpisode(in: [later, missing, first])?.id, "first")
        XCTAssertNil(RewatchSelection.firstEpisode(in: [missing]))
    }

    func testACompletedCollectionUsesItsLatestWatchedMember() throws {
        var first = MediaItem(id: "first", name: "First", type: "Movie")
        first.userData = .init(played: true, lastPlayedDate: "2026-01-02T03:00:00Z")
        var second = MediaItem(id: "second", name: "Second", type: "Movie")
        second.userData = .init(played: true, lastPlayedDate: "2026-01-03T03:00:00.0000000Z")
        let series = MediaItem(id: "show", name: "Show", type: "Series")
        XCTAssertFalse(RewatchSelection.isCompletedCollection([]))
        XCTAssertFalse(RewatchSelection.isCompletedCollection([first, series]))
        XCTAssertTrue(RewatchSelection.isCompletedCollection([first, second]))
        XCTAssertEqual(RewatchSelection.latestWatch(in: [first, second]), second.userData?.lastPlayed)
    }

    func testShelfLimitsAndDeduplicatesTitlesBeforePresentingThem() {
        let items = (1...25).map { index in
            RewatchSelection.Entry(
                item: MediaItem(id: String(index), name: String(index), type: "Movie"),
                date: Date(timeIntervalSince1970: Double(index))
            )
        }
        let entries = items + [items.last!]
        XCTAssertEqual(RewatchSelection.items(entries, sort: .recentlyWatched).map(\.id),
                       (11...25).reversed().map(String.init))
    }

    // LibraryScopeService only fans out when a compatible visible library remains.
    func testRewatchScopedHistoryUsesCompatibleParentsAndPreservesTheOrdinarySweep() throws {
        func library(_ id: String, type: String?) -> MediaItem {
            var item = MediaItem(id: id, name: id, type: "CollectionFolder")
            item.collectionType = type
            return item
        }
        let movie = library("movie", type: "movies")
        let series = library("series", type: "TVShows")
        let untyped = library("untyped", type: nil)
        let unrelated = library("home", type: "homevideos")
        let parents = [movie, series, untyped, unrelated, movie]
        XCTAssertEqual(RewatchSelection.historyParents(in: parents, for: .movies), ["movie", "untyped"])
        XCTAssertEqual(RewatchSelection.historyParents(in: parents, for: .shows), ["series", "untyped"])
        XCTAssertEqual(RewatchSelection.historyParents(in: [series], for: .movies), [nil])
        XCTAssertEqual(RewatchSelection.historyParents(in: [], for: .shows), [nil])

        let server = MediaServer(session: ServerSession(baseURL: URL(string: "https://example.test/server")!,
            serverName: "Home", kind: .jellyfin, userID: "viewer", userName: "Viewer", token: "fixture-token", deviceID: "phone"))
        var options = HomeRecommendationOptions()
        options.scope = .shows
        let scoped = try server.request(for: .recommendationSeeds(options, parentID: "series"))
        let ordinary = try server.request(for: .recommendationSeeds(options))
        func values(_ request: URLRequest) throws -> [String: String] {
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.path, "/server/Users/viewer/Items")
            let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            return Dictionary(uniqueKeysWithValues: items.compactMap { item in item.value.map { (item.name, $0) } })
        }
        var scopedValues = try values(scoped)
        XCTAssertEqual(scopedValues.removeValue(forKey: "ParentId"), "series")
        XCTAssertEqual(scopedValues, try values(ordinary))
        XCTAssertEqual(scopedValues["IncludeItemTypes"], "Episode")
        XCTAssertEqual(scopedValues["Filters"], "IsPlayed")
        XCTAssertEqual(scopedValues["SortBy"], "DatePlayed")
        XCTAssertEqual(scopedValues["Limit"], "30")
    }

    func testRewatchTypesAndOrderingBelongToTheCurrentProfile() {
        var layout = HomeLayout()
        var options = RewatchOptions()
        options.shows = false
        options.collections = false
        options.sort = .shuffle
        layout.setRewatch(options, accountID: "home")
        let saved = HomeLayout(data: layout.data)
        XCTAssertEqual(saved.rewatch(accountID: "home"), options)
        XCTAssertEqual(saved.rewatch(accountID: "other"), RewatchOptions())
    }

    private func episode(_ id: String, season: Int, number: Int, played: Bool) -> MediaItem {
        MediaItem(id: id, name: id, type: "Episode", indexNumber: number, parentIndexNumber: season,
                  userData: .init(played: played))
    }
}
