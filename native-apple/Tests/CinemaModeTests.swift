import Foundation
import XCTest
@testable import MoonfinNative

final class CinemaModeTests: XCTestCase {
    // packages/server_jellyfin/lib/src/api/jellyfin_items_api.dart and the Emby equivalent
    func testTheIntroRequestUsesTheAuthenticatedUsersRouteAndKeepsTheServerPrefix() throws {
        let address = try XCTUnwrap(URL(string: "https://media.example.invalid/prefix"))
        for kind in [ServerKind.jellyfin, .emby] {
            let session = ServerSession(baseURL: address, serverName: "Fixture", kind: kind, userID: "viewer",
                                        userName: "Viewer", token: "fixture-token", deviceID: "fixture-device")
            let request = try MediaServer(session: session).request(for: .cinemaPrerolls("feature"))
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path(), "/prefix/Users/viewer/Items/feature/Intros")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), session.authorization)
        }
    }

    func testProfilesKeepIndependentMovieEpisodeAndSkipPreferences() {
        var settings = CinemaModePreferences()
        XCTAssertEqual(settings.options(for: "viewer"), CinemaModeOptions())
        settings.set(CinemaModeOptions(enabled: false, episodes: true, skipButton: true), for: "viewer")
        let restored = CinemaModePreferences(data: settings.data)
        XCTAssertEqual(restored.options(for: "viewer"),
                       CinemaModeOptions(enabled: false, episodes: true, skipButton: true))
        XCTAssertEqual(restored.options(for: "guest"), CinemaModeOptions())
    }

    func testFreshPlexMoviesCanUseCinemaWithoutASeparateCatalogMediaType() throws {
        let movie = MediaItem(id: "42", name: "Plex Feature", type: "Movie")
        let request = PlaybackRequest(
            title: movie.name, itemID: movie.id, serverURL: try XCTUnwrap(URL(string: "https://media.example.invalid")),
            userID: "viewer", authorization: "", accessToken: "issued-token", usesJellyfinEDL: false,
            mediaSourceID: "51", serverKind: .plex
        )
        let options = CinemaModeOptions()
        XCTAssertTrue(CinemaModePlan.applies(to: movie, request: request, openingTicks: 0, options: options))
        let clip = MediaItem(id: "8", name: "Local pre-roll", type: "Video")
        var queue = PlaybackQueue(
            request: request, prerolls: CinemaModePlan.requests(from: [clip], before: request, skipButton: true)
        )
        XCTAssertEqual(queue.current.itemID, clip.id)
        XCTAssertEqual(queue.current.accessToken, request.accessToken)
        XCTAssertTrue(queue.advanceCinemaPreroll(playbackID: queue.playbackID))
        XCTAssertEqual(queue.current.itemID, movie.id)
        XCTAssertEqual(queue.current.mediaSourceID, "51")
        XCTAssertFalse(CinemaModePlan.applies(to: movie, request: request, openingTicks: 2_000_000, options: options))
    }

    // lib/ui/screens/detail/item_detail_screen.dart _prerollsForStart
    func testOnlyFreshEligibleVideoRequestsPrerolls() throws {
        let options = CinemaModeOptions()
        let movie = MediaItem(id: "feature", name: "Feature", type: "Movie", mediaType: "Video")
        let episode = MediaItem(id: "feature", name: "Episode", type: "Episode", mediaType: "Video")
        let live = MediaItem(id: "feature", name: "Live TV", type: "TvChannel", mediaType: "Video")
        let audio = MediaItem(id: "feature", name: "Album", type: "Audio", mediaType: "Audio")
        let ongoing = try JSONDecoder().decode(MediaItem.self, from: Data(
            #"{"Id":"feature","Name":"Ongoing recording","Type":"Movie","MediaType":"Video","Status":"InProgress"}"#.utf8
        ))
        let target = try targetRequest()
        let kids = KidsModePolicy(enabled: true)
        XCTAssertTrue(CinemaModePlan.applies(to: movie, request: target, openingTicks: 0, options: options))
        XCTAssertFalse(CinemaModePlan.applies(to: movie, request: target, openingTicks: 10_000_000, options: options))
        XCTAssertFalse(CinemaModePlan.applies(to: episode, request: target, openingTicks: 0, options: options))
        XCTAssertTrue(CinemaModePlan.applies(to: episode, request: target, openingTicks: 0,
                                             options: CinemaModeOptions(episodes: true)))
        XCTAssertFalse(CinemaModePlan.applies(to: episode, request: target, openingTicks: 0,
                                              options: CinemaModeOptions(enabled: false, episodes: true)))
        for excluded in [live, audio, ongoing] {
            XCTAssertFalse(CinemaModePlan.applies(to: excluded, request: target, openingTicks: 0, options: options))
        }
        XCTAssertFalse(CinemaModePlan.applies(to: movie, request: target, openingTicks: 0, options: options, kidsMode: kids))
    }

    func testQueueStartsAndFinishesEachPrerollWithoutReplacingTheFeaturesSelectedVersion() throws {
        let target = try targetRequest()
        let clip = MediaItem(id: "clip", name: "Cinema Preview", type: "Trailer", runtimeTicks: 120_000_000)
        let unsafeRepeat = MediaItem(id: target.itemID, name: "Target Posed as Preroll", type: "Movie", mediaType: "Video")
        let audio = MediaItem(id: "audio", name: "Audio", type: "Audio", mediaType: "Audio")
        let requests = CinemaModePlan.requests(from: [clip, unsafeRepeat, audio, clip], before: target, skipButton: true)
        XCTAssertEqual(requests.map(\.itemID), ["clip", "clip"])
        XCTAssertTrue(requests.allSatisfy { $0.cinemaPreroll == .skippable && !$0.usesJellyfinEDL && $0.mediaSourceID == nil })
        XCTAssertTrue(requests.allSatisfy { $0.authorization == target.authorization && $0.accountID == target.accountID })

        var queue = PlaybackQueue(request: target, prerolls: requests)
        let firstOccurrence = queue.playbackID
        XCTAssertEqual(queue.current.itemID, "clip")
        XCTAssertTrue(queue.advanceCinemaPreroll(playbackID: firstOccurrence))
        XCTAssertNotEqual(queue.playbackID, firstOccurrence)
        XCTAssertFalse(queue.advanceCinemaPreroll(playbackID: firstOccurrence))
        XCTAssertEqual(queue.current.itemID, "clip")
        XCTAssertTrue(queue.advanceCinemaPreroll(playbackID: queue.playbackID))
        XCTAssertEqual(queue.current.itemID, target.itemID)
        XCTAssertEqual(queue.current.mediaSourceID, "selected-version")
        XCTAssertTrue(queue.current.usesJellyfinEDL)
        XCTAssertNil(queue.current.cinemaPreroll)
        XCTAssertFalse(queue.advanceCinemaPreroll(playbackID: queue.playbackID))
    }

    // test/playback/cinema_skip_controller_test.dart
    func testTheSkipButtonRequiresMoreThanTenSecondsAndRejectsRapidRepeats() {
        XCTAssertFalse(CinemaSkipWindow.offersButton(preroll: .standard, duration: 20))
        XCTAssertFalse(CinemaSkipWindow.offersButton(preroll: .skippable, duration: nil))
        XCTAssertFalse(CinemaSkipWindow.offersButton(preroll: .skippable, duration: 10))
        XCTAssertTrue(CinemaSkipWindow.offersButton(preroll: .skippable, duration: 10.01))
        let now = ContinuousClock.now
        XCTAssertTrue(CinemaSkipWindow.canSkip(after: nil, now: now))
        XCTAssertFalse(CinemaSkipWindow.canSkip(after: now, now: now + .milliseconds(399)))
        XCTAssertTrue(CinemaSkipWindow.canSkip(after: now, now: now + .milliseconds(400)))
    }

    private func targetRequest() throws -> PlaybackRequest {
        PlaybackRequest(title: "Feature", itemID: "feature",
                        serverURL: try XCTUnwrap(URL(string: "https://media.example.invalid")),
                        userID: "viewer", authorization: "fixture-authorization", accessToken: "fixture-token",
                        usesJellyfinEDL: true, mediaSourceID: "selected-version", serverKind: .jellyfin, accountID: "fixture")
    }
}
