import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class LibraryMyRatingTests: XCTestCase {
    func testLikeAndDislikeOptionsRequireEveryProviderToSupportThem() {
        XCTAssertEqual(group([.jellyfin]).myRatingOptions, [.all, .like, .dislike])
        XCTAssertEqual(group([.emby, .jellyfin]).myRatingOptions, [.all, .like, .dislike])
        XCTAssertEqual(group([.jellyfin], kind: .shows).myRatingOptions, [.all, .like, .dislike])
        XCTAssertTrue(group([.plex]).myRatingOptions.isEmpty)
        XCTAssertTrue(group([.emby, .plex]).myRatingOptions.isEmpty)
        XCTAssertTrue(group([]).myRatingOptions.isEmpty)
    }

    func testMyRatingSharesOneProviderFiltersParameterWithWatchStatusAndHonorsIndependentPredicates() throws {
        let filters = LibraryBrowseFilters(playedStatus: .inProgress, favoritesOnly: true, years: [2024],
                                          contentRatings: ["PG"], audioLanguages: ["eng"], subtitleLanguages: ["spa"],
                                          tags: ["Archive"], genres: ["Drama"], videoQuality: [.hd],
                                          videoFeatures: [.trailer], videoSources: [.dvd], myRating: .like)
        for kind in [ServerKind.jellyfin, .emby] {
            let items = try parameters(kind, filters: filters)
            XCTAssertEqual(items.filter { $0.name == "Filters" }.compactMap(\.value), ["IsResumable,Likes"])
            let query = Dictionary(uniqueKeysWithValues: items.compactMap { item in item.value.map { (item.name, $0) } })
            XCTAssertEqual(query["IsFavorite"], "true")
            XCTAssertEqual(query["Years"], "2024")
            XCTAssertEqual(query["OfficialRatings"], "PG")
            XCTAssertEqual(query["AudioLanguages"], "eng")
            XCTAssertEqual(query["SubtitleLanguages"], "spa")
            XCTAssertEqual(query["Tags"], "Archive")
            XCTAssertEqual(query["Genres"], "Drama")
            XCTAssertEqual(query[kind == .emby ? "IsHD" : "IsHd"], "true")
            XCTAssertEqual(query["HasTrailer"], "true")
            XCTAssertEqual(query["VideoTypes"], "Dvd")
            XCTAssertEqual(query["StartIndex"], "60")
            let dislike = try parameters(kind, filters: .init(playedStatus: .unplayed, myRating: .dislike))
            XCTAssertEqual(dislike.first { $0.name == "Filters" }?.value, "IsUnplayed,Dislikes")
            let likeOnly = try parameters(kind, filters: .init(myRating: .like))
            XCTAssertEqual(likeOnly.first { $0.name == "Filters" }?.value, "Likes")
            let unfiltered = try parameters(kind, filters: .init(myRating: .all))
            XCTAssertFalse(unfiltered.contains { $0.name == "Filters" })
        }
        let plex = try parameters(.plex, filters: .init(playedStatus: .unplayed, myRating: .dislike))
        XCTAssertFalse(plex.contains { $0.name == "Filters" })
        XCTAssertEqual(plex.first { $0.name == "unwatched" }?.value, "1")
    }

    func testProfilePreferencesPersistRatingAndMixedPlexOnlyClampsTheEffectiveQuery() throws {
        let alpha = LibraryBrowsingPreferences.Scope(accountID: "alpha", libraryID: "moonfin-merged-movies", genreID: nil)
        let beta = LibraryBrowsingPreferences.Scope(accountID: "beta", libraryID: "moonfin-merged-movies", genreID: nil)
        let otherLibrary = LibraryBrowsingPreferences.Scope(accountID: "alpha", libraryID: "movies", genreID: nil)
        let saved = LibraryBrowseFilters(playedStatus: .unplayed, favoritesOnly: true, years: [2024], myRating: .dislike)
        var preferences = LibraryBrowsingPreferences()
        var options = preferences.options(scope: alpha, initialFilter: .all)
        options.filters = saved
        preferences.save(options, scope: alpha)

        let reloaded = LibraryBrowsingPreferences(data: preferences.data)
        XCTAssertEqual(reloaded.options(scope: alpha, initialFilter: .all).filters, saved)
        XCTAssertEqual(reloaded.options(scope: beta, initialFilter: .all).filters.myRating, .all)
        XCTAssertEqual(reloaded.options(scope: otherLibrary, initialFilter: .all).filters.myRating, .all)
        let effective = group([.jellyfin, .plex]).supportedBrowseFilters(saved)
        XCTAssertEqual(effective.myRating, .all)
        XCTAssertEqual(effective.playedStatus, .unplayed)
        XCTAssertTrue(effective.favoritesOnly)
        XCTAssertEqual(effective.years, [2024])
        XCTAssertEqual(saved.myRating, .dislike)
        XCTAssertEqual(reloaded.options(scope: alpha, initialFilter: .all).filters.myRating, .dislike)

        let old = try JSONDecoder().decode(LibraryBrowseFilters.self, from: Data(#"{"playedStatus":"played"}"#.utf8))
        XCTAssertEqual(old, .init(playedStatus: .played))
        let liked = MediaItem(id: "liked", name: "Like", type: "Movie", userData: .init(likes: true))
        let disliked = MediaItem(id: "disliked", name: "Dislike", type: "Movie", userData: .init(likes: false))
        let unrated = MediaItem(id: "unrated", name: "Unrated", type: "Movie")
        XCTAssertTrue(LibraryBrowseFilters(myRating: .like).includes(liked))
        XCTAssertTrue(LibraryBrowseFilters(myRating: .dislike).includes(disliked))
        XCTAssertFalse(LibraryBrowseFilters(myRating: .dislike).includes(liked))
        XCTAssertFalse(LibraryBrowseFilters(myRating: .dislike).includes(unrated))
        XCTAssertFalse(LibraryBrowseFilters(myRating: .like).includes(unrated))
    }

    private func group(_ kinds: [ServerKind], kind: FederatedLibrary.Kind = .movies) -> FederatedLibrary.Group {
        .init(kind: kind, members: kinds.enumerated().map { index, kind in
            .init(session: session(kind, index: index), libraryID: "movies-\(index)")
        })
    }

    private func session(_ kind: ServerKind, index: Int = 0) -> ServerSession {
        .init(baseURL: URL(string: "https://media.example.test/\(kind.rawValue)/\(index)")!, serverName: kind.name,
              kind: kind, userID: "viewer", userName: "Viewer", token: "fixture-token", deviceID: "phone")
    }

    private func parameters(_ kind: ServerKind, filters: LibraryBrowseFilters) throws -> [URLQueryItem] {
        let server = MediaServer(session: session(kind))
        let parentID = kind == .plex ? "plex-section:12" : "movies"
        let request = try server.request(for: .items(parentID: parentID, startIndex: 60, sort: .title,
                                                     filter: .all, browseFilters: filters))
        let url = try XCTUnwrap(request.url)
        return try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
    }
}
