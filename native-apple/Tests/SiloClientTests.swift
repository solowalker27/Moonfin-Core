import Foundation
import XCTest
@testable import MoonfinNative

final class SiloClientTests: XCTestCase {
    // Translates the Flutter Silo auth, profile, session-interceptor and catalog contract tests.
    func testPasswordLoginUsesAccountScopeAndPINIsRequiredBeforeProfileRequests() async throws {
        let client = makeClient { request in
            switch request.url?.path {
            case "/moon/api/v2/auth/login":
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                XCTAssertNil(request.value(forHTTPHeaderField: "X-Profile-Id"))
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Silo-Device-Id"), "fixture-1")
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Silo-Client"), "Moonfin")
                XCTAssertEqual(try Self.body(request), ["username": "alice", "password": "secret"])
                return Self.pair("first")
            case "/moon/api/v2/profiles":
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer first")
                XCTAssertNil(request.value(forHTTPHeaderField: "X-Profile-Id"))
                return Self.json("""
                {"items":[{"id":"adults","name":"Adults","has_pin":true,"is_primary":true},
                          {"id":"kids","name":"Kids","is_child":true}]}
                """)
            case "/moon/api/v2/profiles/adults/verify-pin":
                XCTAssertNil(request.value(forHTTPHeaderField: "X-Profile-Id"))
                XCTAssertNil(request.value(forHTTPHeaderField: "X-Profile-Token"))
                let pin = try Self.body(request)["pin"]
                if pin == "0000" { return Self.json(#"{"valid":false}"#) }
                XCTAssertEqual(pin, "1234")
                return Self.json(#"{"valid":true,"profile_token":"proof"}"#)
            case "/moon/api/v2/user/libraries":
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "adults")
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Token"), "proof")
                return Self.json(#"{"items":[{"id":"1","name":"Movies","type":"movies"}]}"#)
            default:
                throw Self.unexpected(request)
            }
        }

        let account = try await client.signIn(username: "alice", password: "secret")
        XCTAssertEqual(account.id, "9")
        let profiles = try await client.profiles()
        XCTAssertEqual(profiles.map(\.name), ["Adults", "Kids"])
        XCTAssertTrue(profiles[1].isChild)
        do {
            try await client.selectProfile(profiles[0])
            XCTFail("A locked profile requires its own proof")
        } catch SiloClientError.pinRequired {}
        do {
            try await client.selectProfile(profiles[0], pin: "0000")
            XCTFail("A wrong PIN must be rejected")
        } catch SiloClientError.invalidPIN {}
        try await client.selectProfile(profiles[0], pin: "1234")
        let libraries = try await client.libraries()
        XCTAssertEqual(libraries.map(\.name), ["Movies"])
    }

    func testExpiredAccessTokenReplaysReadWithRotatedPairBeforeFetchingSecondCursor() async throws {
        let client = makeClient { request in
            switch request.url?.path {
            case "/moon/api/v2/auth/login":
                return Self.pair("first")
            case "/moon/api/v2/auth/refresh":
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                XCTAssertNil(request.value(forHTTPHeaderField: "X-Profile-Id"))
                XCTAssertEqual(try Self.body(request), ["refresh_token": "refresh-first"])
                return Self.json(#"{"access_token":"second","refresh_token":"refresh-second","expires_in":3600}"#)
            case "/moon/api/v2/catalog":
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
                let query = Self.query(request)
                XCTAssertEqual(query["library_id"], "1")
                XCTAssertEqual(query["type"], "movie")
                XCTAssertEqual(query["sort"], "title")
                XCTAssertEqual(query["image_size"], "medium")
                XCTAssertEqual(query["limit"], "100")
                if request.value(forHTTPHeaderField: "Authorization") == "Bearer first" {
                    return Self.json(#"{"code":"invalid_token"}"#, status: 401)
                }
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer second")
                if let cursor = query["cursor"] {
                    XCTAssertEqual(cursor, "key+2/=")
                    return Self.json("""
                    {"items":[{"content_id":"movie-2","title":"Film 2","type":"movie"}],
                     "page":{"has_more":false},"total":2}
                    """)
                }
                return Self.json("""
                {"items":[{"content_id":"movie-1","title":"Film 1","type":"movie",
                           "poster_url":"/api/v2/artwork/title.webp?exp=123&sig=abc"}],
                 "page":{"has_more":true,"next_cursor":"key+2/="},"total":2}
                """)
            default:
                throw Self.unexpected(request)
            }
        }

        _ = try await client.signIn(username: "alice", password: "secret")
        try await client.selectProfile(Self.family)
        let library = SiloLibrary(id: "1", name: "Movies", type: "movies")
        let first = try await client.catalog(library: library)
        XCTAssertEqual(first.items.map(\.title), ["Film 1"])
        XCTAssertEqual(first.nextCursor, "key+2/=")
        let second = try await client.catalog(library: library, cursor: first.nextCursor)
        XCTAssertEqual(second.items.map(\.title), ["Film 2"])
        XCTAssertNil(second.nextCursor)
    }

    func testSearchAndSeriesEpisodeTraversalMatchNativeRoutes() async throws {
        let client = makeClient { request in
            let query = Self.query(request)
            switch request.url?.path {
            case "/moon/api/v2/auth/login":
                return Self.pair("first")
            case "/moon/api/v2/catalog/search/capabilities":
                return Self.json(#"{"video_with_episodes_scope":true}"#)
            case "/moon/api/v2/catalog":
                XCTAssertEqual(query["q"], "The Justice")
                XCTAssertEqual(query["type"], "video_with_episodes")
                XCTAssertNil(query["sort"])
                return Self.json("""
                {"items":[{"content_id":"series-x","type":"series","title":"The Justice"}],"page":{"has_more":false}}
                """)
            case "/moon/api/v2/catalog/items/series-x":
                XCTAssertEqual(query["image_size"], "large")
                return Self.json("""
                {"content_id":"series-x","type":"series","title":"The Justice","overview":"A television drama."}
                """)
            case "/moon/api/v2/catalog/series/series-x/seasons":
                XCTAssertEqual(query["include_artwork"], "true")
                return Self.json(#"{"items":[{"content_id":"season-x","season_number":1,"title":"Season 1"}]}"#)
            case "/moon/api/v2/catalog/items/season-x/episodes":
                return Self.json("""
                {"items":[{"content_id":"episode-x","episode_number":1,"title":"Pilot","still_url":"/api/v2/artwork/pilot"}]}
                """)
            default:
                throw Self.unexpected(request)
            }
        }

        _ = try await client.signIn(username: "alice", password: "secret")
        try await client.selectProfile(Self.family)
        let search = try await client.catalog(search: "  The Justice  ")
        let series = try XCTUnwrap(search.items.first)
        XCTAssertEqual(series.kind, .series)
        let detail = try await client.detail(series)
        XCTAssertEqual(detail.overview, "A television drama.")
        let seasons = try await client.children(of: detail)
        let season = try XCTUnwrap(seasons.first)
        XCTAssertEqual(season.kind, .season)
        let episodes = try await client.children(of: season)
        XCTAssertEqual(episodes.map(\.kind), [.episode])
        XCTAssertEqual(episodes.map(\.title), ["Pilot"])
    }

    func testArtworkPreservesSignedRouteWithoutCredentials() throws {
        let client = makeClient { request in throw Self.unexpected(request) }
        let signed = try XCTUnwrap(client.artworkURL("/api/v2/artwork/p.webp?exp=123&sig=a%2Bb"))
        XCTAssertEqual(signed.absoluteString, "https://silo.example/moon/api/v2/artwork/p.webp?exp=123&sig=a%2Bb")
        XCTAssertNil(client.artworkURL("file:///private/config"))
        XCTAssertNil(client.artworkURL("//silo.example@unknown.example/api/v2/artwork/p.webp"))
    }

    func testInvalidPasswordIsNeverRetriedAsAnExpiredSession() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/moon/api/v2/auth/login")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            return Self.json(#"{"code":"invalid_token"}"#, status: 401)
        }
        do {
            _ = try await client.signIn(username: "alice", password: "wrong")
            XCTFail("Wrong credentials must be rejected")
        } catch SiloClientError.http(401) {}
    }

    private static let family = SiloProfile(
        id: "family", name: "Family", hasPIN: false, isPrimary: true, isChild: false
    )

    private func makeClient(transport: @escaping SiloClient.Transport) -> SiloClient {
        SiloClient(baseURL: URL(string: "https://silo.example/moon")!, deviceID: "fixture-1", transport: transport)
    }

    private static func query(_ request: URLRequest) -> [String: String] {
        let items = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        return Dictionary(uniqueKeysWithValues: items.compactMap { item in
            item.value.map { (item.name, $0) }
        })
    }

    private static func body(_ request: URLRequest) throws -> [String: String] {
        let body = try XCTUnwrap(request.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
    }

    private static func pair(_ access: String) -> (Data, Int) {
        json("""
        {"access_token":"\(access)","refresh_token":"refresh-\(access)","expires_in":3600,
         "user":{"id":9,"username":"alice","password_change_required":false}}
        """)
    }

    private static func json(_ value: String, status: Int = 200) -> (Data, Int) {
        (Data(value.utf8), status)
    }

    private static func unexpected(_ request: URLRequest) -> Error {
        XCTFail("Unexpected request \(request.httpMethod ?? "") \(request.url?.path ?? "")")
        return URLError(.unsupportedURL)
    }
}
