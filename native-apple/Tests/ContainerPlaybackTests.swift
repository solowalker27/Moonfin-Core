import Foundation
import XCTest
@testable import MoonfinNative

final class ContainerPlaybackTests: XCTestCase {
    #if os(iOS)
    func testJellyfinPlaylistProjectionMatchesPinnedSortsAndFilters() throws {
        let input = """
        [
          {"Id":"m0","PlaylistItemId":"entry-0","Name":"Zulu","SortName":"Beta","Type":"Movie",
           "DateCreated":"2025-03-01T10:00:00Z","PremiereDate":"2023-01-01T00:00:00Z","RunTimeTicks":400,
           "CommunityRating":7,"CriticRating":80,"UserData":{"Played":true,"PlayCount":4,"LastPlayedDate":"2026-03-01T00:00:00Z"}},
          {"Id":"m1","PlaylistItemId":"entry-1","Name":"Alpha","SortName":"Zulu","Type":"Movie",
           "DateCreated":"2025-02-01T10:00:00Z","PremiereDate":"2022-01-01T00:00:00Z","RunTimeTicks":300,
           "CommunityRating":8,"CriticRating":75,"UserData":{"IsFavorite":true,"Played":false,"PlaybackPositionTicks":10,"PlayCount":1}},
          {"Id":"a1","PlaylistItemId":"entry-2","Name":"Track","Type":"Audio",
           "DateCreated":"2025-01-01T10:00:00Z","PremiereDate":"2021-01-01T00:00:00Z","RunTimeTicks":200,
           "CommunityRating":6,"UserData":{"IsFavorite":true,"Played":false,"PlayCount":0,"LastPlayedDate":"2026-01-01T00:00:00Z"}}
        ]
        """
        let seed = try JSONDecoder().decode([MediaItem].self, from: Data(input.utf8))
        let entries = seed + [seed[0]]
        var options = JellyfinPlaylistBrowseOptions()
        XCTAssertTrue(options.isOriginalOrder)
        XCTAssertEqual(options.displayedOrdinals(in: entries), [0, 1, 2, 3])
        options.descending = true
        XCTAssertEqual(options.displayedOrdinals(in: entries), [3, 2, 1, 0])
        options.descending = false

        let sorts: [(JellyfinPlaylistBrowseOptions.Order, [Int])] = [
            (.name, [0, 3, 2, 1]), (.dateAdded, [2, 1, 0, 3]), (.releaseDate, [2, 1, 0, 3]),
            (.communityRating, [2, 0, 3, 1]), (.criticRating, [2, 1, 0, 3]), (.runtime, [2, 1, 0, 3]),
            (.lastPlayed, [1, 2, 0, 3]), (.playCount, [2, 1, 0, 3]),
        ]
        for (sort, order) in sorts {
            options.sort = sort
            XCTAssertEqual(options.displayedOrdinals(in: entries), order, sort.rawValue)
        }
        options.descending = true
        XCTAssertEqual(options.displayedOrdinals(in: entries), [0, 3, 1, 2])
        options = .init()
        let statuses: [(LibraryBrowseFilters.PlayedStatus, [Int])] = [
            (.played, [0, 3]), (.unplayed, [2]), (.inProgress, [1]),
        ]
        for (played, order) in statuses {
            options.playedStatus = played
            XCTAssertEqual(options.displayedOrdinals(in: entries), order)
        }
        options.favoritesOnly = true
        options.mediaType = "Audio"
        XCTAssertEqual(options.displayedOrdinals(in: entries), [])
        options.playedStatus = .all
        XCTAssertEqual(options.displayedOrdinals(in: entries), [2])
        options = .init()
        options.sort = .random
        options.randomSeed = 729
        let randomized = options.displayedOrdinals(in: entries)
        XCTAssertEqual(randomized.sorted(), [0, 1, 2, 3])
        XCTAssertEqual(options.displayedOrdinals(in: entries), randomized)
        XCTAssertFalse(options.isOriginalOrder)
        XCTAssertEqual(entries.map(\.id), ["m0", "m1", "a1", "m0"])
    }
    #endif

