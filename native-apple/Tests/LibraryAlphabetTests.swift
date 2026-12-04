import Foundation
import XCTest
@testable import MoonfinNative

final class LibraryAlphabetTests: XCTestCase {
    func testBucketsFollowServerSortNamesAndFoldAccents() throws {
        let titles = try items("""
        [
          {"Id":"1","Name":"The Alien","SortName":"  Álien","Type":"Movie"},
          {"Id":"2","Name":"Café","Type":"Movie"},
          {"Id":"3","Name":"America","SortName":"Žebra","Type":"Movie"},
          {"Id":"4","Name":"Łódź","Type":"Movie"},
          {"Id":"5","Name":"Æon","Type":"Movie"},
          {"Id":"6","Name":"42nd Street","Type":"Movie"},
          {"Id":"7","Name":"!Hello","Type":"Movie"},
          {"Id":"8","Name":"東京物語","Type":"Movie"},
          {"Id":"9","Name":"Unsuitable Fallback","SortName":" ","Type":"Movie"}
        ]
        """)
        XCTAssertEqual(titles.map(LibraryAlphabet.bucket), ["A", "C", "Z", "L", "A", "#", "#", "#", nil])
    }

    func testAlphabetAppliesToTitleSortAndExcludesFlatSongLists() {
        XCTAssertTrue(LibraryAlphabet.applies(sort: .title, genreScope: .movies))
        XCTAssertTrue(LibraryAlphabet.applies(sort: .title, genreScope: .albums))
        XCTAssertFalse(LibraryAlphabet.applies(sort: .title, genreScope: .songs))
        for sort in [LibrarySort.newest, .released, .rating] {
            XCTAssertFalse(LibraryAlphabet.applies(sort: sort, genreScope: .movies))
        }
    }

    func testShowAlphabetDefaultsOffAndCanBeSavedForOneBrowseScope() {
        let scope = LibraryBrowsingPreferences.Scope(accountID: "owner", libraryID: "movies", genreID: nil)
        let otherScope = LibraryBrowsingPreferences.Scope(accountID: "other", libraryID: "movies", genreID: nil)
        var preferences = LibraryBrowsingPreferences()
        var options = preferences.options(scope: scope, initialFilter: .all)
        XCTAssertFalse(options.showsAlphabet)
        options.showsAlphabet = true
        preferences.save(options, scope: scope)
        let restored = LibraryBrowsingPreferences(data: preferences.data)
        XCTAssertTrue(restored.options(scope: scope, initialFilter: .all).showsAlphabet)
        XCTAssertFalse(restored.options(scope: otherScope, initialFilter: .all).showsAlphabet)
    }

    @MainActor
    func testJumpLoadsPagesUntilFirstMatchingVisibleItemAndAllDoesNotPage() async throws {
        var visible = try items(#"[{"Id":"1","Name":"Alfa","Type":"Movie"}]"#)
        let next = try items(#"[{"Id":"2","Name":"A Film","SortName":"Žebra","Type":"Movie"},{"Id":"3","Name":"Za","Type":"Movie"}]"#)
        var calls = 0
        let first = await LibraryAlphabet.find("ALL", items: { visible }, loadNextPage: {
            XCTFail("Jumping to the beginning should never page.")
            return false
        }, isCurrent: { true })
        XCTAssertEqual(first, "1")
        let match = await LibraryAlphabet.find("Z", items: { visible }, loadNextPage: {
            calls += 1
            visible.append(contentsOf: next)
            return true
        }, isCurrent: { true })
        XCTAssertEqual(match, "2")
        XCTAssertEqual(calls, 1)
        let missing = await LibraryAlphabet.find("#", items: { visible }, loadNextPage: {
            calls += 1
            return false
        }, isCurrent: { true })
        XCTAssertNil(missing)
        XCTAssertEqual(calls, 2)
    }

    @MainActor
    func testDelayedJumpCannotRevealAnItemAfterSortFilterOrSourceChanges() async throws {
        let source = session("first")
        let initial = query(session: source)
        let changes = [query(sort: .rating, session: source),
                       query(filters: .init(legacy: .favorite), session: source),
                       query(session: session("renewed")),
                       query(session: source, libraryID: "shows")]
        let arrived = try items(#"[{"Id":"stale","Name":"Zulu","Type":"Movie"}]"#)
        for change in changes {
            var current = initial
            var visible: [MediaItem] = []
            let match = await LibraryAlphabet.find("Z", items: { visible }, loadNextPage: {
                current = change
                visible = arrived
                return true
            }, isCurrent: { current == initial })
            XCTAssertNil(match)
        }
    }

    func testTitleSortedBrowseRequestsServerSortNameWithTheSameAccountAndFilters() throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let server = MediaServer(session: session("profile-token", kind: kind))
            let filters = LibraryBrowseFilters(legacy: .favorite)
            let requests = try [
                server.request(for: .items(parentID: "movies", startIndex: 60, sort: .title, filter: .all, browseFilters: filters)),
                GenreBrowser(server: server).itemRequest(parentID: "movies",
                    genre: .init(id: "drama", name: "Drama", count: nil), scope: .movies,
                    offset: 60, sort: .title, filter: .all, browseFilters: filters),
                StudioBrowser(server: server).itemsRequest(studio: "Studio", offset: 60, sort: .title, filters: filters)
            ]
            for request in requests {
                let components = try XCTUnwrap(URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false))
                let parameters = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
                XCTAssertEqual(parameters["SortBy"], "SortName")
                XCTAssertEqual(parameters["SortOrder"], "Ascending")
                XCTAssertEqual(parameters["StartIndex"], "60")
                XCTAssertTrue(parameters["Fields"]?.split(separator: ",").contains("SortName") ?? false)
                XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("profile-token") ?? false)
                XCTAssertTrue(request.url?.path.hasPrefix("/media/") ?? false)
                XCTAssertTrue(parameters["Filters"]?.contains("IsFavorite") == true || parameters["IsFavorite"] == "true")
            }
        }
    }

    private func query(sort: LibrarySort = .title, filters: LibraryBrowseFilters = .init(legacy: .all),
                       session: ServerSession, libraryID: String = "movies") -> LibraryItemsView.Query {
        .init(sort: sort, filters: filters, session: session, libraryID: libraryID)
    }

    private func session(_ token: String, kind: ServerKind = .jellyfin) -> ServerSession {
        .init(baseURL: URL(string: "https://fixture.local/media")!, serverName: "Fixture", kind: kind,
              userID: "owner", userName: "Fixture", token: token, deviceID: "device")
    }

    private func items(_ json: String) throws -> [MediaItem] {
        try JSONDecoder().decode([MediaItem].self, from: Data(json.utf8))
    }
}
