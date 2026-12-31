import Foundation
import XCTest
@testable import MoonfinNative

final class SeerrDiscoverShelvesTests: XCTestCase {
    private let appendedShelves: [SeerrDiscoverShelf] = [.popularMovies, .upcomingMovies, .popularSeries, .upcomingSeries]
    private let categoryShelves: [SeerrDiscoverShelf] = [.movieGenres, .studios, .seriesGenres, .networks]

    func testTailDefaultsRestoreMissingRowsWithoutChangingSavedOrderOrVisibility() throws {
        let owner = try scope()
        struct Stored: Encodable {
            let id: String
            let enabled: Bool
        }
        let data = try JSONEncoder().encode([owner: [
            Stored(id: "trending", enabled: true),
            Stored(id: "watchlist", enabled: false),
            Stored(id: "futureShelf", enabled: false),
            Stored(id: "trending", enabled: false),
        ]])
        let prefs = SeerrDiscoverShelfPreferences(data: data)
        let rows = prefs.rows(for: owner)
        XCTAssertEqual(rows.map(\.shelf), [.trending, .watchlist, .recentRequests, .recentlyAdded] + appendedShelves + categoryShelves + [.shortcuts])
        XCTAssertEqual(rows.map(\.enabled), [true, false, true, true] + Array(repeating: true, count: 9))
    }

    func testReorderHideAndResetPersistOnlyForTheExactScope() throws {
        let owner = try scope()
        let anotherMediaProfile = try scope(host: "other")
        let anotherSeerrAccount = try scope(userID: 40)
        let olderCompanion = try scope(kind: .plex, companion: "https://other.example.test/moonbase")
        let currentCompanion = try scope(kind: .plex, companion: "https://current.example.test/moonbase")
        var prefs = SeerrDiscoverShelfPreferences()
        prefs.move(.trending, beside: .recentRequests, for: owner)
        prefs.setEnabled(false, shelf: .recentlyAdded, for: owner)
        prefs.setEnabled(false, shelf: .watchlist, for: olderCompanion)
        prefs = SeerrDiscoverShelfPreferences(data: prefs.data)
        XCTAssertEqual(prefs.rows(for: owner).map(\.shelf),
                       [.shortcuts, .trending, .watchlist, .recentRequests] + appendedShelves + categoryShelves + [.recentlyAdded])
        XCTAssertEqual(prefs.rows(for: owner).map(\.enabled), Array(repeating: true, count: 12) + [false])
        XCTAssertEqual(prefs.rows(for: olderCompanion).last?.shelf, .watchlist)
        XCTAssertEqual(prefs.rows(for: olderCompanion).last?.enabled, false)
        for other in [anotherMediaProfile, anotherSeerrAccount, currentCompanion] {
            XCTAssertEqual(prefs.rows(for: other).map(\.shelf),
                           [.shortcuts, .recentRequests, .watchlist, .recentlyAdded, .trending] + appendedShelves + categoryShelves)
            XCTAssertTrue(prefs.rows(for: other).allSatisfy(\.enabled))
        }
        prefs.reset(for: owner)
        XCTAssertTrue(prefs.rows(for: owner).allSatisfy(\.enabled))
        XCTAssertEqual(prefs.rows(for: owner).map(\.shelf),
                       [.shortcuts, .recentRequests, .watchlist, .recentlyAdded, .trending] + appendedShelves + categoryShelves)
        XCTAssertEqual(prefs.rows(for: olderCompanion).last?.enabled, false)
    }

