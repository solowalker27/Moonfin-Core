import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class FederatedHomeGenresTests: XCTestCase {
    func testDuplicateNamesAndIDsRetainTheirServerWhileEmptyGenresAreExcluded() async throws {
        let alpha = session("alpha"), beta = session("beta")
        let log = RequestLog()
        let genres = FederatedHomeGenres { session, options, offset, limit in
            await log.record(session, options: options, offset: offset, limit: limit)
            let same = GenreCategory(id: "adventure", name: "Adventure", count: 3)
            let second = GenreCategory(id: "comedy", name: "Comedy", count: 4)
            let empty = GenreCategory(id: "empty", name: "Empty", count: 0)
            return .init(genres: session == alpha ? [second, same, same, empty] : [same], nextOffset: nil)
        }
        let options = FederatedHomeGenres.Options(scope: .movies, descending: false)
        let result = try await genres.snapshot(sources: [beta, alpha], options: options)
        XCTAssertEqual(result.cards.map(\.genre.name), ["Adventure", "Adventure", "Comedy"])
        XCTAssertEqual(result.cards.map(\.session), [beta, alpha, alpha])
        XCTAssertEqual(Set(result.cards.map(\.id)).count, 3)
        XCTAssertFalse(result.canLoadMore)
        let calls = await log.calls
        XCTAssertEqual(Set(calls.map(\.account)), [alpha.accountID, beta.accountID])
        XCTAssertTrue(calls.allSatisfy { $0.options == options && $0.offset == 0 && $0.limit == 45 })
    }

    func testContinuationConsumesRawOffsetsAndDiscardsClosedProfileBeforeAnyFurtherReads() async throws {
        let alpha = session("alpha"), beta = session("beta")
        let log = RequestLog()
        let genres = FederatedHomeGenres { session, options, offset, limit in
            await log.record(session, options: options, offset: offset, limit: limit)
            if offset == 0 {
                let first = GenreCategory(id: "same", name: "First", count: 3)
                return .init(genres: [first, first], nextOffset: 45)
            }
            return .init(genres: [GenreCategory(id: "same", name: "First", count: 3),
                                  GenreCategory(id: "next", name: "Next", count: 5)], nextOffset: nil)
        }
        let initial = try await genres.snapshot(sources: [beta, alpha], options: .init())
        XCTAssertTrue(initial.canLoadMore)
        await log.reset()
        let next = try await genres.extend(initial, authorized: [beta])
        XCTAssertEqual(next.cards.map(\.genre.id), ["same", "next"])
        XCTAssertTrue(next.cards.allSatisfy { $0.session == beta })
        XCTAssertFalse(next.canLoadMore)
        let calls = await log.calls
        XCTAssertEqual(calls, [.init(account: beta.accountID, options: .init(), offset: 45, limit: 15)])
    }

    func testAccountGenreScopeAndOrderingAreIndependentAndOptIn() throws {
        var layout = HomeLayout()
        XCTAssertFalse(layout.isEnabled(row: HomeLayout.genres, accountID: "beta"))
        layout.setEnabled(true, row: HomeLayout.genres, accountID: "beta")
        let options = FederatedHomeGenres.Options(scope: .shows, descending: true)
        layout.setGenreOptions(options, accountID: "beta")
        let reloaded = HomeLayout(data: layout.data)
        XCTAssertTrue(reloaded.isEnabled(row: HomeLayout.genres, accountID: "beta"))
        XCTAssertFalse(reloaded.isEnabled(row: HomeLayout.genres, accountID: "alpha"))
        XCTAssertEqual(reloaded.genreOptions(accountID: "alpha"), .init())
        XCTAssertEqual(reloaded.genreOptions(accountID: "beta"), options)
        let browser = GenreBrowser(server: MediaServer(session: session("beta")))
        let request = try browser.homeGenreRequest(options: options, offset: 45, limit: 15)
        let query = try XCTUnwrap(URLComponents(url: XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(request.url?.path, "/beta/Genres")
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: query.compactMap { item in item.value.map { (item.name, $0) } }), [
            "UserId": "fixture", "Recursive": "true", "IncludeItemTypes": "Series",
            "SortBy": "SortName", "SortOrder": "Descending", "StartIndex": "45", "Limit": "15",
            "Fields": "ItemCounts,PrimaryImageAspectRatio"
        ])
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"beta-token\"") == true)
    }

    private func session(_ name: String) -> ServerSession {
        .init(baseURL: URL(string: "https://media.example.test/\(name)")!, serverName: name, kind: .jellyfin,
              userID: "fixture", userName: "Viewer", token: "\(name)-token", deviceID: "phone")
    }

    private actor RequestLog {
        struct Call: Equatable, Sendable {
            let account: String
            let options: FederatedHomeGenres.Options
            let offset: Int
            let limit: Int
        }

        private(set) var calls: [Call] = []

        func record(_ source: ServerSession, options: FederatedHomeGenres.Options, offset: Int, limit: Int) {
            calls.append(.init(account: source.accountID, options: options, offset: offset, limit: limit))
        }

        func reset() { calls = [] }
    }
}
