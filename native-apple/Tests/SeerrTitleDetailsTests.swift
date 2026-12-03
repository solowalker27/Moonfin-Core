import Foundation
import XCTest
@testable import MoonfinNative

final class SeerrTitleDetailsTests: XCTestCase {
    // Moonfin's Seerr repository queries provider details, similar titles, and recommendations separately.
    func testTitleAndPersonRoutesUseTypedAuthenticatedProxyPaths() throws {
        let client = client()
        let movies = try client.request(.related(kind: .movie, id: 42, group: .recommendations, page: 3))
        XCTAssertEqual(movies.url?.path, "/media/Moonfin/Seerr/Api/movie/42/recommendations")
        XCTAssertEqual(movies.url?.query, "page=3")
        XCTAssertTrue(movies.value(forHTTPHeaderField: "Authorization")?.contains("fixture-token") == true)

        let series = try client.request(.related(kind: .tv, id: 42, group: .similar, page: 0))
        XCTAssertEqual(series.url?.path, "/media/Moonfin/Seerr/Api/tv/42/similar")
        XCTAssertEqual(series.url?.query, "page=1")
        XCTAssertThrowsError(try client.request(.related(kind: .tv, id: 0, group: .similar, page: 1)))
        XCTAssertEqual(try client.request(.publicSettings).url?.path, "/media/Moonfin/Seerr/Api/settings/public")
        XCTAssertEqual(try client.request(.person(id: 91)).url?.path, "/media/Moonfin/Seerr/Api/person/91")
        XCTAssertEqual(try client.request(.personCredits(id: 91)).url?.path,
                       "/media/Moonfin/Seerr/Api/person/91/combined_credits")
        XCTAssertThrowsError(try client.request(.person(id: -1)))
    }

