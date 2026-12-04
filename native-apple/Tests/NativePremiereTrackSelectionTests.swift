import Foundation
import XCTest
@testable import MoonfinNative

final class NativePremiereTrackSelectionTests: XCTestCase {
    // Flutter passes the selected source and its stream indices together when opening playback.
    func testChangingVersionClearsBothSelectionsAndRejectsCrossVersionIndices() {
        var selection = PlaybackTrackSelection()
        selection.changeSource(to: "alternate")
        selection.audioIndex = 2
        selection.subtitles = .track(4)
        selection.changeSource(to: "alternate")
        XCTAssertEqual(selection.validated(for: "alternate", audio: [1, 2], subtitles: [3, 4])?.audioIndex, 2)
        XCTAssertEqual(selection.validated(for: "alternate", audio: [], subtitles: [4])?.subtitles, .track(4))
        XCTAssertNil(selection.validated(for: "different", audio: [2], subtitles: [4]))
        XCTAssertNil(selection.validated(for: "alternate", audio: [1], subtitles: [3]))

        selection.changeSource(to: "standard")
        XCTAssertNil(selection.audioIndex)
        XCTAssertEqual(selection.subtitles, .automatic)
        selection.changeSource(to: "alternate")
        XCTAssertNil(selection.validated(for: "alternate", audio: [2], subtitles: [4]))
    }

    func testOffDoesNotDependOnTheSourceHavingAnEmbeddedSubtitleIndex() {
        var selection = PlaybackTrackSelection()
        selection.changeSource(to: "alternate")
        selection.subtitles = .off
        XCTAssertEqual(selection.validated(for: "alternate", audio: [], subtitles: [])?.subtitles, .off)
        XCTAssertEqual(selection.subtitles.serverIndex, -1)
        selection.subtitles = .automatic
        XCTAssertNil(selection.subtitles.serverIndex)
    }

