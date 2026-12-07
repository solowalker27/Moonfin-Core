import AVFoundation
import XCTest
@testable import MoonfinNative

final class PlaybackVideoSpeedTests: XCTestCase {
    @MainActor
    func testAVKitRateChangePreservesPauseAndTheEditedSourcePosition() async throws {
        let store = PlaybackVideoSpeedSelection()
        let session = try fixture(selection: store, edit: "4 6 0")
        defer { session.stop() }
        await session.start()
        try await waitFor { session.player.rate > 0 && session.offersVideoPlaybackSpeed }
        session.player.pause()
        try await waitFor { session.player.timeControlStatus == .paused }
        let heldSourcePosition = session.navigationPosition

        session.setVideoPlaybackSpeed(.oneAndAHalf)
        XCTAssertEqual(session.videoPlaybackSpeed, .oneAndAHalf)
        XCTAssertEqual(session.player.defaultRate, 1.5)
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertEqual(session.player.rate, 0)
        XCTAssertEqual(session.navigationPosition, heldSourcePosition, accuracy: 0.05)
        XCTAssertEqual(store.speed, .oneAndAHalf)

        session.player.play()
        try await waitFor { session.player.rate == 1.5 && session.navigationPosition > heldSourcePosition + 0.35 }
        session.stepPlaybackSpeed(by: 1)
        try await waitFor { session.player.rate == 1.75 }
        XCTAssertEqual(session.videoPlaybackSpeed, .oneAndThreeQuarters)
        XCTAssertEqual(store.speed, .oneAndThreeQuarters)
    }

    @MainActor
    func testRetainedRateStartsTheNextStandaloneSourceButNeverChangesSynchronizedVideo() async throws {
        let selection = PlaybackVideoSpeedSelection()
        let first = try fixture(selection: selection)
        await first.start()
        try await waitFor { first.offersVideoPlaybackSpeed }
        first.setVideoPlaybackSpeed(.threeQuarters)
        first.stop()

        let next = try fixture(selection: selection)
        defer { next.stop() }
        await next.start()
        try await waitFor { next.player.rate == 0.75 && next.offersVideoPlaybackSpeed }
        XCTAssertEqual(next.videoPlaybackSpeed, .threeQuarters)

        let synchronized = try fixture(selection: selection, startsPaused: true)
        defer { synchronized.stop() }
        await synchronized.start()
        try await waitFor { !synchronized.isLoading }
        XCTAssertFalse(synchronized.offersVideoPlaybackSpeed)
        synchronized.setVideoPlaybackSpeed(.double)
        synchronized.stepPlaybackSpeed(by: 1)
        XCTAssertEqual(synchronized.player.rate, 0)
        XCTAssertEqual(synchronized.player.defaultRate, 1)
        XCTAssertEqual(selection.speed, .threeQuarters)
    }

    @MainActor
    func testSystemSelectedAVKitRateAlsoUpdatesThePickerAndTheInMemorySelection() async throws {
        let store = PlaybackVideoSpeedSelection()
        let session = try fixture(selection: store)
        defer { session.stop() }
        await session.start()
        try await waitFor { session.offersVideoPlaybackSpeed }
        session.player.pause()
        session.player.defaultRate = 1.25
        try await waitFor { session.videoPlaybackSpeed == .oneAndAQuarter }
        XCTAssertEqual(store.speed, .oneAndAQuarter)
        XCTAssertEqual(session.player.rate, 0)
    }

    @MainActor
    func testLiveAndUnpreparedVideoHideThePickerAndDoNotChangeVideoRate() throws {
        let selection = PlaybackVideoSpeedSelection()
        let pending = try fixture(selection: selection)
        let live = try fixture(selection: selection, isLive: true)
        for session in [pending, live] {
            XCTAssertFalse(session.offersVideoPlaybackSpeed)
            session.setVideoPlaybackSpeed(.double)
            XCTAssertEqual(session.player.defaultRate, 1)
        }
        XCTAssertEqual(selection.speed, .normal)
        XCTAssertFalse(PlaybackKeyboardAction.faster.allowedInGroup)
        XCTAssertFalse(PlaybackKeyboardAction.slower.allowedInGroup)
    }

    @MainActor
    private func fixture(selection: PlaybackVideoSpeedSelection, startsPaused: Bool = false, isLive: Bool = false,
                         edit: String? = nil) throws -> NativePlayerSession {
        let media = try XCTUnwrap(Bundle.main.url(forResource: "Demo", withExtension: "mp4")
            ?? Bundle(for: Self.self).url(forResource: "Demo", withExtension: "mp4"))
        var request = PlaybackRequest(title: "Speed Fixture", itemID: "speed-demo", serverURL: nil, userID: "",
                                      authorization: "", accessToken: "", usesJellyfinEDL: false,
                                      resumeTicks: 75_000_000, runtimeTicks: 180_000_000, localURL: media)
        request.isLive = isLive
        return NativePlayerSession(request: request, startsPaused: startsPaused, videoSpeedSelection: selection,
                                   editLoader: { _, _ in try edit.map(EdlPlaybackPolicy.parse) })
    }

    @MainActor
    private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertTrue(condition(), "The running AVPlayer did not reach the expected transport state.")
    }
}