    func testTheShelfRoutesRetainTheirExactDistinctAuthorization() throws {
        let reviewer = try user(32, permissions: 67_108_880)
        let viewer = try user(31, permissions: 32)
        let unauthenticated = try user(0, permissions: 1)
        XCTAssertEqual(SeerrDiscoverShelf.allCases.filter { $0.endpoint(for: viewer) != nil }, [.recentRequests, .watchlist, .trending] + appendedShelves)
        XCTAssertEqual(SeerrDiscoverShelf.allCases.filter { $0.endpoint(for: reviewer) != nil },
                       [.recentRequests, .watchlist, .recentlyAdded, .trending] + appendedShelves)
        XCTAssertEqual(SeerrDiscoverShelf.allCases.filter { $0.isEligible(for: viewer) },
                       [.recentRequests, .watchlist, .trending] + appendedShelves + categoryShelves + [.shortcuts])
        XCTAssertEqual(SeerrDiscoverShelf.allCases.filter { $0.isEligible(for: reviewer) }, SeerrDiscoverShelf.allCases)
        XCTAssertFalse(SeerrDiscoverShelf.allCases.contains { $0.isEligible(for: unauthenticated) })
        let client = SeerrClient(server: MediaServer(session: session()))
        let watchlist = try request(.watchlist, client: client, user: viewer)
        let trending = try request(.trending, client: client, user: viewer)
        let added = try request(.recentlyAdded, client: client, user: reviewer)
        let personal = try request(.recentRequests, client: client, user: viewer)
        let all = try request(.recentRequests, client: client, user: reviewer)
        XCTAssertEqual(watchlist.url?.path, "/media/Moonfin/Seerr/Api/discover/watchlist")
        XCTAssertEqual(trending.url?.path, "/media/Moonfin/Seerr/Api/discover/trending")
        XCTAssertEqual(added.url?.path, "/media/Moonfin/Seerr/Api/media")
        XCTAssertEqual(personal.url?.path, "/media/Moonfin/Seerr/Api/request")
        XCTAssertEqual(try query(watchlist), ["page": "1"])
        XCTAssertEqual(try query(trending), ["page": "1"])
        XCTAssertEqual(try query(added), ["filter": "allavailable", "sort": "mediaAdded", "take": "15"])
        XCTAssertEqual(try query(personal), ["requestedBy": "31", "skip": "0", "take": "15"])
        XCTAssertEqual(try query(all), ["skip": "0", "take": "15"])
        for request in [watchlist, trending, added, personal, all] {
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("fixture-token") == true)
        }
    }

    func testTrendingOmitsAvailableTitlesWhileRecentMediaAndWatchlistCanShowThem() throws {
        let normal = try title(id: 1)
        let adult = try title(id: 2, adult: true)
        let available = try title(id: 3, status: 5)
        let blocked = try title(id: 4, status: 6)
        let partial = try title(id: 5, status: 4)
        let items = [normal, adult, available, blocked, normal, partial]
        let policy = SeerrDiscoverContentPolicy(hidesAdultContent: true)
        XCTAssertEqual(SeerrDiscoverShelf.trending.preview(items, policy: policy).map(\.id), [normal.id])
        for shelf in [SeerrDiscoverShelf.watchlist, .recentlyAdded] {
            XCTAssertEqual(shelf.preview(items, policy: policy).map(\.id), [normal.id, available.id, partial.id])
        }
        XCTAssertEqual(SeerrDiscoverShelf.trending.preview(items, policy: .init(hidesAdultContent: false)).map(\.id),
                       [normal.id, adult.id])
    }

    func testCurrentAuthorizationIncludesTheCompanionPermissionAndSessionRevision() throws {
        let oldCompanion = try PlexMoonbaseEndpoint("https://other.example.test/companion")
        let newCompanion = try PlexMoonbaseEndpoint("https://current.example.test/companion")
        let server = MediaServer(session: session(kind: .plex))
        let reviewer = try user(32, permissions: 67_108_880)
        let viewer = try user(32, permissions: 32)
        let revision = UUID()
        let current = try XCTUnwrap(SeerrDiscoverShelfAccess(client: .init(server: server, companion: oldCompanion),
                                                           user: reviewer, revision: revision))
        XCTAssertNotEqual(current, SeerrDiscoverShelfAccess(client: .init(server: server, companion: newCompanion),
                                                             user: reviewer, revision: revision))
        XCTAssertNotEqual(current, SeerrDiscoverShelfAccess(client: current.client, user: viewer, revision: revision))
        XCTAssertNotEqual(current, SeerrDiscoverShelfAccess(client: current.client, user: reviewer, revision: UUID()))
        let anonymous = try user(0, permissions: 1)
        XCTAssertNil(SeerrDiscoverShelfAccess(client: current.client, user: anonymous, revision: revision))
    }

    func testUpgradeAppendsFourDefaultsAfterTheExistingLocalOrderAndToggles() throws {
        let owner = try scope()
        struct PreviousRow: Encodable {
            let id: String
            let enabled: Bool
        }
        let before = [PreviousRow(id: "watchlist", enabled: true), PreviousRow(id: "trending", enabled: false),
                      PreviousRow(id: "recentRequests", enabled: true), PreviousRow(id: "recentlyAdded", enabled: false)]
        let preferences = SeerrDiscoverShelfPreferences(data: try JSONEncoder().encode([owner: before]))
        XCTAssertEqual(preferences.rows(for: owner).prefix(8).map(\.shelf),
                       [.watchlist, .trending, .recentRequests, .recentlyAdded] + appendedShelves)
        XCTAssertEqual(preferences.rows(for: owner).prefix(8).map(\.enabled), [true, false, true, false, true, true, true, true])
    }

    func testShortcutsStartFirstOnFreshProfilesAndKeepAnExistingProfileOrder() throws {
        struct StoredRow: Encodable {
            let id: String
            let enabled: Bool
        }
        let owner = try scope()
        let another = try scope(host: "another")
        let previous = [SeerrDiscoverShelf.trending, .watchlist, .recentRequests, .recentlyAdded]
            + appendedShelves + categoryShelves
        let data = try JSONEncoder().encode([owner: previous.map {
            StoredRow(id: $0.rawValue, enabled: $0 != .watchlist)
        }])
        var preferences = SeerrDiscoverShelfPreferences(data: data)
        XCTAssertEqual(preferences.rows(for: owner).map(\.shelf), previous + [.shortcuts])
        XCTAssertEqual(preferences.rows(for: owner).filter { !$0.enabled }.map(\.shelf), [.watchlist])
        XCTAssertEqual(preferences.rows(for: another).first?.shelf, .shortcuts)

        preferences.setEnabled(false, shelf: .shortcuts, for: owner)
        preferences = SeerrDiscoverShelfPreferences(data: preferences.data)
        XCTAssertEqual(preferences.rows(for: owner).last?.shelf, .shortcuts)
        XCTAssertEqual(preferences.rows(for: owner).last?.enabled, false)
        XCTAssertEqual(preferences.rows(for: another).first?.enabled, true)
    }

    func testShortcutsKeepTheFlutterOrderAndUseNativeIssueAuthorization() throws {
        let viewer = try user(31, permissions: 32)
        let issueReporter = try user(32, permissions: 4_194_304)
        XCTAssertEqual(SeerrDiscoverShortcut.available(for: viewer), [.movies, .series, .requests])
        XCTAssertEqual(SeerrDiscoverShortcut.available(for: issueReporter), [.movies, .series, .requests, .issues])
        XCTAssertTrue(SeerrDiscoverShortcut.available(for: try user(0, permissions: 2)).isEmpty)
    }

    func testShortcutArtworkKeepsKindPriorityAndNeverUsesPolicyHiddenOrRepeatedStill() throws {
        let titles = try JSONDecoder().decode([SeerrTitle].self, from: Data("""
            [
              {"id":1,"title":"Movie","backdropPath":"/movie.jpg"},
              {"id":1,"name":"Series","backdropPath":"/series.jpg"},
              {"id":2,"name":"Second Series","backdropPath":"/movie.jpg"},
              {"id":3,"name":"Third Series","backdropPath":"/third.jpg"},
              {"id":4,"title":"Adult","adult":true,"backdropPath":"/adult.jpg"},
              {"id":5,"title":"Blocklisted","mediaInfo":{"status":6},"backdropPath":"/blocked.jpg"},
              {"id":6,"name":"Available","mediaInfo":{"status":5},"backdropPath":"/available.jpg"},
              {"id":7,"title":"Unexpected Origin","backdropPath":"https://example.test/elsewhere.jpg"}
            ]
            """.utf8))
        let paths = SeerrDiscoverShortcut.artwork(for: [.movies, .series, .requests, .issues], in: titles,
                                                  policy: .init(hidesAdultContent: true)).mapValues(\.lastPathComponent)
        XCTAssertEqual(paths, [.movies: "movie.jpg", .series: "series.jpg", .requests: "third.jpg"])
        let scarce = SeerrDiscoverShortcut.artwork(for: [.movies, .series, .requests], in: [titles[1]],
                                                   policy: .init(hidesAdultContent: true))
        XCTAssertEqual(scarce.keys.sorted(by: { $0.rawValue < $1.rawValue }), [.movies])
    }

    func testNewShelvesUseServerDefaultPopularityAndTypedUpcomingGETs() throws {
        let viewer = try user(31, permissions: 32)
        let client = SeerrClient(server: MediaServer(session: session()))
        let expected: [(SeerrDiscoverShelf, String)] = [
            (.popularMovies, "/discover/movies"), (.popularSeries, "/discover/tv"),
            (.upcomingMovies, "/discover/movies/upcoming"), (.upcomingSeries, "/discover/tv/upcoming"),
        ]
        for (shelf, path) in expected {
            let fetch = try request(shelf, client: client, user: viewer)
            XCTAssertEqual(fetch.url?.path, "/media/Moonfin/Seerr/Api" + path)
            XCTAssertEqual(try query(fetch), ["page": "1"])
            XCTAssertEqual(fetch.httpMethod, "GET")
            XCTAssertTrue(fetch.value(forHTTPHeaderField: "Authorization")?.contains("fixture-token") == true)
        }
    }

    func testNewShelvesKeepOnlyTheExpectedKindAndHideAvailableAdultOrBlockedResults() throws {
        let movie = try title(id: 934)
        let series = try title(id: 934, kind: .tv)
        let partial = try title(id: 2, status: 4)
        let complete = try title(id: 3, kind: .tv, status: 5)
        let adult = try title(id: 4, adult: true)
        let blocked = try title(id: 5, kind: .tv, status: 6)
        let all = [movie, movie, series, partial, complete, adult, blocked]
        let policy = SeerrDiscoverContentPolicy(hidesAdultContent: true)
        for shelf in [SeerrDiscoverShelf.popularMovies, .upcomingMovies] {
            XCTAssertEqual(shelf.preview(all, policy: policy).map(\.id), ["movie:934"])
        }
        for shelf in [SeerrDiscoverShelf.popularSeries, .upcomingSeries] {
            XCTAssertEqual(shelf.preview(all, policy: policy).map(\.id), ["tv:934"])
        }
        XCTAssertEqual(SeerrDiscoverShelf.popularMovies.preview(all, policy: .init(hidesAdultContent: false)).map(\.id),
                       ["movie:934", "movie:4"])
    }

    private func scope(host: String = "owner", userID: Int = 32, kind: ServerKind = .jellyfin,
                       companion: String? = nil) throws -> SeerrDiscoverShelfScope {
        let endpoint = try companion.map(PlexMoonbaseEndpoint.init)
        return try XCTUnwrap(SeerrDiscoverShelfScope(account: .init(session: session(host: host, kind: kind), companion: endpoint),
                                                    userID: userID))
    }

    private func session(host: String = "owner", kind: ServerKind = .jellyfin) -> ServerSession {
        ServerSession(baseURL: URL(string: "https://\(host).example.test/media")!, serverName: host, kind: kind,
                      userID: "fixture", userName: "Fixture", token: "fixture-token", deviceID: "fixture-device")
    }

    private func user(_ id: Int, permissions: Int) throws -> SeerrIssueUser {
        try JSONDecoder().decode(SeerrIssueUser.self, from: JSONSerialization.data(withJSONObject: ["id": id, "permissions": permissions]))
    }

    private func title(id: Int, kind: SeerrKind = .movie, adult: Bool = false, status: Int = 1) throws -> SeerrTitle {
        let nameKey = kind == .movie ? "title" : "name"
        let payload: [String: Any] = ["id": id, nameKey: "Title \(id)", "adult": adult, "mediaInfo": ["status": status]]
        return try JSONDecoder().decode(SeerrTitle.self, from: JSONSerialization.data(withJSONObject: payload))
    }

    private func request(_ shelf: SeerrDiscoverShelf, client: SeerrClient, user: SeerrIssueUser) throws -> URLRequest {
        try client.request(XCTUnwrap(shelf.endpoint(for: user)))
    }

    private func query(_ request: URLRequest) throws -> [String: String] {
        let url = try XCTUnwrap(request.url)
        return Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .compactMap { item in item.value.map { (item.name, $0) } })
    }
}

