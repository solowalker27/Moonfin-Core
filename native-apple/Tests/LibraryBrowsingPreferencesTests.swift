import Foundation
import XCTest
@testable import MoonfinNative

final class LibraryBrowsingPreferencesTests: XCTestCase {
    func testSortFilterAndLayoutPersistIndependentlyAcrossLibrariesAndProfiles() {
        var prefs = LibraryBrowsingPreferences()
        let movies = LibraryBrowsingPreferences.Scope(accountID: "owner", libraryID: "movies", genreID: nil)
        let series = LibraryBrowsingPreferences.Scope(accountID: "owner", libraryID: "shows", genreID: nil)
        let guest = LibraryBrowsingPreferences.Scope(accountID: "guest", libraryID: "movies", genreID: nil)
        var editing = prefs.options(scope: movies, initialFilter: .all)
        editing.sort = .newest
        editing.filter = .unplayed
        editing.layout = .list
        prefs.save(editing, scope: movies)
        let restored = LibraryBrowsingPreferences(data: prefs.data)
        XCTAssertEqual(restored.options(scope: movies, initialFilter: .all), editing)
        XCTAssertEqual(restored.options(scope: series, initialFilter: .all).sort, .title)
        XCTAssertEqual(restored.options(scope: guest, initialFilter: .all).layout, .grid)
    }

    func testGenreAndSavedFavoritesDoNotChangeMainLibraryPreferences() {
        var prefs = LibraryBrowsingPreferences()
        let movies = LibraryBrowsingPreferences.Scope(accountID: "owner", libraryID: "movies", genreID: nil)
        let genre = LibraryBrowsingPreferences.Scope(accountID: "owner", libraryID: "movies", genreID: "fav")
        let favorites = LibraryBrowsingPreferences.Scope(accountID: "owner", libraryID: nil, genreID: nil)
        var editing = prefs.options(scope: genre, initialFilter: .all)
        editing.filter = .played
        prefs.save(editing, scope: genre)
        XCTAssertEqual(prefs.options(scope: movies, initialFilter: .all).filter, .all)
        XCTAssertEqual(prefs.options(scope: favorites, initialFilter: .favorite).filter, .favorite)
    }
}
