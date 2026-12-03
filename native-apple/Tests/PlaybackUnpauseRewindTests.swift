import AVFoundation
import XCTest
@testable import MoonfinNative

final class PlaybackUnpauseRewindTests: XCTestCase {
    @MainActor
    func testAnAVKitPauseAndResumeRewindsOnceOnTheEditedSourceClock() async throws {
        let session = try fixture(start: 125_000_000, edit: "6 9 0")
        defer { session.stop() }
        await session.start()
        try await waitFor { session.player.rate > 0 }
        XCTAssertGreaterThanOrEqual(session.navigationPosition, 12.45)

        session.player.pause()
        try await waitFor { session.player.timeControlStatus == .paused }
        session.player.play()
        try await waitFor { session.player.rate > 0 && session.navigationPosition < 10.5 }
        XCTAssertGreaterThanOrEqual(session.navigationPosition, 8.95)
    }

    @MainActor
    func testPausedNativeScrubKeepsTheSelectedTimeWhenPlaybackResumes() async throws {
        let session = try fixture(start: 85_000_000)
        defer { session.stop() }
        await session.start()
        try await waitFor { session.player.rate > 0 }

        session.player.pause()
        try await waitFor { session.player.timeControlStatus == .paused }
        let landed = await session.player.seek(
            to: CMTime(seconds: 11, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero
        )
        XCTAssertTrue(landed)
        session.player.play()
        try await waitFor { session.player.rate > 0 }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertGreaterThanOrEqual(session.navigationPosition, 10.95)
    }

    @MainActor
    func testClosingNavigationAndRemoteResumeUseTheirExistingPositions() async throws {
        let session = try fixture(start: 95_000_000)
        defer { session.stop() }
        await session.start()
        try await waitFor { session.player.rate > 0 }

        session.pauseForNavigation()
        await session.seekFromNavigation(to: 11)
        session.resumeAfterNavigation()
        try await waitFor { session.player.rate > 0 }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertGreaterThanOrEqual(session.navigationPosition, 10.95)

        session.applyRemotePlayback(.pause)
        try await waitFor { session.player.timeControlStatus == .paused }
        let position = session.navigationPosition
        session.applyRemotePlayback(.resume)
        try await waitFor { session.player.rate > 0 }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertGreaterThanOrEqual(session.navigationPosition, position - 0.05)
    }

    @MainActor
    private func fixture(start: Int64, edit: String? = nil) throws -> NativePlayerSession {
        let media = try XCTUnwrap(Bundle.main.url(forResource: "Demo", withExtension: "mp4")
            ?? Bundle(for: Self.self).url(forResource: "Demo", withExtension: "mp4"))
        var request = PlaybackRequest(
            title: "Demo", itemID: "demo", serverURL: nil, userID: "", authorization: "", accessToken: "",
            usesJellyfinEDL: false, resumeTicks: start, runtimeTicks: 180_000_000, localURL: media
        )
        request.unpauseRewind = .five
        return NativePlayerSession(request: request, editLoader: { _, _ in try edit.map(EdlPlaybackPolicy.parse) })
    }

    @MainActor
    private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertTrue(condition(), "The running AVPlayer never reached the expected transport state.")
    }
}