    // Flutter uses the account setting, the server setting, and then the US as its subscription region.
    func testStreamingRegionsPreferTheAccountSettingAndDoNotMixProviderRows() throws {
        let user = try decode(SeerrIssueUser.self, #"{"id":15,"streamingRegion":"FR","settings":{"streamingRegion":"CA"}}"#)
        let oldUser = try decode(SeerrIssueUser.self, #"{"id":15,"streamingRegion":"FR"}"#)
        let settings = try decode(SeerrPublicSettings.self, #"{"streamingRegion":"GB"}"#)
        let details = try decode(SeerrTitleDetails.self, #"{"id":7,"title":"A Title","watchProviders":[{"iso_3166_1":"CA","link":"https://www.themoviedb.org/movie/7/watch?locale=CA","flatrate":[{"id":1,"name":"Canadian Video","logoPath":"/ca.png"},{"id":1,"name":"Canadian Video"}],"buy":[{"id":2,"name":"Purchase Store"}]},{"iso_3166_1":"GB","flatrate":[{"id":3,"name":"British Video"}]},{"iso_3166_1":"US","flatrate":[{"id":4,"name":"American Video"}]}]}"#)
        XCTAssertEqual(user.streamingRegion, "CA")
        XCTAssertEqual(oldUser.streamingRegion, "FR")
        let ca = try XCTUnwrap(details.streaming(userRegion: user.streamingRegion, serverRegion: settings.streamingRegion))
        XCTAssertEqual(ca.providers.map(\.name), ["Canadian Video"])
        XCTAssertEqual(ca.sourceURL?.absoluteString, "https://www.themoviedb.org/movie/7/watch?locale=CA")
        XCTAssertEqual(details.streaming(userRegion: " ", serverRegion: " gb ")?.providers.map(\.id), [3])
        XCTAssertEqual(details.streaming(userRegion: nil, serverRegion: nil)?.providers.map(\.id), [4])
        XCTAssertNil(details.streaming(userRegion: "NZ", serverRegion: "GB"))
    }

    func testUnsafeProviderLinksAndInvalidMetadataDoNotDisableTitleDetails() throws {
        let details = try decode(SeerrTitleDetails.self, #"{"id":8,"name":"A Series","credits":"unavailable","watchProviders":[{"iso_3166_1":"US","link":"https://www.themoviedb.org@untrusted.test/","flatrate":[{"id":1,"name":"A Service","logoPath":"/../elsewhere.png"}]}]}"#)
        XCTAssertEqual(details.title.kind, .tv)
        XCTAssertTrue(details.cast.isEmpty)
        let availability = try XCTUnwrap(details.streaming(userRegion: nil, serverRegion: nil))
        XCTAssertNil(availability.sourceURL)
        XCTAssertNil(availability.providers.first?.logoURL)
        let noMetadata = try decode(SeerrTitleDetails.self, #"{"id":9,"title":"Older Server"}"#)
        XCTAssertEqual(noMetadata.title.name, "Older Server")
        XCTAssertNil(noMetadata.streaming(userRegion: nil, serverRegion: nil))
    }

    func testRelatedResultsIgnoreBlocklistedRowsDuplicateIDsAndTheCurrentTitle() throws {
        let origin = try decode(SeerrTitle.self, #"{"id":7,"title":"Source"}"#)
        let json = #"{"page":2,"totalPages":3,"results":[{"id":7,"title":"Source"},{"id":8,"title":"A New Film"},{"id":8,"title":"Duplicate"},{"id":7,"name":"A Series"},{"id":9,"title":"Blocklisted","mediaInfo":{"status":6}},{"id":10,"mediaType":"person","name":"An Actor"}]}"#
        let page = try decode(SeerrPage.self, json, wrapped: true)
        let kept = SeerrRelatedGroup.similar.displayTitles(page.media, excluding: origin.id)
        XCTAssertEqual(page.totalPages, 3)
        XCTAssertEqual(kept.map(\.id), ["movie:8", "tv:7"])
    }

    func testCastAndCrewLinkToPersonAndFilmographyUsesTypedIdentity() throws {
        let title = try decode(SeerrTitleDetails.self, #"{"id":8,"title":"A Film","credits":{"cast":[{"id":91,"name":"A Person","character":"A Role","order":1},{"id":92,"name":"B Person","character":"Another Role","order":0},{"id":91,"name":"A Person","character":"Second Role","order":4}],"crew":[{"id":91,"name":"A Person","job":"Writer"},{"id":91,"name":"A Person","job":"Producer"}]}}"#)
        XCTAssertEqual(title.cast.map(\.id), [92, 91])
        XCTAssertEqual(title.cast.last?.role, "A Role, Second Role")
        XCTAssertEqual(title.crew.first?.role, "Writer, Producer")

        let person = try decode(SeerrPerson.self, #"{"id":91,"name":"A Person","biography":"A biography","knownForDepartment":"Acting"}"#)
        XCTAssertEqual(person.biography, "A biography")
        XCTAssertEqual(person.knownForDepartment, "Acting")

        let credits = try decode(SeerrPersonCredits.self, #"{"cast":[{"id":8,"title":"Zulu","posterPath":"/a.jpg"},{"id":8,"name":"Alpha","mediaInfo":{"jellyfinMediaId":"library-id"}},{"id":8,"title":"Zulu duplicate","posterPath":"/another.jpg"},{"id":10,"title":"Missing art"},{"id":11,"title":"Blocklisted","posterPath":"/b.jpg","mediaInfo":{"status":6}}],"crew":[]}"#)
        XCTAssertEqual(credits.acting.map(\.id), ["tv:8", "movie:8"])
        XCTAssertTrue(credits.crew.isEmpty)
    }

    private func decode<Value: Decodable>(_ type: Value.Type, _ json: String, wrapped: Bool = false) throws -> Value {
        let raw = Data(json.utf8)
        let response = wrapped ? try JSONSerialization.data(withJSONObject: ["FileContents": raw.base64EncodedString()]) : raw
        return try client().decode(type, data: response)
    }

    private func client() -> SeerrClient {
        SeerrClient(server: MediaServer(session: ServerSession(
            baseURL: URL(string: "https://example.test/media")!, serverName: "Test", kind: .jellyfin,
            userID: "viewer", userName: "Viewer", token: "fixture-token", deviceID: "phone"
        )))
    }
}
