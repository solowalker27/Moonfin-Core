import AVFoundation
import Foundation
import XCTest
@testable import MoonfinNative

final class AetherCompatibilityTests: XCTestCase {
    func testCompatibilityFallbackIsScopedToEarlyAVKitFailureOnOrdinaryDirectVideo() {
        func allows(method: String = "DirectPlay", isAudio: Bool = false, isLive: Bool = false,
                    hasEDL: Bool = false, synchronized: Bool = false, airPlayActive: Bool = false,
                    multipart: Bool = false, playedFirstFrame: Bool = false,
                    hasUnsupportedFormatError: Bool = true) -> Bool {
            AetherCompatibilityPolicy.isEligible(method: method, isAudio: isAudio, isLive: isLive,
                hasEDL: hasEDL, synchronized: synchronized, airPlayActive: airPlayActive, multipart: multipart,
                playedFirstFrame: playedFirstFrame, hasUnsupportedFormatError: hasUnsupportedFormatError)
        }

        XCTAssertTrue(allows())
        XCTAssertFalse(allows(method: "Transcode"))
        XCTAssertFalse(allows(isAudio: true))
        XCTAssertFalse(allows(isLive: true))
        XCTAssertFalse(allows(hasEDL: true))
        XCTAssertFalse(allows(synchronized: true))
        XCTAssertFalse(allows(airPlayActive: true))
        XCTAssertFalse(allows(multipart: true))
        XCTAssertFalse(allows(playedFirstFrame: true))
        XCTAssertFalse(allows(hasUnsupportedFormatError: false))
    }

    @MainActor
    func testMatroskaMovesToCompatibilityPlaybackWithTheSameAuthenticatedSession() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_AETHER_COMPATIBILITY_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated loopback Matroska fixture.")
        }

        let server = ServerSession(baseURL: url, serverName: "Compatibility Fixture", kind: .jellyfin, userID: "viewer",
                                   userName: "Viewer", token: "synthetic-aether-token", deviceID: "moonfin-aether-test")
        let request = PlaybackRequest(title: "Fixture Matroska", itemID: "clip", serverURL: url, userID: server.userID,
                                      authorization: server.authorization, accessToken: server.token, usesJellyfinEDL: false,
                                      runtimeTicks: 180_000_000, deviceID: server.deviceID, serverKind: .jellyfin)
        let player = NativePlayerSession(request: request)
        defer { player.stop() }
        await player.start()
        try await wait("AVKit did not reject the authenticated Matroska video.") { player.canUseCompatibilityPlayback }
        XCTAssertEqual(player.resolvedPlaySessionID, "fixture-play-session")

        try await player.startCompatibilityPlayback()
        try await wait("Aether did not decode and advance the Matroska video.") {
            player.compatibilityHasFirstFrame && player.navigationPosition > 0.25
        }
        XCTAssertEqual(player.resolvedPlaySessionID, "fixture-play-session")

        player.setCompatibilityPlaying(false)
        try await wait("Aether did not pause.") { player.compatibilityIsPaused }
        await player.seekFromNavigation(to: 5)
        try await wait("Aether did not seek to the source timestamp.") {
            player.compatibilityIsPaused && abs(player.navigationPosition - 5) < 0.75
        }
        player.stop()

        let reports = try await waitForReports(at: url)
        XCTAssertTrue(reports.authenticatedCompatibilityFetch)
        XCTAssertEqual(reports.events.filter { $0.event == "start" }.count, 1)
        XCTAssertEqual(reports.events.filter { $0.event == "stop" }.count, 1)
        XCTAssertTrue(reports.events.allSatisfy {
            $0.session == "fixture-play-session" && $0.source == "fixture-source" && $0.method == "DirectPlay"
        })
        XCTAssertTrue(reports.events.contains { $0.event == "progress" && $0.paused })
        XCTAssertEqual(reports.events.last?.ticks ?? 0, 50_000_000, accuracy: 7_500_000)
    }

    @MainActor
    private func wait(_ message: String, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(12)
        repeat {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        XCTFail(message)
        throw PlaybackFailure(message)
    }

    private func waitForReports(at baseURL: URL) async throws -> Reports {
        let deadline = ContinuousClock.now + .seconds(8)
        repeat {
            let (data, _) = try await URLSession.shared.data(from: baseURL.appending(path: "fixture/state"))
            let reports = try JSONDecoder().decode(Reports.self, from: data)
            if reports.events.last?.event == "stop" { return reports }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        throw PlaybackFailure("The original provider session did not receive Stop.")
    }

    private struct Reports: Decodable {
        struct Event: Decodable {
            let event: String
            let session: String
            let source: String
            let method: String
            let ticks: Int64
            let paused: Bool
        }

        let authenticatedCompatibilityFetch: Bool
        let events: [Event]
    }
}
