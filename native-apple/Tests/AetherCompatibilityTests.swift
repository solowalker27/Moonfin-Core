import AVFoundation
import Foundation
import SwiftUI
import UIKit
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

    private let ordinaryID = "11111111111111111111111111111111"
    private let editedID = "22222222222222222222222222222222"
    private let selectedSourceID = "33333333333333333333333333333333"
    private let editedSession = "fixture-edited-native"

    @MainActor
    func testMatroskaMovesToCompatibilityPlaybackWithTheSameAuthenticatedSession() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_AETHER_COMPATIBILITY_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated loopback Matroska fixture.")
        }

        let server = ServerSession(baseURL: url, serverName: "Compatibility Fixture", kind: .jellyfin, userID: "viewer",
                                   userName: "Viewer", token: "synthetic-aether-token", deviceID: "moonfin-aether-test")
        let request = PlaybackRequest(title: "Fixture Matroska", itemID: ordinaryID, serverURL: url, userID: server.userID,
                                      authorization: server.authorization, accessToken: server.token, usesJellyfinEDL: true,
                                      runtimeTicks: 180_000_000, deviceID: server.deviceID, serverKind: .jellyfin)
        let player = NativePlayerSession(request: request, videoSpeedSelection: PlaybackVideoSpeedSelection())
        defer { player.stop() }
        await player.start()
        try await wait("AVKit did not reject the authenticated Matroska video.") { player.canUseCompatibilityPlayback }
        XCTAssertEqual(player.resolvedPlaySessionID, "fixture-play-session")

        let before = try await reports(at: url, item: ordinaryID)
        XCTAssertEqual(before.matroskaProfiles, [true])
        XCTAssertEqual(before.editChecks, [selectedSourceID])
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousWindow = scene.windows.first(where: \.isKeyWindow)
        let surface = UIWindow(windowScene: scene)
        surface.rootViewController = UIHostingController(rootView: AetherCompatibilityVideoSurface(session: player))
        surface.makeKeyAndVisible()
        defer {
            surface.isHidden = true
            previousWindow?.makeKey()
        }
        try await player.startCompatibilityPlayback()
        try await wait("Aether did not decode and advance the Matroska video.") {
            player.compatibilityHasFirstFrame && player.navigationPosition > 0.25
        }
        XCTAssertEqual(player.resolvedPlaySessionID, "fixture-play-session")
        XCTAssertGreaterThan(player.navigationDuration ?? 0, 0)
        XCTAssertTrue(player.compatibilityIsPlaying)

        player.setCompatibilityPlaying(false)
        try await wait("Aether did not pause.") { player.compatibilityIsPaused && !player.compatibilityIsPlaying }
        await player.seekFromNavigation(to: 5)
        try await wait("Aether did not seek to the source timestamp.") {
            player.compatibilityIsPaused && abs(player.navigationPosition - 5) < 0.75
        }
        let held = player.navigationPosition
        player.setVideoPlaybackSpeed(.oneAndAHalf)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertTrue(player.compatibilityIsPaused)
        XCTAssertEqual(player.navigationPosition, held, accuracy: 0.2)
        player.setCompatibilityPlaying(true)
        try await wait("Aether did not resume after changing its paused rate.") {
            !player.compatibilityIsPaused && player.navigationPosition > held + 0.2
        }
        let observation = player.navigationPosition
        try await Task.sleep(for: .seconds(1))
        let movement = player.navigationPosition - observation
        XCTAssertGreaterThan(movement, 1.1)
        XCTAssertLessThan(movement, 1.95)
        XCTAssertEqual(player.videoPlaybackSpeed, .oneAndAHalf)
        let stoppedAt = player.navigationPosition
        player.stop()

        let reports = try await waitForReports(at: url, item: ordinaryID)
        XCTAssertGreaterThan(reports.mediaFetches, before.mediaFetches)
        XCTAssertEqual(reports.events.filter { $0.event == "start" }.count, 1)
        XCTAssertEqual(reports.events.filter { $0.event == "stop" }.count, 1)
        XCTAssertTrue(reports.events.allSatisfy {
            $0.session == "fixture-play-session" && $0.source == selectedSourceID && $0.method == "DirectPlay"
        })
        XCTAssertTrue(reports.events.contains { $0.event == "progress" && $0.paused })
        XCTAssertEqual(Double(reports.events.last?.ticks ?? 0), stoppedAt * 10_000_000, accuracy: 2_000_000)
    }

    @MainActor
    func testSelectedVersionWithActualEditsRenegotiatesAVKitAndKeepsTheCutAndMute() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_AETHER_COMPATIBILITY_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated loopback Matroska fixture.")
        }

        let server = ServerSession(baseURL: url, serverName: "Compatibility Fixture", kind: .jellyfin, userID: "viewer",
                                   userName: "Viewer", token: "synthetic-aether-token", deviceID: "moonfin-aether-test")
        let request = PlaybackRequest(title: "Edited Matroska", itemID: editedID, serverURL: url, userID: server.userID,
                                      authorization: server.authorization, accessToken: server.token, usesJellyfinEDL: true,
                                      runtimeTicks: 180_000_000, deviceID: server.deviceID, serverKind: .jellyfin)
        let player = NativePlayerSession(request: request)
        defer { player.stop() }
        await player.start()
        try await wait("The edited video did not start in AVKit.") { player.player.currentItem?.status == .readyToPlay }
        XCTAssertFalse(player.canUseCompatibilityPlayback)
        XCTAssertEqual(player.resolvedPlaySessionID, editedSession)

        player.player.pause()
        await player.seekFromNavigation(to: 1.5)
        XCTAssertGreaterThanOrEqual(player.navigationPosition, 1.99)
        await player.seekFromNavigation(to: 4.5)
        XCTAssertTrue(player.player.isMuted)
        player.stop()

        let reports = try await waitForReports(at: url, item: editedID)
        XCTAssertEqual(reports.matroskaProfiles, [true, false])
        XCTAssertEqual(reports.requestedSources, ["", selectedSourceID])
        XCTAssertEqual(reports.editChecks, [selectedSourceID])
        XCTAssertEqual(reports.mediaFetches, 0)
        XCTAssertTrue(reports.events.allSatisfy {
            $0.session == editedSession && $0.source == selectedSourceID && $0.method == "Transcode"
        })
    }

    @MainActor
    func testLiveJellyfinNegotiatesAndKeepsMatroskaPlaybackProgress() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_LIVE_AETHER_MATROSKA"] == "1",
              let address = environment["MOONFIN_LIVE_JELLYFIN_URL"], let url = URL(string: address),
              url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Jellyfin server and Matroska fixture.")
        }
        let username = try XCTUnwrap(environment["MOONFIN_LIVE_JELLYFIN_USER"])
        let password = try XCTUnwrap(environment["MOONFIN_LIVE_JELLYFIN_PASSWORD"])
        let account = try await MediaServer.signIn(baseURL: url, kind: .jellyfin, username: username,
                                                   password: password, deviceID: "moonfin-live-aether-\(UUID())")
        let server = MediaServer(session: account)
        let title = "Moonfin Matroska Fixture"
        let matches = try await server.page(.search(title)).items
        let item = try XCTUnwrap(matches.first { $0.name == title })
        let request = PlaybackRequest(title: title, itemID: item.id, serverURL: url, userID: account.userID,
                                      authorization: account.authorization, accessToken: account.token,
                                      usesJellyfinEDL: true, runtimeTicks: item.runtimeTicks, deviceID: account.deviceID,
                                      serverKind: .jellyfin)
        let player = NativePlayerSession(request: request)
        defer { player.stop() }
        await player.start()
        try await wait("Live Jellyfin did not negotiate an eligible direct Matroska stream.") { player.canUseCompatibilityPlayback }
        let playSession = try XCTUnwrap(player.resolvedPlaySessionID)
        XCTAssertFalse(playSession.isEmpty)

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousWindow = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: AetherCompatibilityVideoSurface(session: player))
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previousWindow?.makeKey()
        }
        try await player.startCompatibilityPlayback()
        try await wait("Aether did not decode the live Jellyfin stream.") {
            player.compatibilityHasFirstFrame && player.navigationPosition > 0.25
        }
        XCTAssertEqual(player.resolvedPlaySessionID, playSession)
        player.setCompatibilityPlaying(false)
        await player.seekFromNavigation(to: 6)
        try await wait("Aether did not pause at the selected source position.") {
            player.compatibilityIsPaused && abs(player.navigationPosition - 6) < 0.75
        }
        player.stop()

        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if let position = try await server.item(item.id).userData?.positionTicks, (52_500_000...67_500_000).contains(position) {
                return
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTFail("Live Jellyfin did not persist the source position after compatibility playback stopped.")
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

    private func waitForReports(at baseURL: URL, item: String) async throws -> Reports {
        let deadline = ContinuousClock.now + .seconds(8)
        repeat {
            let snapshot = try await reports(at: baseURL, item: item)
            if snapshot.events.last?.event == "stop" { return snapshot }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        throw PlaybackFailure("The original provider session did not receive Stop.")
    }

    private func reports(at baseURL: URL, item: String) async throws -> Reports {
        let endpoint = baseURL.appending(path: "fixture/state").appending(queryItems: [URLQueryItem(name: "item", value: item)])
        let (data, _) = try await URLSession.shared.data(from: endpoint)
        return try JSONDecoder().decode(Reports.self, from: data)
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

        let mediaFetches: Int
        let matroskaProfiles: [Bool]
        let requestedSources: [String]
        let editChecks: [String]
        let events: [Event]
    }
}
