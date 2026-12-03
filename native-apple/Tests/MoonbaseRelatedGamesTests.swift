import XCTest
@testable import MoonfinNative

final class MoonbaseRelatedGamesTests: XCTestCase {
    func testRelatedGamesExcludeTheOpenGameAndKeepTheServerOrderUpToTwenty() throws {
        let entries = (1...25).map { ["id": "game-\($0)", "title": "Retro Game \(26 - $0)"] }
        let data = try JSONSerialization.data(withJSONObject: entries)
        let catalog = try JSONDecoder().decode([MoonbaseGame].self, from: data)

        let related = catalog[7].relatedGames(in: catalog)

        XCTAssertEqual(related.count, 20)
        XCTAssertEqual(related.map(\.id), (1...21).filter { $0 != 8 }.map { "game-\($0)" })
        XCTAssertEqual(related.map(\.title).first, "Retro Game 25")
    }

    func testTheOnlyGameInASystemHasNoRelatedGames() throws {
        let game = try JSONDecoder().decode(MoonbaseGame.self, from: Data(#"{"id":"fox","title":"Forest Fox"}"#.utf8))
        XCTAssertTrue(game.relatedGames(in: [game]).isEmpty)
    }
}
