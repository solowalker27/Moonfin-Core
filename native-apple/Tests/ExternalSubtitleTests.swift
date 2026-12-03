import AVFoundation
import XCTest
@testable import MoonfinNative

final class ExternalSubtitleTests: XCTestCase {
    // test/playback/subtitle_cues_test.dart
    func testTrackEventsPreserveOverlapsAndUseHalfOpenMediaTimes() throws {
        let cues = try PlaybackSubtitleCues.decodeEvents(Data("""
        {"TrackEvents":[
          {"StartPositionTicks":25000000,"EndPositionTicks":40000000,"Text":"<i>Second</i>"},
          {"StartPositionTicks":15000000,"EndPositionTicks":30000000,"Text":"<b>One</b>\\\\NTwo &amp; three"},
          {"StartPositionTicks":"bad","EndPositionTicks":30000000,"Text":"Ignore"},
          {"StartPositionTicks":33000000,"EndPositionTicks":34000000,"Text":"<i></i>"},
          {"StartPositionTicks":40000000,"EndPositionTicks":40000000,"Text":"Ignore"}
        ]}
        """.utf8))

        XCTAssertNil(cues.text(at: 1.49))
        XCTAssertEqual(cues.text(at: 1.5), "One\nTwo & three")
        XCTAssertEqual(cues.text(at: 2.5), "One\nTwo & three\nSecond")
        XCTAssertEqual(cues.text(at: 3), "Second")
        XCTAssertNil(cues.text(at: 4))
        XCTAssertNil(cues.text(at: .nan))
    }

    // test/playback/backend_payload_external_subtitles_test.dart
    func testDirectPlayKeepsSupportedExternalTracksOnTheResolvedVersion() async throws {
        let baseURL = try XCTUnwrap(URL(string: "https://media.example.net/jellyfin"))
        let request = PlaybackRequest(
            title: "Film", itemID: "film", serverURL: baseURL, userID: "viewer", authorization: "test-auth",
            accessToken: "token", usesJellyfinEDL: false, mediaSourceID: "direct", serverKind: .jellyfin
        )
        let server = PlaybackServer(request: request, baseURL: baseURL, transport: { http in
            let url = try XCTUnwrap(http.url)
            XCTAssertEqual(http.value(forHTTPHeaderField: "Authorization"), "test-auth")
            XCTAssertEqual(url.path, "/jellyfin/Items/film/PlaybackInfo")
            let body = try XCTUnwrap(http.httpBody)
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let deviceProfile = try XCTUnwrap(payload["DeviceProfile"] as? [String: Any])
            let profiles = try XCTUnwrap(deviceProfile["SubtitleProfiles"] as? [[String: String]])
            XCTAssertTrue(profiles.contains { $0["Format"] == "srt" && $0["Method"] == "External" })
            XCTAssertTrue(profiles.contains { $0["Format"] == "vtt" && $0["Method"] == "External" })
            XCTAssertTrue(profiles.contains { $0["Format"] == "pgs" && $0["Method"] == "Encode" })
            return (Data("""
            {"PlaySessionId":"session","MediaSources":[
                {"Id":"other","SupportsDirectPlay":true,"MediaStreams":[
                    {"Type":"Subtitle","Index":2,"Codec":"srt","IsExternal":true,"DisplayTitle":"Other edition"}]},
                {"Id":"Direct","SupportsDirectPlay":true,"MediaStreams":[
                    {"Type":"Subtitle","Index":3,"Codec":"srt","IsExternal":true,"DisplayTitle":"English (SDH)"},
                    {"Type":"Subtitle","Index":4,"Codec":"pgssub","IsExternal":true},
                    {"Type":"Subtitle","Index":5,"Codec":"subrip","IsExternal":false},
                    {"Type":"Subtitle","Index":6,"Codec":"webvtt","IsExternal":true,"Language":"fra"},
                    {"Type":"Subtitle","Index":"bad","Codec":"srt","IsExternal":true}]}
            ]}
            """.utf8), try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
        })

        let stream = try await server.resolve()
        XCTAssertEqual(stream.method, "DirectPlay")
        XCTAssertEqual(stream.sourceID, "Direct")
        XCTAssertEqual(stream.externalSubtitles.map(\.id), [3, 6])
        XCTAssertEqual(stream.externalSubtitles.first?.title, "English (SDH)")
    }

    // test/playback/subtitle_cue_loader_test.dart
    func testAuthenticatedTrackEventsAreRequestedFromTheResolvedPlaybackSource() async throws {
        let baseURL = try XCTUnwrap(URL(string: "https://media.example.net/emby"))
        let client = PlaybackSubtitleClient(
            baseURL: baseURL, authorization: "Emby test-auth", itemID: "film", mediaSourceID: "blue ray",
            transport: { request in
                let url = try XCTUnwrap(request.url)
                XCTAssertEqual(url.path, "/emby/Videos/film/blue ray/Subtitles/4/Stream.js")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Emby test-auth")
                XCTAssertNil(url.query)
                return (Data("""
                {"TrackEvents":[{"StartPositionTicks":10000000,"EndPositionTicks":30000000,"Text":"Test cue"}]}
                """.utf8), try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
            }
        )
        let cues = try await client.load(trackID: 4)
        XCTAssertEqual(cues.text(at: 2), "Test cue")
    }

    @MainActor
    func testAVPlayerRecalculatesExternalCaptionsAfterSeekingAcrossAnEdit() async throws {
        let media = try XCTUnwrap(Bundle.main.url(forResource: "Demo", withExtension: "mp4"))
        let request = PlaybackRequest(
            title: "Film", itemID: "film", serverURL: nil, userID: "", authorization: "", accessToken: "",
            usesJellyfinEDL: false, runtimeTicks: 180_000_000, localURL: media
        )
        let player = NativePlayerSession(request: request, editLoader: { _, _ in
            try EdlPlaybackPolicy.parse("5 7 0")
        })
        defer { player.stop() }
        await player.start()
        player.player.pause()
        player.setExternalSubtitle(try PlaybackSubtitleCues.decodeEvents(Data("""
        {"TrackEvents":[
            {"StartPositionTicks":0,"EndPositionTicks":30000000,"Text":"Start"},
            {"StartPositionTicks":50000000,"EndPositionTicks":70000000,"Text":"Skipped"},
            {"StartPositionTicks":70000000,"EndPositionTicks":85000000,"Text":"After cut"}
        ]}
        """.utf8)))

        XCTAssertEqual(player.subtitleText, "Start")
        await player.seekFromNavigation(to: 5.5)
        XCTAssertEqual(player.subtitleText, "After cut")
        await player.seekFromNavigation(to: 10)
        XCTAssertNil(player.subtitleText)
    }
}
