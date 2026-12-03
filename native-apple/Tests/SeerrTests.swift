import Foundation
import XCTest
@testable import MoonfinNative

final class SeerrTests: XCTestCase {
    // test/data/seerr_http_client_auth_test.dart
    func testMoonbaseStatusAndPasswordLoginUseAuthenticatedServerProxy() throws {
        let client = client(.jellyfin)
        let status = try client.request(.status)
        XCTAssertEqual(status.url?.path, "/moonbox/Moonfin/Seerr/Status")
        XCTAssertTrue(status.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"server-token\"") == true)
        XCTAssertNil(status.url?.query)

        let login = try client.request(.login(username: "moon@example.test", password: "password", mode: .local))
        XCTAssertEqual(login.url?.path, "/moonbox/Moonfin/Seerr/Login")
        XCTAssertEqual(login.httpMethod, "POST")
        let values = try json(login)
        XCTAssertEqual(values["authType"] as? String, "local")
        XCTAssertEqual(values["username"] as? String, "moon@example.test")
        XCTAssertNil(values["authToken"])
    }

    func testPlexMoonbaseReceivesThePMSHeaderAndTheCloudTokenOnlyOnLogin() throws {
        let client = client(.plex)
        let status = try client.request(.status)
        XCTAssertEqual(status.value(forHTTPHeaderField: "X-Plex-Token"), "server-token")
        XCTAssertNil(status.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(status.httpBody)
        let login = try client.request(.plexLogin(token: "cloud-token"))
        let values = try json(login)
        XCTAssertEqual(values["authType"] as? String, "plex")
        XCTAssertEqual(values["authToken"] as? String, "cloud-token")
        XCTAssertNil(values["password"])
    }

    func testSearchDoesNotEncodeSpacesAsPlusesAndPreservesApostrophes() throws {
        let request = try client(.jellyfin).request(.search("L'Île + Moon", page: 2))
        let url = try XCTUnwrap(request.url)
        XCTAssertTrue(url.absoluteString.contains("L%27%C3%8Ele%20%2B%20Moon"))
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.last?.value, "2")
    }

    func testProxyEnvelopeDecodesTheSameAsDirectJSONAndSkipsPersonResults() throws {
        let raw = Data(#"{"page":1,"totalPages":2,"results":[{"id":42,"mediaType":"movie","title":"Film","mediaInfo":{"status":5}},{"id":42,"mediaType":"tv","name":"Series","mediaInfo":{"status":4}},{"id":3,"mediaType":"person","name":"Someone"}]}"#.utf8)
        let encoded = try JSONSerialization.data(withJSONObject: ["FileContents": raw.base64EncodedString()])
        let decoded = try client(.jellyfin).decode(SeerrPage.self, data: encoded)
        XCTAssertEqual(decoded.page, 1)
        XCTAssertEqual(decoded.totalPages, 2)
        XCTAssertEqual(decoded.media.map(\.name), ["Film", "Series"])
        XCTAssertNotEqual(decoded.media[0].id, decoded.media[1].id)
        XCTAssertEqual(decoded.media[0].libraryLabel, "Available")
        XCTAssertEqual(decoded.media[1].libraryLabel, "Partially Available")
    }

    // test/ui/widgets/seerr/seerr_request_dialog_series_match_test.dart
    func testMovieRequestOmitsSeasonsAndTVRequiresSelectedOrAllSeasons() throws {
        let client = client(.jellyfin)
        let movie = try json(client.request(.create(kind: .movie, id: 42, seasons: nil, ultraHD: false)))
        XCTAssertEqual(movie["mediaId"] as? Int, 42)
        XCTAssertNil(movie["seasons"])
        let all = try json(client.request(.create(kind: .tv, id: 23, seasons: nil, ultraHD: true)))
        XCTAssertEqual(all["seasons"] as? String, "all")
        XCTAssertEqual(all["is4k"] as? Bool, true)
        let selected = try json(client.request(.create(kind: .tv, id: 23, seasons: [2, 1, 2], ultraHD: false)))
        XCTAssertEqual(selected["seasons"] as? [Int], [1, 2])
        XCTAssertThrowsError(try client.request(.create(kind: .tv, id: 23, seasons: [], ultraHD: false)))
    }

    private func client(_ kind: ServerKind) -> SeerrClient {
        let plexHome = kind == .plex ? PlexHomeCredential(cloudToken: "cloud-token", serverIdentifier: "fixture") : nil
        let companion = try? PlexMoonbaseEndpoint("https://companion.example.test/moonbox")
        return SeerrClient(server: MediaServer(session: ServerSession(
            baseURL: URL(string: "https://example.test/moonbox")!, serverName: "Test", kind: kind,
            userID: "owner", userName: "Owner", token: "server-token", deviceID: "phone", plexHome: plexHome
        )), companion: companion)
    }

    private func json(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
    }
}
