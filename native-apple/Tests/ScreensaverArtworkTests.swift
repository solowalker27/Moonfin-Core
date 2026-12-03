import Foundation
import XCTest
@testable import MoonfinNative

final class ScreensaverArtworkTests: XCTestCase {
    // Mirrors the Flutter screensaver's library restrictions, excluded genres and rating requirement.
    func testSettingsAreStoredSeparatelyForEachMediaProfile() {
        let rules = ScreensaverArtworkRules(parents: ["library", "collection"], requireRating: true, excludedGenres: "Mystery, Horror")
        let updated = ScreensaverArtworkRules.save(rules, for: "family", in: Data())
        XCTAssertEqual(ScreensaverArtworkRules.read(for: "family", in: updated), rules)
        XCTAssertEqual(ScreensaverArtworkRules.read(for: "other", in: updated), ScreensaverArtworkRules())
    }

    func testPrefersActualBackdropsAndSkipsUnratedOrExcludedItems() {
        let rules = ScreensaverArtworkRules(requireRating: true, excludedGenres: " horror ,  Hórror, Musical ")
        let items = [item("unrated", rating: nil), item("horror", genres: ["HORROR"]),
                     item("poster", backdrop: false), item("wanted"), item("wanted"), item("series", type: "Series")]
        XCTAssertEqual(rules.slides(from: items, scope: .movies).map(\.id), ["wanted"])
        XCTAssertEqual(rules.slides(from: items, scope: .moviesAndShows).map(\.id), ["wanted", "series"])
    }

    func testJellyfinRequestUsesProfileAndPreservesServerScopeAndRatingFilter() throws {
        let server = MediaServer(session: ServerSession(baseURL: URL(string: "https://media.example/base")!, serverName: "Fixture",
            kind: .jellyfin, userID: "kid-friendly", userName: "Family", token: "fixture-token", deviceID: "tv"))
        let rule = ScreensaverArtworkRules(parents: ["collection-id"], requireRating: true)
        let request = try ScreensaverArtworkClient(server: server).request(parent: "collection-id", scope: .shows, rules: rule)
        XCTAssertEqual(request.url?.path, "/base/Users/kid-friendly/Items")
        let parts = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)
        let query = Dictionary(uniqueKeysWithValues: (parts?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query["ParentId"], "collection-id")
        XCTAssertEqual(query["IncludeItemTypes"], "Series")
        XCTAssertEqual(query["HasParentalRating"], "true")
        XCTAssertEqual(query["EnableImageTypes"], "Backdrop,Logo")
    }

    private func item(_ id: String, type: String = "Movie", rating: String? = "PG", genres: [String] = [], backdrop: Bool = true) -> MediaItem {
        var item = MediaItem(id: id, name: id, type: type)
        item.officialRating = rating
        item.genres = genres
        item.backdropImageTags = backdrop ? ["tag"] : nil
        return item
    }
}
