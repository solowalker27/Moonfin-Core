import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class ExternalChartLibraryIndexTests: XCTestCase {
    func testIndexWalksClampedPagesAndKeepsProviderIDsScopedByMediaKind() async throws {
        let film = try title(tmdb: 51, imdb: "tt5100")
        let television = try title(kind: "Series", tmdb: 51)
        let index = ExternalChartLibraryIndex()
        let pages = Pages([
            0: [try item("series", type: "Series", tmdb: 51), try item("virtual", tmdb: 51, virtual: true)],
            2: [try item("exact-tmdb", tmdb: 51, imdb: "TT5100"), try item("exact-imdb", imdb: "tt5100")],
            4: [try item("wrong", tmdb: 52), try item("next-tmdb", tmdb: 51)]
        ])
        let movieIDs = try await index.candidates(for: film, session: session(), fetch: pages.fetch)
        XCTAssertEqual(movieIDs, ["exact-tmdb", "next-tmdb", "exact-imdb"])
        let seriesIDs = try await index.candidates(for: television, session: session(), fetch: pages.fetch)
        XCTAssertEqual(seriesIDs, ["series"])
        let calls = await pages.calls
        XCTAssertEqual(calls, [0, 2, 4, 6])
    }

    func testBulkCatalogCandidatesShareOneReadAcrossVisibleHomeRows() async throws {
        let movie = try title(tmdb: 51)
        let show = try title(kind: "Series", tmdb: 51)
        let index = ExternalChartLibraryIndex()
        let pages = Pages([
            0: [try item("movie-1", tmdb: 51), try item("series-1", type: "Series", tmdb: 51)],
            2: [try item("movie-2", tmdb: 51)]
        ])
        let owner = session()
        async let movies = index.candidates(for: [movie], session: owner, fetch: pages.fetch)
        async let shows = index.candidates(for: [show], session: owner, fetch: pages.fetch)
        let (movieIDs, showIDs) = try await (movies, shows)
        XCTAssertEqual(movieIDs[movie.id], ["movie-1", "movie-2"])
        XCTAssertEqual(showIDs[show.id], ["series-1"])
        let calls = await pages.calls
        XCTAssertEqual(calls, [0, 2, 3])
    }

    func testArtworkLookupsBatchProviderKeysAndHydrateOnlyRequestedUserItemIDs() throws {
        let movie = try title(tmdb: 51, imdb: "tt5100")
        let show = try title(kind: "Series", tmdb: 51)
        let emby = ExternalChartsClient(server: MediaServer(session: session(kind: .emby)))
        let requests = try emby.embyProviderMatchRequests(for: [movie, show])
        let embyMatch = try XCTUnwrap(requests.first)
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(embyMatch.url?.path, "/library/Users/viewer/Items")
        let embyQuery = try query(embyMatch)
        XCTAssertEqual(embyQuery["AnyProviderIdEquals"], "tmdb.51,imdb.tt5100")
        XCTAssertEqual(embyQuery["IncludeItemTypes"], "Movie,Series")
        XCTAssertEqual(embyQuery["Limit"], "4")

        let jellyfin = ExternalChartsClient(server: MediaServer(session: session()))
        let hydrate = try jellyfin.libraryHydrationRequest(ids: ["stale", "correct"])
        XCTAssertEqual(hydrate.url?.path, "/library/Users/viewer/Items")
        XCTAssertEqual(try query(hydrate)["Ids"], "stale,correct")
        XCTAssertEqual(try query(hydrate)["EnableImageTypes"], "Primary")
        XCTAssertTrue(hydrate.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"viewer-token\"") == true)
        XCTAssertThrowsError(try jellyfin.libraryHydrationRequest(ids: []))
    }

    func testLibraryArtRequiresExactTypedMatchesIncludingWhenAnIdIsReplaced() throws {
        let movie = try title(tmdb: 51, imdb: "tt5100")
        let missing = try title(tmdb: 66)
        let items = [
            try item("wrong-type", type: "Series", tmdb: 51),
            try item("virtual", tmdb: 51, virtual: true),
            try item("stale", tmdb: 99),
            try item("imdb", imdb: "tt5100"),
            try item("confirmed", tmdb: 51)
        ]
        let matches = ExternalChartsClient.libraryCopies(for: [movie, missing], candidates: items)
        XCTAssertEqual(matches[movie.id]?.id, "confirmed")
        XCTAssertNil(matches[missing.id])
    }

    func testProviderCandidatesAreBoundedAcrossAnAccountsLibrary() async throws {
        let title = try title(tmdb: 51, imdb: "tt5100")
        let duplicates = try (0..<8).map { try item("tmdb-\($0)", tmdb: 51) }
            + (0..<8).map { try item("imdb-\($0)", imdb: "tt5100") }
        let pages = Pages([0: duplicates])
        let ids = try await ExternalChartLibraryIndex().candidates(for: title, session: session(), fetch: pages.fetch)
        XCTAssertEqual(ids, ["tmdb-0", "tmdb-1", "tmdb-2", "tmdb-3", "imdb-0", "imdb-1", "imdb-2", "imdb-3"])
    }

    func testCompletedSnapshotBelongsToTheExactSessionAndExpires() async throws {
        let title = try title(tmdb: 51)
        let index = ExternalChartLibraryIndex()
        let ownerPages = Pages([0: [try item("owner", tmdb: 51)]])
        let viewerPages = Pages([0: [try item("viewer", tmdb: 51)]])
        let laterPages = Pages([0: [try item("later", tmdb: 51)]])
        let owner = session(user: "owner", token: "owner-token")
        let viewer = session()
        let renewed = session(token: "renewed-token")
        let start = Date(timeIntervalSince1970: 10_000)

        let ownerIDs = try await index.candidates(for: title, session: owner, now: start, fetch: ownerPages.fetch)
        let viewerIDs = try await index.candidates(for: title, session: viewer, now: start, fetch: viewerPages.fetch)
        let renewedIDs = try await index.candidates(for: title, session: renewed, now: start, fetch: laterPages.fetch)
        let expiredIDs = try await index.candidates(for: title, session: renewed, now: start + 1_801, fetch: viewerPages.fetch)
        XCTAssertEqual(ownerIDs, ["owner"])
        XCTAssertEqual(viewerIDs, ["viewer"])
        XCTAssertEqual(renewedIDs, ["later"])
        XCTAssertEqual(expiredIDs, ["viewer"])
    }

    func testRepeatedPageFailsWithoutCachingAnIncompleteSnapshot() async throws {
        let title = try title(tmdb: 51)
        let wrong = try item("wrong", tmdb: 52)
        let index = ExternalChartLibraryIndex()
        let repeating = Pages([0: [wrong], 1: [wrong], 2: [wrong]])
        do {
            _ = try await index.candidates(for: title, session: session(), fetch: repeating.fetch)
            XCTFail("A repeated page cannot establish a complete library index.")
        } catch MediaServerError.invalidResponse {
            let calls = await repeating.calls
            XCTAssertEqual(calls, [0, 1])
        }
        let corrected = Pages([0: [wrong], 1: [try item("correct", tmdb: 51)]])
        let ids = try await index.candidates(for: title, session: session(), fetch: corrected.fetch)
        XCTAssertEqual(ids, ["correct"])
    }

    func testJellyfinPagingUsesTheAuthenticatedUserLibraryAndEmbyFiltersAreBounded() throws {
        let jellyfin = ExternalChartsClient(server: MediaServer(session: session()))
        let request = try jellyfin.libraryProviderPageRequest(at: 17)
        XCTAssertEqual(request.url?.path, "/library/Users/viewer/Items")
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"viewer-token\"") == true)
        XCTAssertEqual(try query(request), ["Recursive": "true", "IncludeItemTypes": "Movie,Series",
                                             "Fields": "ProviderIds", "ImageTypeLimit": "0", "StartIndex": "17",
                                             "Limit": "1000", "EnableTotalRecordCount": "false"])
        let emby = ExternalChartsClient(server: MediaServer(session: session(kind: .emby)))
        let film = try title(tmdb: 51, imdb: "tt5100")
        let filtered = try XCTUnwrap(emby.embyProviderMatchRequest(for: film))
        XCTAssertEqual(filtered.url?.path, "/library/Users/viewer/Items")
        XCTAssertEqual(try query(filtered)["AnyProviderIdEquals"], "tmdb.51,imdb.tt5100")
        XCTAssertEqual(try query(filtered)["IncludeItemTypes"], "Movie")
        XCTAssertEqual(try query(filtered)["Limit"], "4")
        XCTAssertThrowsError(try emby.libraryProviderPageRequest(at: 0))
    }

    func testCancelledLookupDoesNotRequestTheNextPageOrPublishAResult() async throws {
        let title = try title(tmdb: 51)
        let index = ExternalChartLibraryIndex()
        let profile = session()
        let cancelledPages = Pages([0: [try item("old", tmdb: 51)]])
        let lookup = Task {
            try await index.candidates(for: title, session: profile) { offset in
                let page = await cancelledPages.fetch(offset)
                withUnsafeCurrentTask { $0?.cancel() }
                return page
            }
        }
        do {
            _ = try await lookup.value
            XCTFail("A cancelled catalog task cannot return a provider match.")
        } catch is CancellationError {
            let calls = await cancelledPages.calls
            XCTAssertEqual(calls, [0])
        }
        let currentPages = Pages([0: [try item("current", tmdb: 51)]])
        let ids = try await index.candidates(for: title, session: profile, fetch: currentPages.fetch)
        XCTAssertEqual(ids, ["current"])
    }

    private func title(kind: String = "Movie", tmdb: Int? = nil, imdb: String? = nil) throws -> ExternalChartTitle {
        let providers = ["Tmdb": tmdb.map(String.init), "Imdb": imdb].compactMapValues { $0 }
        let data = try JSONSerialization.data(withJSONObject: [
            "success": true, "items": [["name": "Chart Name", "type": kind, "providerIds": providers]]
        ])
        return try XCTUnwrap(ExternalChartsClient.decode(data).first)
    }

    private func item(_ id: String, type: String = "Movie", tmdb: Int? = nil,
                      imdb: String? = nil, virtual: Bool = false) throws -> MediaItem {
        let providers = ["Tmdb": tmdb.map(String.init), "IMDb": imdb].compactMapValues { $0 }
        let data = try JSONSerialization.data(withJSONObject: [
            "Id": id, "Name": "Library Name", "Type": type, "ProviderIds": providers, "IsVirtualItem": virtual
        ])
        return try JSONDecoder().decode(MediaItem.self, from: data)
    }

    private func session(kind: ServerKind = .jellyfin, user: String = "viewer", token: String = "viewer-token") -> ServerSession {
        ServerSession(baseURL: URL(string: "https://media.example.test/library")!, serverName: "Fixture", kind: kind,
                      userID: user, userName: user, token: token, deviceID: "phone")
    }

    private func query(_ request: URLRequest) throws -> [String: String] {
        let url = try XCTUnwrap(request.url)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.compactMap { pair in pair.value.map { (pair.name, $0) } })
    }

    private actor Pages {
        let responses: [Int: [MediaItem]]
        private(set) var calls: [Int] = []

        init(_ responses: [Int: [MediaItem]]) { self.responses = responses }

        nonisolated var fetch: @Sendable (Int) async -> MediaPage {
            { await self.page($0) }
        }

        private func page(_ offset: Int) -> MediaPage {
            calls.append(offset)
            return MediaPage(items: responses[offset] ?? [], total: 0)
        }
    }
}
