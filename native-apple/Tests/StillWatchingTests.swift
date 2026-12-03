import XCTest
@testable import MoonfinNative

final class StillWatchingTests: XCTestCase {
    // test/playback/appletv_prompt_controller_test.dart
    func testDisabledAndBelowThresholdAllowNextUpImmediately() {
        var state = StillWatchingState()
        state.recordCompletion(isEpisode: true)
        let next = prompt()
        XCTAssertFalse(state.holdAdvance(next, behavior: .afterTwo, nextIsEpisode: true))
        state.recordCompletion(isEpisode: true)
        XCTAssertFalse(state.holdAdvance(next, behavior: .disabled, nextIsEpisode: true))
        XCTAssertNil(state.pending)
    }

    func testThresholdHoldsTheNextEpisodeUntilViewerResponds() {
        var state = StillWatchingState()
        let next = prompt()
        state.recordCompletion(isEpisode: true)
        state.recordCompletion(isEpisode: true)
        XCTAssertTrue(state.holdAdvance(next, behavior: .afterTwo, nextIsEpisode: true))
        XCTAssertEqual(state.pending, next)
        XCTAssertEqual(state.resolve(continueWatching: true, current: next), .advance(next))
        XCTAssertNil(state.pending)
        XCTAssertEqual(state.consecutiveEpisodes, 0)
    }

    func testStopExitsWithoutAdvancingAndStaleContinueNeverAdvances() {
        var state = StillWatchingState()
        let first = prompt()
        let changed = prompt()
        state.recordCompletion(isEpisode: true)
        state.recordCompletion(isEpisode: true)
        XCTAssertTrue(state.holdAdvance(first, behavior: .afterTwo, nextIsEpisode: true))
        XCTAssertEqual(state.resolve(continueWatching: true, current: changed), .none)
        XCTAssertNil(state.pending)
        state.recordCompletion(isEpisode: true)
        state.recordCompletion(isEpisode: true)
        XCTAssertTrue(state.holdAdvance(changed, behavior: .afterTwo, nextIsEpisode: true))
        XCTAssertEqual(state.resolve(continueWatching: false, current: nil), .exit)
        XCTAssertEqual(state.resolve(continueWatching: false, current: nil), .none)
    }

    func testViewerActivityResetsWatchingAndPromptsApplyToEpisodesOnly() {
        var state = StillWatchingState()
        state.recordCompletion(isEpisode: true)
        state.recordCompletion(isEpisode: true)
        XCTAssertFalse(state.holdAdvance(prompt(), behavior: .afterTwo, nextIsEpisode: false))
        state.noteActivity()
        XCTAssertEqual(state.consecutiveEpisodes, 0)
        state.recordCompletion(isEpisode: true)
        state.recordCompletion(isEpisode: false)
        XCTAssertEqual(state.consecutiveEpisodes, 0)
    }

    private func prompt() -> PlaybackQueue.NextUp {
        PlaybackQueue.NextUp(playbackID: UUID(), itemID: "next")
    }
}
