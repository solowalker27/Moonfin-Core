import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class LibraryVideoSourceTests: XCTestCase {
    func testDiscSourcesUseNativeLabelsAndRequireSupportFromEveryMember() {
        let options: [LibraryVideoSource] = [.dvd, .bluRay, .iso]
        XCTAssertEqual(options.map(\.title), ["DVD", "Blu-ray", "ISO"])
        XCTAssertEqual(group([.jellyfin]).videoSourceOptions, options)
        XCTAssertEqual(group([.emby, .jellyfin]).videoSourceOptions, options)
        XCTAssertTrue(group([.plex]).videoSourceOptions.isEmpty)
        XCTAssertTrue(group([.jellyfin, .emby, .plex]).videoSourceOptions.isEmpty)
        XCTAssertTrue(group([]).videoSourceOptions.isEmpty)
    }

    func testDiscSourcesComposeWithExistingProviderQueryAndKeepExactVideoTypeValues() throws {
        let main = LibraryBrowseFilters(playedStatus: .inProgress, favoritesOnly: true, years: [2024],
                                        contentRatings: ["PG"], audioLanguages: ["eng"], subtitleLanguages: ["spa"],
                                        tags: ["Archive"], genres: ["Drama"], videoQuality: [.hd],
                                        videoFeatures: [.subtitles, .trailer], videoSources: [.iso, .bluRay, .dvd])
        for kind in [ServerKind.jellyfin, .emby] {
            XCTAssertEqual(try parameters(kind, filters: .init(videoSources: [.dvd]))["VideoTypes"], "Dvd")
            XCTAssertEqual(try parameters(kind, filters: .init(videoSources: [.bluRay]))["VideoTypes"], "BluRay")
            XCTAssertEqual(try parameters(kind, filters: .init(videoSources: [.iso]))["VideoTypes"], "Iso")
            XCTAssertNil(try parameters(kind, filters: .init())["VideoTypes"])
            let query = try parameters(kind, filters: main)
            XCTAssertEqual(query["VideoTypes"], "Dvd,BluRay,Iso")
            XCTAssertEqual(query["Filters"], "IsResumable")
            XCTAssertEqual(query["IsFavorite"], "true")
            XCTAssertEqual(query["Years"], "2024")
            XCTAssertEqual(query["OfficialRatings"], "PG")
            XCTAssertEqual(query["AudioLanguages"], "eng")
            XCTAssertEqual(query["SubtitleLanguages"], "spa")
            XCTAssertEqual(query["Tags"], "Archive")
            XCTAssertEqual(query["Genres"], "Drama")
            XCTAssertEqual(query[kind == .emby ? "IsHD" : "IsHd"], "true")
            XCTAssertEqual(query["HasSubtitles"], "true")
            XCTAssertEqual(query["HasTrailer"], "true")
            XCTAssertEqual(query["StartIndex"], "60")
        }
        let plex = try parameters(.plex, filters: main)
        XCTAssertNil(plex["VideoTypes"])
        XCTAssertEqual(plex["resolution"], "720,1080,4k")
    }

    func testMixedPlexGroupClampsSavedDiscAndFeatureSelectionsWithoutLosingOrdinaryFilters() throws {
        let saved = LibraryBrowseFilters(years: [2024], tags: ["Archive"], genres: ["Drama"],
                                         videoQuality: [.hd, .threeD], videoFeatures: [.trailer],
                                         videoSources: [.dvd, .bluRay])
        XCTAssertEqual(group([.jellyfin, .emby]).supportedBrowseFilters(saved), saved)
        let effective = group([.jellyfin, .emby, .plex]).supportedBrowseFilters(saved)
        XCTAssertTrue(effective.videoSources.isEmpty)
        XCTAssertTrue(effective.videoFeatures.isEmpty)
        XCTAssertEqual(effective.videoQuality, [.hd])
        XCTAssertEqual(effective.tags, ["Archive"])
        XCTAssertEqual(effective.genres, ["Drama"])
        XCTAssertEqual(effective.years, [2024])
        XCTAssertEqual(saved.videoSources, [.dvd, .bluRay])
        XCTAssertNil(try parameters(.jellyfin, filters: effective)["VideoTypes"])
        let old = try JSONDecoder().decode(LibraryBrowseFilters.self,
                                           from: Data(#"{"videoQuality":["hd"],"videoFeatures":["trailer"],"genres":["Drama"]}"#.utf8))
        XCTAssertEqual(old, .init(genres: ["Drama"], videoQuality: [.hd], videoFeatures: [.trailer]))
        XCTAssertTrue(old.videoSources.isEmpty)
        XCTAssertEqual(try JSONDecoder().decode(LibraryBrowseFilters.self, from: JSONEncoder().encode(saved)), saved)
    }

    private func group(_ kinds: [ServerKind]) -> FederatedLibrary.Group {
        .init(kind: .movies, members: kinds.enumerated().map { index, kind in
            .init(session: session(kind, index: index), libraryID: "movies-\(index)")
        })
    }

    private func session(_ kind: ServerKind, index: Int = 0) -> ServerSession {
        .init(baseURL: URL(string: "https://media.example.test/\(kind.rawValue)/\(index)")!, serverName: kind.name,
              kind: kind, userID: "viewer", userName: "Viewer", token: "fixture-token", deviceID: "phone")
    }

    private func parameters(_ kind: ServerKind, filters: LibraryBrowseFilters) throws -> [String: String] {
        let server = MediaServer(session: session(kind))
        let parentID = kind == .plex ? "plex-section:12" : "movies"
        let request = try server.request(for: .items(parentID: parentID, startIndex: 60, sort: .title,
                                                     filter: .all, browseFilters: filters))
        let url = try XCTUnwrap(request.url)
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        return Dictionary(uniqueKeysWithValues: items.compactMap { item in item.value.map { (item.name, $0) } })
    }
}
