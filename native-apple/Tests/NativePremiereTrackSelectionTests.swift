import Foundation
import XCTest
#if os(iOS)
import UIKit
#endif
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

    #if os(iOS)
    @MainActor
    func testPhoneDetailsPGSRejectsWrongEditionAndAmbiguousTracksBeforeLoadingMedia() async throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("iPhone playback only.") }
        let pgs = #"{"Type":"Subtitle","Index":4,"Codec":"pgssub","IsExternal":true,"Language":"spa"}"#
        let embedded = #"{"Type":"Subtitle","Index":4,"Codec":"pgssub","IsExternal":false,"Language":"spa"}"#
        let text = #"{"Type":"Subtitle","Index":4,"Codec":"subrip","IsExternal":true,"Language":"eng"}"#
        let audio = #"{"Type":"Audio","Index":2,"Codec":"aac","Language":"jpn"}"#
        let cases = [
            ("different", [pgs, audio], "The server did not provide the selected media source."),
            ("alternate", [embedded, audio], "The selected subtitle is unavailable."),
            ("alternate", [pgs, pgs, audio], "The selected subtitle is unavailable."),
            ("alternate", [pgs, text, audio], "The selected subtitle is unavailable."),
            ("alternate", [pgs, audio, audio], "The selected audio track is unavailable."),
        ]

        var selection = PlaybackTrackSelection()
        selection.changeSource(to: "alternate")
        selection.audioIndex = 2
        selection.subtitles = .track(4)
        selection.prefersNativeJellyfinExternalPGS = true
        for (source, streams, error) in cases {
            let server = try fixture(kind: .jellyfin, selection: selection, responseSource: source,
                                     givesTranscode: false, mediaStreams: "[" + streams.joined(separator: ",") + "]") { fields in
                XCTAssertTrue(fields["EnableDirectPlay"] as? Bool == true)
                XCTAssertNil(fields["AudioStreamIndex"])
                XCTAssertNil(fields["SubtitleStreamIndex"])
            }
            var request = server.request
            request.mediaSourceID = "alternate"
            let player = NativePlayerSession(request: request, serverFactory: { request, url in
                PlaybackServer(request: request, baseURL: url, transport: server.transport)
            }, editLoader: { _, _ in
                XCTFail("An unverified choice must fail before loading EDL, media, or a subtitle.")
                throw PlaybackFailure("Unexpected playback preparation.")
            })
            await player.start()
            XCTAssertEqual(player.prompt?.message, error)
            XCTAssertNil(player.player.currentItem)
            player.stop()
        }
    }

    func testPhoneDetailsPGSStillUsesTheExplicitTrackFallbackWhenTheOriginalIsUnsupported() async throws {
        var selection = PlaybackTrackSelection()
        selection.changeSource(to: "alternate")
        selection.audioIndex = 2
        selection.subtitles = .track(4)
        selection.prefersNativeJellyfinExternalPGS = true

        let pgs = #"[{"Type":"Subtitle","Index":4,"Codec":"pgssub","IsExternal":true,"Language":"spa"}]"#
        for (supportsDirectPlay, container) in [(false, "mp4"), (true, "mkv")] {
            var probe = try fixture(kind: .jellyfin, selection: selection, responseSource: "alternate",
                                    supportsDirectPlay: supportsDirectPlay, mediaStreams: pgs, container: container) { fields in
                XCTAssertTrue(fields["EnableDirectPlay"] as? Bool == true)
                XCTAssertNil(fields["AudioStreamIndex"])
                XCTAssertNil(fields["SubtitleStreamIndex"])
            }
            probe.allowsExternalJellyfinPGS = true
            let offered = try await probe.resolve(preferringNativeJellyfinSubtitle: true)
            XCTAssertEqual(offered.method, supportsDirectPlay ? "DirectPlay" : "Transcode")
            XCTAssertEqual(offered.sourceID, "alternate")
            XCTAssertTrue(offered.externalSubtitles.isEmpty)
        }

        let fallback = try fixture(kind: .jellyfin, selection: selection, responseSource: "alternate",
                                   supportsDirectPlay: false) { fields in
            XCTAssertEqual(fields["EnableDirectPlay"] as? Bool, false)
            XCTAssertEqual(fields["AudioStreamIndex"] as? Int, 2)
            XCTAssertEqual(fields["SubtitleStreamIndex"] as? Int, 4)
            XCTAssertEqual(fields["AlwaysBurnInSubtitleWhenTranscoding"] as? Bool, true)
        }
        let encoded = try await fallback.resolve()
        XCTAssertEqual(encoded.method, "Transcode")
        XCTAssertEqual(encoded.sourceID, "alternate")
        XCTAssertTrue(encoded.externalSubtitles.isEmpty)
    }
    #endif

    private func fixture(kind: ServerKind, selection: PlaybackTrackSelection, responseSource: String, givesTranscode: Bool = true,
                         transcodePath: String = "/Videos/movie/main.m3u8?StartTimeTicks=50000000",
                         supportsDirectPlay: Bool = true, mediaStreams: String? = nil, container: String = "mp4",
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
            var source: [String: Any] = ["Id": responseSource, "SupportsDirectPlay": supportsDirectPlay, "RunTimeTicks": 450_000_000]
            if let mediaStreams {
                source["Container"] = container
                source["MediaStreams"] = try JSONSerialization.jsonObject(with: Data(mediaStreams.utf8))
            }
            if givesTranscode { source["TranscodingUrl"] = transcodePath }
            return (try JSONSerialization.data(withJSONObject: ["MediaSources": [source], "PlaySessionId": "session"]),
                try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
        })
    }
}
