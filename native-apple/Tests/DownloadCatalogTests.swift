#if os(iOS)
import Foundation
import XCTest
@testable import MoonfinNative

final class DownloadCatalogTests: XCTestCase {
    // test/ui/screens/downloads/downloads_home_test.dart
    func testFilmsAloneShowNoEpisodeOrBookFilters() {
        let catalog = DownloadCatalog(items: [item("movie", type: "Movie")])
        XCTAssertEqual(catalog.filters, [.all, .movies])
        XCTAssertEqual(catalog.standalone(in: .all).map(\.id), ["movie"])
        XCTAssertTrue(catalog.series.isEmpty)
    }

    func testAllCollapsesGroupedEpisodesButEpisodesFilterStillShowsEachOne() {
        let items = [
            item("movie", type: "Movie"),
            item("second", type: "Episode", series: "show", episode: 2),
            item("first", type: "Episode", series: "show", episode: 1),
            item("book", type: "Book"),
            item("unfiled", type: "Episode")
        ]
        let catalog = DownloadCatalog(items: items)
        XCTAssertEqual(catalog.filters, [.all, .movies, .shows, .episodes, .books])
        XCTAssertEqual(catalog.series.first?.id, "show")
        XCTAssertEqual(catalog.series.first?.title, "The Series")
        XCTAssertEqual(catalog.series.first?.episodes.map(\.id), ["first", "second"])
        XCTAssertEqual(catalog.standalone(in: .all).map(\.id), ["movie", "book", "unfiled"])
        XCTAssertEqual(catalog.standalone(in: .episodes).map(\.id), ["second", "first", "unfiled"])
    }

    func testReadingLegacyDownloadKeepsEpisodeVisibleWithoutDisplayMetadata() throws {
        let raw = Data(#"{"id":"episode","title":"Pilot","fileName":"episode.mp4","mediaType":"Episode","seriesID":"series"}"#.utf8)
        let old = try JSONDecoder().decode(DownloadedMedia.self, from: raw)
        let catalog = DownloadCatalog(items: [old])
        XCTAssertEqual(catalog.series.first?.id, "series")
        XCTAssertEqual(catalog.series.first?.episodes.map(\.title), ["Pilot"])
    }

    // test/offline/offline_items_api_test.dart
    func testSavedPlaybackSeasonUsesExactViewerSeriesAndSeasonInEpisodeOrder() {
        let first = episode("first", number: 1, seasonID: "second-season")
        let current = episode("current", number: 2, seasonID: "second-season")
        let final = episode("final", number: 3, seasonID: "second-season")
        let foreign = episode("foreign", accountID: "other", number: 4, seasonID: "second-season")
        let sameNumber = episode("same-number", number: 4, seasonID: "another-season")
        let ambiguousLegacy = episode("legacy", number: 4)
        let differentSeries = episode("other-show", seriesID: "different", number: 5, seasonID: "second-season")
        let catalog = DownloadCatalog(items: [final, foreign, sameNumber, ambiguousLegacy, current, differentSeries, first])
        XCTAssertEqual(catalog.savedPlaybackSeason(containing: current).map(\.id), [first.id, current.id, final.id])
        XCTAssertEqual(catalog.savedPlaybackSeason(containing: ambiguousLegacy).map(\.id), [ambiguousLegacy.id])
    }

    func testSavedPlaybackSeasonRetainsUnambiguousLegacyEpisodes() {
        let first = episode("legacy-first", number: 1)
        let current = episode("legacy-current", number: 2)
        let final = episode("recent-final", number: 3, seasonID: "second-season")
        let special = episode("special", season: 0, number: 1)
        let unnumbered = episode("unnumbered", season: nil, number: 1)
        let catalog = DownloadCatalog(items: [final, current, special, unnumbered, first])
        XCTAssertEqual(catalog.savedPlaybackSeason(containing: current).map(\.id), [first.id, current.id, final.id])
        XCTAssertEqual(catalog.savedPlaybackSeason(containing: final).map(\.id), [first.id, current.id, final.id])
        XCTAssertEqual(catalog.savedPlaybackSeason(containing: special).map(\.id), [special.id])
        XCTAssertEqual(catalog.savedPlaybackSeason(containing: unnumbered).map(\.id), [unnumbered.id])
    }

    // DownloadsHome._nextUnwatched uses the persisted position in playing order.
    func testPlayNextUnwatchedUsesStoredPositionAcrossTheSavedShow() throws {
        var special = episode("special", season: 0, number: 1)
        special.positionTicks = 180_000_000
        var nearlyFinished = episode("season-one", season: 1, number: 1)
        nearlyFinished.runtimeTicks = 600_000_000
        nearlyFinished.positionTicks = 580_000_000
        XCTAssertEqual(nearlyFinished.resumeTicks, 0)
        let firstUnstarted = episode("season-two-first", number: 1)
        var anotherUnstarted = episode("season-two-second", number: 2)
        anotherUnstarted.positionTicks = 0

        let catalog = DownloadCatalog(items: [anotherUnstarted, nearlyFinished, firstUnstarted, special])
        let show = try XCTUnwrap(catalog.series.first)
        XCTAssertEqual(show.nextUnwatchedEpisode?.id, firstUnstarted.id)
    }

    func testPlayNextUnwatchedFallsBackToFirstEpisodeAndUsesAResetPosition() throws {
        var first = episode("special", season: 0, number: 1)
        first.positionTicks = 180_000_000
        var second = episode("season-two", number: 1)
        second.positionTicks = 250_000_000
        let started = try XCTUnwrap(DownloadCatalog(items: [second, first]).series.first)
        XCTAssertEqual(started.nextUnwatchedEpisode?.id, first.id)
        XCTAssertEqual(started.nextUnwatchedEpisode?.resumeTicks, 180_000_000)

        second.positionTicks = 0
        second.bookmarkCompleted = true
        let reset = try XCTUnwrap(DownloadCatalog(items: [second, first]).series.first)
        XCTAssertEqual(reset.nextUnwatchedEpisode?.id, second.id)
    }

    private func episode(_ id: String, accountID: String = "viewer", seriesID: String = "show", season: Int? = 2,
                         number: Int, seasonID: String? = nil) -> DownloadedMedia {
        DownloadedMedia(id: id, title: id, fileName: id + ".mp4", accountID: accountID, itemID: id,
                        mediaType: "Episode", seriesID: seriesID,
                        episodeMetadata: DownloadEpisodeMetadata(seriesName: "Show", season: season,
                                                                 episode: number, seasonID: seasonID))
    }

    private func item(_ id: String, type: String, series: String? = nil, episode: Int? = nil) -> DownloadedMedia {
        DownloadedMedia(id: id, title: id, fileName: id, mediaType: type, seriesID: series,
                        episodeMetadata: series.map { _ in DownloadEpisodeMetadata(seriesName: "The Series", season: 1, episode: episode) })
    }
}
#endif
