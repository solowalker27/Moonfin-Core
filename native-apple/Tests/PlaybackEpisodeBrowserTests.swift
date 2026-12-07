import Foundation
import XCTest
@testable import MoonfinNative

final class PlaybackEpisodeBrowserTests: XCTestCase {
    func testBrowserRequiresAnAuthorizedOnlineStandaloneEpisode() throws {
        let session = fixtureSession()
        let episode = try XCTUnwrap(PlaybackEpisodeContext(item: item("current", season: "season-1", index: 2)))
        var request = playback("current", session: session, context: episode)
        XCTAssertNotNil(PlaybackEpisodeBrowserRequest(playback: request, session: session))
        XCTAssertNil(PlaybackEpisodeBrowserRequest(playback: request, session: fixtureSession(user: "other")))
        XCTAssertNil(PlaybackEpisodeBrowserRequest(playback: request, session: fixtureSession(token: "different-token")))
        XCTAssertNil(PlaybackEpisodeBrowserRequest(playback: request, session: fixtureSession(kind: .plex)))

        request.localURL = URL(fileURLWithPath: "/tmp/demo.mp4")
        XCTAssertNil(PlaybackEpisodeBrowserRequest(playback: request, session: session))
        request.localURL = nil
        request.isEpisode = false
        XCTAssertNil(PlaybackEpisodeBrowserRequest(playback: request, session: session))
        request.isEpisode = true
        request.episodeContext = nil
        XCTAssertNil(PlaybackEpisodeBrowserRequest(playback: request, session: session))
    }

    func testTrackCarryRequiresADifferentEpisodeInTheAuthorizedSeriesAndProfile() throws {
        let session = fixtureSession()
        let currentContext = try XCTUnwrap(PlaybackEpisodeContext(item: item("old", season: "season-1", index: 2)))
        let newContext = try XCTUnwrap(PlaybackEpisodeContext(item: item("new", season: "season-2", index: 1)))
        let otherSeries = try XCTUnwrap(PlaybackEpisodeContext(item: item("other", series: "unrelated", season: "season-2", index: 1)))
        let original = playback("old", session: session, context: currentContext)
        let scope = try XCTUnwrap(PlaybackEpisodeBrowserRequest(playback: original, session: session))
        var next = playback("new", session: session, context: newContext)
        XCTAssertTrue(scope.permitsTrackCarry(to: next))
        XCTAssertFalse(scope.permitsTrackCarry(to: original))
        XCTAssertFalse(scope.permitsTrackCarry(to: playback("new", session: session, context: otherSeries)))
        XCTAssertFalse(scope.permitsTrackCarry(to: playback("new", session: fixtureSession(token: "changed"), context: newContext)))
        XCTAssertFalse(scope.permitsTrackCarry(to: playback("new", session: fixtureSession(user: "other"), context: newContext)))
        XCTAssertFalse(scope.permitsTrackCarry(to: playback("new", session: fixtureSession(kind: .emby), context: newContext)))

        var sourceSpecific = PlaybackTrackSelection()
        sourceSpecific.changeSource(to: "version")
        sourceSpecific.subtitles = .off
        next.trackSelection = sourceSpecific
        XCTAssertFalse(scope.permitsTrackCarry(to: next))
    }

    func testSeasonRowsKeepScopeAndTheServerOrderOfInlineSpecials() throws {
        let session = fixtureSession()
        let current = item("current", season: "season-2", index: 2)
        let scope = try XCTUnwrap(PlaybackEpisodeContext(item: current))
        let request = try XCTUnwrap(PlaybackEpisodeBrowserRequest(playback: playback("current", session: session, context: scope),
                                                                  session: session))
        let first = item("first", season: "season-2", index: 1)
        let inline = item("inline", season: "specials", number: 0, index: 6)
        var virtual = item("virtual", season: "season-2", index: 3)
        virtual.locationType = "Virtual"
        var future = item("future", season: "season-2", index: 4)
        future.premiereDate = "2999-01-01"
        let foreign = item("foreign", series: "other", season: "season-2", index: 5)
        let wrongSeason = item("wrong-season", season: "season-3", index: 5)
        let rows = request.episodes([first, inline, current, foreign, virtual, future, wrongSeason, current],
                                    in: "season-2", policy: KidsModePolicy(enabled: false))
        XCTAssertEqual(rows.map(\.id), ["first", "inline", "current"])
        XCTAssertEqual(rows[1].seasonContextID, "season-2")
        XCTAssertEqual(rows[1].seasonID, "specials")
    }

