import XCTest
@testable import MoonfinNative

final class FeaturedMediaBarTests: XCTestCase {
    // The Flutter Media Bar has a bounded title list rather than one object per Home row.
    func testTitlesKeepServerOrderWithoutDuplicatingVersionsAcrossHomeShelves() {
        let movie = item("movie", type: "Movie")
        let series = item("series", type: "Series")
        let duplicatedMovie = MediaItem(id: "movie", name: "Duplicate in another shelf", type: "Movie")
        let laterMovies = (1...16).map { item("film-\($0)", type: "Movie") }
        let titles = FeaturedMediaBarSelection.titles(in: [item("music", type: "Audio"), movie, series,
                                                           duplicatedMovie, item("", type: "Movie")] + laterMovies)
        XCTAssertEqual(titles.map(\.id), ["movie", "series"] + (1...8).map { "film-\($0)" })
        XCTAssertEqual(titles.first?.name, "movie")
    }

    func testSelectedTitleFollowsItsIdentityThroughARefreshAndFallsBackWhenRemoved() {
        let first = item("first", type: "Movie")
        let next = item("next", type: "Series")
        var selection = FeaturedMediaBarSelection()
        XCTAssertEqual(selection.active(in: [first, next])?.id, first.id)
        selection.select(next.id, from: [first, next])
        XCTAssertEqual(selection.active(in: [first, next])?.id, next.id)
        XCTAssertEqual(selection.active(in: [next, first])?.id, next.id)
        selection.select("another-profile", from: [next, first])
        XCTAssertEqual(selection.active(in: [first, next])?.id, next.id)
        XCTAssertEqual(selection.active(in: [first])?.id, first.id)
        XCTAssertNil(selection.active(in: [MediaItem]()))
    }

    func testProfilesKeepTheTwoMultiTitleModesSeparateFromSingleFeaturedStyles() {
        var preferences = NativeMediaBarPreferences(data: Data())
        preferences.set(.bookshelf, for: "reader")
        preferences.set(.gallery, for: "viewer")
        let restored = NativeMediaBarPreferences(data: preferences.data)
        XCTAssertEqual(restored.mode(for: "reader"), .bookshelf)
        XCTAssertEqual(restored.mode(for: "viewer"), .gallery)
        XCTAssertTrue(NativeMediaBarMode.bookshelf.supportsMultipleTitles)
        XCTAssertTrue(NativeMediaBarMode.gallery.supportsMultipleTitles)
        XCTAssertFalse(NativeMediaBarMode.makd.supportsMultipleTitles)
        XCTAssertFalse(NativeMediaBarMode.off.supportsMultipleTitles)
    }

    private func item(_ id: String, type: String) -> MediaItem {
        MediaItem(id: id, name: id, type: type)
    }
}
