import AVFoundation
import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class ProviderPlaybackMarkerTests: XCTestCase {
    // packages/server_plex/test/plex_items_api_test.dart and lib/data/services/media_segment_service.dart
    func testPlexMarkersUseTheWholeMovieClockAndSeekIntoTheAuthorizedNextPart() async throws {
        let base = try fixture("PLEX").appending(path: "plex")
        let playback = NativePlayerSession(request: request(.plex, base: base, itemID: "81", sourceID: "800", position: 17))
        defer { playback.stop() }
        await playback.start()
        let originalReport = try XCTUnwrap(playback.resolvedPlaySessionID)
        XCTAssertEqual(try assetURL(of: playback).path(), "/plex/library/parts/810/clip.mp4")
        try await wait("Plex's authenticated Intro did not become available inside its source interval.") {
            playback.marker?.range == 16..<25 && playback.marker?.title == "Skip Intro"
        }
        await playback.skipMarker()
        try await wait("The Plex Intro did not land on the next part’s original source clock.") {
            abs(playback.navigationPosition - 25) < 0.5 && playback.marker == nil
        }
        XCTAssertEqual(try assetURL(of: playback).path(), "/plex/library/parts/811/clip.mp4")
        XCTAssertEqual(playback.player.currentTime().seconds, 5, accuracy: 0.6)
        XCTAssertEqual(playback.resolvedPlaySessionID, originalReport)

        await playback.seekFromNavigation(to: 27)
        XCTAssertNil(playback.marker, "The shipped profile leaves commercials disabled.")
        await playback.seekFromNavigation(to: 30)
        try await wait("An authorized partial Plex credits range did not offer its prompt.") {
            playback.marker?.range == 29..<34 && playback.marker?.title == "Skip Credits"
        }
        await playback.skipMarker()
        XCTAssertFalse(playback.isFinished)
        XCTAssertEqual(playback.navigationPosition, 34, accuracy: 0.55)
        XCTAssertEqual(playback.resolvedPlaySessionID, originalReport)

        await playback.seekFromNavigation(to: 4.5)
        XCTAssertNil(playback.marker, "A bookmark, malformed record or one-second Ask segment must not offer a prompt.")
        await playback.seekFromNavigation(to: 36)
        try await wait("Plex’s terminal credits did not offer a prompt.") { playback.marker?.range == 35..<40 }
        await playback.skipMarker()
        XCTAssertTrue(playback.isFinished)
        await playback.stopAndWaitForReporting()
        let completed = try await plexEvents(from: base)
        let mine = completed.filter { $0.item == "81" }
        XCTAssertEqual(mine.filter { $0.kind == "markers" }.count, 1)
        let stops = mine.filter { $0.kind == "stopped" }
        XCTAssertEqual(stops.count, 1)
        XCTAssertEqual(stops.first?.time, 40_000)
        XCTAssertEqual(stops.first?.session, originalReport)
    }

    // packages/server_emby/test/emby_items_api_test.dart and packages/server_emby/lib/src/api/emby_items_api.dart
    func testEmbyUsesTheSelectedVersionAndFallsBackToItsNextChapterForIntroEnd() async throws {
        let base = try fixture("EMBY").appending(path: "scope")
        let playback = NativePlayerSession(request: request(.emby, base: base, itemID: "episode-current",
                                                             sourceID: "source-episode-current", position: 4))
        defer { playback.stop() }
        await playback.start()
        let original = try XCTUnwrap(playback.player.currentItem)
        let url = try assetURL(of: playback)
        let parameters = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(parameters.first { $0.name == "MediaSourceId" }?.value, "source-episode-current")

        try await wait("Emby’s selected source Intro did not use its next valid chapter.") {
            playback.marker?.range == 2..<8 && playback.marker?.title == "Skip Intro"
        }
        await playback.skipMarker()
        XCTAssertTrue(playback.player.currentItem === original)
        XCTAssertFalse(playback.isFinished)
        XCTAssertEqual(playback.navigationPosition, 8, accuracy: 0.55)
        let sourceItems = try await embyEvents(from: base)
        XCTAssertEqual(sourceItems.first { $0.event == "negotiate" }?.source, "source-episode-current")

        await playback.seekFromNavigation(to: 112)
        try await wait("The selected Emby credits marker did not use the exact source runtime.") {
            playback.marker?.range == 111..<120 && playback.marker?.title == "Skip Credits"
        }
        await playback.skipMarker()
        XCTAssertTrue(playback.isFinished)
        await playback.stopAndWaitForReporting()
        let stop = try await embyEvents(from: base).filter { $0.event == "stop" }
        XCTAssertEqual(stop.count, 1)
        XCTAssertEqual(stop.first?.ticks, 1_200_000_000)
    }

    func testEmbyUsesNamedItemChapterMarkersWhenOnlyTheCurrentSourceIsAvailable() async throws {
        let base = try fixture("EMBY_FLAT").appending(path: "scope")
        let playback = NativePlayerSession(request: request(.emby, base: base, itemID: "episode-current",
                                                             sourceID: "source-episode-current", position: 4))
        defer { playback.stop() }
        await playback.start()
        try await wait("The item-scoped Emby Intro did not match the active source’s clock.") {
            playback.marker?.range == 2..<11
        }
        await playback.skipMarker()
        XCTAssertEqual(playback.navigationPosition, 11, accuracy: 0.55)
        await playback.stopAndWaitForReporting()
    }

    func testDeniedOrForeignProviderMarkerMetadataLeavesGenuinePlaybackRunning() async throws {
        let plex = try fixture("PLEX").appending(path: "plex")
        for key in ["82", "83", "84"] {
            let player = NativePlayerSession(request: request(.plex, base: plex, itemID: key, sourceID: "800", position: 17))
            defer { player.stop() }
            await player.start()
            try await wait("The playable Plex part did not survive its marker response.") {
                player.player.currentItem?.status == .readyToPlay && player.navigationPosition > 17
            }
            try await waitForLookup {
                try await self.plexEvents(from: plex).contains { $0.kind == "markers" && $0.item == key }
            }
            XCTAssertNil(player.marker)
            XCTAssertNil(player.prompt)
            await player.stopAndWaitForReporting()
        }

        let emby = try fixture("EMBY_DENIED").appending(path: "scope")
        let player = NativePlayerSession(request: request(.emby, base: emby, itemID: "episode-current",
                                                          sourceID: "source-episode-current", position: 4))
        defer { player.stop() }
        await player.start()
        try await wait("Emby playback did not survive its denied Chapters response.") {
            player.player.currentItem?.status == .readyToPlay && player.navigationPosition > 4
        }
        try await waitForLookup {
            try await self.embyEvents(from: emby).contains { $0.event == "markers" && $0.item == "episode-current" }
        }
        XCTAssertNil(player.marker)
        XCTAssertNil(player.prompt)
        await player.stopAndWaitForReporting()
    }

    private func request(_ kind: ServerKind, base: URL, itemID: String, sourceID: String, position: Int64) -> PlaybackRequest {
        let plex = kind == .plex
        let account = ServerSession(baseURL: base, serverName: "Provider Marker Fixture", kind: kind,
                                    userID: plex ? "viewer" : "fixture", userName: "Fixture Viewer",
                                    token: plex ? "plex-episode-viewer-token" : "scope-fixture-token",
                                    deviceID: plex ? "plex-episode-browser" : "emby-marker-fixture")
        return PlaybackRequest(title: "Marker Fixture", itemID: itemID, serverURL: base, userID: account.userID,
                               authorization: account.authorization, accessToken: account.token, usesJellyfinEDL: false,
                               resumeTicks: position * 10_000_000, mediaSourceID: sourceID, deviceID: account.deviceID,
                               supportsMediaSegments: true, serverKind: kind, accountID: account.accountID)
    }

    private func assetURL(of player: NativePlayerSession) throws -> URL {
        try XCTUnwrap(player.player.currentItem?.asset as? AVURLAsset).url
    }

    private func fixture(_ provider: String) throws -> URL {
        let name = "MOONFIN_PROVIDER_MARKER_\(provider)_URL"
        guard let value = ProcessInfo.processInfo.environment[name], let url = URL(string: value), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run the disposable provider marker fixture.")
        }
        return url
    }

    private func wait(_ message: String, until condition: () -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(9)
        repeat {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(75))
        } while ContinuousClock.now < limit
        throw PlaybackFailure(message)
    }

    private func waitForLookup(_ condition: () async throws -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(4)
        repeat {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(75))
        } while ContinuousClock.now < limit
        throw PlaybackFailure("The authenticated marker metadata route was not requested.")
    }

    private func plexEvents(from base: URL) async throws -> [PlexEvent] {
        let (data, _) = try await URLSession.shared.data(from: base.appending(path: "fixture/state"))
        return try JSONDecoder().decode(PlexReceipt.self, from: data).events
    }

    private func embyEvents(from base: URL) async throws -> [EmbyEvent] {
        let (data, _) = try await URLSession.shared.data(from: base.deletingLastPathComponent().appending(path: "episode-browser-state"))
        return try JSONDecoder().decode(EmbyReceipt.self, from: data).events
    }

    private struct PlexEvent: Decodable {
        let kind: String
        let item: String?
        let session: String?
        let time: Int?
    }

    private struct PlexReceipt: Decodable {
        let events: [PlexEvent]
    }

    private struct EmbyEvent: Decodable {
        let event: String
        let item: String
        let ticks: Int64?
        let source: String?
    }

    private struct EmbyReceipt: Decodable {
        let events: [EmbyEvent]
    }
}
