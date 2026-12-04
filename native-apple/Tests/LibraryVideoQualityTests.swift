import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class LibraryVideoQualityTests: XCTestCase {
    func testQualityChoicesRequireEveryMemberToSupportTheOption() {
        let jellyfin = group([.jellyfin, .jellyfin])
        let withEmby = group([.jellyfin, .emby])
        let withPlex = group([.jellyfin, .plex])
        let mixed = group([.jellyfin, .emby, .plex])
        XCTAssertEqual(jellyfin.videoQualityOptions, [.sd, .hd, .uhd, .threeD])
        XCTAssertEqual(withEmby.videoQualityOptions, [.sd, .hd, .threeD])
        XCTAssertEqual(withPlex.videoQualityOptions, [.sd, .hd, .uhd])
        XCTAssertEqual(mixed.videoQualityOptions, [.sd, .hd])
        XCTAssertTrue(group([]).videoQualityOptions.isEmpty)
        XCTAssertFalse(LibraryVideoQuality.supports(scope: .albums, collectionType: nil))
        XCTAssertFalse(LibraryVideoQuality.supports(scope: nil, collectionType: "playlists"))
        XCTAssertFalse(LibraryVideoQuality.supports(scope: nil, collectionType: "photos"))
        XCTAssertTrue(LibraryVideoQuality.supports(scope: .moviesAndShows, collectionType: nil))
    }

    func testJellyfinAndEmbyPreserveCaseAndCancelSimultaneousSDAndHD() throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let key = kind == .jellyfin ? "IsHd" : "IsHD"
            let otherKey = kind == .jellyfin ? "IsHD" : "IsHd"
            XCTAssertEqual(try parameters(kind, [.sd])[key], "false")
            XCTAssertEqual(try parameters(kind, [.hd])[key], "true")
            XCTAssertNil(try parameters(kind, [.hd])[otherKey])
            XCTAssertNil(try parameters(kind, [.sd, .hd])[key])
            XCTAssertEqual(try parameters(kind, [.sd, .hd, .threeD])["Is3D"], "true")
        }
        let jellyfin = try parameters(.jellyfin, [.sd, .uhd, .threeD])
        XCTAssertEqual(jellyfin["IsHd"], "false")
        XCTAssertEqual(jellyfin["Is4K"], "true")
        XCTAssertEqual(jellyfin["Is3D"], "true")
        XCTAssertNil(try parameters(.emby, [.uhd])["Is4K"])
    }

    func testPlexUsesActualResolutionGroupsAndLets4KTakePrecedence() throws {
        XCTAssertEqual(try parameters(.plex, [.sd])["resolution"], "sd,480,576")
        XCTAssertEqual(try parameters(.plex, [.hd])["resolution"], "720,1080,4k")
        XCTAssertEqual(try parameters(.plex, [.sd, .uhd])["resolution"], "4k")
        XCTAssertNil(try parameters(.plex, [.sd, .hd, .threeD])["resolution"])
        XCTAssertNil(try parameters(.plex, [.threeD])["Is3D"])
        XCTAssertNil(try parameters(.plex, [.hd, .uhd])["Is4K"])
    }

    func testStoredUnsupportedOptionsAreClampedForEveryPageWithoutDroppingOtherFilters() throws {
        let original = LibraryBrowseFilters(years: [2019], contentRatings: ["PG"], audioLanguages: ["eng"],
                                            subtitleLanguages: ["spa"], tags: ["Archive"], genres: ["Drama"],
                                            videoQuality: [.hd, .uhd, .threeD])
        let mixed = group([.jellyfin, .emby, .plex])
        let filters = original.restrictingVideoQuality(to: mixed.videoQualityOptions)
        XCTAssertEqual(filters.videoQuality, [.hd])
        XCTAssertEqual(original.videoQuality, [.hd, .uhd, .threeD])
        for kind in [ServerKind.jellyfin, .emby, .plex] {
            let query = try parameters(kind, filters: filters)
            XCTAssertEqual(query[kind == .plex ? "resolution" : kind == .jellyfin ? "IsHd" : "IsHD"],
                           kind == .plex ? "720,1080,4k" : "true")
            XCTAssertNil(query["Is3D"])
            XCTAssertNil(query["Is4K"])
            XCTAssertEqual(query[kind == .plex ? "year" : "Years"], "2019")
            XCTAssertEqual(query[kind == .plex ? "contentRating" : "OfficialRatings"], "PG")
            XCTAssertEqual(query[kind == .plex ? "audioLanguage" : "AudioLanguages"], "eng")
            XCTAssertEqual(query[kind == .plex ? "subtitleLanguage" : "SubtitleLanguages"], "spa")
            XCTAssertEqual(query[kind == .plex ? "label" : "Tags"], "Archive")
            XCTAssertEqual(query[kind == .plex ? "genre" : "Genres"], "Drama")
            XCTAssertEqual(query[kind == .plex ? "X-Plex-Container-Start" : "StartIndex"], "60")
        }
        let old = try JSONDecoder().decode(LibraryBrowseFilters.self, from: Data(#"{"genres":["Drama"]}"#.utf8))
        XCTAssertEqual(old, .init(genres: ["Drama"]))
        XCTAssertTrue(old.videoQuality.isEmpty)
        XCTAssertEqual(try JSONDecoder().decode(LibraryBrowseFilters.self, from: JSONEncoder().encode(original)), original)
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

    private func parameters(_ kind: ServerKind, _ quality: Set<LibraryVideoQuality>) throws -> [String: String] {
        try parameters(kind, filters: .init(videoQuality: quality))
    }

    private func parameters(_ kind: ServerKind, filters: LibraryBrowseFilters) throws -> [String: String] {
        let server = MediaServer(session: session(kind))
        let parentID = kind == .plex ? "plex-section:12" : "movies"
        let request = try server.request(for: .items(parentID: parentID, startIndex: 60, sort: .title, filter: .all, browseFilters: filters))
        let url = try XCTUnwrap(request.url)
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        return Dictionary(uniqueKeysWithValues: items.compactMap { item in item.value.map { (item.name, $0) } })
    }
}
