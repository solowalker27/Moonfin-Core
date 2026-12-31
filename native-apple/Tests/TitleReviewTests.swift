import Foundation
import XCTest
@testable import MoonfinNative

final class TitleReviewTests: XCTestCase {
    #if os(iOS)
    func testJellyfinParentCollectionsScopeAndPaging() throws {
        let session = ServerSession(baseURL: URL(string: "https://media.example.test/jellyfin")!, serverName: "Fixture",
                                    kind: .jellyfin, userID: "exact-viewer", userName: "Viewer", token: "viewer-token",
                                    deviceID: "fixture")
        let client = JellyfinParentCollections(server: MediaServer(session: session))
        func params(_ request: URLRequest) throws -> [String: String] {
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.path, "/jellyfin/Users/exact-viewer/Items")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("viewer-token") == true)
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            return Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
        }
        let containers = try params(client.request(parentID: nil, offset: 80))
        XCTAssertEqual(containers["IncludeItemTypes"], "BoxSet")
        XCTAssertEqual(containers["Recursive"], "true")
        XCTAssertEqual(containers["StartIndex"], "80")
        XCTAssertEqual(containers["EnableTotalRecordCount"], "true")

        let membership = try params(client.request(parentID: "exact-collection", offset: 0))
        XCTAssertEqual(membership["ParentId"], "exact-collection")
        XCTAssertEqual(membership["Recursive"], "false")
        XCTAssertEqual(membership["SortBy"], "PremiereDate,SortName")
        XCTAssertNil(membership["IncludeItemTypes"])

        let movie = MediaItem(id: "movie", name: "Fixture Movie", type: "Movie")
        let series = MediaItem(id: "series", name: "Fixture Series", type: "Series")
        var cursor = JellyfinParentCollections.Cursor()
        XCTAssertEqual(try cursor.consume(MediaPage(items: [movie], total: 2)), 1)
        XCTAssertThrowsError(try cursor.consume(MediaPage(items: [movie], total: 2)))
        XCTAssertThrowsError(try cursor.consume(MediaPage(items: [], total: 2)))
        XCTAssertThrowsError(try cursor.consume(MediaPage(items: [series], total: 3)))
        XCTAssertNil(try cursor.consume(MediaPage(items: [series], total: 2)))
        var empty = JellyfinParentCollections.Cursor()
        XCTAssertNil(try empty.consume(MediaPage(items: [], total: 0)))
        var incomplete = JellyfinParentCollections.Cursor()
        XCTAssertThrowsError(try incomplete.consume(MediaPage(items: [movie], total: nil)))

        var preferences = JellyfinDetailSections.Preferences()
        XCTAssertTrue(preferences.visibility(accountID: "first").shows(.collections))
        preferences.setVisible(false, section: .collections, accountID: "first")
        XCTAssertFalse(preferences.visibility(accountID: "first").shows(.collections))
        XCTAssertTrue(preferences.visibility(accountID: "second").shows(.collections))
        XCTAssertTrue(JellyfinParentCollections.supports(.nouveau))
        XCTAssertTrue(JellyfinParentCollections.supports(.modern))
        XCTAssertFalse(JellyfinParentCollections.supports(.frost))
        XCTAssertFalse(JellyfinParentCollections.supports(.minimalist))
    }
    #endif

    #if os(iOS)
    func testJellyfinDetailsSectionsKeepViewerRolesAndCapabilityIndependent() throws {
        let actor = MediaItem.Person(id: "actor", name: "Actor", role: "Character", type: "Actor", primaryImageTag: nil)
        let guest = MediaItem.Person(id: "guest", name: "Guest", role: "Guest Role", type: "GuestStar", primaryImageTag: nil)
        let director = MediaItem.Person(id: "director", name: "Director", role: nil, type: "Director", primaryImageTag: nil)
        let writer = MediaItem.Person(id: "writer", name: "Writer", role: nil, type: "Writer", primaryImageTag: nil)
        let other = MediaItem.Person(id: "composer", name: "Composer", role: nil, type: "Composer", primaryImageTag: nil)
        let people = [actor, guest, director, writer, other]
        var settings = JellyfinDetailSections.Preferences()
        XCTAssertTrue(JellyfinDetailSections.Section.allCases.allSatisfy { settings.visibility(accountID: "viewer").shows($0) })
        settings.setVisible(false, section: .cast, accountID: "viewer")
        settings.setVisible(false, section: .reviews, accountID: "viewer")
        let restored = JellyfinDetailSections.Preferences(data: settings.data)
        let own = restored.visibility(accountID: "viewer")
        let peer = restored.visibility(accountID: "peer")
        XCTAssertEqual(own.people(people).map(\.id), ["director", "writer", "composer"])
        XCTAssertFalse(own.shows(.reviews))
        XCTAssertTrue(own.shows(.crew))
        XCTAssertEqual(peer.people(people).map(\.id), people.map(\.id))
        XCTAssertTrue(peer.shows(.reviews))

        settings.setVisible(true, section: .cast, accountID: "viewer")
        settings.setVisible(false, section: .crew, accountID: "viewer")
        XCTAssertEqual(settings.visibility(accountID: "viewer").people(people).map(\.id), ["actor", "guest", "composer"])
        for (body, supported) in [
            (#"{"tmdbReviewsSupported":true}"#, true),
            (#"{"TmdbReviewsSupported":true}"#, true),
            (#"{"tmdbReviewsSupported":false}"#, false),
            (#"{"tmdbDetailsSupported":true}"#, false),
        ] {
            let capability = try JSONDecoder().decode(TitleReviewCapability.self, from: Data(body.utf8))
            XCTAssertEqual(capability.supportsReviews, supported)
        }
    }
    #endif

    // test/data/repositories/tmdb_reviews_test.dart
    func testDecodesTheReviewFieldsThePluginProvides() throws {
        let result = try reviews("""
            {"success":true,"totalResults":2,"reviews":[{"id":"a","author":"Brett Pascoe","rating":9,
            "content":"In my **top 5**.","createdAt":"2021-06-23T10:11:12.000Z",
            "avatarUrl":"https://image.tmdb.org/t/p/w185/pic.jpg","url":"https://www.themoviedb.org/review/a"},
            {"id":"b","author":"Goddard","rating":null,"content":"Fine."}]}
            """)
        XCTAssertEqual(result.count, 2)
        let first = try XCTUnwrap(result.first)
        XCTAssertEqual(first.author, "Brett Pascoe")
        XCTAssertEqual(first.rating, 9)
        XCTAssertEqual(first.date, Date(timeIntervalSince1970: 1_624_443_072))
        XCTAssertEqual(first.avatarURL?.host, "image.tmdb.org")
        XCTAssertEqual(first.pageURL?.absoluteString, "https://www.themoviedb.org/review/a")
        XCTAssertNil(result.last?.rating)
        XCTAssertNil(result.last?.avatarURL)
    }

    // test/data/repositories/tmdb_reviews_test.dart
    func testSkipsMalformedAndBlankReviewsWithoutDiscardingTheWholeCollection() throws {
        let result = try reviews("""
            {"reviews":[{"author":"a","content":""},{"author":"b"},"not a review",
            {"content":"   "},{"author":7,"content":"Kept, with no name.","rating":"nine"}]}
            """)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.content, "Kept, with no name.")
        XCTAssertEqual(result.first?.author, "")
        XCTAssertNil(result.first?.rating)
        XCTAssertTrue(try reviews(#"{"success":true}"#).isEmpty)
    }

    // test/ui/widgets/detail_reviews_test.dart
    func testMarkdownRemovesFormattingMarkersAndDistinguishesTheTeaserFromTheWholeReview() throws {
        let result = try reviews("""
            {"reviews":[{"content":"In my **top 5**. A [source](https://example.test) and a bad [link](javascript:alert)."}]}
            """)
        let review = try XCTUnwrap(result.first)
        XCTAssertEqual(String(review.teaser.characters), "In my top 5. A source and a bad link.")
        XCTAssertTrue(review.teaser.runs.allSatisfy { $0.link == nil })
        XCTAssertEqual(review.body.runs.compactMap(\.link).map(\.host), ["example.test"])
    }

    func testReviewLinksAndAvatarsUseAllowedHTTPSOrigins() throws {
        let review = try XCTUnwrap(reviews("""
            {"reviews":[{"content":"Read this","url":"https://www.themoviedb.org.example.test/review/a",
            "avatarUrl":"http://image.tmdb.org/t/p/w185/pic.jpg"}]}
            """).first)
        XCTAssertNil(review.pageURL)
        XCTAssertNil(review.avatarURL)
    }

    func testReviewsUseTheLibraryProviderIDAndReviewType() throws {
        let series = try item(#"{"Id":"library-key","Name":"Series","Type":"Series","ProviderIds":{"TMDB":" 42 "}}"#)
        let key = try XCTUnwrap(TitleReviewQuery(item: series, language: "en-US"))
        XCTAssertEqual(key.tmdbID, 42)
        XCTAssertEqual(key.kind, .tv)
        let episode = try item(#"{"Id":"episode","Name":"Episode","Type":"Episode","ProviderIds":{"Tmdb":"43"}}"#)
        XCTAssertNil(TitleReviewQuery(item: episode, language: "en-US"))
        let unidentified = try item(#"{"Id":"123","Name":"Movie","Type":"Movie"}"#)
        XCTAssertNil(TitleReviewQuery(item: unidentified, language: "en-US"))

        for kind in [ServerKind.jellyfin, .emby] {
            let server = server(kind)
            let request = try TitleReviewClient(server: server).request(key)
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.path, "/media/Moonfin/Tmdb/Reviews")
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: query.compactMap { item in item.value.map { (item.name, $0) } }),
                           ["tmdbId": "42", "type": "tv", "language": "en-US"])
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("MediaBrowser ") == true)

            let detail = try server.request(for: .detail(series.id))
            XCTAssertTrue(detail.url?.query?.contains("ProviderIds") == true)
        }
    }

    private func item(_ json: String) throws -> MediaItem {
        try JSONDecoder().decode(MediaItem.self, from: Data(json.utf8))
    }

    private func reviews(_ json: String) throws -> [TitleReview] {
        try JSONDecoder().decode(TitleReviewsResponse.self, from: Data(json.utf8)).reviews
    }

    private func server(_ kind: ServerKind) -> MediaServer {
        MediaServer(session: ServerSession(
            baseURL: URL(string: "https://example.test/media")!, serverName: "Fixture", kind: kind,
            userID: "viewer", userName: "Viewer", token: "server-token", deviceID: "phone"
        ))
    }
}
