import Foundation
import XCTest
@testable import MoonfinNative

final class SiloAccountHomeTests: XCTestCase {
    // Translates the Flutter restored Silo account/session and profile-token separation tests.
    func testRestoredAccountRotatesItsKeychainPairAndNeverRestoresProfileProof() async throws {
        let store = SiloCredentialStore(service: "org.moonfin.tests.silo.\(UUID().uuidString)")
        let route: SiloClient.Transport = { request in
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Profile-Id"))
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Profile-Token"))
            switch request.url?.path {
            case "/moon/api/v2/auth/login":
                return Self.login()
            case "/moon/api/v2/profiles":
                let authorization = request.value(forHTTPHeaderField: "Authorization")
                if authorization == "Bearer first" { return Self.json(#"{"code":"invalid_token"}"#, status: 401) }
                XCTAssertEqual(authorization, "Bearer second")
                return Self.json(#"{"items":[{"id":"family","name":"Family","has_pin":true}]}"#)
            case "/moon/api/v2/auth/refresh":
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                let body = try XCTUnwrap(request.httpBody)
                XCTAssertEqual(try JSONSerialization.jsonObject(with: body) as? [String: String], ["refresh_token": "refresh-first"])
                return Self.json(#"{"access_token":"second","refresh_token":"refresh-second","expires_in":3600}"#)
            case "/moon/api/v2/auth/logout":
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer second")
                return (Data(), 204)
            default:
                throw Self.unexpected(request)
            }
        }
        let initial = client(route)
        let account = try await initial.signIn(username: "viewer", password: "temporary")
        let saved = try await initial.saveAccount(account, to: store)
        defer { try? store.remove(saved) }
        XCTAssertEqual(try store.accounts(), [saved])
        XCTAssertEqual(saved.username, "viewer")

        let restored = client(route)
        let restoredAccount = try await restored.restoreAccount(saved, from: store)
        XCTAssertEqual(restoredAccount.id, account.id)
        let profiles = try await restored.profiles()
        XCTAssertEqual(profiles.first?.name, "Family")
        XCTAssertTrue(profiles.first?.hasPIN == true)
        let active = await restored.activeProfile
        XCTAssertNil(active)

        let coldStart = client { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer second")
            return try await route(request)
        }
        _ = try await coldStart.restoreAccount(saved, from: store)
        _ = try await coldStart.profiles()
        try await coldStart.signOut()
        XCTAssertEqual(try store.accounts(), [])
    }

    func testRefusedRefreshRemovesTheStaleSavedCredential() async throws {
        let store = SiloCredentialStore(service: "org.moonfin.tests.silo.\(UUID().uuidString)")
        let initial = client { request in
            XCTAssertEqual(request.url?.path, "/moon/api/v2/auth/login")
            return Self.login()
        }
        let account = try await initial.signIn(username: "viewer", password: "temporary")
        let saved = try await initial.saveAccount(account, to: store)
        defer { try? store.remove(saved) }
        let restored = client { request in
            XCTAssertTrue(["/moon/api/v2/profiles", "/moon/api/v2/auth/refresh"].contains(request.url?.path ?? ""))
            return Self.json(#"{"code":"invalid_token"}"#, status: 401)
        }
        _ = try await restored.restoreAccount(saved, from: store)
        do {
            _ = try await restored.profiles()
            XCTFail("An expired Silo login must ask for fresh credentials.")
        } catch SiloClientError.signedOut {}
        XCTAssertEqual(try store.accounts(), [])
    }

    func testContinueWatchingAndNextUpFollowTheProfileLayoutAndPreserveResume() async throws {
        let client = client { request in
            if request.url?.path == "/moon/api/v2/auth/login" { return Self.login() }
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
            switch request.url?.path {
            case "/moon/api/v2/home/layout":
                return Self.json("""
                {"sections":[{"id":"watch row","section_type":"continue_watching"},
                              {"id":"next row","section_type":"next_up"},{"id":"other","section_type":"recently_added"}]}
                """)
            case "/moon/api/v2/home/sections/watch row/items":
                XCTAssertEqual(request.url?.query, "image_size=medium")
                return Self.json("""
                {"items":[{"content_id":"movie-a","type":"movie","title":"In Progress","position_seconds":74.25},
                          {"content_id":"episode-a","type":"episode","title":"Next Episode","item_source":"next_up"}]}
                """)
            case "/moon/api/v2/home/sections/next row/items":
                return Self.json("""
                {"items":[{"content_id":"episode-a","type":"episode","title":"Next Episode"},
                          {"content_id":"episode-b","type":"episode","title":"Another Episode"}]}
                """)
            default:
                throw Self.unexpected(request)
            }
        }
        try await open(client)
        let rows = try await client.homeRows()
        XCTAssertEqual(rows.resume.map(\.title), ["In Progress"])
        XCTAssertEqual(rows.resume.first?.positionSeconds, 74.25)
        XCTAssertEqual(rows.nextUp.map(\.title), ["Next Episode", "Another Episode"])
    }

    func testContinueWatchingFallsBackToResumePointsWhenTheProfileRemovedTheSection() async throws {
        let client = client { request in
            switch request.url?.path {
            case "/moon/api/v2/auth/login":
                return Self.login()
            case "/moon/api/v2/home/layout":
                return Self.json(#"{"sections":[]}"#)
            case "/moon/api/v2/progress":
                let query = request.url?.query ?? ""
                XCTAssertTrue(query.contains("status=in_progress"))
                return Self.json("""
                {"items":[{"media_item_id":"episode-x","position_seconds":82.5,"completed":false}]}
                """)
            case "/moon/api/v2/catalog/items/episode-x":
                return Self.json(#"{"content_id":"episode-x","title":"Pilot","type":"episode"}"#)
            default:
                throw Self.unexpected(request)
            }
        }
        try await open(client)
        let rows = try await client.homeRows()
        XCTAssertEqual(rows.resume.map(\.title), ["Pilot"])
        XCTAssertEqual(rows.resume.first?.positionSeconds, 82.5)
        XCTAssertTrue(rows.nextUp.isEmpty)
    }

    private func open(_ client: SiloClient) async throws {
        _ = try await client.signIn(username: "viewer", password: "temporary")
        try await client.selectProfile(SiloProfile(id: "family", name: "Family", hasPIN: false, isPrimary: true, isChild: false))
    }

    private func client(_ transport: @escaping SiloClient.Transport) -> SiloClient {
        SiloClient(baseURL: URL(string: "https://silo.example/moon")!, deviceID: "fixture-1", transport: transport)
    }

    private static func login() -> (Data, Int) {
        json(#"{"access_token":"first","refresh_token":"refresh-first","expires_in":3600,"user":{"id":"9","username":"viewer"}}"#)
    }

    private static func json(_ value: String, status: Int = 200) -> (Data, Int) { (Data(value.utf8), status) }

    private static func unexpected(_ request: URLRequest) -> Error {
        XCTFail("Unexpected request \(request.httpMethod ?? "") \(request.url?.path ?? "")")
        return URLError(.unsupportedURL)
    }
}