    func testConfirmedChoicePreservesFreshProgressAndRefusesChangedIdentity() throws {
        let session = fixtureSession(kind: .emby)
        let current = item("current", season: "season-2", index: 2)
        let context = try XCTUnwrap(PlaybackEpisodeContext(item: current))
        let request = try XCTUnwrap(PlaybackEpisodeBrowserRequest(playback: playback("current", session: session, context: context),
                                                                  session: session))
        let listed = item("picked", season: "season-2", index: 3)
        var selected = listed
        selected.userData = MediaItem.UserData(positionTicks: 70_000_000, played: false)
        let next = item("next", season: "season-2", index: 4)
        let list = request.episodes([current, listed, next], in: "season-2", policy: KidsModePolicy(enabled: false))
        let first = try XCTUnwrap(request.selection(selected, from: list, in: "season-2", policy: KidsModePolicy(enabled: false)))
        XCTAssertEqual(first.episodes.map(\.id), ["current", "picked", "next"])
        XCTAssertEqual(first.index, 1)
        XCTAssertEqual(first.episodes[first.index].userData?.positionTicks, 70_000_000)
        XCTAssertNil(request.selection(current, from: list, in: "season-2", policy: KidsModePolicy(enabled: false)))
        selected.seriesID = "foreign-shared-id"
        XCTAssertNil(request.selection(selected, from: list, in: "season-2", policy: KidsModePolicy(enabled: false)))
    }

    func testReplacingQueueAtAnExplicitEpisodeRetainsThatBookmarkAndOnlyItsSeason() throws {
        let session = fixtureSession()
        var queue = PlaybackQueue(request: playback("original", session: session))
        queue.append([playback("original-next", session: session)])
        var picked = playback("picked", session: session)
        picked.resumeTicks = 70_000_000
        let requests = [playback("before", session: session), picked, playback("after", session: session)]
        let originalID = queue.playbackID
        XCTAssertTrue(queue.replaceSeason(with: requests, startingAt: 1))
        XCTAssertNotEqual(queue.playbackID, originalID)
        XCTAssertEqual(queue.current.resumeTicks, 70_000_000)
        XCTAssertEqual(queue.previous?.itemID, "before")
        XCTAssertEqual(queue.upcoming.map(\.itemID), ["after"])
        XCTAssertFalse(queue.replaceSeason(with: requests, startingAt: 3))
        XCTAssertEqual(queue.current.itemID, "picked")
    }

    private func fixtureSession(user: String = "viewer", token: String = "local-token",
                                kind: ServerKind = .jellyfin) -> ServerSession {
        ServerSession(baseURL: URL(string: "http://127.0.0.1:8096")!, serverName: "Episodes",
                      kind: kind, userID: user, userName: user, token: token, deviceID: "episode-tests")
    }

    private func playback(_ id: String, session: ServerSession, context: PlaybackEpisodeContext? = nil) -> PlaybackRequest {
        PlaybackRequest(title: id, itemID: id, serverURL: session.baseURL, userID: session.userID,
                        authorization: session.authorization, accessToken: session.token, usesJellyfinEDL: true,
                        isEpisode: true, deviceID: session.deviceID, serverKind: session.kind,
                        accountID: session.accountID, episodeContext: context)
    }

    private func item(_ id: String, series: String = "series", season: String, number: Int = 2, index: Int) -> MediaItem {
        var entry = MediaItem(id: id, name: id, type: "Episode")
        entry.seriesID = series
        entry.seasonID = season
        entry.parentIndexNumber = number
        entry.indexNumber = index
        return entry
    }
}
