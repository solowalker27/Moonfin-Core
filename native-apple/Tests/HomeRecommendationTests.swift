import Foundation
import XCTest
@testable import MoonfinNative

final class HomeRecommendationTests: XCTestCase {
    // test/data/services/recommendation_scoring_test.dart
    func testMatchingAllCategoriesScoresTwoHundred() throws {
        let base = try fullTitle(name: "Dune")
        let sequel = try fullTitle(name: "Dune: Part Two")
        XCTAssertEqual(HomeRecommendationScoring.score(sequel, anchoredOn: base), 200, accuracy: 0.0001)
        XCTAssertTrue(HomeRecommendationScoring.relatedTitles("Alien", "Aliens"))
        XCTAssertTrue(HomeRecommendationScoring.relatedTitles("The Dark Knight", "The Dark Knight Rises"))
        XCTAssertFalse(HomeRecommendationScoring.relatedTitles("The Dark Knight", "Dark Waters"))
        XCTAssertFalse(HomeRecommendationScoring.relatedTitles("Alien", "The Alienist"))
    }

    // test/data/services/recommendation_filler_test.dart
    func testFiltersWatchedAndAdultTitlesThenRanksAndFillsSparseResults() {
        var base = MediaItem(id: "movie", name: "Dune", type: "Movie", officialRating: "PG-13", genres: ["Adventure"])
        base.userData = .init(played: true)
        let unrelated = MediaItem(id: "filler", name: "Field Recordings", type: "Movie", officialRating: "PG", premiereDate: "2026-01-01")
        var watched = MediaItem(id: "watched", name: "Dune: Legacy", type: "Movie", officialRating: "PG-13", genres: ["Adventure"])
        watched.userData = .init(played: true)
        let related = MediaItem(id: "sequel", name: "Dune: Part Two", type: "Movie", officialRating: "PG", genres: ["Adventure"])
        let adult = MediaItem(id: "adult", name: "Dune: Legacy", type: "Movie", officialRating: "R")
        let noRating = MediaItem(id: "unrated", name: "Unrated", type: "Movie")
        let show = MediaItem(id: "show", name: "Dune: Origins", type: "Series", officialRating: "TV-PG")
        let candidates = [base, unrelated, noRating, adult, watched, related, related, show]
        var options = HomeRecommendationOptions()
        options.limitRating = true
        XCTAssertEqual(HomeRecommendationScoring.select(candidates, anchoredOn: base, options: options).map(\.id),
                       ["sequel", "filler"])
        options.includeWatched = true
        options.limitRating = false
        let ids = HomeRecommendationScoring.select(candidates, anchoredOn: base, options: options).map(\.id)
        XCTAssertEqual(Set(ids), ["sequel", "filler", "adult", "watched", "unrated"])
    }

    // row_data_source.dart keeps the full ordered Since You Watched pool beyond its 15-item preview.
    func testExpandedMovieShelfPreservesItsPreviewOrderForBothSources() {
        let anchor = MediaItem(id: "anchor", name: "Atlas", type: "Movie", genres: ["Drama"])
        let titles = (0..<30).map { index in
            MediaItem(id: "movie-\(index)", name: index.isMultiple(of: 2) ? "Atlas Entry \(index)" : "Orchard \(index)",
                      type: "Movie", genres: ["Drama"])
        }
        var watched = MediaItem(id: "watched", name: "Atlas Rewatch", type: "Movie")
        watched.userData = .init(played: true)
        let candidates = [anchor, watched] + titles + [titles[0]]
        for provider in HomeRecommendationOptions.Provider.allCases {
            var options = HomeRecommendationOptions()
            options.provider = provider
            let preview = HomeRecommendationScoring.select(candidates, anchoredOn: anchor, options: options)
            let expanded = HomeRecommendationScoring.select(candidates, anchoredOn: anchor, options: options, limit: 100)
            XCTAssertEqual(preview.count, 15)
            XCTAssertEqual(preview.map(\.id), Array(expanded.prefix(15)).map(\.id))
            XCTAssertEqual(Set(expanded.map(\.id)), Set(titles.map(\.id)))
            XCTAssertEqual(expanded.count, titles.count)
            if provider == .server { XCTAssertEqual(expanded.map(\.id), titles.map(\.id)) }
        }
    }

