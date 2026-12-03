import Foundation
import XCTest
@testable import MoonfinNative

final class AllGenresTests: XCTestCase {
    // Flutter's All Genres only offers genres that lead to movies or shows.
    func testActiveJellyfinAndEmbyUseAnUnscopedMovieAndShowGenreQuery() throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let browser = GenreBrowser(server: server(kind))
            let genres = try browser.genreRequest(parentID: nil, scope: .moviesAndShows)
            XCTAssertEqual(genres.url?.path, "/media/Genres")
            let query = try parameters(genres)
            XCTAssertNil(query["ParentId"])
            XCTAssertEqual(query["IncludeItemTypes"], "Movie,Series")
            let genre = GenreCategory(id: "id", name: "Drama", count: 2)
            let listing = try browser.itemRequest(parentID: nil, genre: genre, scope: .moviesAndShows,
                                                  offset: 60, sort: .rating, filter: .unplayed)
            let items = try parameters(listing)
            XCTAssertNil(items["ParentId"])
            XCTAssertEqual(items["GenreIds"], "id")
            XCTAssertEqual(items["StartIndex"], "60")
            XCTAssertEqual(items["Filters"], "IsUnplayed")
        }
    }

    func testGlobalPlexBrowseUsesTheGenreNameInsteadOfASectionSpecificID() throws {
        let browser = GenreBrowser(server: server(.plex))
        let genre = GenreCategory(id: "normalized-sci-fi", name: "Sci-Fi", count: nil)
        let listing = try browser.itemRequest(parentID: nil, genre: genre, scope: .moviesAndShows,
                                              offset: 120, sort: .title, filter: .favorite)
        let query = try parameters(listing)
        XCTAssertEqual(listing.url?.path, "/media/library/all")
        XCTAssertEqual(query["genre"], "Sci-Fi")
        XCTAssertEqual(query["type"], "1,2")
        XCTAssertEqual(query["X-Plex-Container-Start"], "120")
        XCTAssertEqual(query["userRating"], "10")
    }

    func testCombinedCountsExcludeNonVideoAndLeaveUnknownCountsOpen() throws {
        let data = Data(#"{"Items":[{"Id":"drama","Name":"Drama","MovieCount":2,"SeriesCount":3},{"Id":"music","Name":"Music","MovieCount":0,"SeriesCount":0},{"Id":"mystery","Name":"Mystery"}]}"#.utf8)
        let genres = try GenreBrowser.decodeGenres(data, kind: .jellyfin, scope: .moviesAndShows)
        XCTAssertEqual(genres, [
            GenreCategory(id: "drama", name: "Drama", count: 5),
            GenreCategory(id: "mystery", name: "Mystery", count: nil)
        ])
    }

    func testPlexCategoriesMergeEquivalentNamesAcrossLibrarySections() {
        let entries = [
            GenreCategory(id: "1", name: "Drama", count: nil),
            GenreCategory(id: "2", name: "Sci-Fi", count: nil),
            GenreCategory(id: "42", name: "drama", count: nil),
            GenreCategory(id: "43", name: "Documentary", count: nil)
        ]
        let merged = GenreBrowser.mergePlexGenres(entries)
        XCTAssertEqual(merged.map(\.name), ["Documentary", "Drama", "Sci-Fi"])
        XCTAssertEqual(Set(merged.map(\.id)).count, 3)
    }

    private func server(_ kind: ServerKind) -> MediaServer {
        MediaServer(session: ServerSession(baseURL: URL(string: "https://example.test/media")!, serverName: "Home",
                                           kind: kind, userID: "viewer", userName: "Viewer", token: "local", deviceID: "phone"))
    }

    private func parameters(_ request: URLRequest) throws -> [String: String] {
        let url = try XCTUnwrap(request.url)
        let entries = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: entries.compactMap { item in item.value.map { (item.name, $0) } })
    }
}
