import Foundation
import XCTest
@testable import MoonfinNative

final class LiveTVGuideTests: XCTestCase {
    // test/livetv/guide_window_test.dart
    func testWindowBeginsAtLocalHalfHourAndMovesWithoutBreakingTime() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 20_700)!
        let captured = Date(timeIntervalSince1970: 0).addingTimeInterval(60)
        let window = LiveTVGuideWindow(containing: captured, calendar: calendar)
        XCTAssertEqual(calendar.component(.minute, from: window.start), 30)
        XCTAssertLessThanOrEqual(window.start, captured)
        XCTAssertLessThan(captured.timeIntervalSince(window.start), 1800)
        XCTAssertEqual(window.end.timeIntervalSince(window.start), 10_800)
        XCTAssertEqual(window.shifted(by: 1).start, window.end)
    }

    // test/livetv/guide_cell_test.dart
    func testGuideClipsOverlapsAndKeepsGenuineGaps() throws {
        let window = LiveTVGuideWindow(start: Date(timeIntervalSince1970: 18_000))
        let lead = try program("lead", channel: "one", from: -1800, to: 2400, window: window)
        let overlap = try program("overlap", channel: "one", from: 1800, to: 3600, window: window)
        let tail = try program("tail", channel: "one", from: 6000, to: 14_400, window: window)
        let foreign = try program("wrong channel", channel: "two", from: 3600, to: 6000, window: window)
        let cells = LiveTVGuideCell.build([overlap, foreign, tail, lead], channelID: "one", in: window)
        XCTAssertEqual(cells.map { $0.program?.id }, ["lead", "overlap", nil, "tail"])
        XCTAssertEqual(cells.map { $0.start.timeIntervalSince(window.start) }, [0, 2400, 3600, 6000])
        XCTAssertEqual(cells.map { $0.end.timeIntervalSince(window.start) }, [2400, 3600, 6000, 10_800])
        XCTAssertEqual(cells.first?.start, window.start)
        XCTAssertEqual(cells.last?.end, window.end)
    }

    func testNoProgramMakesExactlyOneGapAndEdgeTouchCreatesNoGhostCell() throws {
        let window = LiveTVGuideWindow(start: Date(timeIntervalSince1970: 18_000))
        let previous = try program("prior", channel: "c", from: -1200, to: 0, window: window)
        let next = try program("next", channel: "c", from: 10_800, to: 11_000, window: window)
        let cells = LiveTVGuideCell.build([previous, next], channelID: "c", in: window)
        XCTAssertEqual(cells.count, 1)
        XCTAssertNil(cells.first?.program)
        XCTAssertEqual(cells.first?.start, window.start)
        XCTAssertEqual(cells.first?.end, window.end)
    }

    // packages/server_jellyfin/lib/src/api/jellyfin_live_tv_api.dart
    func testGuideUsesCompactQueryOrStructuredChannelListForLargeLineups() throws {
        let client = fixtureClient(.jellyfin)
        let window = LiveTVGuideWindow(start: Date(timeIntervalSince1970: 18_000))
        let small = try client.guideRequest(channelIDs: ["a", "b"], in: window)
        let query = try XCTUnwrap(URLComponents(url: XCTUnwrap(small.url), resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(small.httpMethod, "GET")
        XCTAssertEqual(query.first { $0.name == "ChannelIds" }?.value, "a,b")
        XCTAssertEqual(query.first { $0.name == "MinEndDate" }?.value, window.start.ISO8601Format())
        XCTAssertEqual(query.first { $0.name == "MaxStartDate" }?.value, window.end.ISO8601Format())

        let channels = (0..<65).map { String(repeating: "1", count: 30) + String($0) }
        let large = try client.guideRequest(channelIDs: channels, in: window)
        XCTAssertEqual(large.httpMethod, "POST")
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(large.httpBody)) as? [String: Any])
        XCTAssertEqual(body["ChannelIds"] as? [String], channels)
        XCTAssertEqual(body["EnableImages"] as? Bool, false)
        XCTAssertEqual(body["UserId"] as? String, "viewer")
    }

    func testSeriesRecordingUsesTheSeriesRouteAndPreservesServerDefaults() throws {
        let client = fixtureClient(.emby)
        let defaults: [String: Any] = ["PrePaddingSeconds": 60, "RecordNewOnly": false]
        let request = try client.recordingRequest(programID: "id", defaults: defaults, seriesEpisodes: .newOnly)
        XCTAssertEqual(request.url?.path, "/prefix/LiveTv/SeriesTimers")
        XCTAssertEqual(request.httpMethod, "POST")
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["ProgramId"] as? String, "id")
        XCTAssertEqual(body["PrePaddingSeconds"] as? Int, 60)
        XCTAssertEqual(body["RecordNewOnly"] as? Bool, true)
        let single = try client.recordingRequest(programID: "id", defaults: [:], seriesEpisodes: nil)
        XCTAssertEqual(single.url?.path, "/prefix/LiveTv/Timers")
        XCTAssertEqual(try client.cancellationRequest("timer", series: true).url?.path, "/prefix/LiveTv/SeriesTimers/timer")
    }

    private func program(_ name: String, channel: String, from: TimeInterval, to: TimeInterval,
                         window: LiveTVGuideWindow) throws -> LiveTVProgram {
        let data = try JSONEncoder().encode([
            "Id": name, "Name": name, "ChannelId": channel,
            "StartDate": window.start.addingTimeInterval(from).ISO8601Format(),
            "EndDate": window.start.addingTimeInterval(to).ISO8601Format()
        ])
        return try JSONDecoder().decode(LiveTVProgram.self, from: data)
    }

    private func fixtureClient(_ kind: ServerKind) -> LiveTVClient {
        LiveTVClient(session: ServerSession(baseURL: URL(string: "https://fixture.test/prefix")!, serverName: "Fixture",
                                           kind: kind, userID: "viewer", userName: "Viewer", token: "fixture", deviceID: "fixture"))
    }
}