    // The pinned mixed scope ranks Movie and Series together in the full shelf and its first 15.
    func testMixedRecommendationSourcesKeepBothTypesAndTheirPreviewOrder() {
        let anchor = MediaItem(id: "movie-anchor", name: "Atlas", type: "Movie", genres: ["Drama"])
        let late = MediaItem(id: "series-tail", name: "Orchard Signal", type: "Series", genres: ["Drama"])
        let earlier = (0..<16).map { index in
            MediaItem(id: "title-\(index)", name: "Atlas Entry \(index)",
                      type: index.isMultiple(of: 2) ? "Movie" : "Series", genres: ["Drama"])
        }
        let episode = MediaItem(id: "episode", name: "Atlas", type: "Episode", genres: ["Drama"])
        var watched = MediaItem(id: "watched", name: "Atlas", type: "Series", genres: ["Drama"])
        watched.userData = .init(played: true)
        let candidates = [anchor, episode, watched] + earlier + [late, earlier[0]]
        for provider in HomeRecommendationOptions.Provider.allCases {
            var options = HomeRecommendationOptions()
            options.scope = .both
            options.provider = provider
            let preview = HomeRecommendationScoring.select(candidates, anchoredOn: anchor, options: options)
            let expanded = HomeRecommendationScoring.select(candidates, anchoredOn: anchor, options: options, limit: 100)
            XCTAssertEqual(preview.map(\.id), Array(expanded.prefix(15)).map(\.id))
            XCTAssertEqual(Set(preview.map(\.type)), ["Movie", "Series"])
            XCTAssertEqual(Set(expanded.map(\.id)), Set(earlier.map(\.id) + [late.id]))
            XCTAssertEqual(expanded.count, 17)
            XCTAssertEqual(expanded.last?.id, late.id)
            if provider == .server { XCTAssertEqual(expanded.map(\.id), earlier.map(\.id) + [late.id]) }
        }
    }

