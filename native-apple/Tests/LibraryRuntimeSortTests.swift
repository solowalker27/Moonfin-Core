import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class LibraryRuntimeSortTests: XCTestCase {
    func testProviderRequestsUseRuntimeAndTitleKeysInTheSelectedDirection() throws {
        for sort in [LibrarySort.runtime, .runtimeDescending] {
            for kind in [ServerKind.jellyfin, .emby, .plex] {
                let server = MediaServer(session: session("viewer", kind: kind))
                let parent = kind == .plex ? "plex-section:9" : "movies"
                let filters = LibraryBrowseFilters(playedStatus: .unplayed, favoritesOnly: true, years: [2024])
                let request = try server.request(for: .items(parentID: parent, startIndex: 60, sort: sort,
                                                             filter: .all, browseFilters: filters))
                let drilldown = try GenreBrowser(server: server).itemRequest(
                    parentID: parent, genre: .init(id: "52", name: "Drama", count: nil), scope: .movies,
                    offset: 60, sort: sort, filter: .all, browseFilters: filters)
                for request in [request, drilldown] {
                    let query = try parameters(request)
                    if kind == .plex {
                        XCTAssertEqual(query["sort"], sort == .runtime ? "duration,titleSort" : "duration:desc,titleSort:desc")
                        XCTAssertEqual(query["X-Plex-Container-Start"], "60")
                        XCTAssertEqual(query["userRating"], "10")
                        XCTAssertEqual(query["unwatched"], "1")
                        XCTAssertEqual(query["year"], "2024")
                    } else {
                        XCTAssertEqual(query["SortBy"], "Runtime,SortName")
                        XCTAssertEqual(query["SortOrder"], sort == .runtime ? "Ascending" : "Descending")
                        XCTAssertEqual(query["StartIndex"], "60")
                        XCTAssertEqual(query["IsFavorite"], "true")
                        XCTAssertEqual(query["Filters"], "IsUnplayed")
                        XCTAssertEqual(query["Years"], "2024")
                        XCTAssertTrue(query["Fields"]?.split(separator: ",").contains("SortName") == true)
                    }
                }
            }
        }
    }

    func testPlexMillisecondsDecodeAsJellyfinAndEmbyTicksWithoutLosingZeroOrNil() throws {
        let data = Data(#"""
        {"MediaContainer":{"totalSize":3,"Metadata":[
          {"ratingKey":"42","title":"Duration","type":"movie","duration":60000},
          {"ratingKey":"43","title":"Zero duration","type":"movie","duration":0},
          {"ratingKey":"44","title":"Unknown duration","type":"movie"}
        ]}}
        """#.utf8)
        let page = try PlexCatalog.decodePage(data, endpoint: .items(parentID: "plex-section:9", startIndex: 0,
                                                                    sort: .runtime, filter: .all))
        XCTAssertEqual(page.items.map(\.runtimeTicks), [600_000_000, 0, nil])
    }

    func testMergedRuntimePagingHandlesZeroMissingDurationAndFoldedTitleTiesInBothDirections() async throws {
        let group = FederatedLibrary.Group(kind: .movies, members: [
            .init(session: session("alpha", kind: .jellyfin), libraryID: "alpha"),
            .init(session: session("beta", kind: .plex), libraryID: "beta"),
        ])
        let long = title("a-long", sortName: "First Alphabetically", ticks: 900_000_000)
        let alphaTie = title("a-tie", sortName: "Été", ticks: 600_000_000)
        let betaTie = title("b-tie", sortName: "Élan", ticks: 600_000_000)
        let alphaMissing = title("a-missing", sortName: "Alpha", ticks: nil)
        let betaMissing = title("b-missing", sortName: "Beta", ticks: nil)
        let zero = title("b-zero", sortName: "Zero", ticks: 0)
        let sources = ["alpha": [long, alphaTie, alphaMissing], "beta": [betaTie, zero, betaMissing]]

        for sort in [LibrarySort.runtime, .runtimeDescending] {
            let access = AccessLog()
            var pager = FederatedLibrary.Pager(group: group, sort: sort, filter: .all, pageSize: 2) { member, offset, _, _ in
                await access.record(library: member.libraryID, offset: offset)
                let items = sources[member.libraryID] ?? []
                let sorted = sort == .runtime ? Array(items.reversed()) : items
                return MediaPage(items: Array(sorted.dropFirst(offset).prefix(2)), total: sorted.count)
            }
            let first = try await pager.next(limit: 2)
            XCTAssertEqual(first.cards.count, 2)
            XCTAssertTrue(first.hasMore)
            let initial = await access.offsets
            XCTAssertEqual(initial, ["alpha": [0], "beta": [0]])

            let result = try await pager.next(limit: 10)
            let ids = result.cards.map(\.primary.item.id)
            if sort == .runtime {
                XCTAssertEqual(ids, ["a-missing", "b-missing", "b-zero", "b-tie", "a-tie", "a-long"])
            } else {
                XCTAssertEqual(ids, ["a-long", "a-tie", "b-tie", "b-zero", "b-missing", "a-missing"])
            }
            XCTAssertFalse(result.hasMore)
            let offsets = await access.offsets
            XCTAssertEqual(offsets, ["alpha": [0, 2], "beta": [0, 2]])
        }
    }

    func testRuntimeDirectionPersistsByProfileAndKeepsEarlierSortsReadable() {
        let alpha = LibraryBrowsingPreferences.Scope(accountID: "alpha", libraryID: "moonfin-merged-movies", genreID: nil)
        let beta = LibraryBrowsingPreferences.Scope(accountID: "beta", libraryID: "moonfin-merged-movies", genreID: nil)
        var preferences = LibraryBrowsingPreferences()
        var alphaOptions = preferences.options(scope: alpha, initialFilter: .all)
        alphaOptions.sort = .runtimeDescending
        alphaOptions.filters.favoritesOnly = true
        preferences.save(alphaOptions, scope: alpha)
        var betaOptions = preferences.options(scope: beta, initialFilter: .all)
        betaOptions.sort = .lastPlayedDescending
        preferences.save(betaOptions, scope: beta)
        let reloaded = LibraryBrowsingPreferences(data: preferences.data)
        XCTAssertEqual(reloaded.options(scope: alpha, initialFilter: .all), alphaOptions)
        XCTAssertEqual(reloaded.options(scope: beta, initialFilter: .all), betaOptions)
        XCTAssertEqual(SiloLibraryBrowseOptions.availableSorts, [.title, .newest, .released, .rating])
    }

    private func session(_ name: String, kind: ServerKind) -> ServerSession {
        .init(baseURL: URL(string: "https://\(name).example.test")!, serverName: name, kind: kind,
              userID: "viewer", userName: "Viewer", token: "fixture-token", deviceID: "phone")
    }

    private func title(_ id: String, sortName: String, ticks: Int64?) -> MediaItem {
        .init(id: id, name: id, type: "Movie", runtimeTicks: ticks, sortName: sortName)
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
