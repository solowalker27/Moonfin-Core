import Foundation
import XCTest
@testable import MoonfinNative

final class LibraryCombinedFiltersTests: XCTestCase {
    func testFavoriteAndInProgressUseIndependentAuthenticatedParametersAcrossProviders() throws {
        let filters = LibraryBrowseFilters(playedStatus: .inProgress, favoritesOnly: true)
        for kind in [ServerKind.jellyfin, .emby] {
            let server = media(kind)
            let request = try server.request(for: .items(parentID: "movies", startIndex: 60, sort: .newest,
                                                         filter: .all, browseFilters: filters))
            XCTAssertEqual(request.url?.path, "/\(kind.rawValue)/Users/viewer/Items")
            let query = try parameters(request)
            XCTAssertEqual(query["ParentId"], "movies")
            XCTAssertEqual(query["Filters"], "IsResumable")
            XCTAssertEqual(query["IsFavorite"], "true")
            XCTAssertEqual(query["SortBy"], "DateCreated")
            XCTAssertEqual(query["StartIndex"], "60")
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"demo-token\"") == true)
        }

        let plex = media(.plex)
        let request = try plex.request(for: .items(parentID: "plex-section:8", startIndex: 60, sort: .newest,
                                                   filter: .all, browseFilters: filters))
        XCTAssertEqual(request.url?.path, "/plex/library/sections/8/all")
        let query = try parameters(request)
        XCTAssertEqual(query["inProgress"], "1")
        XCTAssertEqual(query["userRating"], "10")
        XCTAssertNil(query["unwatched"])
        XCTAssertNil(query["Filters"])
        XCTAssertEqual(query["sort"], "addedAt:desc")
        XCTAssertEqual(query["X-Plex-Container-Start"], "60")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "demo-token")
    }

    func testGenreKeepsItsIDWhileCombiningPlayedStatusAndFavorites() throws {
        let genre = GenreCategory(id: "adventure", name: "Adventure", count: nil)
        let filters = LibraryBrowseFilters(playedStatus: .unplayed, favoritesOnly: true)
        let server = media(.emby)
        let request = try GenreBrowser(server: server).itemRequest(parentID: nil, genre: genre, scope: .moviesAndShows,
                                                                  offset: 15, sort: .title, filter: .all, browseFilters: filters)
        let query = try parameters(request)
        XCTAssertEqual(query["GenreIds"], "adventure")
        XCTAssertEqual(query["IncludeItemTypes"], "Movie,Series")
        XCTAssertEqual(query["Filters"], "IsUnplayed")
        XCTAssertEqual(query["IsFavorite"], "true")
        XCTAssertEqual(query["StartIndex"], "15")

        let legacy = try GenreBrowser(server: server).itemRequest(parentID: nil, genre: genre, scope: .moviesAndShows,
                                                                 offset: 15, sort: .title, filter: .favorite)
        XCTAssertEqual(try parameters(legacy)["Filters"], "IsFavorite")
    }

    func testLegacyPreferencesMigrateAndCombinedFiltersRemainScoped() throws {
        let movies = LibraryBrowsingPreferences.Scope(accountID: "one", libraryID: "movies", genreID: nil)
        let other = LibraryBrowsingPreferences.Scope(accountID: "two", libraryID: "movies", genreID: nil)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let key = try encoder.encode(movies).base64EncodedString()
        let legacy = try JSONSerialization.data(withJSONObject: [key: ["sort": "DateCreated", "filter": "IsFavorite", "layout": "List"]])
        var prefs = LibraryBrowsingPreferences(data: legacy)
        var choices = prefs.options(scope: movies, initialFilter: .all)
        XCTAssertEqual(choices.filters, .init(playedStatus: .all, favoritesOnly: true))
        XCTAssertEqual(choices.sort, .newest)
        XCTAssertEqual(choices.layout, .list)
        choices.filters.playedStatus = .inProgress
        prefs.save(choices, scope: movies)
        let restored = LibraryBrowsingPreferences(data: prefs.data)
        XCTAssertEqual(restored.options(scope: movies, initialFilter: .all).filters, choices.filters)
        XCTAssertEqual(restored.options(scope: other, initialFilter: .all).filters, .init())
        XCTAssertEqual(restored.options(scope: other, initialFilter: .favorite).filters, .init(favoritesOnly: true))
    }

    private func media(_ kind: ServerKind) -> MediaServer {
        MediaServer(session: .init(baseURL: URL(string: "https://media.example.test/\(kind.rawValue)")!,
                                   serverName: kind.name, kind: kind, userID: "viewer", userName: "Viewer",
                                   token: "demo-token", deviceID: "phone"))
    }

    private func parameters(_ request: URLRequest) throws -> [String: String] {
        let url = try XCTUnwrap(request.url)
        let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        return Dictionary(uniqueKeysWithValues: query.compactMap { name in name.value.map { (name.name, $0) } })
    }
}