    func testAuthenticatedProvidersPinTheSelectedSourceAndPassZeroAudioAndOff() async throws {
        var selection = PlaybackTrackSelection()
        selection.changeSource(to: "alternate")
        selection.audioIndex = 0
        selection.subtitles = .off
        for kind in [ServerKind.jellyfin, .emby] {
            let server = try fixture(kind: kind, selection: selection, responseSource: "alternate") { fields in
                XCTAssertEqual(fields["MediaSourceId"] as? String, "alternate")
                XCTAssertEqual(fields["AudioStreamIndex"] as? Int, 0)
                XCTAssertEqual(fields["SubtitleStreamIndex"] as? Int, -1)
                XCTAssertEqual(fields["EnableDirectPlay"] as? Bool, false)
                XCTAssertEqual(fields["EnableDirectStream"] as? Bool, false)
                XCTAssertNil(fields["AlwaysBurnInSubtitleWhenTranscoding"])
            }
            let stream = try await server.resolve()
            XCTAssertEqual(stream.sourceID, "alternate")
            XCTAssertEqual(stream.method, "Transcode")
            let query = URLComponents(url: stream.url, resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(query?.first { $0.name == "AudioStreamIndex" }?.value, "0")
            XCTAssertEqual(query?.first { $0.name == "SubtitleStreamIndex" }?.value, "-1")
            XCTAssertNil(query?.first { $0.name == "StartTimeTicks" })
        }
    }

    func testSpecificSubtitleUsesProviderEncodingAndLeavesAudioAutomatic() async throws {
        var selection = PlaybackTrackSelection()
        selection.changeSource(to: "alternate")
        selection.subtitles = .track(4)
        let server = try fixture(kind: .jellyfin, selection: selection, responseSource: "alternate") { fields in
            XCTAssertNil(fields["AudioStreamIndex"])
            XCTAssertEqual(fields["SubtitleStreamIndex"] as? Int, 4)
            XCTAssertEqual(fields["AlwaysBurnInSubtitleWhenTranscoding"] as? Bool, true)
            let profile = try XCTUnwrap(fields["DeviceProfile"] as? [String: Any])
            let subtitles = try XCTUnwrap(profile["SubtitleProfiles"] as? [[String: String]])
            XCTAssertFalse(subtitles.isEmpty)
            XCTAssertTrue(subtitles.allSatisfy { $0["Method"] == "Encode" })
        }
        let stream = try await server.resolve()
        XCTAssertEqual(stream.method, "Transcode")
    }

    func testOverrideForAnotherSourceDoesNotChangeExistingDirectPlayback() async throws {
        var selection = PlaybackTrackSelection()
        selection.changeSource(to: "alternate")
        selection.audioIndex = 2
        selection.subtitles = .off
        let server = try fixture(kind: .jellyfin, selection: selection, responseSource: "standard") { fields in
            XCTAssertEqual(fields["MediaSourceId"] as? String, "standard")
            XCTAssertNil(fields["AudioStreamIndex"])
            XCTAssertNil(fields["SubtitleStreamIndex"])
            XCTAssertEqual(fields["EnableDirectPlay"] as? Bool, true)
        }
        let stream = try await server.resolve(sourceID: "standard")
        XCTAssertEqual(stream.sourceID, "standard")
        XCTAssertEqual(stream.method, "DirectPlay")
    }

    func testProviderCannotSilentlyOfferDirectPlaybackForAnExplicitChoice() async throws {
        var selection = PlaybackTrackSelection()
        selection.changeSource(to: "alternate")
        selection.audioIndex = 2
        let server = try fixture(kind: .jellyfin, selection: selection, responseSource: "alternate", givesTranscode: false) { _ in }
        do {
            _ = try await server.resolve()
            XCTFail("A direct file cannot establish that the provider applied the chosen audio index.")
        } catch let error as PlaybackFailure {
            XCTAssertTrue(error.message.contains("tracks"))
        }
    }

    func testAProviderURLCannotSubstituteAnotherSelectedAudioIndex() async throws {
        var selection = PlaybackTrackSelection()
        selection.changeSource(to: "alternate")
        selection.audioIndex = 2
        let server = try fixture(kind: .jellyfin, selection: selection, responseSource: "alternate",
            transcodePath: "/Videos/movie/main.m3u8?AudioStreamIndex=1") { _ in }
        do {
            _ = try await server.resolve()
            XCTFail("A conflicting provider URL cannot be played as the requested audio.")
        } catch let error as PlaybackFailure {
            XCTAssertTrue(error.message.contains("tracks"))
        }
    }

    private func fixture(kind: ServerKind, selection: PlaybackTrackSelection, responseSource: String, givesTranscode: Bool = true,
                         transcodePath: String = "/Videos/movie/main.m3u8?StartTimeTicks=50000000",
                         verify: @escaping @Sendable ([String: Any]) throws -> Void) throws -> PlaybackServer {
        let base = try XCTUnwrap(URL(string: "https://fixture.example/media"))
        let request = PlaybackRequest(title: "Fixture", itemID: "movie", serverURL: base, userID: "viewer",
            authorization: "MediaBrowser Token=fixture-token", accessToken: "fixture-token", usesJellyfinEDL: true,
            serverKind: kind, trackSelection: selection)
        return PlaybackServer(request: request, baseURL: base, transport: { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.path, "/media/Items/movie/PlaybackInfo")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "MediaBrowser Token=fixture-token")
            let body = try XCTUnwrap(request.httpBody)
            try verify(XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any]))
            var source: [String: Any] = ["Id": responseSource, "SupportsDirectPlay": true, "RunTimeTicks": 450_000_000]
            if givesTranscode { source["TranscodingUrl"] = transcodePath }
            return (try JSONSerialization.data(withJSONObject: ["MediaSources": [source], "PlaySessionId": "session"]),
                try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
        })
    }
}
