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

    @MainActor
    func testPlexSwitchesEmbeddedSubtitlesAndKeepsPausedEditedPlaybackPosition() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_RUN_LIVE_PLEX_BURNED_SWITCH"] == "1" else {
            throw XCTSkip("Run with the disposable Plex fixture containing two embedded tracks.")
        }
        let (server, film) = try await fixture()
        let credentials = server.session
        let request = PlaybackRequest(
            title: film.name, itemID: film.id, serverURL: credentials.baseURL, userID: credentials.userID,
            authorization: credentials.authorization, accessToken: credentials.token, usesJellyfinEDL: false,
            runtimeTicks: film.runtimeTicks, deviceID: credentials.deviceID, serverKind: .plex
        )
        let edits = try EdlPlaybackPolicy.parse("1 2 0\n4 8 1\n")
        let trace = PlaybackTrace()
        let playback = NativePlayerSession(request: request, serverFactory: { request, baseURL in
            var server = PlaybackServer(request: request, baseURL: baseURL)
            server.plexTransport = { request in
                await trace.record(request)
                return try await MediaServer.sendRequest(request)
            }
            return server
        }, editLoader: { _, _ in edits })
        defer { playback.stop() }
        await playback.start(transcode: true)
        try await waitForCaption(playback) { playback.player.currentItem?.status == .readyToPlay }
        let logicalSession = try XCTUnwrap(playback.resolvedPlaySessionID)
        let english = try XCTUnwrap(playback.burnedSubtitleTracks.first { $0.title.localizedCaseInsensitiveContains("English") })
        let french = try XCTUnwrap(playback.burnedSubtitleTracks.first { $0.title.localizedCaseInsensitiveContains("French") })
        playback.player.pause()
        await playback.seekFromNavigation(to: 5)
        XCTAssertTrue(playback.player.isMuted)
        let first = try XCTUnwrap(playback.player.currentItem)
        let before = try XCTUnwrap(first.asset as? AVURLAsset).url

        try await playback.switchBurnedSubtitle(english.id)
        let englishItem = try XCTUnwrap(playback.player.currentItem)
        try await waitForCaption(playback) { englishItem.status == .readyToPlay }
        XCTAssertEqual(playback.selectedBurnedSubtitleID, english.id)
        XCTAssertEqual(playback.player.rate, 0)
        XCTAssertEqual(playback.navigationPosition, 5, accuracy: 0.5)
        XCTAssertTrue(playback.player.isMuted)
        XCTAssertFalse(first === englishItem)

        try await playback.switchBurnedSubtitle(french.id)
        let frenchItem = try XCTUnwrap(playback.player.currentItem)
        try await waitForCaption(playback) { frenchItem.status == .readyToPlay }
        XCTAssertEqual(playback.selectedBurnedSubtitleID, french.id)
        XCTAssertEqual(playback.resolvedPlaySessionID, logicalSession)
        XCTAssertEqual(playback.navigationPosition, 5, accuracy: 0.5)
        XCTAssertTrue(playback.player.isMuted)
        let englishURL = try XCTUnwrap(englishItem.asset as? AVURLAsset).url
        let frenchURL = try XCTUnwrap(frenchItem.asset as? AVURLAsset).url
        XCTAssertNotEqual(englishURL, frenchURL)

        playback.player.play()
        try await waitForCaption(playback) { playback.navigationPosition > 5.1 }
        let beforeTurningOff = playback.navigationPosition
        try await playback.switchBurnedSubtitle(nil)
        try await waitForCaption(playback) { playback.player.rate > 0 }
        XCTAssertGreaterThanOrEqual(playback.navigationPosition, beforeTurningOff - 0.25)
        playback.player.pause()
        XCTAssertNil(playback.selectedBurnedSubtitleID)
        XCTAssertEqual(playback.resolvedPlaySessionID, logicalSession)
        let current = try XCTUnwrap(playback.player.currentItem)
        let offURL = try XCTUnwrap(current.asset as? AVURLAsset).url
        XCTAssertNotEqual(offURL, before)
        let expectedEncoders = Set([before, englishURL, frenchURL, offURL].compactMap { url in
            URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "session" }?.value
        })
        XCTAssertEqual(expectedEncoders.count, 4)
        await playback.seekFromNavigation(to: 1.5)
        XCTAssertEqual(playback.navigationPosition, 2, accuracy: 0.5)
        XCTAssertFalse(playback.player.isMuted)

        let beforeStop = await trace.timeline
        XCTAssertTrue(beforeStop.contains { $0.state == "paused" })
        XCTAssertFalse(beforeStop.contains { $0.state == "stopped" })
        playback.stop()
        let deadline = ContinuousClock.now + .seconds(10)
        repeat {
            let events = await trace.timeline
            let stoppedEncoders = await trace.stoppedEncoders
            if events.last?.state == "stopped", stoppedEncoders.count >= expectedEncoders.count {
                XCTAssertEqual(events.filter { $0.state == "stopped" }.count, 1)
                XCTAssertTrue(events.allSatisfy { $0.session == logicalSession })
                XCTAssertEqual(stoppedEncoders.count, expectedEncoders.count)
                XCTAssertEqual(Set(stoppedEncoders), expectedEncoders)
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        XCTFail("Plex did not receive a final timeline stop and one release for each encoder.")
    }

    private actor PlaybackTrace {
        struct Event: Sendable {
            let state: String?
            let session: String?
        }

        private(set) var timeline: [Event] = []
        private(set) var stoppedEncoders: [String] = []

        func record(_ request: URLRequest) {
            guard let url = request.url else { return }
            let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            if url.path.hasSuffix("/:/timeline") {
                timeline.append(Event(state: fields?.first { $0.name == "state" }?.value,
                                      session: fields?.first { $0.name == "X-Plex-Session-Identifier" }?.value))
            } else if url.path.hasSuffix("/transcode/universal/stop"), let session = fields?.first(where: { $0.name == "session" })?.value {
                stoppedEncoders.append(session)
            }
        }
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
