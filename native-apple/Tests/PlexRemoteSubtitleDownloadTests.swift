import AVFoundation
import Foundation
import XCTest
@testable import MoonfinNative

final class PlexRemoteSubtitleDownloadTests: XCTestCase {
    // packages/server_plex/test/plex_items_api_test.dart
    @MainActor
    func testSubtitleSearchUsesThePlexAccountAndTwoLetterLanguage() async throws {
        let trace = SearchFixture()
        let session = ServerSession(baseURL: try XCTUnwrap(URL(string: "https://media.example.invalid/plex")),
                                    serverName: "Plex Fixture", kind: .plex, userID: "viewer", userName: "Viewer",
                                    token: "plex-subtitle-token", deviceID: "fixture-client")
        let client = RemoteSubtitleDownloadClient(server: MediaServer(session: session), itemID: "77", sourceID: "2") {
            try await trace.response($0)
        }
        for language in ["eng", "fre"] {
            let result = try await client.search(language: language)
            XCTAssertEqual(result.map(\.id), ["901"])
            XCTAssertEqual(result.first?.provider, "OpenSubtitles")
            XCTAssertEqual(result.first?.format, "srt")
        }
        let requests = await trace.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["GET", "GET", "GET", "GET"])
        XCTAssertEqual(requests.map { $0.url?.path() }, [
            "/plex/", "/plex/library/metadata/77/subtitles", "/plex/", "/plex/library/metadata/77/subtitles",
        ])
        XCTAssertEqual(requests.compactMap { $0.url?.query() }, ["language=en", "language=fr"])
        XCTAssertTrue(requests.allSatisfy { $0.value(forHTTPHeaderField: "X-Plex-Token") == "plex-subtitle-token" })
        XCTAssertTrue(requests.allSatisfy { $0.value(forHTTPHeaderField: "X-Plex-Client-Identifier") == "fixture-client" })
    }

    @MainActor
    func testAuthenticatedDownloadActivatesTextFromTheActualPlexPartWithoutReplacingPlayback() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let raw = environment["MOONFIN_PLEX_REMOTE_SUBTITLE_FIXTURE_URL"],
              let address = URL(string: raw), address.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the strict Plex subtitle fixture.")
        }
        let account = ServerSession(baseURL: address, serverName: "Plex Fixture", kind: .plex, userID: "viewer",
                                    userName: "Viewer", token: "plex-subtitle-token", deviceID: "fixture-client")
        let playback = NativePlayerSession(request: PlaybackRequest(
            title: "Plex Subtitle Fixture", itemID: "77", serverURL: address, userID: account.userID,
            authorization: account.authorization, accessToken: account.token, usesJellyfinEDL: false,
            resumeTicks: 185_000_000, mediaSourceID: "2", runtimeTicks: 360_000_000,
            deviceID: account.deviceID, serverKind: .plex, accountID: account.accountID
        ))
        defer { playback.stop() }
        await playback.start()
        let item = try XCTUnwrap(playback.player.currentItem)
        let asset = try XCTUnwrap(item.asset as? AVURLAsset)
        XCTAssertEqual(asset.url.path(), "/plex/library/parts/22/fixture.mp4")
        XCTAssertGreaterThanOrEqual(playback.navigationPosition, 18.48)
        let originalSession = try XCTUnwrap(playback.resolvedPlaySessionID)
        let target = try XCTUnwrap(playback.remoteSubtitleTarget)
        let client = try XCTUnwrap(playback.remoteSubtitleClient(for: target))
        let results = try await client.search(language: "eng")
        let result = try XCTUnwrap(results.first)
        XCTAssertEqual(result.id, "901")
        let updated = try await client.download(result, delays: [.milliseconds(100), .milliseconds(250)]) {
            playback.remoteSubtitleTarget == target
        }
        let subtitle = try XCTUnwrap(updated)
        XCTAssertEqual(subtitle.track.plexSource?.path, "/library/streams/105")
        XCTAssertTrue(playback.selectDownloadedSubtitle(subtitle, for: target))

        let deadline = ContinuousClock.now + .seconds(8)
        while playback.subtitleText != "Caption from the selected Plex part" && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(playback.subtitleText, "Caption from the selected Plex part")
        XCTAssertTrue(playback.player.currentItem === item)
        XCTAssertEqual(playback.resolvedPlaySessionID, originalSession)
        let (data, _) = try await URLSession.shared.data(from: address.appending(path: "fixture/state"))
        let state = try JSONDecoder().decode(FixtureState.self, from: data)
        XCTAssertEqual(state.downloads, ["/library/streams/901"])
        XCTAssertEqual(state.captionStreams, ["/library/streams/105"])
        XCTAssertEqual(state.searchLanguages, ["en"])
        XCTAssertEqual(state.playingParts, [22])
        XCTAssertEqual(state.reportingSessions, [originalSession])
    }

    private struct FixtureState: Decodable {
        let downloads: [String]
        let captionStreams: [String]
        let searchLanguages: [String]
        let playingParts: [Int]
        let reportingSessions: [String]
    }

    private actor SearchFixture {
        private(set) var requests: [URLRequest] = []

        func response(_ request: URLRequest) throws -> Data {
            requests.append(request)
            switch request.url?.path() {
            case "/plex/":
                return Data(#"{"MediaContainer":{"allowSync":false}}"#.utf8)
            case "/plex/library/metadata/77/subtitles":
                return Data(#"""
                    {"MediaContainer":{"Stream":[
                        {"id":901,"title":"Fixture English","languageCode":"eng","format":"srt","providerTitle":"OpenSubtitles"},
                        {"id":"901","title":"Duplicate","languageCode":"eng","format":"srt"},
                        {"title":"Missing ID","languageCode":"eng"},
                        {"id":"../private","title":"Untrusted path"}
                    ]}}
                    """#.utf8)
            default:
                throw MediaServerError.http(404)
            }
        }
    }
}
