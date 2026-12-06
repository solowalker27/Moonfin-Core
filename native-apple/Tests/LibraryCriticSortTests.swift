import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class LibraryCriticSortTests: XCTestCase {
    func testAuthenticatedJellyfinAndEmbyRequestsKeepPagingFiltersAndTitleTiebreak() throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let server = MediaServer(session: session("viewer", kind: kind))
            let filters = LibraryBrowseFilters(playedStatus: .unplayed, favoritesOnly: true, years: [2024])
            for sort in [LibrarySort.criticRating, .criticRatingDescending] {
                let request = try server.request(for: .items(parentID: "movies", startIndex: 60, sort: sort,
                                                             filter: .all, browseFilters: filters))
                let drilldown = try GenreBrowser(server: server).itemRequest(
                    parentID: "movies", genre: .init(id: "52", name: "Drama", count: nil), scope: .movies,
                    offset: 60, sort: sort, filter: .all, browseFilters: filters)
                for request in [request, drilldown] {
                    let query = try parameters(request)
                    XCTAssertEqual(query["SortBy"], "CriticRating,SortName")
                    XCTAssertEqual(query["SortOrder"], sort == .criticRating ? "Ascending" : "Descending")
                    XCTAssertEqual(query["StartIndex"], "60")
                    XCTAssertEqual(query["IsFavorite"], "true")
                    XCTAssertEqual(query["Filters"], "IsUnplayed")
                    XCTAssertEqual(query["Years"], "2024")
                    XCTAssertTrue(query["Fields"]?.split(separator: ",").contains("SortName") == true)
                    XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("fixture-token") == true)
                }
            }
        }
    }

    func testAvailabilityOmitsPlexAndMusicWithoutChangingCommunityRating() throws {
        XCTAssertTrue(LibrarySort.supportsCriticRating(for: [.jellyfin, .emby]))
        XCTAssertFalse(LibrarySort.supportsCriticRating(for: []))
        XCTAssertFalse(LibrarySort.supportsCriticRating(for: [.jellyfin, .plex]))
        XCTAssertFalse(LibrarySort.supportsCriticRating(for: [.emby], genreScope: .songs))
        XCTAssertFalse(LibrarySort.supportsCriticRating(for: [.emby], collectionType: "Music"))

        let plex = MediaServer(session: session("plex", kind: .plex))
        XCTAssertThrowsError(try plex.request(for: .items(parentID: "plex-section:9", startIndex: 0,
                                                         sort: .criticRating, filter: .all)))
        let request = try plex.request(for: .items(parentID: "plex-section:9", startIndex: 0,
                                                   sort: .rating, filter: .all))
        XCTAssertEqual(try parameters(request)["sort"], "audienceRating:desc")
    }

    func testMergedPagingDistinguishesUnratedFromZeroAndFoldsAccentTiesInBothDirections() async throws {
        let group = FederatedLibrary.Group(kind: .movies, members: [
            .init(session: session("alpha", kind: .jellyfin), libraryID: "alpha"),
            .init(session: session("beta", kind: .emby), libraryID: "beta"),
        ])
        let alpha = try JSONDecoder().decode([MediaItem].self, from: Data(#"""
          [{"Id":"a-high","Name":"First Alphabetically","Type":"Movie","CriticRating":100},
           {"Id":"a-tie","Name":"Alpha Card","SortName":"Été","Type":"Movie","CriticRating":"77"},
           {"Id":"a-unrated","Name":"Alpha","Type":"Movie"}]
          """#.utf8))
        let beta = try JSONDecoder().decode([MediaItem].self, from: Data(#"""
          [{"Id":"b-tie","Name":"Beta Card","SortName":"Élan","Type":"Movie","CriticRating":77},
           {"Id":"b-zero","Name":"Zero","Type":"Movie","CriticRating":0},
           {"Id":"b-unrated","Name":"Beta","Type":"Movie","CriticRating":"NaN"}]
          """#.utf8))
        let sources = ["alpha": alpha, "beta": beta]

        for sort in [LibrarySort.criticRating, .criticRatingDescending] {
            let access = AccessLog()
            var pager = FederatedLibrary.Pager(group: group, sort: sort, filter: .all, pageSize: 2) { member, offset, effectiveSort, _ in
                await access.record(library: member.libraryID, offset: offset, sort: effectiveSort)
                let items = sources[member.libraryID] ?? []
                let sorted = effectiveSort == .criticRating ? Array(items.reversed()) : items
                return MediaPage(items: Array(sorted.dropFirst(offset).prefix(2)), total: sorted.count)
            }
            let first = try await pager.next(limit: 2)
            XCTAssertTrue(first.hasMore)
            XCTAssertEqual(first.cards.count, 2)
            let initial = await access.offsets
            XCTAssertEqual(initial, ["alpha": [0], "beta": [0]])
            let final = try await pager.next(limit: 10)
            let ids = final.cards.map(\.primary.item.id)
            XCTAssertEqual(ids, sort == .criticRating
                ? ["a-unrated", "b-unrated", "b-zero", "b-tie", "a-tie", "a-high"]
                : ["a-high", "a-tie", "b-tie", "b-zero", "b-unrated", "a-unrated"])
            XCTAssertFalse(final.hasMore)
            let offsets = await access.offsets
            let sorts = await access.sorts
            XCTAssertEqual(offsets, ["alpha": [0, 2], "beta": [0, 2]])
            XCTAssertEqual(sorts, [sort])
        }
    }

    func testMergedPlexMembershipUsesTitleWithoutOverwritingProfilePreference() async throws {
        let scope = LibraryBrowsingPreferences.Scope(accountID: "alpha", libraryID: "moonfin-merged-movies", genreID: nil)
        var preferences = LibraryBrowsingPreferences()
        var options = preferences.options(scope: scope, initialFilter: .all)
        options.sort = .criticRatingDescending
        options.filters.favoritesOnly = true
        preferences.save(options, scope: scope)
        let reopened = LibraryBrowsingPreferences(data: preferences.data)
        XCTAssertEqual(reopened.options(scope: scope, initialFilter: .all), options)

        let group = FederatedLibrary.Group(kind: .movies, members: [
            .init(session: session("alpha", kind: .jellyfin), libraryID: "alpha"),
            .init(session: session("beta", kind: .plex), libraryID: "beta"),
        ])
        let access = AccessLog()
        var pager = FederatedLibrary.Pager(group: group, sort: options.sort, filter: .all) { member, offset, sort, _ in
            await access.record(library: member.libraryID, offset: offset, sort: sort)
            return MediaPage(items: [], total: 0)
        }
        _ = try await pager.next(limit: 2)
        let sorts = await access.sorts
        XCTAssertEqual(sorts, [.title])
        XCTAssertEqual(reopened.options(scope: scope, initialFilter: .all).sort, .criticRatingDescending)
    }

    private func session(_ name: String, kind: ServerKind) -> ServerSession {
        .init(baseURL: URL(string: "https://\(name).example.test")!, serverName: name, kind: kind,
              userID: "viewer", userName: "Viewer", token: "fixture-token", deviceID: "phone")
    }

    private func parameters(_ request: URLRequest) throws -> [String: String] {
        let url = try XCTUnwrap(request.url)
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        return Dictionary(uniqueKeysWithValues: items.compactMap { item in item.value.map { (item.name, $0) } })
    }

    private actor AccessLog {
        private(set) var offsets: [String: [Int]] = [:]
        private(set) var sorts = Set<LibrarySort>()

        func record(library: String, offset: Int, sort: LibrarySort) {
            offsets[library, default: []].append(offset)
            sorts.insert(sort)
        }
    }
}
