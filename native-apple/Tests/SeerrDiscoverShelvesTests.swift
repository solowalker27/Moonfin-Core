import Foundation
import XCTest
@testable import MoonfinNative

final class SeerrDiscoverShelvesTests: XCTestCase {
    private let appendedShelves: [SeerrDiscoverShelf] = [.popularMovies, .upcomingMovies, .popularSeries, .upcomingSeries]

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
        XCTAssertEqual(rows.map(\.shelf), [.trending, .watchlist, .recentRequests, .recentlyAdded] + appendedShelves)
        XCTAssertEqual(rows.map(\.enabled), [true, false, true, true] + Array(repeating: true, count: 4))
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
        XCTAssertEqual(prefs.rows(for: owner).map(\.shelf), [.trending, .watchlist, .recentRequests] + appendedShelves + [.recentlyAdded])
        XCTAssertEqual(prefs.rows(for: owner).map(\.enabled), Array(repeating: true, count: 7) + [false])
        XCTAssertEqual(prefs.rows(for: olderCompanion).last?.shelf, .watchlist)
        XCTAssertEqual(prefs.rows(for: olderCompanion).last?.enabled, false)
        for other in [anotherMediaProfile, anotherSeerrAccount, currentCompanion] {
            XCTAssertEqual(prefs.rows(for: other).map(\.shelf), [.recentRequests, .watchlist, .recentlyAdded, .trending] + appendedShelves)
            XCTAssertTrue(prefs.rows(for: other).allSatisfy(\.enabled))
        }
        prefs.reset(for: owner)
        XCTAssertTrue(prefs.rows(for: owner).allSatisfy(\.enabled))
        XCTAssertEqual(prefs.rows(for: owner).map(\.shelf), [.recentRequests, .watchlist, .recentlyAdded, .trending] + appendedShelves)
        XCTAssertEqual(prefs.rows(for: olderCompanion).last?.enabled, false)
    }

    func testTheShelfRoutesRetainTheirExactDistinctAuthorization() throws {
        let reviewer = try user(32, permissions: 67_108_880)
        let viewer = try user(31, permissions: 32)
        let unauthenticated = try user(0, permissions: 1)
        XCTAssertEqual(SeerrDiscoverShelf.allCases.filter { $0.endpoint(for: viewer) != nil }, [.recentRequests, .watchlist, .trending] + appendedShelves)
        XCTAssertEqual(SeerrDiscoverShelf.allCases.filter { $0.endpoint(for: reviewer) != nil },
                       [.recentRequests, .watchlist, .recentlyAdded, .trending] + appendedShelves)
        XCTAssertTrue(SeerrDiscoverShelf.allCases.allSatisfy { $0.endpoint(for: unauthenticated) == nil })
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
        XCTAssertEqual(preferences.rows(for: owner).map(\.shelf), [.watchlist, .trending, .recentRequests, .recentlyAdded] + appendedShelves)
        XCTAssertEqual(preferences.rows(for: owner).map(\.enabled), [true, false, true, false, true, true, true, true])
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
