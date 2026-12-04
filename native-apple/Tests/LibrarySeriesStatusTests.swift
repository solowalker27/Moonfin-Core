import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class LibrarySeriesStatusTests: XCTestCase {
    func testSeriesStatusOptionsDependOnSeriesContextAndEveryOwningProvider() {
        XCTAssertEqual(group([.jellyfin]).seriesStatusOptions, [.all, .continuing, .ended, .unreleased])
        XCTAssertEqual(group([.jellyfin, .emby]).seriesStatusOptions, [.all, .continuing, .ended])
        XCTAssertEqual(group([.emby]).seriesStatusOptions, [.all, .continuing, .ended])
        XCTAssertTrue(group([.jellyfin, .plex]).seriesStatusOptions.isEmpty)
        XCTAssertTrue(group([.jellyfin, .emby], kind: .movies).seriesStatusOptions.isEmpty)
        XCTAssertTrue(group([]).seriesStatusOptions.isEmpty)
        XCTAssertTrue(LibrarySeriesStatus.supports(scope: nil, collectionType: "tvshows"))
        XCTAssertTrue(LibrarySeriesStatus.supports(scope: .moviesAndShows, collectionType: nil))
        XCTAssertTrue(LibrarySeriesStatus.supports(scope: .shows, collectionType: nil))
        XCTAssertFalse(LibrarySeriesStatus.supports(scope: .movies, collectionType: "movies"))
        XCTAssertFalse(LibrarySeriesStatus.supports(scope: .albums, collectionType: nil))
        XCTAssertFalse(LibrarySeriesStatus.supports(scope: nil, collectionType: nil))
    }

    func testProviderSeriesStatusIsOneExactValueAndRetainsActivePredicatesAndOffset() throws {
        let continuing = LibraryBrowseFilters(playedStatus: .unplayed, favoritesOnly: true, years: [2024],
                                              contentRatings: ["TV-PG"], audioLanguages: ["eng"], subtitleLanguages: ["spa"],
                                              tags: ["Archive"], genres: ["Drama"], videoQuality: [.hd],
                                              videoFeatures: [.subtitles], videoSources: [.dvd], seriesStatus: .continuing)
        for kind in [ServerKind.jellyfin, .emby] {
            let query = try parameters(kind, filters: continuing)
            XCTAssertEqual(query["SeriesStatus"], "Continuing")
            XCTAssertEqual(query["Filters"], "IsUnplayed")
            XCTAssertEqual(query["IsFavorite"], "true")
            XCTAssertEqual(query["Years"], "2024")
            XCTAssertEqual(query["OfficialRatings"], "TV-PG")
            XCTAssertEqual(query["AudioLanguages"], "eng")
            XCTAssertEqual(query["SubtitleLanguages"], "spa")
            XCTAssertEqual(query["Tags"], "Archive")
            XCTAssertEqual(query["Genres"], "Drama")
            XCTAssertEqual(query[kind == .emby ? "IsHD" : "IsHd"], "true")
            XCTAssertEqual(query["HasSubtitles"], "true")
            XCTAssertEqual(query["VideoTypes"], "Dvd")
            XCTAssertEqual(query["StartIndex"], "60")
            XCTAssertEqual(try parameters(kind, filters: .init(seriesStatus: .ended))["SeriesStatus"], "Ended")
            XCTAssertNil(try parameters(kind, filters: .init(seriesStatus: .all))["SeriesStatus"])
        }
        XCTAssertEqual(try parameters(.jellyfin, filters: .init(seriesStatus: .unreleased))["SeriesStatus"], "Unreleased")
        XCTAssertNil(try parameters(.emby, filters: .init(seriesStatus: .unreleased))["SeriesStatus"])
        XCTAssertNil(try parameters(.plex, filters: continuing)["SeriesStatus"])
    }

    func testChangingMergedProvidersOrContextClampsStoredStatusWithoutRewritingOtherFilters() throws {
        let saved = LibraryBrowseFilters(years: [2024], tags: ["Archive"], videoQuality: [.hd], seriesStatus: .unreleased)
        XCTAssertEqual(group([.jellyfin]).supportedBrowseFilters(saved), saved)
        let effective = group([.jellyfin, .emby]).supportedBrowseFilters(saved)
        XCTAssertEqual(effective.seriesStatus, .all)
        XCTAssertEqual(effective.videoQuality, [.hd])
        XCTAssertEqual(effective.tags, ["Archive"])
        XCTAssertEqual(effective.years, [2024])
        XCTAssertEqual(saved.seriesStatus, .unreleased)
        XCTAssertNil(try parameters(.jellyfin, filters: effective)["SeriesStatus"])
        XCTAssertEqual(group([.jellyfin], kind: .movies).supportedBrowseFilters(saved).seriesStatus, .all)
        XCTAssertEqual(group([.jellyfin, .plex]).supportedBrowseFilters(.init(seriesStatus: .continuing)).seriesStatus, .all)

        let old = try JSONDecoder().decode(LibraryBrowseFilters.self,
                                           from: Data(#"{"videoQuality":["hd"],"genres":["Drama"]}"#.utf8))
        XCTAssertEqual(old, .init(genres: ["Drama"], videoQuality: [.hd]))
        XCTAssertEqual(try JSONDecoder().decode(LibraryBrowseFilters.self, from: JSONEncoder().encode(saved)), saved)
        let series = MediaItem(id: "series", name: "Series", type: "Series", status: "Continuing")
        let movie = MediaItem(id: "movie", name: "Movie", type: "Movie", status: "Continuing")
        XCTAssertTrue(LibraryBrowseFilters(seriesStatus: .continuing).includes(series))
        XCTAssertFalse(LibraryBrowseFilters(seriesStatus: .ended).includes(series))
        XCTAssertFalse(LibraryBrowseFilters(seriesStatus: .continuing).includes(movie))
    }

    private func group(_ kinds: [ServerKind], kind: FederatedLibrary.Kind = .shows) -> FederatedLibrary.Group {
        .init(kind: kind, members: kinds.enumerated().map { index, kind in
            .init(session: session(kind, index: index), libraryID: "series-\(index)")
        })
    }

    private func session(_ kind: ServerKind, index: Int = 0) -> ServerSession {
        .init(baseURL: URL(string: "https://media.example.test/\(kind.rawValue)/\(index)")!, serverName: kind.name,
              kind: kind, userID: "viewer", userName: "Viewer", token: "fixture-token", deviceID: "phone")
    }

    private func parameters(_ kind: ServerKind, filters: LibraryBrowseFilters) throws -> [String: String] {
        let server = MediaServer(session: session(kind))
        let parentID = kind == .plex ? "plex-section:12" : "series"
        let request = try server.request(for: .items(parentID: parentID, startIndex: 60, sort: .title,
                                                     filter: .all, browseFilters: filters))
        let url = try XCTUnwrap(request.url)
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        return Dictionary(uniqueKeysWithValues: items.compactMap { item in item.value.map { (item.name, $0) } })
    }
}
