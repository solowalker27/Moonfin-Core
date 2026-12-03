import Foundation
import XCTest
@testable import MoonfinNative

final class GenreBrowseTests: XCTestCase {
    // test/data/utils/genre_browse_utils_test.dart
    func testCountUsesTheLibraryMediaTypesAndPreservesUnknownCounts() throws {
        let data = Data(#"{"Items":[{"Id":"rock","Name":"Rock","AlbumCount":12,"SongCount":140},{"Id":"unknown","Name":"Folk"},{"Id":"empty","Name":"Empty","AlbumCount":0}]}"#.utf8)
        let page = try GenreBrowser.decodeGenres(data, kind: .jellyfin, scope: .albums)
        XCTAssertEqual(page.map(\.name), ["Rock", "Folk"])
        XCTAssertEqual(page.first?.count, 12)
        XCTAssertNil(page.last?.count)
        XCTAssertEqual(try GenreBrowser.decodeGenres(data, kind: .emby, scope: .songs).first?.count, 140)
    }

    func testGenreScopeKeepsBookAndMusicResultsNarrow() {
        XCTAssertEqual(GenreScope.library("books"), .books)
        XCTAssertEqual(GenreScope.library("music"), .albums)
        XCTAssertEqual(GenreScope.library("tvshows"), .shows)
        XCTAssertNil(GenreScope.library("photos"))
        XCTAssertEqual(GenreScope.books.itemTypes, "Book,AudioBook,Audio")
    }

    func testJellyfinAndEmbyListGenresWithExplicitAccountAndParent() throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let browser = browser(kind)
            let request = try browser.genreRequest(parentID: "library", scope: .shows)
            XCTAssertEqual(request.url?.path, "/prefix/Genres")
            let values = try query(request)
            XCTAssertEqual(values["UserId"], "owner")
            XCTAssertEqual(values["ParentId"], "library")
            XCTAssertEqual(values["Recursive"], "true")
            XCTAssertEqual(values["IncludeItemTypes"], "Series")
        }
    }

    func testGenreNamesWithCommasStayOneFilterAndPagingIsRetained() throws {
        let request = try browser(.emby).itemRequest(
            parentID: "library", genre: GenreCategory(id: "id", name: "Folk, World + Country", count: nil),
            scope: .songs, offset: 60, sort: .newest, filter: .favorite
        )
        XCTAssertEqual(request.url?.path, "/prefix/Users/owner/Items")
        let parameters = try query(request)
        XCTAssertEqual(parameters["GenreIds"], "id")
        XCTAssertEqual(parameters["IncludeItemTypes"], "Audio")
        XCTAssertEqual(parameters["StartIndex"], "60")
        XCTAssertEqual(parameters["Filters"], "IsFavorite")
    }

    // packages/server_plex/lib/src/api/plex_items_api.dart
    func testPlexUsesSectionGenreKeysAndScopesItemRequests() throws {
        let plex = browser(.plex)
        let request = try plex.genreRequest(parentID: "plex-section:2", scope: .movies)
        XCTAssertEqual(request.url?.path, "/prefix/library/sections/2/genre")
        let genres = try GenreBrowser.decodeGenres(
            Data(#"{"MediaContainer":{"Directory":[{"key":"Folk%2C+World","title":"Folk, World"},{"key":93,"title":"Drama"}]}}"#.utf8),
            kind: .plex, scope: .movies
        )
        let request2 = try plex.itemRequest(parentID: "plex-section:2", genre: try XCTUnwrap(genres.first),
            scope: .movies, offset: 30, sort: .title, filter: .unplayed)
        XCTAssertEqual(request2.url?.path, "/prefix/library/sections/2/all")
        let parameters = try query(request2)
        XCTAssertEqual(parameters["type"], "1")
        XCTAssertEqual(parameters["genre"], "Folk%2C+World")
        XCTAssertEqual(parameters["unwatched"], "1")
        XCTAssertEqual(parameters["X-Plex-Container-Start"], "30")
        XCTAssertThrowsError(try plex.genreRequest(parentID: "plex-section:../2", scope: .movies))
    }

    private func browser(_ kind: ServerKind) -> GenreBrowser {
        GenreBrowser(server: MediaServer(session: ServerSession(
            baseURL: URL(string: "https://example.test/prefix")!, serverName: "Test", kind: kind,
            userID: "owner", userName: "Owner", token: "token", deviceID: "test"
        )))
    }

    private func query(_ request: URLRequest) throws -> [String: String] {
        let url = try XCTUnwrap(request.url)
        let values = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: values.compactMap { item in item.value.map { (item.name, $0) } })
    }
}
