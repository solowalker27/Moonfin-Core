#if os(iOS)
import Foundation
import XCTest
@testable import MoonfinNative

final class DownloadSearchAndSortTests: XCTestCase {
    // Flutter's DownloadsHome searches the rows in the current media tab.
    func testSearchFoldsAccentsAcrossGroupTitlesAndEpisodeTitlesWithinTheSelectedFilter() {
        let catalog = DownloadCatalog(items: [
            item("first", "Élan de nuit", series: "summer"),
            item("second", "Last Light", series: "summer"),
            item("movie", "A coastal trip"),
            item("other", "An ungrouped episode", type: "Episode")
        ])
        XCTAssertEqual(catalog.rows(in: .all, search: "  ELAN de nuit  ").map(\.id), [.series("summer")])
        XCTAssertEqual(catalog.rows(in: .shows, search: "serie").map(\.id), [.series("summer")])
        XCTAssertEqual(catalog.rows(in: .episodes, search: "serie").map(\.id), [.item("first"), .item("second")])
        XCTAssertTrue(catalog.rows(in: .movies, search: "Elan de nuit").isEmpty)
        XCTAssertTrue(catalog.rows(in: .all, search: "unknown").isEmpty)
    }

    // Size counts every saved episode in a group. Date Added uses its newest episode.
    func testSortOrdersGroupsAndSingleTitlesTogetherInTheChosenMode() {
        let catalog = DownloadCatalog(items: [
            item("first", "Episode 1", date: 6, series: "summer"),
            item("middle", "coast", date: 10),
            item("second", "Episode 2", date: 50, series: "summer"),
            item("last", "Anchor"),
        ])
        let sizes: [String: Int64] = ["first": 70, "second": 50, "middle": 100, "last": 30]

        XCTAssertEqual(catalog.rows(in: .all, sizesByID: sizes).map(\.id),
                       [.series("summer"), .item("middle"), .item("last")])
        XCTAssertEqual(catalog.rows(in: .all, sort: .name, sizesByID: sizes).map(\.id),
                       [.item("last"), .item("middle"), .series("summer")])
        XCTAssertEqual(catalog.rows(in: .all, sort: .dateAdded).map(\.id),
                       [.series("summer"), .item("middle"), .item("last")])
        XCTAssertEqual(catalog.rows(in: .episodes, sort: .dateAdded).map(\.id), [.item("second"), .item("first")])
        XCTAssertEqual(catalog.rows(in: .movies, sort: .name).map(\.id), [.item("last"), .item("middle")])
    }

    func testMissingLegacySizesAndTiedDatesKeepCatalogOrderAndDistinctRowIDs() {
        let catalog = DownloadCatalog(items: [
            item("same", "First stored title"),
            item("in-series", "Saved episode", series: "same"),
            item("last", "Last stored title"),
        ])
        let stored: [DownloadCatalog.Row.ID] = [.item("same"), .series("same"), .item("last")]
        XCTAssertEqual(catalog.rows(in: .all, sizesByID: ["same": 10, "in-series": 10]).map(\.id), stored)
        XCTAssertEqual(catalog.rows(in: .all, sort: .dateAdded).map(\.id), stored)
        XCTAssertEqual(Set(stored).count, 3)
    }

    private func item(_ id: String, _ title: String, date: TimeInterval? = nil, series: String? = nil,
                      type: String = "Movie") -> DownloadedMedia {
        .init(id: id, title: title, fileName: id + ".mp4", itemID: id,
              mediaType: series == nil ? type : "Episode", seriesID: series,
              downloadedAt: date.map(Date.init(timeIntervalSince1970:)),
              episodeMetadata: series.map { _ in DownloadEpisodeMetadata(seriesName: "Série d’été", season: 1, episode: nil) })
    }
}
#endif
