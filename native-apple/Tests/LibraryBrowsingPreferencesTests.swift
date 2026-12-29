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

    func testMovieGroupingReadsLegacyDecadeAndKeepsEachPreferenceScoped() throws {
        let movies = LibraryBrowsingPreferences.Scope(accountID: "owner", libraryID: "movies", genreID: nil)
        let other = LibraryBrowsingPreferences.Scope(accountID: "owner", libraryID: "other", genreID: nil)
        let peer = LibraryBrowsingPreferences.Scope(accountID: "peer", libraryID: "movies", genreID: nil)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let legacy: [String: [String: Any]] = [try encoder.encode(movies).base64EncodedString(): [
            "sort": LibrarySort.title.rawValue, "filter": LibraryFilter.all.rawValue,
            "layout": "List", "groupsByDecade": true,
        ], try encoder.encode(other).base64EncodedString(): [
            "sort": LibrarySort.title.rawValue, "filter": LibraryFilter.all.rawValue, "layout": "Grid",
        ]]
        var prefs = LibraryBrowsingPreferences(data: try JSONSerialization.data(withJSONObject: legacy))
        var editing = prefs.options(scope: movies, initialFilter: .all)
        XCTAssertEqual(editing.grouping, .decade)
        XCTAssertEqual(editing.layout, .list)
        XCTAssertEqual(prefs.options(scope: other, initialFilter: .all).grouping, .none)
        editing.grouping = .parentalRating
        editing.folderView = true
        editing.filters.years = [1994]
        prefs.save(editing, scope: movies)
        let restored = LibraryBrowsingPreferences(data: prefs.data)
        XCTAssertEqual(restored.options(scope: movies, initialFilter: .all), editing)
        XCTAssertEqual(restored.options(scope: peer, initialFilter: .all).grouping, .none)
    }

    func testMovieGroupingRanksKnownAndRegionalRatingsBeforeUnrated() {
        let ratings: [String?] = ["Unknown", "R", " \n ", "TV-G", "NC-17", "R", "PG-13", "GB-12",
                                  "Generic label", "NR", "Other", "TV-Y7-FV", nil, "Regional TV-MA", "GB-18"]
        let movies = ratings.enumerated().map { index, rating in
            MediaItem(id: String(index), name: "Movie \(index)", type: "Movie", officialRating: rating)
        }
        let sections = LibraryMovieGroup.sections(for: movies, grouping: .parentalRating)
        XCTAssertEqual(sections.map(\.title), ["TV-G", "TV-Y7-FV", "GB-12", "PG-13", "R", "Regional TV-MA",
                                               "NC-17", "GB-18", "Generic label", "NR", "Other", "Unknown", "Unrated"])
        XCTAssertEqual(sections.first { $0.title == "R" }?.items.map(\.id), ["1", "5"])
        XCTAssertEqual(sections.last?.items.map(\.id), ["2", "12"])
    }
}