    // Pinned visible-library fanout merges recent histories before selecting anchors.
    func testLocalMixedRecommendationVisibilityScopesSeedsAndCandidates() throws {
        func library(_ id: String, type: String?) -> MediaItem {
            var item = MediaItem(id: id, name: id, type: "CollectionFolder")
            item.collectionType = type
            return item
        }
        func played(_ id: String, type: String, date: String) -> MediaItem {
            var item = MediaItem(id: id, name: id, type: type)
            item.userData = .init(played: true, lastPlayedDate: date)
            return item
        }

        let libraries = [
            library("shows", type: "TVShows"), library("movies", type: "movies"),
            library("mixed", type: nil), library("audio", type: "music"), library("shows", type: "tvshows")
        ]
        var options = HomeRecommendationOptions(scope: .both)
        XCTAssertEqual(HomeRecommendationPlanning.visibleParents(in: libraries, options: options), ["shows", "movies", "mixed"])
        XCTAssertNil(HomeRecommendationPlanning.visibleParents(in: [], options: options))
        XCTAssertNil(HomeRecommendationPlanning.visibleParents(in: [library("audio", type: "music")], options: options))
        options.provider = .server
        XCTAssertEqual(HomeRecommendationPlanning.visibleParents(in: libraries, options: options), ["shows", "movies", "mixed"])
        options.provider = .local

        let episode = played("episode", type: "Episode", date: "2026-05-06T10:12:13.900Z")
        let movie = played("movie", type: "Movie", date: "2026-05-06T10:12:14Z")
        let older = played("older", type: "Movie", date: "2026-05-05T10:12:14Z")
        let pages = [[episode], [movie, older]]
        XCTAssertEqual(HomeRecommendationPlanning.orderedSeeds(pages, mode: .recent).map(\.id),
                       ["movie", "episode", "older"])
        XCTAssertEqual(HomeRecommendationPlanning.orderedSeeds(pages, mode: .favorites).map(\.id),
                       ["episode", "movie", "older"])
        XCTAssertEqual(HomeRecommendationPlanning.orderedSeeds(pages, mode: .random).map(\.id),
                       ["episode", "movie", "older"])

        let jellyfin = server(.jellyfin)
        for seed in HomeRecommendationOptions.Seed.allCases {
            options.seed = seed
            let request = try jellyfin.request(for: .recommendationSeeds(options, parentID: "shows"))
            XCTAssertEqual(request.url?.path, "/proxy/Users/viewer/Items")
            let fields = try query(request)
            XCTAssertEqual(fields["ParentId"], "shows")
            XCTAssertEqual(fields["IncludeItemTypes"], seed == .recent ? "Movie,Episode" : "Movie,Series")
            XCTAssertEqual(fields["SortBy"], seed == .random ? "Random" : "DatePlayed")
            XCTAssertEqual(fields["Filters"], "IsPlayed")
            XCTAssertEqual(fields["IsFavorite"], seed == .favorites ? "true" : nil)
            XCTAssertEqual(fields["Limit"], "30")
        }
        for genres in [["Drama"], []] {
            let request = try jellyfin.request(for: .recommendationCandidates(.both, genres: genres, parentID: "movies"))
            let fields = try query(request)
            XCTAssertEqual(fields["ParentId"], "movies")
            XCTAssertEqual(fields["IncludeItemTypes"], "Movie,Series")
            XCTAssertEqual(fields["Genres"], genres.isEmpty ? nil : "Drama")
            XCTAssertEqual(fields["Limit"], "100")
        }
        let fallback = try jellyfin.request(for: .recommendationCandidates(.both, genres: []))
        XCTAssertNil(try query(fallback)["ParentId"])
        let serverSimilar = try jellyfin.request(for: .similar("anchor", limit: 100, bypassPlugin: true))
        XCTAssertEqual(serverSimilar.url?.path, "/proxy/Items/anchor/Similar")
        XCTAssertEqual(try query(serverSimilar)["bypass"], "moonfin")
    }

    // Pinned pure scopes use typed visible roots for both providers and every watched source.
    func testPureRecommendationsUseCompatibleVisibleParentsForBothSources() throws {
        func library(_ id: String, type: String?) -> MediaItem {
            var item = MediaItem(id: id, name: id, type: "CollectionFolder")
            item.collectionType = type
            return item
        }
        let movies = library("movies", type: "Movies")
        let shows = library("shows", type: "TVShows")
        let unknown = library("mixed", type: nil)
        let music = library("audio", type: "music")
        let libraries = [shows, unknown, movies, music, movies]
        let jellyfin = server(.jellyfin)
        let scopes: [(HomeRecommendationOptions.Scope, String, [String], MediaItem)] = [
            (.movies, "Movie", ["mixed", "movies"], shows),
            (.shows, "Series", ["shows", "mixed"], movies)
        ]
        for (scope, typed, expected, incompatible) in scopes {
            for provider in HomeRecommendationOptions.Provider.allCases {
                var options = HomeRecommendationOptions(scope: scope, provider: provider)
                XCTAssertEqual(HomeRecommendationPlanning.visibleParents(in: libraries, options: options), expected)
                XCTAssertNil(HomeRecommendationPlanning.visibleParents(in: [], options: options))
                XCTAssertNil(HomeRecommendationPlanning.visibleParents(in: [incompatible, music], options: options))
                for seed in HomeRecommendationOptions.Seed.allCases {
                    options.seed = seed
                    let fields = try query(jellyfin.request(for: .recommendationSeeds(options, parentID: expected[0])))
                    XCTAssertEqual(fields["ParentId"], expected[0])
                    XCTAssertEqual(fields["IncludeItemTypes"], scope == .shows && seed == .recent ? "Episode" : typed)
                    XCTAssertEqual(fields["Filters"], "IsPlayed")
                    XCTAssertEqual(fields["SortBy"], seed == .random ? "Random" : "DatePlayed")
                    XCTAssertEqual(fields["IsFavorite"], seed == .favorites ? "true" : nil)
                    XCTAssertEqual(fields["Limit"], "30")
                }
                let candidate = try query(jellyfin.request(for: .recommendationCandidates(scope, genres: ["Drama"], parentID: expected[0])))
                XCTAssertEqual(candidate["ParentId"], expected[0])
                XCTAssertEqual(candidate["IncludeItemTypes"], typed)
                XCTAssertEqual(candidate["Limit"], "100")
                let similar = try query(jellyfin.request(for: .similar("anchor", limit: 100, bypassPlugin: true)))
                XCTAssertEqual(similar["UserId"], "viewer")
                XCTAssertEqual(similar["bypass"], "moonfin")
                XCTAssertNil(similar["ParentId"])
            }
        }
    }

