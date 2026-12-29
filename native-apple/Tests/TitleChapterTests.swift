import Foundation
import XCTest
@testable import MoonfinNative

final class TitleChapterTests: XCTestCase {
    func testSelectedVersionKeepsOriginalTicksAndChapterImageIndices() throws {
        let item = try JSONDecoder().decode(MediaItem.self, from: Data("""
            {"Id":"feature","Name":"Feature","Type":"Movie","RunTimeTicks":600000000,
             "Chapters":[{"Name":"Default opening","StartPositionTicks":0}],
             "MediaSources":[
               {"Id":"4K","Chapters":[{"Name":"Only in 4K","StartPositionTicks":0}]},
               {"Id":"HD","RunTimeTicks":400000000,"Chapters":[
                  {"Name":"Middle","StartPositionTicks":200000007,"ImageTag":"HD Art"},
                  {"Name":"Broken","StartPositionTicks":"wrong"},
                  {"Name":"Start","StartPositionTicks":0},
                  {"Name":"Duplicate","StartPositionTicks":200000007},
                  {"Name":"At end","StartPositionTicks":400000000},
                  {"Name":"Negative","StartPositionTicks":-1}
               ]},
               {"Id":"SD"}
             ]}
            """.utf8))
        let selected = TitleChapter.list(from: item, sourceID: "hd")
        XCTAssertEqual(selected.map(\.title), ["Start", "Middle"])
        XCTAssertEqual(selected.map(\.startTicks), [0, 200_000_007])
        XCTAssertEqual(selected.map(\.imageIndex), [2, 0])
        XCTAssertEqual(selected.last?.imageTag, "HD Art")
        XCTAssertEqual(TitleChapter.list(from: item, sourceID: "4K").map(\.title), ["Only in 4K"])
        XCTAssertEqual(TitleChapter.list(from: item, sourceID: "SD").map(\.title), ["Default opening"])
        XCTAssertEqual(TitleChapter.list(from: item, sourceID: nil).map(\.title), ["Only in 4K"])
        XCTAssertTrue(TitleChapter.list(from: item, sourceID: "missing").isEmpty)
        let chapter = try XCTUnwrap(selected.last)
        var chosen = item
        var tracks = PlaybackTrackSelection()
        tracks.changeSource(to: "HD")
        tracks.audioIndex = 2
        tracks.subtitles = .off
        chosen.preferredTrackSelection = tracks
        let scoped = chapter.playbackItem(chosen)
        XCTAssertEqual(scoped.preferredMediaSourceID, "HD")
        XCTAssertEqual(scoped.preferredTrackSelection, tracks)

        tracks.changeSource(to: "4K")
        tracks.audioIndex = 3
        chosen.preferredTrackSelection = tracks
        XCTAssertNil(chapter.playbackItem(chosen).preferredTrackSelection)
    }