    func testScopedMovieCollectionPlaybackRequiresCompleteExactMoviesAndPreservesBookmark() throws {
        let viewer = ServerSession(baseURL: try XCTUnwrap(URL(string: "https://jellyfin.example")), serverName: "Fixture",
                                   kind: .jellyfin, userID: "viewer", userName: "Viewer", token: "fixture", deviceID: "queue")
        let browser = GenreBrowser(server: .init(session: viewer))
        let genre = GenreCategory(id: "exact-genre", name: "Genre", count: nil)
        let request = try browser.movieCollectionPlaybackRequest(collectionID: "exact-collection", genre: genre)
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(url.path, "/Users/viewer/Items")
        let values = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let query = Dictionary(uniqueKeysWithValues: values.map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query["ParentId"], "exact-collection")
        XCTAssertEqual(query["GenreIds"], genre.id)
        XCTAssertEqual(query["IncludeItemTypes"], "Movie")
        XCTAssertEqual(query["Recursive"], "false")
        XCTAssertEqual(query["SortBy"], "SortName")
        XCTAssertEqual(query["EnableTotalRecordCount"], "true")
        XCTAssertTrue(Set(query["Fields"]?.split(separator: ",") ?? []).isSuperset(of: ["MediaSources", "UserData"]))
        XCTAssertNil(query["Limit"])
        XCTAssertNil(query["CollapseBoxSetItems"])

        let ordered: [[String: Any]] = [
            ["Id": "watched", "Name": "First Movie", "Type": "Movie", "MediaSources": [["Id": "watched-source"]],
             "UserData": ["Played": true]],
            ["Id": "resume", "Name": "Middle Movie", "Type": "Movie", "MediaSources": [["Id": "resume-source"]],
             "UserData": ["PlaybackPositionTicks": 180_000_000]],
            ["Id": "virtual", "Name": "Missing Movie", "Type": "Movie", "LocationType": "Virtual"],
            ["Id": "linked", "Name": "Outside Movie", "Type": "Movie", "MediaSources": [["Id": "linked-source"]]],
        ]
        func snapshot(_ rows: [[String: Any]], total: Int?) throws -> MediaPage {
            let payload: [String: Any] = ["Items": rows, "TotalRecordCount": total.map { $0 as Any } ?? NSNull()]
            return try JSONDecoder().decode(MediaPage.self, from: JSONSerialization.data(withJSONObject: payload))
        }
        let exact = try GenreBrowser.completeMovieCollectionPlaybackMembers(snapshot(ordered, total: ordered.count))
        let collection = MediaItem(id: "exact-collection", name: "Stock BoxSet", type: "BoxSet")
        let resumed = try XCTUnwrap(ContainerPlaybackPlanner.genreMovieCollectionPlan(
            for: collection, entries: exact, resume: true, startsAtFirstEntry: false))
        XCTAssertEqual(resumed.first.id, "resume")
        XCTAssertEqual(resumed.resumeTicks, 180_000_000)
        XCTAssertEqual(resumed.upcoming.map(\.id), ["linked"])
        let shuffled = try XCTUnwrap(ContainerPlaybackPlanner.genreMovieCollectionPlan(
            for: collection, entries: exact, resume: false, startsAtFirstEntry: true))
        XCTAssertEqual(shuffled.first.id, "watched")
        XCTAssertEqual(shuffled.upcoming.map(\.id), ["resume", "linked"])
        XCTAssertEqual(shuffled.resumeTicks, 0)

        for incomplete in [try snapshot(ordered, total: nil), try snapshot(ordered, total: 5),
                            try snapshot([ordered[0], ordered[0]], total: 2),
                            try snapshot([["Id": "series", "Name": "Wrong Type", "Type": "Series"]], total: 1)] {
            XCTAssertThrowsError(try GenreBrowser.completeMovieCollectionPlaybackMembers(incomplete))
        }
    }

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
