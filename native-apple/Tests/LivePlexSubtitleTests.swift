import AVFoundation
import Foundation
import XCTest
@testable import MoonfinNative

final class LivePlexSubtitleTests: XCTestCase {
    @MainActor
    func testPlexSidecarRendersDuringDirectAndUniversalHLSPlayback() async throws {
        let (server, film) = try await fixture()
        let credentials = server.session
        for transcode in [false, true] {
            let request = PlaybackRequest(
                title: film.name, itemID: film.id, serverURL: credentials.baseURL, userID: credentials.userID,
                authorization: credentials.authorization, accessToken: credentials.token, usesJellyfinEDL: false,
                resumeTicks: 30_000_000, runtimeTicks: film.runtimeTicks, deviceID: credentials.deviceID, serverKind: .plex
            )
            let playback = NativePlayerSession(request: request, startsPaused: true)
            defer { playback.stop() }
            await playback.start(transcode: transcode)
            if let prompt = playback.prompt { throw PlaybackFailure(prompt.message) }
            let item = try XCTUnwrap(playback.player.currentItem)
            let asset = try XCTUnwrap(item.asset as? AVURLAsset)
            XCTAssertEqual(asset.url.pathExtension, transcode ? "m3u8" : "mp4")

            let english = try XCTUnwrap(playback.externalSubtitleTracks.first { $0.title.localizedCaseInsensitiveContains("English") })
            playback.selectExternalSubtitle(english.id)
            try await waitForCaption(playback) { playback.subtitleText == "Plex fixture English" }
            let french = try XCTUnwrap(playback.externalSubtitleTracks.first { $0.title.localizedCaseInsensitiveContains("French") })
            playback.selectSecondaryExternalSubtitle(french.id)
            try await waitForCaption(playback) {
                playback.subtitleText == "Plex fixture English" && playback.secondarySubtitleText == "Plex fixture French"
            }
            await playback.seekFromNavigation(to: 14)
            XCTAssertNil(playback.subtitleText)
            XCTAssertNil(playback.secondarySubtitleText)
        }
    }

    @MainActor
    func testPlexUniversalHLSUsesServerSelectedEmbeddedSubtitle() async throws {
        let (server, film) = try await fixture()
        let credentials = server.session
        let response = try await server.send(server.request(for: .detail(film.id)))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: response) as? [String: Any])
        let container = try XCTUnwrap(root["MediaContainer"] as? [String: Any])
        let media = try XCTUnwrap((container["Metadata"] as? [[String: Any]])?.first?["Media"] as? [[String: Any]])
        let part = try XCTUnwrap((media.first?["Part"] as? [[String: Any]])?.first)
        let partID = try XCTUnwrap(part["id"] as? Int)
        let streams = try XCTUnwrap(part["Stream"] as? [[String: Any]])
        let embedded = try XCTUnwrap(streams.first { $0["streamType"] as? Int == 3 && $0["key"] == nil })
        let streamID = try XCTUnwrap(embedded["id"] as? Int)

        func setSelection(_ id: Int) async throws {
            let url = try PlexCatalog.url(base: credentials.baseURL, path: "/library/parts/\(partID)", query: [
                URLQueryItem(name: "subtitleStreamID", value: String(id)),
                URLQueryItem(name: "allParts", value: "1")
            ])
            var request = URLRequest(url: url)
            request.httpMethod = "PUT"
            PlexLinkClient.configure(&request, deviceID: credentials.deviceID, token: credentials.token)
            _ = try await server.send(request)
        }
        try await setSelection(streamID)
        do {
            let request = PlaybackRequest(
                title: film.name, itemID: film.id, serverURL: credentials.baseURL, userID: credentials.userID,
                authorization: credentials.authorization, accessToken: credentials.token, usesJellyfinEDL: false,
                runtimeTicks: film.runtimeTicks, deviceID: credentials.deviceID, serverKind: .plex
            )
            let playback = NativePlayerSession(request: request)
            defer { playback.stop() }
            await playback.start(transcode: true)
            try await waitForCaption(playback) { playback.player.currentTime().seconds > 1.6 }
            let item = try XCTUnwrap(playback.player.currentItem)
            let asset = try XCTUnwrap(item.asset as? AVURLAsset)
            let url = try XCTUnwrap(URLComponents(url: asset.url, resolvingAgainstBaseURL: false))
            XCTAssertEqual(url.queryItems?.first(where: { $0.name == "subtitles" })?.value, "burn")
        } catch {
            try? await setSelection(0)
            throw error
        }
        try await setSelection(0)
    }

    private func fixture() async throws -> (MediaServer, MediaItem) {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_LIVE_PLEX_SUBTITLES_URL"],
              let address = URL(string: input), address.host() == "127.0.0.1" else {
            throw XCTSkip("Run this test against the opt-in loopback Plex subtitle fixture.")
        }
        let credentials = ServerSession(baseURL: address, serverName: "Plex Fixture", kind: .plex,
                                        userID: "fixture", userName: "Fixture", token: "", deviceID: "moonfin-plex-subtitles")
        let server = MediaServer(session: credentials)
        let libraries = try await server.page(.libraries)
        let library = try XCTUnwrap(libraries.items.first { $0.name == "Moonfin Plex Subtitles" })
        let items = try await server.page(.items(parentID: library.id, startIndex: 0, sort: .title, filter: .all))
        let film = try XCTUnwrap(items.items.first { $0.name == "Moonfin Subtitle Fixture" })
        return (server, try await server.item(film.id))
    }

    @MainActor
    private func waitForCaption(_ playback: NativePlayerSession, condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(15)
        while clock.now < deadline {
            if let prompt = playback.prompt { throw PlaybackFailure(prompt.message) }
            if let error = playback.subtitleError { throw PlaybackFailure(error) }
            if condition() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("The Plex caption or stream did not become ready.")
    }
}
