import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class NativeGameSearchTests: XCTestCase {
    func testGamesUseTheActiveAuthenticatedAccountAndOnlyGlobalTitleQueries() throws {
        let alpha = session("alpha"), beta = session("beta")
        let alphaContext = try XCTUnwrap(MoonbaseFeatureContext(session: alpha, companion: nil))
        let betaContext = try XCTUnwrap(MoonbaseFeatureContext(session: beta, companion: nil))
        XCTAssertNil(NativeGameSearch.Query(term: "Arcade", context: alphaContext, active: beta,
                                            scopedToLibrary: false, kidsMode: false))
        XCTAssertNil(NativeGameSearch.Query(term: "Arcade", context: betaContext, active: beta,
                                            scopedToLibrary: true, kidsMode: false))
        XCTAssertNil(NativeGameSearch.Query(term: "Arcade", context: betaContext, active: beta,
                                            scopedToLibrary: false, kidsMode: true))
        XCTAssertNil(NativeGameSearch.Query(term: "studio: Arcade", context: betaContext, active: beta,
                                            scopedToLibrary: false, kidsMode: false))
        let query = try XCTUnwrap(NativeGameSearch.Query(term: "Arcade", context: betaContext, active: beta,
                                                        scopedToLibrary: false, kidsMode: false))
        let request = try query.client.request(.games(libraryID: "arcade", systemID: nil))
        XCTAssertEqual(request.url?.path, "/beta/Moonfin/Games/arcade/Games")
        XCTAssertNil(request.url?.query())
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"beta-token\"") == true)
    }

    func testCatalogCacheAndSameIDsStayScopedAndMatchAccentedFilenames() async throws {
        let alpha = session("alpha"), beta = session("beta")
        let alphaContext = try XCTUnwrap(MoonbaseFeatureContext(session: alpha, companion: nil))
        let betaContext = try XCTUnwrap(MoonbaseFeatureContext(session: beta, companion: nil))
        let log = QueryLog()
        let inventory = NativeGameSearchInventory { client in
            let active = client.identity.account
            await log.record(active.serverName)
            let library = try JSONDecoder().decode(MoonbaseGameLibrary.self, from: Data(#"{"id":"arcade","name":"Arcade"}"#.utf8))
            let text = active == beta
                ? #"{"id":"shared","title":"Moon Pilot","fileName":"Arcadé Needle.nes"}"#
                : #"{"id":"shared","title":"Unrelated Cabinet","fileName":"Arcadé Needle.nes"}"#
            let game = try JSONDecoder().decode(MoonbaseGame.self, from: Data(text.utf8))
            return [.init(accountID: active.accountID, library: library, game: game)]
        }
        let betaFilename = try XCTUnwrap(NativeGameSearch.Query(term: "arcade needle", context: betaContext, active: beta,
                                                               scopedToLibrary: false, kidsMode: false))
        let betaTitle = try XCTUnwrap(NativeGameSearch.Query(term: "moon pilot", context: betaContext, active: beta,
                                                            scopedToLibrary: false, kidsMode: false))
        let first = try await inventory.matches(betaFilename)
        let second = try await inventory.matches(betaTitle)
        XCTAssertEqual(first.map(\.title), ["Moon Pilot"])
        XCTAssertEqual(first.map(\.id), second.map(\.id))
        let betaCalls = await log.calls
        XCTAssertEqual(betaCalls, ["beta"])

        let alphaFilename = try XCTUnwrap(NativeGameSearch.Query(term: "arcade needle", context: alphaContext, active: alpha,
                                                                scopedToLibrary: false, kidsMode: false))
        let other = try await inventory.matches(alphaFilename)
        XCTAssertEqual(other.map(\.title), ["Unrelated Cabinet"])
        XCTAssertNotEqual(first.first?.id, other.first?.id)
        let allCalls = await log.calls
        XCTAssertEqual(allCalls, ["beta", "alpha"])
        await inventory.retain(nil)
    }

    func testResultLimitAndDeduplicationKeepLibraryScopedIdentity() throws {
        let a = try JSONDecoder().decode(MoonbaseGameLibrary.self, from: Data(#"{"id":"a","name":"First"}"#.utf8))
        let b = try JSONDecoder().decode(MoonbaseGameLibrary.self, from: Data(#"{"id":"b","name":"Second"}"#.utf8))
        let games = try (1...30).map { index in
            try JSONDecoder().decode(MoonbaseGame.self, from: Data("""
                {"id":"\(index)","title":"Arcade \(index)"}
                """.utf8))
        }
        let first = NativeGameSearch.Result(accountID: "viewer", library: a, game: games[0])
        let other = NativeGameSearch.Result(accountID: "viewer", library: b, game: games[0])
        let inventory = [first, first, other] + games.dropFirst().map { NativeGameSearch.Result(accountID: "viewer", library: a, game: $0) }
        let matches = NativeGameSearch.matches("arcade", in: inventory)
        XCTAssertEqual(matches.count, 24)
        XCTAssertEqual(Array(matches.prefix(2).map(\.id)), [first.id, other.id])
    }

    private func session(_ name: String) -> ServerSession {
        ServerSession(baseURL: URL(string: "https://media.example.test/\(name)")!, serverName: name, kind: .jellyfin,
                      userID: "viewer", userName: "Viewer", token: "\(name)-token", deviceID: "phone")
    }

    private actor QueryLog {
        private(set) var calls: [String] = []
        func record(_ source: String) { calls.append(source) }
    }
}
