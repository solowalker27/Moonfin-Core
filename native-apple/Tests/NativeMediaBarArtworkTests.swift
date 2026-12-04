import XCTest
@testable import MoonfinNative

final class NativeMediaBarArtworkTests: XCTestCase {
    func testMakDAndAyaPersistAndHaveDistinctArtworkHeights() throws {
        var preferences = NativeMediaBarPreferences(data: Data())
        preferences.set(.makd, for: "profile-a")
        preferences.set(.aya, for: "profile-b")
        let restored = NativeMediaBarPreferences(data: preferences.data)
        XCTAssertEqual(restored.mode(for: "profile-a"), .makd)
        XCTAssertEqual(restored.mode(for: "profile-b"), .aya)
        for fullHeight in [258, 390, 475] as [CGFloat] {
            let makd = try XCTUnwrap(NativeMediaBarMode.makd.cardHeight(relativeTo: fullHeight))
            let aya = try XCTUnwrap(NativeMediaBarMode.aya.cardHeight(relativeTo: fullHeight))
            let banner = try XCTUnwrap(NativeMediaBarMode.banner.cardHeight(relativeTo: fullHeight))
            XCTAssertEqual(makd, fullHeight)
            XCTAssertLessThan(aya, makd)
            XCTAssertGreaterThan(aya, banner)
        }
    }

    // Flutter MediaBarRepository looks up each featured title's own Logo tag.
    func testJellyfinAndEmbyUseExactLogoTagAndTheirOwnAuthenticatedArtworkQuery() throws {
        let item = try JSONDecoder().decode(MediaItem.self, from: Data("""
            {"Id":"film-1","Name":"Fixture Film","Type":"Movie",
             "ImageTags":{"Primary":"poster-tag","Logo":"logo+tag"},"ParentLogoImageTag":"parent-logo"}
            """.utf8))
        for kind in [ServerKind.jellyfin, .emby] {
            let logo = try XCTUnwrap(server(kind).titleLogoArtwork(for: item))
            XCTAssertEqual(logo.host, "media.example.test")
            XCTAssertEqual(logo.path, "/media/Items/film-1/Images/Logo")
            let query = URLComponents(url: logo, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertTrue(query.contains(URLQueryItem(name: "maxWidth", value: "600")))
            XCTAssertTrue(query.contains(URLQueryItem(name: "tag", value: "logo+tag")))
            XCTAssertTrue(query.contains(URLQueryItem(name: kind.artworkTokenParameter, value: "fixture-token")))
        }
    }

    // packages/server_plex/test/plex_item_mapper_test.dart maps Image.clearLogo separately from posters.
    func testPlexMapsClearLogoAndResolvesTheExactAuthenticatedRelativePath() throws {
        let payload = Data("""
            {"MediaContainer":{"Metadata":[{"ratingKey":"17","title":"Fixture Film","type":"movie",
              "thumb":"/library/metadata/17/thumb","Image":[
               {"type":"poster","url":"/library/metadata/17/posters/1"},
               {"type":"clearLogo","url":"/library/metadata/17/clearLogo/4?X-Plex-Token=stale"}]}]}}
            """.utf8)
        let item = try XCTUnwrap(PlexCatalog.decodePage(payload, endpoint: .latest(parentID: nil)).items.first)
        XCTAssertEqual(item.imageTags?["Primary"], "/library/metadata/17/thumb")
        let logo = try XCTUnwrap(server(.plex).titleLogoArtwork(for: item))
        XCTAssertEqual(logo.host, "media.example.test")
        XCTAssertEqual(logo.path, "/media/library/metadata/17/clearLogo/4")
        let query = URLComponents(url: logo, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(query.filter { $0.name == "X-Plex-Token" }.map(\.value), ["fixture-token"])
    }

    func testMissingBlankOrForeignLogoMetadataNeverGuessesAnotherImage() {
        var item = MediaItem(id: "film", name: "Fixture Film", type: "Movie", imageTags: ["Primary": "poster"])
        for kind in ServerKind.allCases {
            XCTAssertNil(server(kind).titleLogoArtwork(for: item))
        }
        item.imageTags?["Logo"] = " "
        XCTAssertNil(server(.jellyfin).titleLogoArtwork(for: item))
        item.imageTags?["Logo"] = "https://away.example.test/library/metadata/17/clearLogo/4"
        XCTAssertNil(server(.plex).titleLogoArtwork(for: item))
    }

    private func server(_ kind: ServerKind) -> MediaServer {
        let account = ServerSession(baseURL: URL(string: "https://media.example.test/media")!, serverName: "Fixture",
            kind: kind, userID: "viewer", userName: "Viewer", token: "fixture-token", deviceID: "test-device")
        return MediaServer(session: account)
    }
}
