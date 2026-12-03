import Foundation
import XCTest
@testable import MoonfinNative

final class PublicServerProfilesTests: XCTestCase {
    // Translates ServerUserRepository's /Users/Public mapping and the server profile picker.
    func testListsPublicJellyfinProfilesAnonymouslyAndBuildsAvatarURLs() async throws {
        let client = PublicServerProfilesClient(baseURL: try ServerAddress.parse("https://media.example.com/moon"),
                                                kind: .jellyfin, deviceID: "fixture") { request in
            XCTAssertEqual(request.url?.absoluteString, "https://media.example.com/moon/Users/Public")
            XCTAssertEqual(request.httpMethod, "GET")
            let authorization = request.value(forHTTPHeaderField: "Authorization")
            XCTAssertTrue(authorization?.contains("DeviceId=\"fixture\"") == true)
            XCTAssertFalse(authorization?.contains("Token=") == true)
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Emby-Token"))
            return (Data("""
            [
              {"Id":"viewer", "Name":"Viewer", "PrimaryImageTag":"revision", "HasPassword":false},
              {"Id":42, "Name":"Family", "ImageTags":{"Primary":"second"}},
              {"Id":"hidden", "Name":"Hidden", "Policy":{"IsHidden":true}},
              {"Id":"", "Name":"Incomplete"},
              {"Id":"viewer", "Name":"Duplicate"}
            ]
            """.utf8), 200)
        }

        let profiles = try await client.load()
        XCTAssertEqual(profiles.map(\.id), ["viewer", "42"])
        XCTAssertEqual(profiles.map(\.name), ["Viewer", "Family"])
        XCTAssertEqual(profiles.map(\.hasPassword), [false, true])
        XCTAssertEqual(profiles.compactMap { $0.avatarURL?.absoluteString }, [
            "https://media.example.com/moon/Users/viewer/Images/Primary?tag=revision",
            "https://media.example.com/moon/Users/42/Images/Primary?tag=second"
        ])
    }

    func testEmbyRetriesLegacyPrefixAfterEndpointNotFound() async throws {
        let client = PublicServerProfilesClient(baseURL: try ServerAddress.parse("https://media.example.com/moon"),
                                                kind: .emby, deviceID: "fixture") { request in
            XCTAssertEqual(request.url?.host, "media.example.com")
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Emby ") == true)
            switch request.url?.path {
            case "/moon/Users/Public":
                return (Data(), 404)
            case "/moon/emby/Users/Public":
                return (Data(#"[{"Id":"emby-user", "Name":"Emby Viewer", "PrimaryImageTag":"image"}]"#.utf8), 200)
            default:
                XCTFail("Unexpected public profile route")
                throw URLError(.badURL)
            }
        }
        let profile = try await client.load().first
        XCTAssertEqual(profile?.avatarURL?.path, "/moon/emby/Users/emby-user/Images/Primary")
    }

    func testPermissionErrorDoesNotRetryWithAnAlternateOrPrivateEndpoint() async throws {
        let client = PublicServerProfilesClient(baseURL: try ServerAddress.parse("https://media.example.com"),
                                                kind: .emby, deviceID: "fixture") { request in
            XCTAssertEqual(request.url?.path, "/Users/Public")
            return (Data(), 401)
        }
        do {
            _ = try await client.load()
            XCTFail("Expected the server permission error")
        } catch MediaServerError.http(401) {
            // Manual sign-in remains available when public profiles are disabled.
        }
    }
}
