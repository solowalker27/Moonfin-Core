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

    func testClearingEveryFilterPreservesFolderViewSortAndOtherSavedChoices() throws {
        let selected = LibraryBrowsingPreferences.Scope(accountID: "viewer", libraryID: "movies", genreID: nil)
        let otherLibrary = LibraryBrowsingPreferences.Scope(accountID: "viewer", libraryID: "other", genreID: nil)
        let otherViewer = LibraryBrowsingPreferences.Scope(accountID: "other", libraryID: "movies", genreID: nil)
        let active = LibraryBrowseFilters(playedStatus: .played, favoritesOnly: true, years: [2025],
            contentRatings: ["PG"], audioLanguages: ["eng"], subtitleLanguages: ["jpn"], tags: ["imax"],
            genres: ["Drama"], videoQuality: [.hd], videoFeatures: [.subtitles], videoSources: [.bluRay],
            seriesStatus: .continuing, myRating: .like)
        let choices = LibraryBrowsingPreferences.Options(sort: .released, filters: active, layout: .list,
            showsAlphabet: true, folderView: true, folderOrder: .selectedSort)
        var preferences = LibraryBrowsingPreferences()
        for scope in [selected, otherLibrary, otherViewer] { preferences.save(choices, scope: scope) }
        var cleared = preferences.options(scope: selected, initialFilter: .all)
        cleared.filter = .all
        preferences.save(cleared, scope: selected)
        let reopened = LibraryBrowsingPreferences(data: preferences.data)
        let saved = reopened.options(scope: selected, initialFilter: .all)
        XCTAssertEqual(saved.filters, LibraryBrowseFilters())
        XCTAssertEqual(saved.sort, choices.sort)
        XCTAssertEqual(saved.layout, choices.layout)
        XCTAssertEqual(saved.showsAlphabet, choices.showsAlphabet)
        XCTAssertEqual(saved.folderView, choices.folderView)
        XCTAssertEqual(saved.folderOrder, choices.folderOrder)
        XCTAssertEqual(reopened.options(scope: otherLibrary, initialFilter: .all), choices)
        XCTAssertEqual(reopened.options(scope: otherViewer, initialFilter: .all), choices)

        let server = media(.jellyfin)
        let library = JellyfinFolderBrowse.LibraryMode(kind: .movies, options: saved)
        let request = try JellyfinFolderBrowse(server: server).request(folderID: "movies", group: .media(offset: 0),
            library: .init(mode: library, sort: saved.sort, filters: saved.filters))
        let query = try parameters(request)
        XCTAssertEqual(query, ["ParentId": "movies", "Recursive": "false", "SortBy": "PremiereDate,SortName",
                               "SortOrder": "Descending", "Fields": "Overview,Genres,SortName", "CollapseBoxSetItems": "false",
                               "EnableTotalRecordCount": "true", "StartIndex": "0", "Limit": "60"])
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"demo-token\"") == true)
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