    // Server Similar keeps its supplied order and existing watched/rating policy.
    func testServerMixedRecommendationsScopeSeedsAndKeepSimilarOrder() throws {
        var films = MediaItem(id: "films", name: "Films", type: "CollectionFolder")
        films.collectionType = "movies"
        var shows = MediaItem(id: "shows", name: "Shows", type: "CollectionFolder")
        shows.collectionType = "tvshows"
        var options = HomeRecommendationOptions(scope: .both, provider: .server, limitRating: true)
        XCTAssertEqual(HomeRecommendationPlanning.visibleParents(in: [films, shows], options: options), ["films", "shows"])
        XCTAssertNil(HomeRecommendationPlanning.visibleParents(in: [], options: options))
        let jellyfin = server(.jellyfin)
        for seed in HomeRecommendationOptions.Seed.allCases {
            options.seed = seed
            let request = try jellyfin.request(for: .recommendationSeeds(options, parentID: "shows"))
            XCTAssertEqual(request.url?.path, "/proxy/Users/viewer/Items")
            let fields = try query(request)
            XCTAssertEqual(fields["ParentId"], "shows")
            XCTAssertEqual(fields["Filters"], "IsPlayed")
            XCTAssertEqual(fields["IncludeItemTypes"], seed == .recent ? "Movie,Episode" : "Movie,Series")
            XCTAssertEqual(fields["IsFavorite"], seed == .favorites ? "true" : nil)
            XCTAssertEqual(fields["SortBy"], seed == .random ? "Random" : "DatePlayed")
        }
        let similar = try jellyfin.request(for: .similar("anchor", limit: 100, bypassPlugin: true))
        XCTAssertEqual(similar.url?.path, "/proxy/Items/anchor/Similar")
        let queryValues = try query(similar)
        XCTAssertEqual(queryValues["UserId"], "viewer")
        XCTAssertEqual(queryValues["Limit"], "100")
        XCTAssertEqual(queryValues["bypass"], "moonfin")
        XCTAssertNil(queryValues["ParentId"])

        let anchor = MediaItem(id: "anchor", name: "Atlas", type: "Movie", officialRating: "PG-13", genres: ["Drama"])
        let hidden = MediaItem(id: "hidden", name: "Orchard Signal", type: "Series", officialRating: "PG")
        let highlyMatched = MediaItem(id: "visible", name: "Atlas Entry", type: "Movie", officialRating: "PG", genres: ["Drama"])
        let adult = MediaItem(id: "rating", name: "Adult Drama", type: "Movie", officialRating: "R")
        var watched = MediaItem(id: "watched", name: "Watched", type: "Movie", officialRating: "PG")
        watched.userData = .init(played: true)
        XCTAssertEqual(HomeRecommendationScoring.select([hidden, adult, watched, highlyMatched, hidden],
                                                       anchoredOn: anchor, options: options).map(\.id),
                       ["hidden", "visible"])
    }

