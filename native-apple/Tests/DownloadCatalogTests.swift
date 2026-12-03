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

    private func item(_ id: String, type: String, series: String? = nil, episode: Int? = nil) -> DownloadedMedia {
        DownloadedMedia(id: id, title: id, fileName: id, mediaType: type, seriesID: series,
                        episodeMetadata: series.map { _ in DownloadEpisodeMetadata(seriesName: "The Series", season: 1, episode: episode) })
    }
}
#endif
