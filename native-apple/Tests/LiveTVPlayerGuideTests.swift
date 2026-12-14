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

    func testHomeOnNowUsesTheBoundedAuthenticatedRecommendationRoute() throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let session = onNowSession(kind: kind, token: "demo")
            let request = try LiveTVClient(session: session).onNowRequest()
            let url = try XCTUnwrap(request.url)
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), session.authorization)
            XCTAssertEqual(url.path, "/prefix/LiveTv/Programs/Recommended")
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value) }),
                           ["Limit": "15", "IsAiring": "true"])
        }
        XCTAssertThrowsError(try LiveTVClient(session: onNowSession(kind: .plex, token: "demo")).onNowRequest())
        XCTAssertThrowsError(try LiveTVClient(session: onNowSession(kind: .jellyfin, token: "")).onNowRequest())
    }

    func testHomeOnNowDefaultsOffAndDoesNotChangeAnotherProfileOrShelf() {
        var layout = HomeLayout()
        XCTAssertFalse(layout.isEnabled(row: HomeLayout.onNow, accountID: "first"))
        layout.setEnabled(true, row: HomeLayout.onNow, accountID: "first")
        let restored = HomeLayout(data: layout.data)
        XCTAssertTrue(restored.isEnabled(row: HomeLayout.onNow, accountID: "first"))
        XCTAssertFalse(restored.isEnabled(row: HomeLayout.onNow, accountID: "second"))
        XCTAssertTrue(restored.isEnabled(row: HomeLayout.resume, accountID: "first"))
    }

    func testHomeOnNowKeepsOnlyCurrentRecommendationsFromTheUniqueAuthorizedLineup() throws {
        let active = try program("alpha-now", from: -60, to: 60)
        let beta = try program("beta-now", channel: "beta", from: -30, to: 10)
        let stale = try program("gamma-recommendation", channel: "gamma", from: -10, to: 60)
        let gamma = try program("gamma-current", channel: "gamma", from: -10, to: 60)
        let duplicate = try program("delta-now", channel: "delta", from: -10, to: 60)
        let lineup = try [
            onNowChannel("alpha", current: active), onNowChannel("beta"), onNowChannel("gamma", current: gamma),
            onNowChannel("delta"), onNowChannel("delta")
        ]
        let recommendations = try [
            program("old", from: -200, to: 0), beta, active, active, stale, duplicate,
            program("unknown", channel: "unlisted", from: -5, to: 25), program("next", from: 1, to: 50)
        ]
        let cards = HomeOnNow.cards(channels: lineup, recommendations: recommendations, at: now)
        XCTAssertEqual(cards.map(\.program.id), [beta.id, active.id])
        XCTAssertEqual(cards.map(\.channel.id), ["beta", "alpha"])
    }

    @MainActor
    func testHomeOnNowRevalidatesExactAiringBeforeTuning() async throws {
        let selected = try program("alpha-now", from: -45, to: 60)
        let stable = try onNowChannel("alpha", current: selected)
        let card = HomeOnNow.Card(channel: stable, program: selected)
        let valid = try await HomeOnNow.validatedChannel(for: card, authorized: { true }, channels: { [stable] },
            programs: { channel, timestamp in
                XCTAssertEqual(channel, "alpha")
                XCTAssertEqual(timestamp, self.now)
                return [selected]
            }, now: { self.now })
        XCTAssertEqual(valid.id, "alpha")

        let responses = try [
            program("replacement", from: -45, to: 60), program("alpha-now", from: -40, to: 60),
            program("alpha-now", channel: "foreign", from: -45, to: 60),
            program("alpha-now", from: -45, to: 0),
        ]
        for response in responses {
            do {
                _ = try await HomeOnNow.validatedChannel(for: card, authorized: { true }, channels: { [stable] },
                    programs: { _, _ in [response] }, now: { self.now })
                XCTFail("A changed airing must not return a tuneable channel.")
            } catch let error as HomeOnNow.Unavailable {
                XCTAssertEqual(error, .airing)
            }
        }
    }

    @MainActor
    func testHomeOnNowStopsAtRevokedLineupAndAtAnAccountRetiredDuringGuideRead() async throws {
        let selected = try program("alpha-now", from: -45, to: 60)
        let stable = try onNowChannel("alpha", current: selected)
        let card = HomeOnNow.Card(channel: stable, program: selected)
        do {
            _ = try await HomeOnNow.validatedChannel(for: card, authorized: { true }, channels: { [] },
                programs: { _, _ in XCTFail("The removed channel must not receive a guide request."); return [] },
                now: { self.now })
            XCTFail("An unlisted channel must not tune.")
        } catch let error as HomeOnNow.Unavailable {
            XCTAssertEqual(error, .lineup)
        }

        var revision = UUID()
        let selectedRevision = revision
        do {
            _ = try await HomeOnNow.validatedChannel(for: card, authorized: { revision == selectedRevision }, channels: { [stable] },
                programs: { _, _ in
                    revision = UUID()
                    return [selected]
                }, now: { self.now })
            XCTFail("A retired activation must not return its channel.")
        } catch let error as HomeOnNow.Unavailable {
            XCTAssertEqual(error, .profile)
        }
    }

    private func onNowSession(kind: ServerKind, token: String) -> ServerSession {
        ServerSession(baseURL: URL(string: "https://fixture.test/prefix")!, serverName: "Fixture",
                      kind: kind, userID: "viewer", userName: "Viewer", token: token, deviceID: "device")
    }

    private func onNowChannel(_ id: String, current: LiveTVProgram? = nil) throws -> LiveTVItem {
        var fields: [String: Any] = ["Id": id, "Name": id]
        if let current {
            fields["CurrentProgram"] = [
                "Id": current.id, "Name": current.name, "ChannelId": current.channelID ?? "",
                "StartDate": current.startDate ?? "", "EndDate": current.endDate ?? "",
            ]
        }
        return try JSONDecoder().decode(LiveTVItem.self, from: JSONSerialization.data(withJSONObject: fields))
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
