import AVFoundation
import Foundation
import XCTest
@testable import MoonfinNative

final class LiveTVPlayerGuideTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 21_600)

    func testAuthenticatedNowAndNextRequestUsesThePlaybackGuideWindow() throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let session = ServerSession(baseURL: URL(string: "https://fixture.test/prefix")!, serverName: "Fixture",
                                        kind: kind, userID: "viewer", userName: "Viewer", token: "demo", deviceID: "device")
            let request = try LiveTVClient(session: session).playerGuideRequest(channelID: "alpha", at: now)
            let url = try XCTUnwrap(request.url)
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let fields = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value) })
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), session.authorization)
            XCTAssertEqual(url.path, "/prefix/LiveTv/Programs")
            XCTAssertEqual(fields["ChannelIds"] ?? nil, "alpha")
            XCTAssertEqual(fields["UserId"] ?? nil, "viewer")
            XCTAssertEqual(fields["Fields"] ?? nil, "Overview")
            XCTAssertEqual(fields["EnableTotalRecordCount"] ?? nil, "false")
            XCTAssertEqual(fields["MinEndDate"] ?? nil, now.addingTimeInterval(-1800).ISO8601Format())
            XCTAssertEqual(fields["MaxStartDate"] ?? nil, now.addingTimeInterval(10_800).ISO8601Format())
        }
    }

    func testExpiredAndOtherChannelsNeverAppearAsCurrentOrNext() throws {
        let rows = try [
            program("late", from: 1400, to: 2400),
            program("foreign", channel: "beta", from: -20, to: 10),
            program("invalid", from: -20, to: -40),
            program("current", from: -45, to: 12),
            program("expired", from: -300, to: 0),
            program("next", from: 25, to: 600),
        ]
        let listing = LiveTVOnNowSchedule(programs: rows, channelID: "alpha", at: now)
        XCTAssertEqual(listing.current?.id, "current")
        XCTAssertEqual(listing.next?.id, "next")
        XCTAssertEqual(listing.refreshDate, now.addingTimeInterval(12))
    }

    func testAiringEndImmediatelyClearsCurrentAndNextStartsAtItsBoundary() throws {
        let rows = try [program("current", from: -100, to: 5), program("next", from: 12, to: 80)]
        let gap = LiveTVOnNowSchedule(programs: rows, channelID: "alpha", at: now.addingTimeInterval(5))
        XCTAssertNil(gap.current)
        XCTAssertEqual(gap.next?.id, "next")
        XCTAssertEqual(gap.refreshDate, now.addingTimeInterval(12))

        let boundary = LiveTVOnNowSchedule(programs: rows, channelID: "alpha", at: now.addingTimeInterval(12))
        XCTAssertEqual(boundary.current?.id, "next")
        XCTAssertNil(boundary.next)
        XCTAssertEqual(boundary.refreshDate, now.addingTimeInterval(72))
    }

    func testGuideRecordingRequiresTheSameAiringAndRejectsExpiredOrAlreadyRecordedPrograms() throws {
        let selected = try program("title", from: 10, to: 30)
        let shifted = try program("title", from: 15, to: 35)
        let replacement = try program("replacement", from: 10, to: 30)
        let recorded = try program("title", from: 10, to: 30, timer: "existing-timer")
        XCTAssertNoThrow(try LiveTVGuideRecording.validate(selected, against: [selected], at: now, series: false))
        for changed in [shifted, replacement, recorded] {
            XCTAssertThrowsError(try LiveTVGuideRecording.validate(selected, against: [changed], at: now, series: false))
        }
        XCTAssertThrowsError(try LiveTVGuideRecording.validate(selected, against: [], at: now, series: false))
        XCTAssertThrowsError(try LiveTVGuideRecording.validate(selected, against: [selected], at: now.addingTimeInterval(10), series: false))
        XCTAssertThrowsError(try LiveTVGuideRecording.validate(selected, against: [selected], at: now.addingTimeInterval(30), series: false))
    }

    #if os(iOS)
    @MainActor
    func testLiveGuidePreviewFollowsOnlyTheAlreadyPlayingItemAndLeavesRenderingAttached() throws {
        let player = AVPlayer()
        let mirror = LiveTVGuideVideoMirror(player: player)
        let movie = try XCTUnwrap(Bundle.main.url(forResource: "Demo", withExtension: "mp4"))
        let first = AVPlayerItem(url: movie)
        let second = AVPlayerItem(url: movie)
        let retainedOutput = AVPlayerItemVideoOutput()
        first.add(retainedOutput)
        XCTAssertFalse(mirror.followCurrentItem())

        player.replaceCurrentItem(with: first)
        XCTAssertTrue(mirror.followCurrentItem())
        let observer = first.outputs.first { $0 !== retainedOutput }
        XCTAssertNotNil(observer)
        XCTAssertEqual(observer?.suppressesPlayerRendering, false)
        XCTAssertFalse(mirror.followCurrentItem())
        XCTAssertEqual(first.outputs.count, 2)
        XCTAssertTrue(player.currentItem === first)

        player.replaceCurrentItem(with: second)
        XCTAssertTrue(mirror.followCurrentItem())
        XCTAssertTrue(first.outputs.first === retainedOutput)
        XCTAssertEqual(first.outputs.count, 1)
        XCTAssertEqual(second.outputs.count, 1)
        XCTAssertTrue(player.currentItem === second)
        mirror.stop()
        mirror.stop()
        XCTAssertTrue(second.outputs.isEmpty)
        XCTAssertTrue(player.currentItem === second)
        XCTAssertEqual(player.rate, 0)
    }
    #endif

    private func program(_ id: String, channel: String = "alpha", from: TimeInterval, to: TimeInterval,
                         timer: String? = nil) throws -> LiveTVProgram {
        var fields = [
            "Id": id, "Name": id, "ChannelId": channel,
            "StartDate": now.addingTimeInterval(from).ISO8601Format(),
            "EndDate": now.addingTimeInterval(to).ISO8601Format(),
        ]
        fields["TimerId"] = timer
        return try JSONDecoder().decode(LiveTVProgram.self, from: JSONEncoder().encode(fields))
    }
}
