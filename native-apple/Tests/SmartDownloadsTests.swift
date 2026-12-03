#if os(iOS)
import Foundation
import XCTest
@testable import MoonfinNative

final class SmartDownloadsTests: XCTestCase {
    private let enabled = Date(timeIntervalSince1970: 1_800_000_000)
    private var downloaded: Date { enabled.addingTimeInterval(60) }
    private var watched: Date { enabled.addingTimeInterval(120) }
    private var now: Date { enabled.addingTimeInterval(180) }

    // Translated from test/offline/auto_download_planner_test.dart.
    func testInitialSubscriptionQueuesEpisodesInAiredOrder() throws {
        let plan = plan(episodes: [
            try episode("s2e1", season: 2, number: 1),
            try episode("s1e2", number: 2),
            try episode("s1e1", number: 1)
        ], keepReady: 2)
        XCTAssertEqual(plan.toQueue.map(\.id), ["s1e1", "s1e2"])
        XCTAssertEqual(plan.toRemove, [])
    }

    // Translated from test/offline/smart_download_planner_test.dart.
    func testFreshWatchReplacesAnAutomaticDownload() throws {
        let plan = plan(episodes: [
            try episode("e1", number: 1, played: true, playedAt: watched),
            try episode("e2", number: 2),
            try episode("e3", number: 3)
        ], records: [record("e1"), record("e2")], keepReady: 2)
        XCTAssertEqual(plan.toQueue.map(\.id), ["e3"])
        XCTAssertEqual(plan.toRemove, ["e1"])
    }

    func testManualAndKeptFilesStayAndDoNotConsumeUnwatchedSlots() throws {
        let plan = plan(episodes: [
            try episode("manual", number: 1, played: true, playedAt: watched),
            try episode("kept", number: 2, played: true, playedAt: watched),
            try episode("e3", number: 3),
            try episode("e4", number: 4)
        ], records: [record("manual", automatic: false), record("kept", kept: true)], keepReady: 2)
        XCTAssertEqual(plan.toQueue.map(\.id), ["e3", "e4"])
        XCTAssertTrue(plan.toRemove.isEmpty)
    }

    func testUnknownOrOlderWatchDatesProtectExistingDownloads() throws {
        let plan = plan(episodes: [
            try episode("older", number: 1, played: true, playedAt: enabled),
            try episode("unknown", number: 2, played: true),
            try episode("e3", number: 3)
        ], records: [record("older"), record("unknown")], keepReady: 1)
        XCTAssertEqual(plan.toQueue.map(\.id), ["e3"])
        XCTAssertTrue(plan.toRemove.isEmpty)
    }

    func testPlayingEpisodeIsHeldAndNeverDeleted() throws {
        let plan = plan(episodes: [
            try episode("e1", number: 1, played: true, playedAt: watched),
            try episode("e2", number: 2, played: true, playedAt: watched),
            try episode("e3", number: 3)
        ], records: [record("e2")], keepReady: 1, playing: "e2")
        XCTAssertTrue(plan.toQueue.isEmpty)
        XCTAssertTrue(plan.toRemove.isEmpty)
    }

    func testInFlightCountsAndCancelledEpisodeIsSkipped() throws {
        let plan = plan(episodes: [
            try episode("e1", number: 1),
            try episode("e2", number: 2),
            try episode("e3", number: 3),
            try episode("e4", number: 4)
        ], records: [record("e1", automatic: false)], inFlight: ["e2"], skipped: ["e3"], keepReady: 3)
        XCTAssertEqual(plan.toQueue.map(\.id), ["e4"])
    }

    func testQueuesAfterTheFurthestWatchAcrossSeasons() throws {
        let plan = plan(episodes: [
            try episode("s2e1", season: 2, number: 1),
            try episode("s1e2", number: 2),
            try episode("s1e3", number: 3, played: true, playedAt: watched),
            try episode("s2e2", season: 2, number: 2)
        ], records: [record("s1e3")], keepReady: 2)
        XCTAssertEqual(plan.toQueue.map(\.id), ["s2e1", "s2e2"])
        XCTAssertEqual(plan.toRemove, ["s1e3"])
    }

    func testSkipsSpecialsAndEpisodesWithoutPlayableFiles() throws {
        let plan = plan(episodes: [
            try episode("special", season: 0, number: 1),
            try episode("missing", number: 1, extras: ["IsMissing": true]),
            try episode("virtual", number: 2, extras: ["LocationType": "Virtual"]),
            try episode("future", number: 3, extras: ["PremiereDate": now.addingTimeInterval(1000).ISO8601Format()]),
            try episode("available", number: 4)
        ], keepReady: 3)
        XCTAssertEqual(plan.toQueue.map(\.id), ["available"])
    }

    func testOfflineFinishCanReplaceAutomaticFileBeforeServerSync() throws {
        let plan = plan(episodes: [
            try episode("e1", number: 1),
            try episode("e2", number: 2)
        ], records: [record("e1")], keepReady: 1, finishedAt: ["e1": watched])
        XCTAssertEqual(plan.toQueue.map(\.id), ["e2"])
        XCTAssertEqual(plan.toRemove, ["e1"])
    }

    func testWatchedFilesStayWhenAutomaticRemovalIsOff() throws {
        let plan = plan(episodes: [
            try episode("e1", number: 1, played: true, playedAt: watched),
            try episode("e2", number: 2)
        ], records: [record("e1")], keepReady: 1, removeWatched: false)
        XCTAssertEqual(plan.toQueue.map(\.id), ["e2"])
        XCTAssertTrue(plan.toRemove.isEmpty)
    }

    func testNoDuplicateTransfersForDuplicateServerItems() throws {
        let one = try episode("e1", number: 1)
        let plan = plan(episodes: [one, one, try episode("e2", number: 2)], keepReady: 3)
        XCTAssertEqual(plan.toQueue.map(\.id), ["e1", "e2"])
    }

    private func episode(
        _ id: String, season: Int = 1, number: Int,
        played: Bool = false, playedAt: Date? = nil, extras: [String: Any] = [:]
    ) throws -> SmartDownloadEpisode {
        var userData: [String: Any] = ["Played": played]
        userData["LastPlayedDate"] = playedAt?.ISO8601Format()
        let payload: [String: Any] = [
            "Id": id, "Name": id, "ParentIndexNumber": season, "IndexNumber": number, "UserData": userData
        ].merging(extras) { _, extra in extra }
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try JSONDecoder().decode(SmartDownloadEpisode.self, from: data)
    }

    private func record(_ id: String, automatic: Bool = true, kept: Bool = false) -> SmartDownloadRecord {
        SmartDownloadRecord(id: id, downloadedAt: downloaded, automatic: automatic, kept: kept)
    }

    private func plan(
        episodes: [SmartDownloadEpisode], records: [SmartDownloadRecord] = [],
        inFlight: Set<String> = [], skipped: Set<String> = [], keepReady: Int,
        playing: String? = nil, finishedAt: [String: Date] = [:], removeWatched: Bool = true
    ) -> SmartDownloadPlan {
        SmartDownloadPlanner.plan(
            episodes: episodes, records: records, inFlightIDs: inFlight, skippedIDs: skipped,
            keepReady: keepReady, removeWatched: removeWatched, enabledAt: enabled,
            playingItemID: playing, finishedAt: finishedAt, now: now
        )
    }
}
#endif
