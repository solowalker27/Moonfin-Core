import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class LibraryLastPlayedTests: XCTestCase {
    func testProviderRequestsRetainLastPlayedAndTitleKeysInTheSelectedDirection() throws {
        for sort in [LibrarySort.lastPlayed, .lastPlayedDescending] {
            for kind in [ServerKind.jellyfin, .emby, .plex] {
                let server = MediaServer(session: session("viewer", kind: kind))
                let parent = kind == .plex ? "plex-section:9" : "movies"
                let request = try server.request(for: .items(parentID: parent, startIndex: 60, sort: sort, filter: .favorite))
                let drilldown = try GenreBrowser(server: server).itemRequest(
                    parentID: parent, genre: .init(id: "52", name: "Drama", count: nil), scope: .movies,
                    offset: 60, sort: sort, filter: .favorite)
                for request in [request, drilldown] {
                    let query = try parameters(request)
                    if kind == .plex {
                        XCTAssertEqual(query["sort"], sort == .lastPlayed ? "lastViewedAt,titleSort" : "lastViewedAt:desc,titleSort:desc")
                        XCTAssertEqual(query["X-Plex-Container-Start"], "60")
                        XCTAssertEqual(query["userRating"], "10")
                    } else {
                        XCTAssertEqual(query["SortBy"], "DatePlayed,SortName")
                        XCTAssertEqual(query["SortOrder"], sort == .lastPlayed ? "Ascending" : "Descending")
                        XCTAssertEqual(query["StartIndex"], "60")
                        XCTAssertTrue(query["Fields"]?.split(separator: ",").contains("UserData") == true)
                        XCTAssertTrue(query["Fields"]?.split(separator: ",").contains("SortName") == true)
                    }
                }
            }
        }
    }

    func testPlexDecodesProviderPlaybackTimeForMergedSorting() throws {
        let bytes = Data(#"{"MediaContainer":{"totalSize":1,"Metadata":[{"ratingKey":"42","title":"Playback","titleSort":"Playback","type":"movie","lastViewedAt":1767225600}]}}"#.utf8)
        let page = try PlexCatalog.decodePage(bytes, endpoint: .items(parentID: "plex-section:9", startIndex: 0,
                                                                     sort: .lastPlayedDescending, filter: .all))
        XCTAssertEqual(page.items.first?.userData?.lastPlayed, Date(timeIntervalSince1970: 1767225600))
        XCTAssertEqual(page.items.first?.sortName, "Playback")
    }

    func testMergedLastPlayedKeepsProviderOffsetsAndSameDirectionTitleTies() async throws {
        let a = session("alpha", kind: .jellyfin)
        let b = session("beta", kind: .emby)
        let group = FederatedLibrary.Group(kind: .movies, members: [
            .init(session: a, libraryID: "alpha"), .init(session: b, libraryID: "beta"),
        ])
        let newest = title("a-latest", sortName: "Earlier in alphabet", date: "2026-12-05T00:00:00Z")
        let alphaTie = title("a-tie", sortName: "Été", date: "2026-12-04T01:30:00+01:30")
        let betaTie = title("b-tie", sortName: "Élan", date: "2026-12-04T00:00:00.000Z")
        let exactTie = title("b-exact", sortName: "ETE", date: "2026-12-04T00:00:00Z")
        let older = title("b-earlier", sortName: "Later in alphabet", date: "2026-12-01T00:00:00Z")
        let alphaNever = title("a-never", sortName: "Alpha", date: "0001-01-01T00:00:00Z")
        let betaNever = title("b-never", sortName: "Beta", date: nil)
        let descending = ["alpha": [newest, alphaTie, alphaNever], "beta": [exactTie, betaTie, older, betaNever]]
        let ascending = ["alpha": [alphaNever, alphaTie, newest], "beta": [betaNever, older, betaTie, exactTie]]

        for sort in [LibrarySort.lastPlayedDescending, .lastPlayed] {
            let rows = sort == .lastPlayedDescending ? descending : ascending
            let access = AccessLog()
            var pager = FederatedLibrary.Pager(group: group, sort: sort, filter: .all, pageSize: 2) { member, offset, _, _ in
                await access.record(library: member.libraryID, offset: offset)
                let values = rows[member.libraryID] ?? []
                return MediaPage(items: Array(values.dropFirst(offset).prefix(2)), total: values.count)
            }
            let first = try await pager.next(limit: 2)
            XCTAssertEqual(first.cards.count, 2)
            XCTAssertTrue(first.hasMore)
            let onlyFirstPages = await access.offsets
            XCTAssertEqual(onlyFirstPages, ["alpha": [0], "beta": [0]])

            _ = try await pager.next(limit: 2)
            let all = try await pager.next(limit: 10)
            let actual = all.cards.map(\.primary.item.id)
            if sort == .lastPlayedDescending {
                XCTAssertEqual(actual, ["a-latest", "a-tie", "b-exact", "b-tie", "b-earlier", "b-never", "a-never"])
            } else {
                XCTAssertEqual(actual, ["a-never", "b-never", "b-earlier", "b-tie", "a-tie", "b-exact", "a-latest"])
            }
            XCTAssertFalse(all.hasMore)
            let offsets = await access.offsets
            XCTAssertEqual(offsets, ["alpha": [0, 2], "beta": [0, 2]])
        }
    }

    func testLastPlayedPreferencePersistsByProfileAndKeepsExistingSiloChoices() throws {
        let main = LibraryBrowsingPreferences.Scope(accountID: "one", libraryID: "moonfin-merged-movies", genreID: nil)
        let other = LibraryBrowsingPreferences.Scope(accountID: "two", libraryID: "moonfin-merged-movies", genreID: nil)
        var preferences = LibraryBrowsingPreferences()
        var options = preferences.options(scope: main, initialFilter: .all)
        options.sort = .lastPlayedDescending
        options.filters.favoritesOnly = true
        preferences.save(options, scope: main)
        let reloaded = LibraryBrowsingPreferences(data: preferences.data)
        XCTAssertEqual(reloaded.options(scope: main, initialFilter: .all), options)
        XCTAssertEqual(reloaded.options(scope: other, initialFilter: .all).sort, .title)
        XCTAssertEqual(SiloLibraryBrowseOptions.availableSorts, [.title, .newest, .released, .rating])
        XCTAssertEqual(SiloLibraryBrowseOptions(sort: .lastPlayed).sort, .title)
        XCTAssertEqual(SiloLibraryBrowseOptions(sort: .lastPlayedDescending).catalogSort, "title")
    }

    private func session(_ name: String, kind: ServerKind) -> ServerSession {
        .init(baseURL: URL(string: "https://\(name).example.test")!, serverName: name, kind: kind,
              userID: "viewer", userName: "Viewer", token: "fixture-token", deviceID: "phone")
    }

    private func title(_ id: String, sortName: String, date: String?) -> MediaItem {
        .init(id: id, name: id, type: "Movie", userData: .init(lastPlayedDate: date), sortName: sortName)
    }

    private func parameters(_ request: URLRequest) throws -> [String: String] {
        let url = try XCTUnwrap(request.url)
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        return Dictionary(uniqueKeysWithValues: items.compactMap { item in item.value.map { (item.name, $0) } })
    }

    private actor AccessLog {
        private(set) var offsets: [String: [Int]] = [:]
        func record(library: String, offset: Int) { offsets[library, default: []].append(offset) }
    }
}
