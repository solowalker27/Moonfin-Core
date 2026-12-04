import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class LibraryVideoFeatureTests: XCTestCase {
    func testFeatureOptionsAreExposedOnlyWhenEveryProviderSupportsThem() {
        let available: [LibraryVideoFeature] = [.subtitles, .trailer, .extras, .themeSong, .themeVideo]
        XCTAssertEqual(group([.jellyfin, .emby]).videoFeatureOptions, available)
        XCTAssertEqual(group([.jellyfin]).videoFeatureOptions, available)
        XCTAssertEqual(group([.emby]).videoFeatureOptions, available)
        XCTAssertTrue(group([.jellyfin, .plex]).videoFeatureOptions.isEmpty)
        XCTAssertTrue(group([.plex]).videoFeatureOptions.isEmpty)
        XCTAssertTrue(group([]).videoFeatureOptions.isEmpty)
    }

    func testJellyfinAndEmbyUseExactlyTheirIndependentPositiveFeatureQueries() throws {
        let flags: [LibraryVideoFeature: String] = [
            .subtitles: "HasSubtitles", .trailer: "HasTrailer", .extras: "HasSpecialFeature",
            .themeSong: "HasThemeSong", .themeVideo: "HasThemeVideo",
        ]
        for kind in [ServerKind.jellyfin, .emby] {
            for (feature, name) in flags {
                let individual = try parameters(kind, filters: .init(videoFeatures: [feature]))
                XCTAssertEqual(individual[name], "true")
                XCTAssertEqual(Set(individual.keys).intersection(flags.values), [name])
                XCTAssertNil(individual["Filters"])
            }
            let all = try parameters(kind, filters: .init(videoFeatures: Set(flags.keys)))
            for name in flags.values { XCTAssertEqual(all[name], "true") }
            let empty = try parameters(kind, filters: .init())
            XCTAssertTrue(Set(empty.keys).isDisjoint(with: flags.values))
        }
        let plex = try parameters(.plex, filters: .init(videoFeatures: Set(flags.keys)))
        XCTAssertTrue(Set(plex.keys).isDisjoint(with: flags.values))
    }

    func testFeatureSelectionComposesWithCurrentFiltersAndIsClampedWithoutRewritingPreferences() throws {
        let stored = LibraryBrowseFilters(playedStatus: .inProgress, favoritesOnly: true, years: [2024],
                                          contentRatings: ["PG"], audioLanguages: ["eng"], subtitleLanguages: ["spa"],
                                          tags: ["Archive"], genres: ["Drama"], videoQuality: [.hd],
                                          videoFeatures: [.subtitles, .trailer, .themeSong])
        for kind in [ServerKind.jellyfin, .emby] {
            let query = try parameters(kind, filters: stored)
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
            XCTAssertEqual(query["HasThemeSong"], "true")
            XCTAssertNil(query["HasSpecialFeature"])
            XCTAssertNil(query["HasThemeVideo"])
            XCTAssertEqual(query["StartIndex"], "60")
        }
        let groupWithPlex = group([.jellyfin, .emby, .plex])
        let effective = stored.restrictingVideoFeatures(to: groupWithPlex.videoFeatureOptions)
        XCTAssertTrue(effective.videoFeatures.isEmpty)
        XCTAssertEqual(effective.videoQuality, [.hd])
        XCTAssertEqual(effective.genres, ["Drama"])
        XCTAssertEqual(stored.videoFeatures, [.subtitles, .trailer, .themeSong])
        XCTAssertNil(try parameters(.jellyfin, filters: effective)["HasTrailer"])

        let saved = try JSONDecoder().decode(LibraryBrowseFilters.self,
                                             from: Data(#"{"videoQuality":["hd"],"genres":["Drama"]}"#.utf8))
        XCTAssertEqual(saved, .init(genres: ["Drama"], videoQuality: [.hd]))
        XCTAssertTrue(saved.videoFeatures.isEmpty)
        XCTAssertEqual(try JSONDecoder().decode(LibraryBrowseFilters.self, from: JSONEncoder().encode(stored)), stored)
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