final class SeerrDiscoverCategoryTests: XCTestCase {
    private let legacy = ["recentRequests", "watchlist", "recentlyAdded", "trending",
                          "popularMovies", "upcomingMovies", "popularSeries", "upcomingSeries"]
    private let categories = ["movieGenres", "studios", "seriesGenres", "networks"]

    func testCategoryShelvesAppendToLegacyOrderAndRestorePerCompanionDefaults() throws {
        let old = try makeAccess(userID: 31, plexCompanion: "https://old.example.test/companion")
        let replacement = try makeAccess(userID: 31, plexCompanion: "https://new.example.test/companion")
        let otherUser = try makeAccess(userID: 32, plexCompanion: "https://old.example.test/companion")
        let saved = Array(legacy.reversed())
        struct Stored: Encodable {
            let id: String
            let enabled: Bool
        }
        var preferences = SeerrDiscoverShelfPreferences(data: try JSONEncoder().encode([
            old.scope: saved.enumerated().map { Stored(id: $0.element, enabled: $0.offset % 2 == 0) },
        ]))
        let upgraded = preferences.rows(for: old.scope)
        XCTAssertEqual(upgraded.map(\.shelf.rawValue), saved + categories + ["shortcuts"])
        XCTAssertEqual(upgraded.map(\.enabled), [true, false, true, false, true, false, true, false] + Array(repeating: true, count: 5))
        preferences.setEnabled(false, shelf: .seriesGenres, for: old.scope)
        for access in [replacement, otherUser] {
            XCTAssertEqual(preferences.rows(for: access.scope).map(\.shelf.rawValue), ["shortcuts"] + legacy + categories)
            XCTAssertTrue(preferences.rows(for: access.scope).allSatisfy(\.enabled))
        }
    }

