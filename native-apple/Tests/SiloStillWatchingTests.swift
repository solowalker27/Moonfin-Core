import XCTest
@testable import MoonfinNative

final class SiloStillWatchingTests: XCTestCase {
    private let profile = SiloClient.ProfileIdentity(id: "family", selection: UUID())

    // Flutter's player route subscribes before the initial queue entry. Subsequent
    // source replacements count once while binding or replanning that source does not.
    func testAuthorizedOccurrencesCountOnceAndViewerTransitionsResetTheThreshold() {
        var state = SiloStillWatchingState()
        let first = occurrence("one")
        let second = occurrence("two")
        state.enter(first)
        state.enter(first)
        XCTAssertEqual(state.consecutiveEpisodes, 1)
        XCTAssertFalse(state.hold(handoff(first, next: "two"), behavior: .afterTwo))
        state.enter(second)
        XCTAssertEqual(state.consecutiveEpisodes, 2)
        XCTAssertTrue(state.hold(handoff(second, next: "three"), behavior: .afterTwo))
        state.cancel(second)
        state.enter(occurrence("four"), viewerSelected: true)
        XCTAssertEqual(state.consecutiveEpisodes, 0)
    }

    func testViewerSeekOrPauseResetsOnlyTheActiveOccurrenceAndContinueResetsAgain() {
        var state = SiloStillWatchingState()
        let first = occurrence("one")
        let second = occurrence("two")
        state.enter(first)
        state.enter(second)
        state.noteActivity(in: first)
        XCTAssertEqual(state.consecutiveEpisodes, 2)
        state.noteActivity(in: second)
        XCTAssertEqual(state.consecutiveEpisodes, 0)
        XCTAssertFalse(state.hold(handoff(second, next: "three"), behavior: .afterTwo))

        let third = occurrence("three")
        let fourth = occurrence("four")
        state.enter(third)
        state.enter(fourth)
        let offer = handoff(fourth, next: "five")
        XCTAssertTrue(state.hold(offer, behavior: .afterTwo))
        XCTAssertEqual(state.resolve(continueWatching: true, current: offer), .advance)
        XCTAssertEqual(state.consecutiveEpisodes, 0)
        XCTAssertNil(state.pending)
    }

    func testDoneNeverAdvancesAndAChangedTargetOrProfileCannotContinueTheOffer() {
        for changeProfile in [false, true] {
            var state = SiloStillWatchingState()
            let first = occurrence("one")
            let second = occurrence("two")
            state.enter(first)
            state.enter(second)
            let offer = handoff(second, next: "three")
            XCTAssertTrue(state.hold(offer, behavior: .afterTwo))
            if changeProfile {
                let retired = SiloClient.ProfileIdentity(id: profile.id, selection: UUID())
                let replacement = SiloStillWatchingState.Occurrence(id: second.id, episodeID: second.episodeID, profile: retired)
                state.enter(replacement)
                let newProfile = SiloStillWatchingState.Handoff(occurrence: replacement, planID: offer.planID,
                                                                nextEpisodeID: offer.nextEpisodeID)
                XCTAssertEqual(state.resolve(continueWatching: true, current: newProfile), .none)
            } else {
                let differentCandidate = SiloStillWatchingState.Handoff(occurrence: second, planID: offer.planID,
                                                                         nextEpisodeID: "other")
                XCTAssertEqual(state.resolve(continueWatching: true, current: differentCandidate), .none)
            }
            XCTAssertNil(state.pending)
        }

        var state = SiloStillWatchingState()
        state.enter(occurrence("one"))
        let second = occurrence("two")
        state.enter(second)
        let offer = handoff(second, next: "three")
        XCTAssertFalse(state.hold(offer, behavior: .disabled))
        XCTAssertTrue(state.hold(offer, behavior: .afterTwo))
        XCTAssertEqual(state.resolve(continueWatching: false, current: offer), .done)
        XCTAssertEqual(state.resolve(continueWatching: true, current: offer), .none)
    }

    private func occurrence(_ episode: String) -> SiloStillWatchingState.Occurrence {
        .init(id: UUID(), episodeID: episode, profile: profile)
    }

    private func handoff(_ episode: SiloStillWatchingState.Occurrence, next: String) -> SiloStillWatchingState.Handoff {
        .init(occurrence: episode, planID: UUID(), nextEpisodeID: next)
    }
}
