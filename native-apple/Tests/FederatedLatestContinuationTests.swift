import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class FederatedLatestContinuationTests: XCTestCase {
    func testCumulativePagingKeepsExistingCardsAndAsksOnlyTheLibraryOwner() async throws {
        let alpha = session("alpha"), beta = session("beta")
        let movies = MediaItem(id: "movies", name: "Movies", type: "CollectionFolder", collectionType: "movies")
        let log = RequestLog()
        let catalog = FederatedHomeLatest(access: { _ in .init(libraries: [movies], excluded: []) }, fetch: { source, _, limit, _ in
            await log.record(source, limit: limit)
            if source == alpha, limit == 15 { return (1...15).map(Self.movie) }
            if source == alpha { return [Self.movie(2), Self.movie(22)] + (1...20).map(Self.movie) }
            return [Self.movie(90)]
        })
        let sources = [beta, alpha]
        let rows = try await catalog.rows(sources: sources, options: .init())
        let initial = try XCTUnwrap(rows.last)
        XCTAssertEqual(initial.continuation?.library.id, "movies")
        XCTAssertEqual(initial.continuation?.session, alpha)
        XCTAssertEqual(initial.continuation?.canLoadMore, true)
        XCTAssertEqual(rows.first?.continuation?.canLoadMore, false)

        await log.reset()
        let next = try await catalog.extend(initial, authorized: sources)
        XCTAssertEqual(next.cards.map(\.primary.item.id), ((1...15).map(Self.movie) + [Self.movie(22)] + (16...20).map(Self.movie)).map(\.id))
        XCTAssertEqual(next.continuation?.canLoadMore, false)
        let calls = await log.calls
        XCTAssertEqual(calls, [.init(account: alpha.accountID, limit: 30)])
    }

    func testGroupedShelvesDoNotPageAndLockedOrExcludedLibrariesCannotContinue() async throws {
        let alpha = session("alpha"), beta = session("beta")
        let movies = MediaItem(id: "movies", name: "Movies", type: "CollectionFolder", collectionType: "movies")
        let log = RequestLog()
        let catalog = FederatedHomeLatest(access: { _ in
            let excluded = await log.excluded
            return .init(libraries: [movies], excluded: excluded ? ["movies"] : [])
        }, fetch: { source, _, limit, _ in
            await log.record(source, limit: limit)
            return (1...15).map(Self.movie)
        })
        let sources = [beta, alpha]
        let grouped = try await catalog.rows(sources: sources, options: .init(groupByType: true))
        XCTAssertNil(grouped.first?.continuation)
        let split = try await catalog.rows(sources: sources, options: .init())
        let alphaShelf = try XCTUnwrap(split.last)
        await log.reset()

        do {
            _ = try await catalog.extend(alphaShelf, authorized: [beta])
            XCTFail("A closed source cannot continue its shelf.")
        } catch MediaServerError.http(403) {}
        await log.excludeLibrary()
        do {
            _ = try await catalog.extend(alphaShelf, authorized: sources)
            XCTFail("An excluded library cannot continue its shelf.")
        } catch MediaServerError.http(403) {}
        let calls = await log.calls
        XCTAssertTrue(calls.isEmpty)
    }

    func testShortNormalizedTVShelfWidensTheRawWindowToReachMoreSeries() async throws {
        let account = session("alpha")
        let tv = MediaItem(id: "tv", name: "TV", type: "CollectionFolder", collectionType: "tvshows")
        let first = MediaItem(id: "first", name: "First Episode", type: "Episode", seriesName: "First Show", seriesID: "one")
        let second = MediaItem(id: "second", name: "Second Episode", type: "Episode", seriesName: "Second Show", seriesID: "two")
        let log = RequestLog()
        let catalog = FederatedHomeLatest(access: { _ in .init(libraries: [tv], excluded: []) }, fetch: { source, _, limit, _ in
            await log.record(source, limit: limit)
            return limit == 60 ? Array(repeating: first, count: 60) : Array(repeating: first, count: 60) + [second]
        })
        let rows = try await catalog.rows(sources: [account], options: .init())
        let initial = try XCTUnwrap(rows.first)
        XCTAssertEqual(initial.cards.map(\.primary.item.id), ["one"])
        XCTAssertEqual(initial.continuation?.canLoadMore, true)
        let next = try await catalog.extend(initial, authorized: [account])
        XCTAssertEqual(next.cards.map(\.primary.item.id), ["one", "two"])
        let calls = await log.calls
        XCTAssertEqual(calls.map(\.limit), [60, 75])
    }

    private func session(_ server: String) -> ServerSession {
        ServerSession(baseURL: URL(string: "https://media.example.test/\(server)")!, serverName: server, kind: .jellyfin,
                      userID: "fixture", userName: "Viewer", token: "\(server)-token", deviceID: "phone")
    }

    private nonisolated static func movie(_ position: Int) -> MediaItem {
        MediaItem(id: "movie-\(position)", name: "Movie \(position)", type: "Movie")
    }

    private actor RequestLog {
        struct Call: Equatable, Sendable {
            let account: String
            let limit: Int
        }

        private(set) var calls: [Call] = []
        private(set) var excluded = false
        func record(_ session: ServerSession, limit: Int) { calls.append(.init(account: session.accountID, limit: limit)) }
        func reset() { calls = [] }
        func excludeLibrary() { excluded = true }
    }
}