    func testVerifiedJellyfinEditionChaptersKeepTheExactOwnerAndOrdinal() throws {
        let root = try JSONDecoder().decode(MediaItem.self, from: Data("""
            {"Id":"root","Name":"Movie","Type":"Movie",
             "Chapters":[{"Name":"Sibling","StartPositionTicks":120000000,"ImageTag":"primary"}],
             "MediaSources":[{"Id":"root"},{"Id":"alternate"},{"Id":"third"}]}
            """.utf8))
        let exact = try JSONDecoder().decode(MediaItem.self, from: Data("""
            {"Id":"alternate","Name":"Movie","Type":"Movie","RunTimeTicks":350000000,
             "Chapters":[
               {"Name":"Broken","StartPositionTicks":"invalid","ImageTag":"never"},
               {"Name":"Alternate turn","StartPositionTicks":170000000,"ImageTag":"verified+alternate"},
               {"Name":"Without artwork","StartPositionTicks":290000000}
             ],
             "MediaSources":[{"Id":"alternate"}]}
            """.utf8))
        let chapters = TitleChapter.verifiedJellyfinAlternateList(root: root, edition: exact, sourceID: "alternate")
        XCTAssertEqual(chapters.map(\.title), ["Alternate turn", "Without artwork"])
        XCTAssertEqual(chapters.map(\.imageIndex), [1, 2])
        let chapter = try XCTUnwrap(chapters.first)
        XCTAssertEqual(chapter.startTicks, 170_000_000)
        XCTAssertEqual(chapter.playbackItem(root).preferredMediaSourceID, "alternate")

        let server = try self.server(kind: .jellyfin, prefix: "jellyfin")
        let request = try XCTUnwrap(chapter.verifiedEditionArtworkRequest(server: server))
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(url.path, "/jellyfin/Items/alternate/Images/Chapter/1")
        XCTAssertEqual(query(url)["tag"], "verified+alternate")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), server.session.authorization)
        XCTAssertNil(chapter.artworkURL(itemID: root.id, server: server))
        XCTAssertNil(chapters.last?.verifiedEditionArtworkRequest(server: server))
        let emby = try self.server(kind: .emby, prefix: "emby")
        XCTAssertNil(chapter.verifiedEditionArtworkRequest(server: emby))

        XCTAssertTrue(TitleChapter.verifiedJellyfinAlternateList(root: root, edition: root, sourceID: "alternate").isEmpty)
        XCTAssertTrue(TitleChapter.verifiedJellyfinAlternateList(root: root, edition: exact, sourceID: "third").isEmpty)
        var duplicate = root
        duplicate.mediaSources?.append(try XCTUnwrap(exact.mediaSources?.first))
        XCTAssertTrue(TitleChapter.verifiedJellyfinAlternateList(root: duplicate, edition: exact, sourceID: "alternate").isEmpty)
    }

    func testChapterStartBypassesResumeAndRewindBeforeResolvingEditsOnOriginalClock() throws {
        let chapter = PlaybackOpening.chapter(200_000_007)
        XCTAssertEqual(chapter.position(rewind: .five, resumeEnabled: true, synchronized: false), 200_000_007)
        XCTAssertEqual(chapter.position(rewind: .thirty, resumeEnabled: false, synchronized: false), 200_000_007)
        XCTAssertEqual(chapter.position(rewind: .thirty, resumeEnabled: false, synchronized: true), 200_000_007)
        XCTAssertEqual(PlaybackOpening.chapter(0).position(rewind: .five, resumeEnabled: true, synchronized: false), 0)
        XCTAssertEqual(PlaybackOpening.resume(335_000_007).position(
            rewind: .five, resumeEnabled: true, synchronized: false), 285_000_007)
        XCTAssertEqual(PlaybackOpening.resume(335_000_007).position(
            rewind: .five, resumeEnabled: false, synchronized: false), 0)

        let timeline = PlaybackTimeline(policy: try EdlPlaybackPolicy.parse("18 24 0\n30 34 1"),
                                        offset: 5, duration: 45)
        let time = Double(chapter.position(rewind: .five, resumeEnabled: true,
                                           synchronized: false)) / 10_000_000
        let target = timeline.resolve(mediaTime: time)
        XCTAssertEqual(target.mediaTime, 24)
        XCTAssertEqual(target.playerTime, 19)
        let afterCut = timeline.resolve(mediaTime: 32)
        XCTAssertEqual(afterCut.mediaTime, 32)
        XCTAssertTrue(afterCut.isMuted)
    }

    func testPlexUsesDocumentedChapterOffsetsAndOnlyOwnedArtwork() throws {
        let data = Data("""
            {"MediaContainer":{"Metadata":[{"ratingKey":"900","title":"Film","type":"movie","duration":45000,
              "Chapter":[{"tag":"Start","startTimeOffset":-15,"thumb":"/library/metadata/900/chapter/0"},
                {"tag":"Middle","startTimeOffset":29001,"thumb":"https://unrelated.example/chapter"},
                {"tag":"At end","startTimeOffset":45000}]}]}}
            """.utf8)
        let item = try XCTUnwrap(PlexCatalog.decodePage(data, endpoint: .detail("900")).items.first)
        let entries = TitleChapter.list(from: item, sourceID: nil)
        XCTAssertEqual(entries.map(\.startTicks), [0, 290_010_000])
        guard entries.count == 2 else { return }
        let server = try self.server(kind: .plex, prefix: "plex")
        let artwork = try XCTUnwrap(entries[0].artworkURL(itemID: item.id, server: server))
        XCTAssertEqual(artwork.host, "fixture.example")
        XCTAssertEqual(artwork.path, "/plex/library/metadata/900/chapter/0")
        XCTAssertEqual(query(artwork)["X-Plex-Token"], "plex-token")
        XCTAssertNil(entries[1].artworkURL(itemID: item.id, server: server))
        let request = try server.request(for: .detail("900"))
        XCTAssertEqual(query(try XCTUnwrap(request.url))["includeChapters"], "1")
    }

    func testJellyfinAndEmbyChapterImagesUseTheAuthenticatedItemAndProviderToken() throws {
        let item = try JSONDecoder().decode(MediaItem.self, from: Data("""
            {"Id":"featured","Name":"Feature","Type":"Movie","Chapters":[
              {"Name":"Start","StartPositionTicks":0},
              {"Name":"Next","StartPositionTicks":70000000,"ImageTag":"tag+with space"}]}
            """.utf8))
        let chapter = try XCTUnwrap(TitleChapter.list(from: item, sourceID: nil).last)
        for kind in [ServerKind.jellyfin, .emby] {
            let prefix = kind == .emby ? "emby" : "jellyfin"
            let server = try self.server(kind: kind, prefix: prefix)
            let image = try XCTUnwrap(chapter.artworkURL(itemID: item.id, server: server))
            XCTAssertEqual(image.path, "/\(prefix)/Items/featured/Images/Chapter/1")
            XCTAssertEqual(query(image)["tag"], "tag+with space")
            XCTAssertEqual(query(image)[kind.artworkTokenParameter], "\(prefix)-token")
            let request = try server.request(for: .detail(item.id))
            XCTAssertTrue(query(try XCTUnwrap(request.url))["Fields"]?.split(separator: ",").contains("Chapters") == true)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), server.session.authorization)
        }
    }

    func testModernAndSpotlightReserveChaptersWithoutExpandingRestrictedDetails() {
        let loaded: Set<NativeTitleSection> = [.chapters]
        for style in [NativeDetailStyle.modern, .spotlight] {
            XCTAssertEqual(NativeTitleSection.available(for: style, itemType: "Movie", loaded: loaded,
                allowsExpandedInformation: true), [.chapters])
            XCTAssertTrue(NativeTitleSection.available(for: style, itemType: "Movie", loaded: loaded,
                allowsExpandedInformation: false).isEmpty)
        }
        XCTAssertEqual(NativeTitleSection.available(for: .frost, itemType: "Movie", loaded: loaded,
            allowsExpandedInformation: true), [.overview, .details])
    }

    private func server(kind: ServerKind, prefix: String) throws -> MediaServer {
        let url = try XCTUnwrap(URL(string: "https://fixture.example/\(prefix)"))
        return MediaServer(session: ServerSession(baseURL: url, serverName: prefix, kind: kind,
            userID: "viewer", userName: "Viewer", token: "\(prefix)-token", deviceID: "native"))
    }

    private func query(_ url: URL) -> [String: String] {
        (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).reduce(into: [:]) {
            $0[$1.name] = $1.value
        }
    }
}
