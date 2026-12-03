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

    func testGenreArtworkSamplesUseTheOwnerVideoScopeAndBoundedRandomPaging() throws {
        for kind in [ServerKind.jellyfin, .emby, .plex] {
            let browser = GenreBrowser(server: MediaServer(session: session("beta", kind: kind)))
            let genre = try XCTUnwrap(kind == .plex
                ? GenreBrowser.mergePlexGenres([.init(id: "42", name: "Adventure", count: nil)]).first
                : GenreCategory(id: "shared", name: "Adventure", count: 3))
            let request = try browser.homeGenreArtworkRequest(genre: genre, scope: .shows)
            let url = try XCTUnwrap(request.url)
            let parameters = try query(url)
            if kind == .plex {
                XCTAssertEqual(url.path, "/beta/library/all")
                XCTAssertEqual(parameters, ["genre": "42", "type": "2", "sort": "random",
                                             "X-Plex-Container-Start": "0", "X-Plex-Container-Size": "10"])
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "beta-token")
            } else {
                XCTAssertEqual(url.path, "/beta/Users/fixture/Items")
                XCTAssertEqual(parameters["GenreIds"], "shared")
                XCTAssertEqual(parameters["IncludeItemTypes"], "Series")
                XCTAssertEqual(parameters["ExcludeItemTypes"], "Episode")
                XCTAssertEqual(parameters["Recursive"], "true")
                XCTAssertEqual(parameters["SortBy"], "Random")
                XCTAssertEqual(parameters["SortOrder"], "Ascending")
                XCTAssertEqual(parameters["Limit"], "10")
                XCTAssertEqual(parameters["EnableImageTypes"], "Primary")
                XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"beta-token\"") == true)
            }
        }
    }

    func testArtworkKeepsStoredPortraitAndUsesAValidRepresentativeBeforeUnshapedStoredPrimary() throws {
        let json = Data("""
        {"Items":[
            {"Id":"portrait","Name":"Portrait","MovieCount":2,"SeriesCount":1,
             "PrimaryImageTag":"stored","PrimaryImageAspectRatio":0.67},
            {"Id":"wide","Name":"Wide","MovieCount":2,"SeriesCount":1,
             "ImageTags":{"Primary":"wide-own"},"PrimaryImageAspectRatio":1.5},
            {"Id":"fallback","Name":"Fallback","MovieCount":2,"SeriesCount":1}
        ]}
        """.utf8)
        let candidates = Data("""
        {"Items":[
            {"Id":"episode","Type":"Episode","ImageTags":{"Primary":"wrong-type"}},
            {"Id":"movie","Type":"Movie","PrimaryImageTag":"wrong-scope"},
            {"Id":"series-empty","Type":"Series","ImageTags":{"Primary":""}},
            {"Id":"series","Type":"Series","PrimaryImageTag":"sample+key"}
        ]}
        """.utf8)
        let genres = try GenreBrowser.decodeGenres(json, kind: .jellyfin, scope: .moviesAndShows)
        let browser = GenreBrowser(server: MediaServer(session: session("alpha")))
        let stored = try XCTUnwrap(browser.homeGenreArtworkURL(for: genres[0], from: candidates, scope: .shows))
        XCTAssertEqual(stored.path, "/alpha/Items/portrait/Images/Primary")
        XCTAssertEqual(try query(stored)["tag"], "stored")
        let sampled = try XCTUnwrap(browser.homeGenreArtworkURL(for: genres[1], from: candidates, scope: .shows))
        XCTAssertEqual(sampled.path, "/alpha/Items/series/Images/Primary")
        XCTAssertEqual(try query(sampled)["tag"], "sample+key")
        XCTAssertEqual(try query(sampled)["ApiKey"], "alpha-token")
        let empty = Data(#"{"Items":[]}"#.utf8)
        let wide = try XCTUnwrap(browser.homeGenreArtworkURL(for: genres[1], from: empty, scope: .shows))
        XCTAssertEqual(wide.path, "/alpha/Items/wide/Images/Primary")
        XCTAssertEqual(try query(wide)["tag"], "wide-own")
        XCTAssertNil(browser.homeGenreArtworkURL(for: genres[2], from: empty, scope: .shows))

        let emby = GenreBrowser(server: MediaServer(session: session("beta", kind: .emby)))
        let embyArtwork = try XCTUnwrap(emby.homeGenreArtworkURL(for: genres[2], from: candidates, scope: .shows))
        XCTAssertEqual(try query(embyArtwork)["api_key"], "beta-token")
    }

    func testPlexArtworkUsesAnOwnedMetadataThumbFromItsRandomResult() throws {
        let browser = GenreBrowser(server: MediaServer(session: session("plex", kind: .plex)))
        let genre = GenreCategory(id: "adventure", name: "Adventure", count: nil)
        let json = Data("""
        {"MediaContainer":{"size":2,"Metadata":[
            {"ratingKey":"101","type":"episode","title":"Episode","thumb":"/library/metadata/101/thumb/1"},
            {"ratingKey":"102","type":"show","title":"Series","thumb":"/library/metadata/102/thumb/2"}
        ]}}
        """.utf8)
        let url = try XCTUnwrap(browser.homeGenreArtworkURL(for: genre, from: json, scope: .shows))
        XCTAssertEqual(url.path, "/plex/library/metadata/102/thumb/2")
        XCTAssertEqual(try query(url)["X-Plex-Token"], "plex-token")
    }

    func testArtworkOnlySamplesDisplayedGenresAndNeverResamplesOrUsesAClosedProfile() async throws {
        let alpha = session("alpha"), beta = session("beta")
        let log = ArtworkLog()
        let options = FederatedHomeGenres.Options(scope: .shows)
        let genres = FederatedHomeGenres(artwork: { card, options in
            await log.begin(card, options: options)
            try await Task.sleep(for: .milliseconds(10))
            await log.end()
            guard card.session == alpha else { return nil }
            return URL(string: "https://media.example.test/alpha/art/\(card.genre.id)")
        }, load: { _, _, offset, _ in
            let values = (0..<18).map { index in
                let id = String(format: "%02d", index)
                return GenreCategory(id: id, name: id, count: 1)
            }
            return .init(genres: offset == 0 ? values : [], nextOffset: nil)
        })
        let first = try await genres.snapshot(sources: [alpha, beta], options: options)
        XCTAssertEqual(first.cards.count, 15)
        XCTAssertTrue(first.cards.allSatisfy { ($0.artworkURL != nil) == ($0.session == alpha) })
        let initial = await log.calls
        XCTAssertEqual(Set(initial.map(\.id)), Set(first.cards.map(\.id)))
        XCTAssertTrue(initial.allSatisfy { $0.options == options })
        let highWater = await log.highWater
        XCTAssertLessThanOrEqual(highWater, 6)
        let extended = try await genres.extend(first, authorized: [beta])
        XCTAssertEqual(extended.cards.count, 18)
        XCTAssertTrue(extended.cards.allSatisfy { $0.session == beta && $0.artworkURL == nil })
        let added = await log.calls.dropFirst(initial.count)
        XCTAssertEqual(Set(added.map(\.id)), Set(extended.cards.map(\.id)).subtracting(initial.map(\.id)))
    }

    private func query(_ url: URL) throws -> [String: String] {
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        return Dictionary(uniqueKeysWithValues: items.compactMap { item in item.value.map { (item.name, $0) } })
    }

    private actor ArtworkLog {
        struct Call: Sendable {
            let id: FederatedSearch.Hit.ID
            let options: FederatedHomeGenres.Options
        }
        private(set) var calls: [Call] = []
        private(set) var highWater = 0
        private var active = 0

        func begin(_ card: FederatedHomeGenres.Card, options: FederatedHomeGenres.Options) {
            calls.append(.init(id: card.id, options: options))
            active += 1
            highWater = max(highWater, active)
        }

        func end() { active -= 1 }
    }

    private func session(_ name: String, kind: ServerKind = .jellyfin) -> ServerSession {
        .init(baseURL: URL(string: "https://media.example.test/\(name)")!, serverName: name, kind: kind,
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