    func testGenreSliderListRequiresNoQueryAndKeepsTypedAuthentication() throws {
        let jellyfin = try makeAccess(userID: 31)
        let plex = try makeAccess(userID: 31, plexCompanion: "https://companion.example.test/companion")
        let movie = try jellyfin.client.request(.genreSlider(kind: .movie))
        let series = try plex.client.request(.genreSlider(kind: .tv))
        XCTAssertEqual(movie.url?.path, "/media/Moonfin/Seerr/Api/discover/genreslider/movie")
        XCTAssertTrue(movie.value(forHTTPHeaderField: "Authorization")?.contains("fixture-token") == true)
        XCTAssertNil(movie.value(forHTTPHeaderField: "X-Plex-Token"))
        XCTAssertEqual(series.url?.host, "companion.example.test")
        XCTAssertEqual(series.url?.path, "/companion/Moonfin/Seerr/Api/discover/genreslider/tv")
        XCTAssertEqual(series.value(forHTTPHeaderField: "X-Plex-Token"), "fixture-token")
        XCTAssertNil(series.value(forHTTPHeaderField: "Authorization"))
        for request in [movie, series] {
            XCTAssertNil(request.url?.query)
            XCTAssertEqual(request.httpMethod, "GET")
        }
    }

    func testTypedCategoryBrowseKeepsItsExactKindIDAndPage() throws {
        let client = try makeAccess(userID: 31).client
        let cases: [(SeerrDiscoverCategoryFilter, String, String)] = [
            (.genre(kind: .movie, id: 28), "movies", "genre"),
            (.genre(kind: .tv, id: 28), "tv", "genre"),
            (.company(kind: .studio, id: 28), "movies", "studio"),
            (.company(kind: .network, id: 28), "tv", "network"),
        ]
        for (filter, path, key) in cases {
            let request = try client.request(.categoryBrowse(filter, page: 2))
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.path, "/media/Moonfin/Seerr/Api/discover/" + path)
            XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems, [
                URLQueryItem(name: "page", value: "2"), URLQueryItem(name: "sortBy", value: "popularity.desc"),
                URLQueryItem(name: key, value: "28"),
            ])
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("fixture-token") == true)
            XCTAssertEqual(request.httpMethod, "GET")
        }
        for invalid in [SeerrDiscoverCategoryFilter.genre(kind: .movie, id: 0),
                        .company(kind: .network, id: -2)] {
            XCTAssertThrowsError(try client.request(.categoryBrowse(invalid, page: 1)))
        }
    }

    func testAnchoredGenreBrowseKeepsIdentityAndOnlyDropsTypeSpecificOptions() throws {
        let anchor = try XCTUnwrap(SeerrGenreBrowseAnchor(kind: .movie, id: 18))
        XCTAssertNil(SeerrGenreBrowseAnchor(kind: .movie, id: 0))
        XCTAssertTrue(anchor.supports(.movie, genres: []))
        XCTAssertFalse(anchor.supports(.tv, genres: [.init(id: 10759, name: "Action & Adventure", backdrops: nil)]))
        XCTAssertTrue(anchor.supports(.tv, genres: [.init(id: 18, name: "Drama", backdrops: nil)]))
        XCTAssertFalse(anchor.supports(.tv, genres: [.init(id: 18, name: " ", backdrops: nil), .init(id: 28, name: "Drama", backdrops: nil)]))

        var options = SeerrBrowseOptions()
        options.sort = .releaseDate
        options.ascending = true
        options.genreIDs = [28, 18, 0]
        options.language = "fr"
        options.minimumVotes = 100
        options.runtime = .underHalfHour
        options.releaseWindow = .twenties
        options.tvStatuses = [.ended]
        let client = try makeAccess(userID: 31).client
        let movie = try client.request(.browse(kind: .movie, options: anchor.applying(to: options), page: 3))
        let seriesOptions = options.changingMediaKind(to: .tv)
        let series = try client.request(.browse(kind: .tv, options: anchor.applying(to: seriesOptions), page: 2))
        let resetOptions = seriesOptions.clearingFilters()
        let reset = try client.request(.browse(kind: .tv, options: anchor.applying(to: resetOptions), page: 1))
        func query(_ request: URLRequest) throws -> [String: String] {
            let url = try XCTUnwrap(request.url)
            let parameters = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            return Dictionary(uniqueKeysWithValues: parameters.map { ($0.name, $0.value ?? "") })
        }
        XCTAssertEqual(movie.url?.path, "/media/Moonfin/Seerr/Api/discover/movies")
        XCTAssertEqual(try query(movie), ["page": "3", "sortBy": "primary_release_date.asc", "genre": "18,28",
                                         "language": "fr", "voteCountGte": "100", "withRuntimeLte": "30",
                                         "primaryReleaseDateGte": "2020-01-01"])
        XCTAssertEqual(series.url?.path, "/media/Moonfin/Seerr/Api/discover/tv")
        XCTAssertEqual(try query(series), ["page": "2", "sortBy": "first_air_date.asc", "genre": "18",
                                          "language": "fr", "voteCountGte": "100", "withRuntimeLte": "30",
                                          "firstAirDateGte": "2020-01-01"])
        XCTAssertEqual(try query(reset), ["page": "1", "sortBy": "first_air_date.asc", "genre": "18"])
        XCTAssertTrue(seriesOptions.tvStatuses.isEmpty)
        XCTAssertTrue(seriesOptions.genreIDs.isEmpty)
        options.sort = .revenue
        XCTAssertEqual(options.changingMediaKind(to: .tv).sort, .popularity)
        XCTAssertNil(options.changingMediaKind(to: .tv).ascending)
        for request in [movie, series, reset] {
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("fixture-token") == true)
        }
    }

    func testGenreTilesPreserveUniqueOrderAndOnlyUseSafeProviderArtwork() throws {
        let data = Data("""
            [{"id":28,"name":"Fixture Action","backdrops":["https://elsewhere.test/a.png","/first.jpg"]},
             {"id":28,"name":"Duplicate"},
             {"id":0,"name":"Invalid"},
             {"id":35,"name":"   "},
             {"id":18,"name":"Fixture Drama"}]
            """.utf8)
        let response = try JSONDecoder().decode([SeerrDiscoveryGenre].self, from: data)
        let items = SeerrDiscoverCategory.genres(response, kind: .movie)
        XCTAssertEqual(items.map(\.id), [28, 18])
        XCTAssertEqual(items.map(\.name), ["Fixture Action", "Fixture Drama"])
        XCTAssertEqual(items.first?.artwork?.absoluteString, "https://image.tmdb.org/t/p/w342/first.jpg")
        XCTAssertNil(items.last?.artwork)
        XCTAssertEqual(items.first?.filter, .genre(kind: .movie, id: 28))
        for (shelf, company) in [(SeerrDiscoverShelf.studios, SeerrCompanyKind.studio), (.networks, .network)] {
            XCTAssertEqual(shelf.categorySource, .company(company))
            XCTAssertEqual(SeerrDiscoverCategory.companies(company).map(\.id), company.companies.map(\.providerID))
        }
    }

    @MainActor
    func testScopeRejectsANewerAuthorizationAndAReplacementCompanion() throws {
        let original = try makeAccess(userID: 31, plexCompanion: "https://original.example.test/scoped-category")
        let replacement = try makeAccess(userID: 31, plexCompanion: "https://replacement.example.test/scoped-category")
        XCTAssertTrue(original.isCurrent { true })
        XCTAssertFalse(original.isCurrent { original.scope == replacement.scope })
        let staleRevision = try XCTUnwrap(SeerrDiscoverShelfAccess(client: original.client, user: original.user,
                                                                  revision: UUID()))
        XCTAssertFalse(staleRevision.isCurrent { true })
        let state = SeerrAccountState.shared
        XCTAssertTrue(state.beginSignOut(original.scope.account))
        defer { state.finishSignOut(original.scope.account, succeeded: false) }
        XCTAssertFalse(original.isCurrent { true })
        XCTAssertTrue(replacement.isCurrent { true })
    }

    private func makeAccess(userID: Int, plexCompanion companion: String? = nil) throws -> SeerrDiscoverShelfAccess {
        let plexHome = companion.map { _ in PlexHomeCredential(cloudToken: "cloud-token", serverIdentifier: "fixture") }
        let session = ServerSession(baseURL: URL(string: "https://server.example.test/media")!, serverName: "Fixture",
                                    kind: companion == nil ? .jellyfin : .plex, userID: "fixture", userName: "Fixture",
                                    token: "fixture-token", deviceID: "fixture-device", plexHome: plexHome)
        let user = try JSONDecoder().decode(SeerrIssueUser.self, from: Data("{\"id\":\(userID),\"permissions\":32}".utf8))
        let client = SeerrClient(server: MediaServer(session: session), companion: try companion.map(PlexMoonbaseEndpoint.init))
        return try XCTUnwrap(SeerrDiscoverShelfAccess(client: client, user: user, revision: nil))
    }
}
