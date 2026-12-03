import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class FederatedHomeLatestTests: XCTestCase {
    func testPerLibraryAndGroupedModesHonorSourceExclusionsAndFoldAuthenticatedCopies() async throws {
        let alpha = session("alpha"), beta = session("beta"), closed = session("closed")
        let movies = MediaItem(id: "movies", name: "Movies", type: "CollectionFolder", collectionType: "movies")
        let excluded = MediaItem(id: "excluded", name: "Excluded", type: "CollectionFolder", collectionType: "movies")
        let recordings = MediaItem(id: "recordings", name: "Live TV", type: "CollectionFolder", collectionType: "livetv")
        let alphaTitles = [Self.film("shared-alpha", "Alpha Copy", "5", "2026-12-01T12:00:00Z"),
                           Self.film("same-local-id", "Alpha Only", "6", "2026-12-01T11:00:00Z")]
        let betaTitles = [Self.film("shared-beta", "Beta Copy", "5", "2026-12-02T12:00:00Z"),
                          Self.film("same-local-id", "Beta Only", "7", "2026-12-02T11:00:00Z")]
        let log = ReadLog()
        let catalog = FederatedHomeLatest(access: { _ in .init(libraries: [movies, excluded, recordings], excluded: ["excluded"]) },
                                        fetch: { source, library, limit, providerIDs in
            await log.record(source: source, library: library.id, limit: limit, providerIDs: providerIDs)
            return source == alpha ? alphaTitles : betaTitles
        })
        let sources = FederatedSearch.sources(active: alpha, authorized: [alpha, beta], includeOthers: true)
        let separate = try await catalog.rows(sources: sources, options: .init())
        XCTAssertEqual(separate.map(\.title), ["Latest in Movies (alpha)", "Latest in Movies (beta)"])
        XCTAssertEqual(separate.map { $0.cards.map(\.primary.item.name) }, [["Alpha Copy", "Alpha Only"], ["Beta Copy", "Beta Only"]])

        let grouped = try await catalog.rows(sources: sources, options: .init(groupByType: true))
        let shelf = try XCTUnwrap(grouped.first)
        XCTAssertEqual(grouped.map(\.title), ["Latest in Movies"])
        XCTAssertEqual(shelf.cards.map(\.primary.item.name), ["Beta Copy", "Beta Only", "Alpha Only"])
        XCTAssertEqual(shelf.cards.first?.copies.map(\.session), [beta, alpha])
        XCTAssertEqual(shelf.cards.first?.copies.map(\.item.id), ["shared-beta", "shared-alpha"])
        let calls = await log.calls
        XCTAssertEqual(calls.count, 4)
        XCTAssertEqual(Set(calls.map(\.library)), ["movies"])
        XCTAssertEqual(Set(calls.map(\.limit)), [15])
        XCTAssertEqual(calls.filter(\.providerIDs).count, 2)
        XCTAssertFalse(calls.contains { $0.account == closed.accountID })
    }

    func testTelevisionNormalizesToSeriesAndUsesTheExpandedUnwatchedWindow() async throws {
        let account = session("active")
        let tv = MediaItem(id: "tv", name: "Shows", type: "CollectionFolder", collectionType: "tvshows")
        let watched = MediaItem(id: "watched", name: "Watched Show", type: "Series", childCount: 3,
                                userData: .init(played: false, unplayedItemCount: 0))
        let item = MediaItem(id: "episode-1", name: "Episode", type: "Episode", seriesName: "Complete Series", seriesID: "series",
                             seriesPrimaryImageTag: "series-poster", imageTags: ["Primary": "episode-poster"],
                             providerIDs: ["Tmdb": "42"])
        let another = MediaItem(id: "episode-2", name: "Episode 2", type: "Episode", seriesName: "Complete Series", seriesID: "series")
        let log = ReadLog()
        let catalog = FederatedHomeLatest(access: { _ in .init(libraries: [tv], excluded: []) }, fetch: { source, library, limit, providerIDs in
            await log.record(source: source, library: library.id, limit: limit, providerIDs: providerIDs)
            if limit == 60 { return Array(repeating: watched, count: 59) + [item] }
            return [watched, item, another]
        })
        let rows = try await catalog.rows(sources: [account], options: .init(hidesWatched: true))
        let card = try XCTUnwrap(rows.first?.cards.first)
        XCTAssertEqual(rows.first?.cards.count, 1)
        XCTAssertEqual(card.primary.item.id, "series")
        XCTAssertEqual(card.primary.item.type, "Series")
        XCTAssertEqual(card.primary.item.imageTags?["Primary"], "series-poster")
        XCTAssertNil(card.primary.item.providerIDs)
        let calls = await log.calls
        XCTAssertEqual(calls.map(\.limit), [60, 100])
    }

    func testProviderRoutesAndProfileSpecificOptions() throws {
        let jellyfin = MediaServer(session: session("jellyfin"))
        let request = try jellyfin.request(for: .latestForHome(parentID: "movies", limit: 60, includeProviderIDs: true))
        XCTAssertEqual(request.url?.path, "/jellyfin/Users/viewer/Items/Latest")
        XCTAssertEqual(try query(request)["ParentId"], "movies")
        XCTAssertEqual(try query(request)["Limit"], "60")
        XCTAssertTrue(try query(request)["Fields"]?.contains("ProviderIds") == true)
        XCTAssertEqual(try jellyfin.latestConfigurationRequest()?.url?.path, "/jellyfin/Users/Me")
        XCTAssertEqual(try query(jellyfin.request(for: .latestLibraries))["IncludeHidden"], "true")

        let emby = MediaServer(session: session("emby", kind: .emby))
        XCTAssertEqual(try emby.latestConfigurationRequest()?.url?.path, "/emby/Users/viewer")
        XCTAssertNil(try query(emby.request(for: .latestLibraries))["IncludeHidden"])
        let plex = MediaServer(session: session("plex", kind: .plex))
        XCTAssertNil(try plex.latestConfigurationRequest())
        let plexLatest = try plex.request(for: .latestForHome(parentID: "plex-section:7", limit: 15, includeProviderIDs: true))
        XCTAssertEqual(plexLatest.url?.path, "/plex/library/sections/7/recentlyAdded")
        XCTAssertEqual(try query(plexLatest)["includeGuids"], "1")

        var layout = HomeLayout()
        layout.setLatestOptions(.init(groupByType: true, hidesWatched: true), accountID: "alpha")
        let restored = HomeLayout(data: layout.data)
        XCTAssertEqual(restored.latestOptions(accountID: "alpha"), .init(groupByType: true, hidesWatched: true))
        XCTAssertEqual(restored.latestOptions(accountID: "beta"), .init())
    }

    // test/data/services/recently_released_scope_test.dart
    func testRecentlyReleasedRoutesMatchLibraryScopeWatchedPolicyAndPremiereOrder() throws {
        let cutoff = Date(timeIntervalSince1970: 1_800_000_000)
        let cases = [
            ("movies", "Movie"), ("music", "MusicAlbum"), ("books", "Book,AudioBook"),
            ("audiobooks", "AudioBook,Audio"), ("tvshows", "Episode"), ("homevideos", nil)
        ]
        for kind in [ServerKind.jellyfin, .emby] {
            let server = MediaServer(session: session(kind.rawValue, kind: kind))
            for (collection, types) in cases {
                let request = try server.request(for: .recentlyReleasedForHome(.init(
                    library: releaseLibrary("library", collection), seriesType: .episode, limit: 60,
                    hidesWatched: true, includesProviderIDs: true, before: cutoff
                )))
                let fields = try query(request)
                XCTAssertEqual(request.url?.path, "/\(kind.rawValue)/Users/viewer/Items")
                XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("\(kind.rawValue)-token") == true)
                XCTAssertEqual(fields["ParentId"], "library")
                XCTAssertEqual(fields["IncludeItemTypes"], types)
                XCTAssertEqual(fields["Recursive"], types == nil ? nil : "true")
                XCTAssertEqual(fields["Filters"], "IsUnplayed")
                XCTAssertEqual(fields["SortBy"], "PremiereDate")
                XCTAssertEqual(fields["SortOrder"], "Descending")
                XCTAssertEqual(fields["Limit"], "60")
                XCTAssertEqual(fields["MaxPremiereDate"], cutoff.ISO8601Format())
                XCTAssertTrue(fields["Fields"]?.contains("ProviderIds") == true)
            }
        }

        let plex = MediaServer(session: session("plex", kind: .plex))
        let request = try plex.request(for: .recentlyReleasedForHome(.init(
            library: releaseLibrary("plex-section:42", "tvshows"), seriesType: .season, limit: 60,
            hidesWatched: true, includesProviderIDs: true, before: cutoff
        )))
        XCTAssertEqual(request.url?.path, "/plex/library/sections/42/all")
        XCTAssertEqual(try query(request), ["type": "3", "sort": "originallyAvailableAt:desc", "unwatched": "1",
                                            "X-Plex-Container-Start": "0", "X-Plex-Container-Size": "60", "includeGuids": "1"])
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "plex-token")
    }

    func testRecentlyReleasedVisibilityAndTelevisionPreferenceStayWithTheirProfile() {
        var layout = HomeLayout()
        XCTAssertFalse(layout.isEnabled(row: HomeLayout.recentlyReleased, accountID: "alpha"))
        layout.setEnabled(true, row: HomeLayout.recentlyReleased, accountID: "alpha")
        layout.setRecentlyReleasedSeriesType(.episode, accountID: "alpha")
        layout.setLatestOptions(.init(groupByType: true, hidesWatched: true), accountID: "alpha")
        let restored = HomeLayout(data: layout.data)
        XCTAssertTrue(restored.isEnabled(row: HomeLayout.recentlyReleased, accountID: "alpha"))
        XCTAssertFalse(restored.isEnabled(row: HomeLayout.recentlyReleased, accountID: "beta"))
        XCTAssertEqual(restored.recentlyReleasedSeriesType(accountID: "alpha"), .episode)
        XCTAssertEqual(restored.recentlyReleasedSeriesType(accountID: "beta"), .series)
        XCTAssertEqual(restored.latestOptions(accountID: "alpha"), .init(groupByType: true, hidesWatched: true))
    }

    func testPerLibraryAndGroupedReleasesKeepPremiereOrderCopiesAndAvailableProviders() async throws {
        let alpha = session("alpha"), beta = session("beta", kind: .plex), unavailable = session("down")
        let movies = releaseLibrary("movies", "movies")
        let blocked = releaseLibrary("excluded", "movies")
        let playlist = releaseLibrary("playlists", "playlists")
        let log = ReleaseLog()
        let catalog = FederatedHomeLatest(access: { source in
            if source == unavailable { throw MediaServerError.http(503) }
            return .init(libraries: [movies, blocked, playlist], excluded: [blocked.id])
        }, fetchReleased: { source, query in
            await log.record(source: source, query: query)
            if source == alpha {
                return [
                    Self.releasedFilm("copy-a", "Alpha Copy", "2", "2026-11-04T12:00:00Z", "2026-12-01T13:00:00Z"),
                    Self.releasedFilm("same-id", "Alpha Archive", "3", "2026-10-20T00:00:00Z", "2026-12-02T13:00:00Z")
                ]
            }
            return [
                Self.releasedFilm("copy-b", "Beta Copy", "2", "2026-11-07", "2026-10-01T13:00:00Z"),
                Self.releasedFilm("same-id", "Beta Premiere", "4", "2026-11-06", "2026-09-01T13:00:00Z")
            ]
        })
        let sources = FederatedSearch.sources(active: alpha, authorized: [alpha, beta, unavailable], includeOthers: true)
        let individual = try await catalog.rows(sources: sources, options: .init(), kind: .recentlyReleased(.series))
        XCTAssertEqual(individual.map(\.title), ["Recently Released in movies (alpha)", "Recently Released in movies (beta)"])
        XCTAssertEqual(individual.map { $0.cards.map(\.primary.session) }, [[alpha, alpha], [beta, beta]])
        XCTAssertTrue(individual.allSatisfy { $0.continuation?.showsLibraryLink == false })

        let grouped = try await catalog.rows(sources: sources, options: .init(groupByType: true), kind: .recentlyReleased(.series))
        XCTAssertEqual(grouped.map(\.title), ["Recently Released in Movies"])
        let row = try XCTUnwrap(grouped.first)
        XCTAssertEqual(row.cards.map(\.primary.item.name), ["Beta Copy", "Beta Premiere", "Alpha Archive"])
        XCTAssertEqual(row.cards[0].copies.map(\.session), [beta, alpha])
        XCTAssertNil(row.continuation)
        let calls = await log.calls
        XCTAssertEqual(Set(calls.map(\.source)), [alpha.accountID, beta.accountID])
        XCTAssertTrue(calls.allSatisfy { $0.query.library.id == "movies" && $0.query.limit == 15 })
        XCTAssertEqual(calls.filter { $0.query.includesProviderIDs }.count, 2)
    }

    // test/data/services/recently_released_paging_test.dart
    func testRecentlyReleasedRefetchesTheLargerOwnedWindowAndStopsAtTheEnd() async throws {
        let active = session("active")
        let movieLibrary = releaseLibrary("movies", "movies")
        let log = ReleaseLog()
        let catalog = FederatedHomeLatest(access: { _ in .init(libraries: [movieLibrary], excluded: []) },
                                          fetchReleased: { owner, query in
            await log.record(source: owner, query: query)
            return (0..<min(query.limit, 22)).map { MediaItem(id: "movie-\($0)", name: "Film \($0)", type: "Movie") }
        })
        let rows = try await catalog.rows(sources: [active], options: .init(), kind: .recentlyReleased(.series))
        let first = try XCTUnwrap(rows.first)
        XCTAssertEqual(first.cards.count, 15)
        XCTAssertTrue(first.continuation?.canLoadMore == true)
        let second = try await catalog.extend(first, authorized: [active])
        XCTAssertEqual(second.cards.map(\.primary.item.id), (0..<22).map { "movie-\($0)" })
        XCTAssertFalse(second.continuation?.canLoadMore == true)
        do {
            _ = try await catalog.extend(first, authorized: [])
            XCTFail("A released shelf cannot reopen a closed profile")
        } catch MediaServerError.http(403) {
        }
        let calls = await log.calls
        XCTAssertEqual(calls.map(\.query.limit), [15, 30])
    }

    func testTelevisionReleasePreferenceUsesExpandedWindowAndProjectsTheSeries() async throws {
        let active = session("active")
        let television = releaseLibrary("tv", "tvshows")
        let initial = MediaItem(id: "ep1", name: "New Episode", type: "Episode", seriesName: "Our Series", seriesID: "show",
                                seriesPrimaryImageTag: "poster", premiereDate: "2026-11-20",
                                providerIDs: ["Tmdb": "123"])
        let another = MediaItem(id: "ep2", name: "Another Episode", type: "Episode", seriesName: "Other Series", seriesID: "other")
        let log = ReleaseLog()
        let catalog = FederatedHomeLatest(access: { _ in .init(libraries: [television], excluded: []) },
                                          fetchReleased: { owner, query in
            await log.record(source: owner, query: query)
            return query.limit == 60 ? Array(repeating: initial, count: 60) : [initial, another]
        })
        let rows = try await catalog.rows(sources: [active], options: .init(), kind: .recentlyReleased(.episode))
        let cards = try XCTUnwrap(rows.first?.cards)
        XCTAssertEqual(cards.map(\.primary.item.name), ["Our Series", "Other Series"])
        XCTAssertEqual(cards.first?.primary.item.premiereDate, "2026-11-20")
        XCTAssertEqual(cards.first?.primary.item.imageTags?["Primary"], "poster")
        XCTAssertNil(cards.first?.primary.item.providerIDs)
        let calls = await log.calls
        XCTAssertEqual(calls.map(\.query.limit), [60, 100])
        XCTAssertTrue(calls.allSatisfy { $0.query.seriesType == .episode })
    }

    private func releaseLibrary(_ id: String, _ collection: String) -> MediaItem {
        MediaItem(id: id, name: id, type: "CollectionFolder", collectionType: collection)
    }

    private nonisolated static func releasedFilm(_ id: String, _ name: String, _ tmdb: String,
                                                 _ release: String, _ added: String) -> MediaItem {
        MediaItem(id: id, name: name, type: "Movie", premiereDate: release, providerIDs: ["Tmdb": tmdb], dateCreated: added)
    }

    private actor ReleaseLog {
        struct Call: Sendable {
            let source: String
            let query: HomeRecentlyReleasedQuery
        }

        private(set) var calls: [Call] = []
        func record(source: ServerSession, query: HomeRecentlyReleasedQuery) {
            calls.append(.init(source: source.accountID, query: query))
        }
    }

    private func session(_ server: String, kind: ServerKind = .jellyfin) -> ServerSession {
        ServerSession(baseURL: URL(string: "https://media.example.test/\(server)")!, serverName: server, kind: kind,
                      userID: "viewer", userName: "Viewer", token: "\(server)-token", deviceID: "phone")
    }

    private nonisolated static func film(_ id: String, _ name: String, _ tmdb: String, _ date: String) -> MediaItem {
        MediaItem(id: id, name: name, type: "Movie", providerIDs: ["Tmdb": tmdb], dateCreated: date)
    }

    private func query(_ request: URLRequest) throws -> [String: String] {
        let url = try XCTUnwrap(request.url)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.compactMap { pair in pair.value.map { (pair.name, $0) } })
    }

    private actor ReadLog {
        struct Call: Sendable {
            let account: String
            let library: String
            let limit: Int
            let providerIDs: Bool
        }

        private(set) var calls: [Call] = []
        func record(source: ServerSession, library: String, limit: Int, providerIDs: Bool) {
            calls.append(.init(account: source.accountID, library: library, limit: limit, providerIDs: providerIDs))
        }
    }
}
