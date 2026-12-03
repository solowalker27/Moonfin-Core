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
