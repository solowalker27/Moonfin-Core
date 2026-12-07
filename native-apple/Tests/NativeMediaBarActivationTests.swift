import XCTest
@testable import MoonfinNative

final class NativeMediaBarActivationTests: XCTestCase {
    private let unrestricted = KidsModePolicy(enabled: false)

    func testVisibleActionsMatchTheMediaBarStylesThatOfferThem() {
        XCTAssertEqual(NativeMediaBarMode.allCases.filter(NativeMediaBarActivation.showsVisibleActions),
                       [.makd, .bookshelf, .gallery])
    }

    func testFeaturedPlayUsesOwnedMoviesOrSeriesAndNeverAnOutsideIdentifier() throws {
        let film = MediaItem(id: "movie", name: "Film", type: "Movie")
        let series = MediaItem(id: "series", name: "Series", type: "Series")
        let trailer = MediaItem(id: "trailer", name: "Trailer", type: "Trailer")
        let outside = try XCTUnwrap(ExternalChartsClient.decode(Data(
            #"{"success":true,"items":[{"name":"Outside","type":"Movie","providerIds":{"tmdb":703},"backdropUrl":"/wide.jpg"}]}"#.utf8
        )).first)
        let exactMatch = try XCTUnwrap(NativeMediaBarSlide.fromChart(outside, owned: film, fallbackBackdrop: nil))
        let unowned = try XCTUnwrap(NativeMediaBarSlide.fromChart(outside, owned: nil, fallbackBackdrop: nil))

        XCTAssertEqual(NativeMediaBarActivation.playableItem(from: .local(film), policy: unrestricted)?.id, film.id)
        XCTAssertEqual(NativeMediaBarActivation.playableItem(from: .local(series), policy: unrestricted)?.id, series.id)
        XCTAssertEqual(NativeMediaBarActivation.playableItem(from: exactMatch, policy: unrestricted)?.id, film.id)
        XCTAssertNil(NativeMediaBarActivation.playableItem(from: unowned, policy: unrestricted))
        XCTAssertNil(NativeMediaBarActivation.playableItem(from: .local(trailer), policy: unrestricted))
        XCTAssertNil(NativeMediaBarActivation.playableItem(from: .local(.init(id: "", name: "Unknown", type: "Movie")),
                                                            policy: unrestricted))
    }

    @MainActor
    func testAutoplayIntentIsOneShotAndRequiresTheSameAuthorizedItemAndAccount() {
        let film = MediaItem(id: "movie", name: "Film", type: "Movie")
        let sameIDWrongType = MediaItem(id: "movie", name: "Other", type: "Series")
        let otherID = MediaItem(id: "another-movie", name: "Another", type: "Movie")
        let request = NativeMediaBarActivation.Intent(item: film, accountID: "viewer")

        XCTAssertFalse(request.take(authorized: sameIDWrongType, accountID: "viewer", policy: unrestricted))
        XCTAssertFalse(request.take(authorized: otherID, accountID: "viewer", policy: unrestricted))
        XCTAssertFalse(request.take(authorized: film, accountID: "other", policy: unrestricted))
        XCTAssertTrue(request.take(authorized: film, accountID: "viewer", policy: unrestricted))
        XCTAssertFalse(request.take(authorized: film, accountID: "viewer", policy: unrestricted))
        XCTAssertTrue(NativeMediaBarActivation.Intent(item: film, accountID: "viewer")
            .take(authorized: film, accountID: "viewer", policy: unrestricted))
    }

    @MainActor
    func testHomeActivityIntentAcceptsExactEpisodesAndStillRequiresTheSameUnlockedProfile() {
        let episode = MediaItem(id: "episode", name: "Actual Next Up", type: "Episode")
        let otherEpisode = MediaItem(id: "different", name: "Other Episode", type: "Episode")
        let series = MediaItem(id: "series", name: "Series", type: "Series")
        let movie = MediaItem(id: "movie", name: "Movie", type: "Movie")
        let trailer = MediaItem(id: "trailer", name: "Trailer", type: "Trailer")
        XCTAssertNil(NativeMediaBarActivation.playableItem(from: .local(episode), policy: unrestricted))
        for item in [movie, episode, series] {
            XCTAssertEqual(NativeMediaBarActivation.activityPlayableItem(item, policy: unrestricted)?.id, item.id)
        }
        XCTAssertNil(NativeMediaBarActivation.activityPlayableItem(trailer, policy: unrestricted))
        let intent = NativeMediaBarActivation.Intent(item: episode, accountID: "viewer", source: .activity)
        XCTAssertFalse(intent.take(authorized: otherEpisode, accountID: "viewer", policy: unrestricted))
        XCTAssertFalse(intent.take(authorized: episode, accountID: "other", policy: unrestricted))
        XCTAssertFalse(intent.take(authorized: episode, accountID: "viewer", policy: .init(enabled: true)))
        XCTAssertTrue(intent.take(authorized: episode, accountID: "viewer", policy: unrestricted))
        XCTAssertFalse(intent.take(authorized: episode, accountID: "viewer", policy: unrestricted))
    }

}
