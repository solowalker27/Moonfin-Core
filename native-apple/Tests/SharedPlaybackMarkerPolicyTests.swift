import AVFoundation
import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class SharedPlaybackMarkerPolicyTests: XCTestCase {
    // lib/data/services/media_segment_service.dart and lib/data/utils/media_segment_actions.dart
    func testSkipTargetsRoundUpAfterTheLastSourceTick() async {
        let marker = PlaybackServer.Segment(type: "Outro", startTicks: 123_400_000, endTicks: 160_000_001)
        XCTAssertEqual(marker.skipTarget, 16.001, accuracy: 0.000_001)
    }

    func testLegacySiloAutoSkipsShortIntroAndRearmsOnlyAtTheDeliberateRewindBoundary() async throws {
        let base = try fixture("PLEX").appending(path: "plex")
        let restore = applyLegacyPreferences("intro:skip,recap:askToSkip,outro:doNothing")
        defer { restore() }
        var acceptedPositions: [Int64] = []
        var activity = 0
        let player = NativePlayerSession(request: request(.plex, base: base, position: 4), onPosition: {
            acceptedPositions.append($0)
        }, onActivity: {
            activity += 1
        })
        defer { player.stop() }
        await player.start()
        let sessionID = try XCTUnwrap(player.resolvedPlaySessionID)
        try await wait("Auto must skip the one-second Intro without presenting Ask UI.") {
            acceptedPositions.contains { abs($0 - 50_000_000) < 1_000_000 } && player.marker == nil
        }

        player.player.pause()
        try await Task.sleep(for: .milliseconds(150))
        let beforeExplicitSeek = activity
        await player.seekFromNavigation(to: 4.7)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(player.navigationPosition, 4.7, accuracy: 0.2)
        XCTAssertNil(player.marker)
        XCTAssertFalse(player.isFinished)

        await player.seekFromNavigation(to: 4)
        try await wait("An explicit rewind to the Intro start must rearm its automatic skip.") {
            abs(player.navigationPosition - 5) < 0.15 && player.marker == nil
        }
        XCTAssertEqual(player.player.rate, 0, "Automatic seeking must preserve the explicit pause.")
        XCTAssertEqual(player.resolvedPlaySessionID, sessionID)
        XCTAssertEqual(activity - beforeExplicitSeek, 2, "Only the two deliberate seeks count as user activity.")
        XCTAssertFalse(player.isFinished)
        await player.stopAndWaitForReporting()
    }

    func testExplicitDisabledAndMalformedOrOmittedLegacyActionsNeverSeekOrComplete() async throws {
        let base = try fixture("EMBY").appending(path: "scope")
        for actions in ["intro:doNothing,outro:doNothing", "intro:bad,recap:skip,:skip", ""] {
            let restore = applyLegacyPreferences(actions)
            defer { restore() }
            let player = NativePlayerSession(request: request(.emby, base: base, position: 4))
            defer { player.stop() }
            await player.start()
            try await wait("Emby did not prepare its normal playback item.") {
                player.player.currentItem?.status == .readyToPlay && player.navigationPosition > 4
            }
            player.player.pause()
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertNil(player.marker)
            XCTAssertLessThan(player.navigationPosition, 8)
            await player.seekFromNavigation(to: 112)
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertNil(player.marker)
            XCTAssertFalse(player.isFinished)
            XCTAssertEqual(player.navigationPosition, 112, accuracy: 0.2)
            await player.stopAndWaitForReporting()
        }
    }

    func testDefaultAskStillShowsTheOriginalClockPrompt() async throws {
        let base = try fixture("EMBY").appending(path: "scope")
        let restore = applyLegacyPreferences(nil)
        defer { restore() }
        let player = NativePlayerSession(request: request(.emby, base: base, position: 4))
        defer { player.stop() }
        await player.start()
        try await wait("The shipped Intro preference must still Ask.") {
            player.marker?.range == 2..<8 && player.marker?.title == "Skip Intro"
        }
        player.player.pause()
        XCTAssertLessThan(player.navigationPosition, 8)
        await player.skipMarker()
        XCTAssertEqual(player.navigationPosition, 8, accuracy: 0.2)
        await player.stopAndWaitForReporting()
    }

    func testPlexAutoCreditsUseTheSameSourceClockAndOnlyTerminalCreditsComplete() async throws {
        let base = try fixture("PLEX").appending(path: "plex")
        let restore = applyLegacyPreferences("intro:doNothing,outro:skip")
        defer { restore() }
        var acceptedPositions: [Int64] = []
        let player = NativePlayerSession(request: request(.plex, base: base, position: 30), onPosition: {
            acceptedPositions.append($0)
        })
        defer { player.stop() }
        await player.start()
        let sessionID = try XCTUnwrap(player.resolvedPlaySessionID)
        try await wait("Automatic partial credits must land on the next source frame without completing.") {
            acceptedPositions.contains { abs($0 - 340_000_000) < 1_000_000 } && player.marker == nil
        }
        player.player.pause()
        XCTAssertFalse(player.isFinished)
        XCTAssertEqual(player.player.currentTime().seconds, 14, accuracy: 0.5)
        let beforeTerminal = try await plexEvents(from: base)
        XCTAssertFalse(beforeTerminal.contains { $0.kind == "stopped" && $0.session == sessionID })

        await player.seekFromNavigation(to: 36)
        try await wait("At the verified terminal credits, Auto should complete this title exactly once.") { player.isFinished }
        await player.stopAndWaitForReporting()
        let reports = try await plexEvents(from: base).filter { $0.kind == "stopped" && $0.session == sessionID }
        XCTAssertEqual(reports.count, 1)
        XCTAssertEqual(reports.first?.time, 40_000)
    }

    func testSynchronizedSessionDoesNotApplyTheLocalAutoCreditsPreference() async throws {
        let base = try fixture("PLEX").appending(path: "plex")
        let restore = applyLegacyPreferences("intro:skip,outro:skip")
        defer { restore() }
        let player = NativePlayerSession(request: request(.plex, base: base, position: 36), startsPaused: true)
        defer { player.stop() }
        await player.start()
        let sessionID = try XCTUnwrap(player.resolvedPlaySessionID)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertNil(player.marker)
        XCTAssertFalse(player.isFinished)
        XCTAssertEqual(player.navigationPosition, 36, accuracy: 0.2)
        let beforeClose = try await plexEvents(from: base)
        XCTAssertFalse(beforeClose.contains { $0.kind == "stopped" && $0.session == sessionID })
        await player.stopAndWaitForReporting()
    }

    private func applyLegacyPreferences(_ value: String?) -> () -> Void {
        let actualKey = "siloMediaSegmentActions"
        let defaults = UserDefaults.standard
        let oldValue = defaults.object(forKey: actualKey)
        defaults.set(value, forKey: actualKey)
        return { defaults.set(oldValue, forKey: actualKey) }
    }

    private func request(_ kind: ServerKind, base: URL, position: Int64) -> PlaybackRequest {
        let plex = kind == .plex
        let account = ServerSession(baseURL: base, serverName: "Marker policy fixture", kind: kind,
                                    userID: plex ? "viewer" : "fixture", userName: "Fixture Viewer",
                                    token: plex ? "plex-episode-viewer-token" : "scope-fixture-token",
                                    deviceID: plex ? "plex-episode-browser" : "emby-marker-fixture")
        return PlaybackRequest(title: "Marker policy fixture", itemID: plex ? "81" : "episode-current",
                               serverURL: base, userID: account.userID, authorization: account.authorization,
                               accessToken: account.token, usesJellyfinEDL: false, resumeTicks: position * 10_000_000,
                               mediaSourceID: plex ? "800" : "source-episode-current", deviceID: account.deviceID,
                               supportsMediaSegments: true, serverKind: kind, accountID: account.accountID)
    }

    private func fixture(_ provider: String) throws -> URL {
        let name = "MOONFIN_PROVIDER_MARKER_\(provider)_URL"
        guard let value = ProcessInfo.processInfo.environment[name], let url = URL(string: value), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run the disposable provider marker fixture.")
        }
        return url
    }

    private func wait(_ message: String, until condition: () -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(5)
        repeat {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(75))
        } while ContinuousClock.now < limit
        XCTFail(message)
        throw CancellationError()
    }

    private func plexEvents(from base: URL) async throws -> [Receipt.Event] {
        let (data, _) = try await URLSession.shared.data(from: base.appending(path: "fixture/state"))
        return try JSONDecoder().decode(Receipt.self, from: data).events
    }

    private struct Receipt: Decodable {
        struct Event: Decodable {
            let kind: String
            let session: String?
            let time: Int?
        }
        let events: [Event]
    }
}
