import Foundation
import XCTest
@testable import MoonfinNative

final class LiveTVPlaybackRecordingTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let channel = "channel"

    func testSavedRecordingPrimaryUsesTheAdvertisedTagAndPreservesThumbPriority() throws {
        func recording(_ tags: [String: String]? = nil) throws -> LiveTVItem {
            var payload: [String: Any] = ["Id": "recording", "Name": "Saved Programme"]
            payload["ImageTags"] = tags
            return try decode(payload)
        }
        let first = try XCTUnwrap(recording(["Primary": "cache-tag-one"]).recordingArtwork)
        let second = try XCTUnwrap(recording(["Primary": "cache-tag-two"]).recordingArtwork)
        XCTAssertEqual(first.recordingID, "recording")
        XCTAssertEqual(first.tag, "cache-tag-one")
        XCTAssertEqual(second.tag, "cache-tag-two")
        XCTAssertNotEqual(first, second)
        XCTAssertNil(try recording().recordingArtwork)
        XCTAssertNil(try recording(["Primary": " "]).recordingArtwork)
        XCTAssertNil(try recording(["Backdrop": "other"]).recordingArtwork)
        XCTAssertNil(try recording(["Thumb": "", "Primary": "secondary"]).recordingArtwork)
    }

    func testSavedRecordingThumbUsesOnlyTheAdvertisedOwnBackdropAtIndexZero() throws {
        func recording(_ tags: [String: String], backdrop: Any? = nil) throws -> LiveTVItem {
            var payload: [String: Any] = ["Id": "recording", "Name": "Saved Programme", "ImageTags": tags]
            payload["BackdropImageTags"] = backdrop
            return try decode(payload)
        }
        let tags = ["Thumb": "thumb-image-tag", "Primary": "lower-priority-primary"]
        let own = try XCTUnwrap(recording(tags, backdrop: ["own-zero", "own-one"]).recordingArtwork)
        XCTAssertEqual(own.recordingID, "recording")
        XCTAssertEqual(own.type, .backdrop)
        XCTAssertEqual(own.tag, "own-zero")
        XCTAssertNil(try recording(tags).recordingArtwork)
        XCTAssertNil(try recording(tags, backdrop: [" ", "own-one"]).recordingArtwork)
        XCTAssertNil(try recording(tags, backdrop: "invalid").recordingArtwork)
        XCTAssertNil(try recording([:], backdrop: ["own-zero"]).recordingArtwork)
        let primary = try XCTUnwrap(recording(["Primary": "primary"], backdrop: ["own-zero"]).recordingArtwork)
        XCTAssertEqual(primary.type, .primary)
        XCTAssertEqual(primary.tag, "primary")
    }

    func testScheduledRecordingsNormalizeProviderUnsetDatesWithoutAcceptingMalformedEnds() throws {
        let unset = "0001-01-01T00:00:00.0000000Z"
        let scheduled = now.addingTimeInterval(1800).ISO8601Format()
        let concluded = now.addingTimeInterval(-60).ISO8601Format()
        func timer(start: String, end: String?) throws -> ScheduledLiveTVRecording {
            var payload: [String: Any] = [
                "Id": "timer", "Name": "Example", "ProgramId": "program", "ChannelId": "channel",
                "SeriesTimerId": "rule", "StartDate": start, "Status": "New"
            ]
            payload["EndDate"] = end
            return try JSONDecoder().decode(ScheduledLiveTVRecording.self, from: JSONSerialization.data(withJSONObject: payload))
        }

        let future = try timer(start: scheduled, end: unset)
        let sameWithAbsentEnd = try timer(start: scheduled, end: nil)
        XCTAssertNil(future.end)
        XCTAssertTrue(future.isUpcoming(at: now))
        XCTAssertTrue(future.isCancellable(at: now))
        XCTAssertTrue(future.matches(sameWithAbsentEnd))

        let neverScheduled = try timer(start: unset, end: nil)
        XCTAssertNil(neverScheduled.start)
        XCTAssertFalse(neverScheduled.isUpcoming(at: now))
        XCTAssertFalse(neverScheduled.isCancellable(at: now))

        let malformed = try timer(start: scheduled, end: "invalid")
        XCTAssertFalse(malformed.isCancellable(at: now))
        XCTAssertFalse(future.matches(malformed))
        XCTAssertFalse(try timer(start: concluded, end: concluded).isUpcoming(at: now))
    }

    func testUpcomingSavedRecordingWindowUsesElapsedTimeAndProviderOrder() throws {
        let beforeUSSpringClockChange = try Date.ISO8601FormatStyle().parse("2026-03-08T06:30:00Z")
        func record(_ id: String, _ start: TimeInterval?, _ end: TimeInterval?, _ status: String = "New") throws -> ScheduledLiveTVRecording {
            var payload = ["Id": id, "Status": status]
            payload["StartDate"] = start.map { beforeUSSpringClockChange.addingTimeInterval($0).ISO8601Format() }
            payload["EndDate"] = end.map { beforeUSSpringClockChange.addingTimeInterval($0).ISO8601Format() }
            return try decode(payload)
        }
        let records = try [
            record("pending", 600, 1800),
            record("active", -20, 1800, "InProgress"),
            record("at-boundary", 86_400, 87_000),
            record("ended", -120, 0),
            record("cancelled", 500, 1000, "Cancelled"),
            record("completed", -120, 1000, "Completed"),
            record("error", 700, 1000, "Error"),
            record("undated", nil, 1000),
            record("last", 86_399, nil),
            record("duplicate", 200, 900),
            record("DUPLICATE", 210, 800),
        ]
        XCTAssertEqual(ScheduledLiveTVRecording.next24Hours(records, at: beforeUSSpringClockChange).map(\.id),
                       ["pending", "active", "last"])
    }

    func testUpcomingSavedRecordingRequiresExactAiringIdentity() throws {
        let start = now.addingTimeInterval(600)
        func record(program: String? = "programme", channel: String? = "channel",
                    embedded: [String: String]? = nil) throws -> ScheduledLiveTVRecording {
            var payload: [String: Any] = ["Id": "timer", "Name": "Pending", "StartDate": start.ISO8601Format()]
            payload["ProgramId"] = program
            payload["ChannelId"] = channel
            payload["ProgramInfo"] = embedded
            return try decode(payload)
        }

        let direct = try record()
        let embedded = try record(program: nil, embedded: ["Id": "programme", "Name": "Show"])
        let airing = try XCTUnwrap(direct.upcomingAiring)
        XCTAssertEqual(embedded.upcomingAiring, airing)
        XCTAssertEqual(embedded.upcomingTitle, "Show")
        XCTAssertNil(try record(program: nil).upcomingAiring)
        XCTAssertNil(try record(program: "timer").upcomingAiring)
        XCTAssertNil(try record(channel: "channel,other").upcomingAiring)
        XCTAssertNil(try record(embedded: ["Id": "other"]).upcomingAiring)
        XCTAssertNil(try record(embedded: ["Id": "programme", "ChannelId": "other"]).upcomingAiring)
        XCTAssertNil(try record(embedded: ["Id": "programme", "StartDate": now.ISO8601Format()]).upcomingAiring)

        let expected = try program(id: "programme", begin: 600)
        let wrongChannel = try program(id: "programme", channel: "other", begin: 600)
        let rescheduled = try program(id: "programme", begin: 601)
        let wrongID = try program(id: "nearby", begin: 600)
        XCTAssertTrue(airing.matches(expected))
        for other in [wrongChannel, rescheduled, wrongID] {
            XCTAssertFalse(airing.matches(other))
        }
    }

    func testOnlyTheCurrentAiringOnThePlayingChannelIsEligible() throws {
        let programs = try [
            program(id: "other", channel: "other-channel", begin: -5, end: 30),
            program(id: "ended", begin: -30, end: 0),
            program(id: "", begin: -20, end: 60),
            program(id: "future", begin: 1, end: 60),
            program(id: "current", begin: 0, end: 30)
        ]
        let airing = LiveTVRecordingAiring.current(channelID: channel, programs: programs, timers: [], at: now)
        XCTAssertEqual(airing?.program.id, "current")
        XCTAssertNil(LiveTVRecordingAiring.current(channelID: channel, programs: programs, timers: [], at: now.addingTimeInterval(60)))
    }

    func testActiveTimerWinsOverNewAndCancelledGuideTimer() throws {
        let program = try program(id: "abc-def", series: "series-1", timer: "stale")
        let state = try airing(program, timers: [
            timer(id: "stale", status: "Cancelled"),
            timer(id: "pending", program: "abcdef", status: "New"),
            timer(id: "active", program: "abcdef", series: "active-series", status: "InProgress"),
            timer(id: "different", program: "other", status: "InProgress")
        ])
        XCTAssertEqual(state.timerID, "active")
        XCTAssertTrue(state.isRecording)
        XCTAssertEqual(state.seriesTimerID, "active-series")
        XCTAssertEqual(state.actions, [.cancelProgram, .editSeries, .cancelSeries])
        XCTAssertEqual(state.target(for: .cancelProgram), "active")
    }

    func testIgnoredTimersPreserveSeriesRuleAndEarliestFutureEpisode() throws {
        let program = try program(id: "current", series: "series-1", timer: "stale")
        let state = try airing(program, timers: [
            timer(id: "stale", status: "Cancelled"),
            timer(id: "complete", program: "current", status: "Completed"),
            timer(id: "later", series: "series-1", status: "New", start: 160),
            timer(id: "earliest", series: "series1", status: "New", start: 60),
            timer(id: "other", series: "other", status: "New", start: 50),
            timer(id: "cancelled", series: "series-1", status: "Cancelled", start: 45),
            timer(id: "past", series: "series-1", status: "New", start: -5)
        ])
        XCTAssertNil(state.timerID)
        XCTAssertFalse(state.isRecording)
        XCTAssertEqual(state.seriesTimerID, "series-1")
        XCTAssertEqual(state.nextSeriesRecording, now.addingTimeInterval(60))
        XCTAssertEqual(state.actions, [.recordProgram, .editSeries, .cancelSeries])
    }

    func testOffersSingleRecordingAndSeriesCreationOnlyForSeries() throws {
        let film = try airing(program(id: "film", isSeries: false))
        XCTAssertEqual(film.actions, [.recordProgram])
        let episode = try airing(program(id: "episode"))
        XCTAssertEqual(episode.actions, [.recordProgram, .recordSeries])
        let activeWithoutRule = try airing(program(id: "episode"), timers: [timer(id: "active", program: "episode", status: "InProgress")])
        XCTAssertEqual(activeWithoutRule.actions, [.cancelProgram, .recordSeries])
    }

    func testAiringAndActionMustStillMatchBeforeMutation() throws {
        let initial = try airing(program(id: "same", series: "series-1"), timers: [timer(id: "active", program: "same", status: "InProgress")])
        let scheduledChangedStatus = try airing(program(id: "same", series: "series-1"), timers: [
            timer(id: "active", program: "same", status: "New")
        ])
        XCTAssertNoThrow(try initial.validate(.cancelProgram, against: scheduledChangedStatus))
        let movedChannel = try XCTUnwrap(LiveTVRecordingAiring.current(
            channelID: "other", programs: [try program(id: "same", channel: "other")], timers: [], at: now
        ))
        let sameIDAnotherShowing = try airing(program(id: "same", begin: -15, series: "series-1"))
        let anotherProgram = try airing(program(id: "replacement", series: "series-1"))
        let replacementTimer = try airing(program(id: "same", series: "series-1"), timers: [
            timer(id: "different-timer", program: "same", status: "InProgress")
        ])
        for current in [nil, movedChannel, sameIDAnotherShowing, anotherProgram, replacementTimer] {
            XCTAssertThrowsError(try initial.validate(.cancelProgram, against: current))
        }
        XCTAssertNoThrow(try initial.validate(.editSeries, against: replacementTimer))
        XCTAssertThrowsError(try initial.validate(.recordSeries, against: initial))
    }

    func testGuideProgramIdentityIncludesTheChannelAndStartTime() throws {
        let current = try airing(program(id: "same", begin: -5))
        XCTAssertTrue(current.matchesProgram(try program(id: "same", begin: -5)))
        XCTAssertFalse(current.matchesProgram(try program(id: "different", begin: -5)))
        XCTAssertFalse(current.matchesProgram(try program(id: "same", begin: -15)))
        XCTAssertFalse(current.matchesProgram(try program(id: "same", channel: "other", begin: -5)))
    }

    private func program(id: String, channel: String = "channel", begin: TimeInterval = -3, end: TimeInterval = 1800,
                         series: String? = nil, timer: String? = nil, isSeries: Bool = true) throws -> LiveTVProgram {
        var payload: [String: Any] = [
            "Id": id, "Name": "Current Program", "ChannelId": channel, "IsSeries": isSeries,
            "StartDate": now.addingTimeInterval(begin).ISO8601Format(), "EndDate": now.addingTimeInterval(end).ISO8601Format()
        ]
        payload["TimerId"] = timer
        payload["SeriesTimerId"] = series
        return try decode(payload)
    }

    private func timer(id: String, program: String? = nil, series: String? = nil, status: String,
                       start: TimeInterval? = nil) throws -> LiveTVRecordingTimer {
        var payload: [String: Any] = ["Id": id, "Status": status]
        payload["ProgramId"] = program
        payload["SeriesTimerId"] = series
        payload["StartDate"] = start.map { now.addingTimeInterval($0).ISO8601Format() }
        return try decode(payload)
    }

    private func airing(_ program: LiveTVProgram, timers: [LiveTVRecordingTimer] = []) throws -> LiveTVRecordingAiring {
        try XCTUnwrap(LiveTVRecordingAiring.current(channelID: channel, programs: [program], timers: timers, at: now))
    }

    private func decode<Value: Decodable>(_ payload: [String: Any]) throws -> Value {
        try JSONDecoder().decode(Value.self, from: JSONSerialization.data(withJSONObject: payload))
    }
}
