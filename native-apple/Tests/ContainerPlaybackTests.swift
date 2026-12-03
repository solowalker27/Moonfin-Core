import Foundation
import XCTest
@testable import MoonfinNative

final class ContainerPlaybackTests: XCTestCase {
    // The Series/Season playback selection in lib/ui/screens/detail/item_detail_screen.dart.
    func testPartlyWatchedSeriesResumesTheEpisodeInProgress() throws {
        let series = MediaItem(id: "series", name: "Series", type: "Series")
        let firstUnwatched = episode("early", season: 1, number: 1)
        let inProgress = episode("current", season: 2, number: 3, position: 90_000_000)
        let next = episode("next", season: 2, number: 4)
        let special = episode("special", season: 0, number: 1, position: 10_000_000)

        let plan = try XCTUnwrap(ContainerPlaybackPlanner.plan(
            for: series, entries: [next, special, firstUnwatched, inProgress], resume: true
        ))
        XCTAssertEqual(plan.kind, .episodic)
        XCTAssertEqual(plan.first.id, inProgress.id)
        XCTAssertEqual(plan.resumeTicks, 90_000_000)
        XCTAssertEqual(plan.upcoming.map(\.id), [next.id])
    }

    func testSeasonStartsAtAnUnwatchedEpisodeWhenNothingIsInProgress() throws {
        let season = MediaItem(id: "season", name: "Season", type: "Season", indexNumber: 1, seriesID: "series")
        let watched = episode("watched", season: 1, number: 1, position: 42, played: true)
        let unwatched = episode("unwatched", season: 1, number: 2)
        let following = episode("next", season: 1, number: 3)
        let plan = try XCTUnwrap(ContainerPlaybackPlanner.plan(
            for: season, entries: [following, watched, unwatched], resume: true
        ))
        XCTAssertEqual(plan.first.id, unwatched.id)
        XCTAssertEqual(plan.resumeTicks, 0)
        XCTAssertEqual(plan.upcoming.map(\.id), [following.id])
    }

    // The music-album branch remembers the track but starts that track from zero.
    func testAlbumStartsTheInProgressTrackAtZeroAndPreservesDiscOrder() throws {
        let album = MediaItem(id: "album", name: "Album", type: "MusicAlbum", mediaType: "Audio")
        let first = track("first", disc: 1, number: 1)
        let second = track("second", disc: 1, number: 2, position: 40_000_000)
        let third = track("third", disc: 2, number: 1)

        XCTAssertFalse(album.isPlayable, "The album must resolve into a track queue before opening the player.")
        let resumed = try XCTUnwrap(ContainerPlaybackPlanner.plan(
            for: album, entries: [third, first, second], resume: true
        ))
        XCTAssertEqual(resumed.kind, .album)
        XCTAssertEqual(resumed.first.id, second.id)
        XCTAssertEqual(resumed.resumeTicks, 0)
        XCTAssertEqual(resumed.upcoming.map(\.id), [third.id])

        let restarted = try XCTUnwrap(ContainerPlaybackPlanner.plan(
            for: album, entries: [third, first, second], resume: false
        ))
        XCTAssertEqual(restarted.first.id, first.id)
        XCTAssertEqual(restarted.upcoming.map(\.id), [second.id, third.id])
    }

    func testSelectingAnAlbumTrackQueuesWhatFollowsWithoutSeeking() throws {
        let album = MediaItem(id: "album", name: "Album", type: "MusicAlbum")
        let first = track("first", disc: 1, number: 1, position: 40_000_000)
        let selected = track("selected", disc: 1, number: 2, position: 60_000_000)
        let last = track("last", disc: 2, number: 1)
        let plan = try XCTUnwrap(ContainerPlaybackPlanner.plan(
            for: album, entries: [last, first, selected], resume: true, startingAt: selected.id
        ))
        XCTAssertEqual(plan.first.id, selected.id)
        XCTAssertEqual(plan.resumeTicks, 0)
        XCTAssertEqual(plan.upcoming.map(\.id), [last.id])
    }

    // Flutter uses the playlist's order and resumes its partly watched item.
    func testPlaylistPreservesServerOrderAndRepeatsAfterTheResumePoint() throws {
        let playlist = MediaItem(id: "playlist", name: "Playlist", type: "Playlist")
        let first = MediaItem(id: "video", name: "Video", type: "Movie",
                              userData: MediaItem.UserData(positionTicks: 40_000_000))
        let second = track("track", disc: 1, number: 1)
        let container = MediaItem(id: "folder", name: "Folder", type: "Folder")
        let plan = try XCTUnwrap(ContainerPlaybackPlanner.plan(
            for: playlist, entries: [first, second, container, first], resume: true
        ))
        XCTAssertEqual(plan.kind, .playlist)
        XCTAssertEqual(plan.first.id, first.id)
        XCTAssertEqual(plan.resumeTicks, 40_000_000)
        XCTAssertEqual(plan.upcoming.map(\.id), [second.id, first.id])
    }

    func testExplicitPlaylistQueueKeepsRepeatedOccurrences() throws {
        let first = playbackRequest("first")
        let second = playbackRequest("second")
        var queue = PlaybackQueue(request: first)
        queue.append([second, first, first], allowRepeats: true)
        XCTAssertEqual(queue.upcoming.map(\.itemID), ["second", "first", "first"])
        XCTAssertTrue(queue.playUpcoming(at: 1))
        XCTAssertEqual(queue.current.itemID, "first")
        XCTAssertEqual(queue.previous?.itemID, "second")
        XCTAssertTrue(queue.finish(playbackID: queue.playbackID))
        XCTAssertTrue(queue.advance(try XCTUnwrap(queue.nextUp)))
        XCTAssertEqual(queue.current.itemID, "first")
        XCTAssertTrue(queue.upcoming.isEmpty)
    }

    func testAnEmptyOrUnsupportedContainerDoesNotPrepareAPlayer() {
        let album = MediaItem(id: "album", name: "Album", type: "MusicAlbum")
        let person = MediaItem(id: "person", name: "Person", type: "Person")
        XCTAssertNil(ContainerPlaybackPlanner.plan(for: album, entries: [], resume: true))
        XCTAssertNil(ContainerPlaybackPlanner.plan(for: person, entries: [track("track", disc: 1, number: 1)], resume: true))
    }

    private func episode(_ id: String, season: Int, number: Int, position: Int64? = nil, played: Bool = false) -> MediaItem {
        MediaItem(id: id, name: id, type: "Episode", indexNumber: number, parentIndexNumber: season, seriesID: "series",
                  userData: MediaItem.UserData(positionTicks: position, played: played))
    }

    private func track(_ id: String, disc: Int, number: Int, position: Int64? = nil) -> MediaItem {
        MediaItem(id: id, name: id, type: "Audio", indexNumber: number, parentIndexNumber: disc,
                  userData: MediaItem.UserData(positionTicks: position, played: false))
    }

    private func playbackRequest(_ itemID: String) -> PlaybackRequest {
        PlaybackRequest(title: itemID, itemID: itemID, serverURL: nil, userID: "", authorization: "",
                        accessToken: "", usesJellyfinEDL: false)
    }
}
