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

    // Mirrors the Flutter screensaver's inherited backdrop and per-item title logo selection.
    func testInheritedBackdropUsesItsOwnerAndTheLogoKeepsTheSelectedTitleID() throws {
        let client = try artworkClient(.jellyfin)
        func inheritedItem(_ id: String, owner: String = "backdrop-owner", rating: String? = "PG") -> MediaItem {
            var entry = item(id, rating: rating, backdrop: false)
            entry.backdropImageTags = [""]
            entry.parentBackdropItemID = owner
            entry.parentBackdropImageTags = ["inherited-tag"]
            entry.imageTags = ["Logo": "title-logo", "Primary": "poster"]
            return entry
        }
        var inherited = inheritedItem("title")
        let missingOwner = inheritedItem("missing-owner", owner: "")
        let unmatched = inheritedItem("unrated-inherited", rating: nil)
        let rules = ScreensaverArtworkRules(requireRating: true)

        XCTAssertEqual(rules.slides(from: [missingOwner, unmatched, inherited], scope: .movies).map(\.id), ["title"])
        let backdrop = try XCTUnwrap(client.server.artwork(for: inherited, wide: true))
        let logo = try XCTUnwrap(client.server.titleLogoArtwork(for: inherited))
        XCTAssertEqual(backdrop.path, "/base/Items/backdrop-owner/Images/Backdrop/0")
        XCTAssertEqual(logo.path, "/base/Items/title/Images/Logo")
        for url in [backdrop, logo] {
            let parameters = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            XCTAssertEqual(parameters.first { $0.name == "ApiKey" }?.value, "family-token")
        }

        inherited.backdropImageTags = ["explicit"]
        XCTAssertEqual(client.server.artwork(for: inherited, wide: true)?.path, "/base/Items/title/Images/Backdrop/0")
        let request = try client.request(parent: nil, scope: .movies, rules: rules)
        let fields = try XCTUnwrap(query(request)["Fields"]).components(separatedBy: ",")
        XCTAssertTrue(Set(["ParentBackdropItemId", "ParentBackdropImageTags", "ImageTags"]).isSubset(of: fields))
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

    func testMaximumAgePreservesPreviousProfileRulesAndTheSeparateRatingRequirement() {
        let old = Data(#"{"family":{"parents":["movies"],"requireRating":true,"excludedGenres":"Horror"}}"#.utf8)
        var rules = ScreensaverArtworkRules.read(for: "family", in: old)
        XCTAssertEqual(rules.maximumAge, .any)
        XCTAssertTrue(rules.requireRating)
        XCTAssertEqual(rules.parents, ["movies"])
        XCTAssertEqual(rules.excludedGenres, "Horror")
        rules.maximumAge = .age12
        let storage = ScreensaverArtworkRules.save(rules, for: "family", in: old)
        XCTAssertEqual(ScreensaverArtworkRules.read(for: "family", in: storage), rules)
        XCTAssertEqual(ScreensaverArtworkRules.read(for: "adult", in: storage).maximumAge, .any)
        XCTAssertEqual(ScreensaverMaximumAge.allCases.map(\.rawValue), ["any", "0", "6", "12", "16", "18"])
    }

    func testAuthorizedArtworkRequestsUseTheServerAgeFilterWithoutRequiringRatingsImplicitly() throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let client = try artworkClient(kind)
            var rules = ScreensaverArtworkRules(maximumAge: .age12)
            let request = try client.request(parent: "collection-id", scope: .shows, rules: rules)
            XCTAssertEqual(request.url?.path, "/base/Users/family/Items")
            XCTAssertEqual(try query(request)["ParentId"], "collection-id")
            XCTAssertEqual(try query(request)["IncludeItemTypes"], "Series")
            XCTAssertEqual(try query(request)["MaxOfficialRating"], "12")
            XCTAssertNil(try query(request)["HasParentalRating"])
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains(#"Token="family-token""#) == true)

            rules.requireRating = true
            let both = try client.request(parent: nil, scope: .moviesAndShows, rules: rules)
            XCTAssertEqual(try query(both)["MaxOfficialRating"], "12")
            XCTAssertEqual(try query(both)["HasParentalRating"], "true")

            rules.maximumAge = .any
            let unrestricted = try client.request(parent: nil, scope: .moviesAndShows, rules: rules)
            XCTAssertNil(try query(unrestricted)["MaxOfficialRating"])
            XCTAssertEqual(try query(unrestricted)["HasParentalRating"], "true")
        }
    }

    func testAgeLimitedArtworkNeverUsesAnUnverifiedFallbackOrUnsupportedPlexRoute() async throws {
        let candidates = [item("home-rated"), item("home-unrated", rating: nil)]
        XCTAssertEqual(ScreensaverArtworkRules().cachedSlides(from: candidates, scope: .movies).map(\.id),
                       ["home-rated", "home-unrated"])
        let filtered = ScreensaverArtworkRules(maximumAge: .age16)
        XCTAssertTrue(filtered.cachedSlides(from: candidates, scope: .movies).isEmpty)
        XCTAssertTrue(ScreensaverArtworkRules(parents: ["movies"]).cachedSlides(from: candidates, scope: .movies).isEmpty)
        let plex = try artworkClient(.plex)
        let unsupported = await plex.slides(scope: .movies, rules: filtered)
        XCTAssertTrue(unsupported.isEmpty)
    }

    private func artworkClient(_ kind: ServerKind) throws -> ScreensaverArtworkClient {
        let url = try XCTUnwrap(URL(string: "https://media.example/base"))
        return ScreensaverArtworkClient(server: MediaServer(session: .init(baseURL: url, serverName: "Fixture",
            kind: kind, userID: "family", userName: "Family", token: "family-token", deviceID: "fixture")))
    }

    private func query(_ request: URLRequest) throws -> [String: String] {
        let url = try XCTUnwrap(request.url)
        let parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        return Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    }

    private func item(_ id: String, type: String = "Movie", rating: String? = "PG", genres: [String] = [], backdrop: Bool = true) -> MediaItem {
        var item = MediaItem(id: id, name: id, type: type)
        item.officialRating = rating
        item.genres = genres
        item.backdropImageTags = backdrop ? ["tag"] : nil
        return item
    }
}