    func testRecommendationPreferencesAndRowsStayScopedToAnAccount() {
        var layout = HomeLayout()
        var options = HomeRecommendationOptions()
        options.rows = 3
        options.scope = .shows
        options.seed = .favorites
        options.provider = .server
        options.includeWatched = true
        layout.setRecommendations(options, accountID: "home")
        let restored = HomeLayout(data: layout.data)
        XCTAssertEqual(restored.recommendations(accountID: "home"), options)
        XCTAssertEqual(restored.recommendations(accountID: "other").rows, 0)
        XCTAssertEqual(options.rowIDs, ["recommendations:1", "recommendations:2", "recommendations:3"])
    }

    func testCatalogQueriesUseWatchedSourcesAndCandidateScopeOnEachServer() throws {
        var options = HomeRecommendationOptions()
        options.scope = .both
        let jellyfin = server(.jellyfin)
        let request = try jellyfin.request(for: .recommendationSeeds(options))
        XCTAssertEqual(request.url?.path, "/proxy/Users/viewer/Items")
        let parameters = try query(request)
        XCTAssertEqual(parameters["IncludeItemTypes"], "Movie,Episode")
        XCTAssertEqual(parameters["SortBy"], "DatePlayed")
        XCTAssertEqual(parameters["Filters"], "IsPlayed")
        XCTAssertTrue(parameters["Fields"]?.contains("Tags") == true)

        options.seed = .favorites
        options.scope = .shows
        let emby = server(.emby)
        let embyRequest = try emby.request(for: .recommendationSeeds(options))
        XCTAssertEqual(embyRequest.url?.path, "/proxy/Users/viewer/Items")
        XCTAssertEqual(try query(embyRequest)["IncludeItemTypes"], "Series")
        XCTAssertEqual(try query(embyRequest)["IsFavorite"], "true")

        options.seed = .recent
        let plexRequest = try server(.plex).request(for: .recommendationSeeds(options))
        XCTAssertEqual(plexRequest.url?.path, "/proxy/library/all")
        XCTAssertEqual(try query(plexRequest)["type"], "4")
        XCTAssertEqual(try query(plexRequest)["sort"], "lastViewedAt:desc")
        XCTAssertEqual(try query(plexRequest)["unwatched"], "0")

        let candidates = try jellyfin.request(for: .recommendationCandidates(options.scope, genres: ["Sci-Fi", "Drama"]))
        XCTAssertEqual(try query(candidates)["IncludeItemTypes"], "Series")
        XCTAssertEqual(try query(candidates)["Genres"], "Sci-Fi|Drama")
    }

    private func fullTitle(name: String) throws -> MediaItem {
        let person = { (role: String, number: Int) in (1...number).map {
            ["Id": "\(role)-\($0)", "Name": "\(role) \($0)", "Type": role]
        } }
        let data = try JSONSerialization.data(withJSONObject: [
            "Id": name, "Name": name, "Type": "Movie", "ProductionYear": 2024, "CommunityRating": 8.5,
            "Genres": ["Action", "Adventure", "Drama", "Sci-Fi", "Fantasy"],
            "Tags": ["desert", "spice", "epic", "chosen one", "prophecy"],
            "Studios": [["Name": "Legendary"], ["Name": "WB"]],
            "People": person("Director", 3) + person("Writer", 4) + person("Actor", 3)
        ])
        return try JSONDecoder().decode(MediaItem.self, from: data)
    }

    private func server(_ kind: ServerKind) -> MediaServer {
        MediaServer(session: ServerSession(baseURL: URL(string: "https://example.test/proxy")!, serverName: "Home",
                                           kind: kind, userID: "viewer", userName: "Viewer", token: "secret", deviceID: "phone"))
    }

    private func query(_ request: URLRequest) throws -> [String: String] {
        let url = try XCTUnwrap(request.url)
        let entries = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: entries.compactMap { item in item.value.map { (item.name, $0) } })
    }
}
