import Foundation
import XCTest
@testable import MoonfinNative

final class SiloLibraryNavigationTests: XCTestCase {
    // Flutter silo_user_configuration_test.dart and silo_user_views_api_test.dart.
    func testSignedProfileReadsHiddenLibrariesAndWritesOnlyTheChangedSetting() async throws {
        let fixture = ConfigurationServer()
        let client = try makeClient { try await fixture.respond(to: $0) }
        let profile = try await open(client)

        let visible = try await client.visibleNavigationLibraries()
        XCTAssertEqual(visible.map(\.id), ["2", "1", "4"])
        let settings = try await client.libraryNavigationSettings(forProfile: profile)
        XCTAssertEqual(settings.libraries.map(\.id), ["2", "3", "1", "4"])
        XCTAssertEqual(settings.configuration.hiddenViews, ["3"])

        let restored = try await client.setLibraryNavigationVisible(true, libraryID: "3", forProfile: profile)
        XCTAssertEqual(restored.hiddenViews, [])
        XCTAssertEqual(restored.orderedViews, ["77", "2", "3", "1"])
        let reordered = try await client.setLibraryNavigationOrder(["1", "4", "3", "2"], forProfile: profile)
        XCTAssertEqual(reordered.orderedViews, ["77", "1", "4", "3", "2"])
        XCTAssertEqual(reordered.hiddenViews, [])

        _ = try await client.setLibraryNavigationOrder(["1", "4", "3", "2"], forProfile: profile)
        let writes = await fixture.writes
        XCTAssertEqual(writes, [
            .init(key: "ui.disabled_library_ids", value: []),
            .init(key: "ui.library_order", value: [77, 1, 4, 3, 2]),
        ])
    }

    func testStaleProfileAndNonNumericLibraryCannotWrite() async throws {
        let fixture = ConfigurationServer()
        let client = try makeClient { try await fixture.respond(to: $0) }
        let previous = try await open(client)
        do {
            _ = try await client.setLibraryNavigationVisible(false, libraryID: "bad", forProfile: previous)
            XCTFail("Only positive numeric Silo library identifiers can be written")
        } catch SiloClientError.invalidItem {}
        try await client.selectProfile(SiloProfile(id: "other", name: "Other", hasPIN: false, isPrimary: false, isChild: false))
        do {
            _ = try await client.setLibraryNavigationOrder(["1", "2"], forProfile: previous)
            XCTFail("A stale Silo profile cannot update the active profile")
        } catch is CancellationError {}
        let writes = await fixture.writes
        XCTAssertTrue(writes.isEmpty)
    }

    func testServerOrderRemainsUsableIfNavigationSettingsAreUnavailable() async throws {
        let fixture = ConfigurationServer(settingsMissing: true)
        let client = try makeClient { try await fixture.respond(to: $0) }
        _ = try await open(client)
        let libraries = try await client.visibleNavigationLibraries()
        XCTAssertEqual(libraries.map(\.id), ["1", "2", "4"])
    }

    private func open(_ client: SiloClient) async throws -> SiloClient.ProfileIdentity {
        _ = try await client.signIn(username: "viewer", password: "temporary")
        try await client.selectProfile(SiloProfile(id: "family", name: "Family", hasPIN: true, isPrimary: true, isChild: false),
                                       pin: "1234")
        let selected = await client.activeProfile
        return try XCTUnwrap(selected)
    }

    private func makeClient(_ transport: @escaping SiloClient.Transport) throws -> SiloClient {
        let base = try XCTUnwrap(URL(string: "https://silo.example/profile"))
        return SiloClient(baseURL: base, deviceID: "fixture-1", transport: transport)
    }

    private actor ConfigurationServer {
        struct Write: Equatable {
            let key: String
            let value: [Int]
        }

        var writes: [Write] = []
        var values = ["ui.library_order": [77, 2, 3, 1], "ui.disabled_library_ids": [3]]
        let settingsMissing: Bool

        init(settingsMissing: Bool = false) { self.settingsMissing = settingsMissing }

        func respond(to request: URLRequest) throws -> (Data, Int) {
            let path = try XCTUnwrap(request.url?.path)
            switch path {
            case "/profile/api/v2/auth/login":
                return (Data(#"{"access_token":"token","refresh_token":"refresh","expires_in":3600,"user":{"id":"viewer","username":"viewer"}}"#.utf8), 200)
            case "/profile/api/v2/profiles/family/verify-pin":
                return (Data(#"{"valid":true,"profile_token":"verified"}"#.utf8), 200)
            default:
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token")
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Token"), "verified")
            }

            let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
            if path.hasSuffix("/settings/values/effective") {
                XCTAssertEqual(Set(query.compactMap(\.value)), Set(values.keys))
                XCTAssertTrue(query.allSatisfy { $0.name == "keys" })
                if settingsMissing { return (Data(), 404) }
                let items: [[String: Any]] = values.map { ["key": $0.key, "value": $0.value] }
                return (try JSONSerialization.data(withJSONObject: ["items": items]), 200)
            }
            if path.hasSuffix("/user/libraries") {
                XCTAssertTrue(query.isEmpty || query == [URLQueryItem(name: "include_hidden", value: "true")])
                let ids = query.isEmpty ? [4, 2, 1] : [4, 2, 1, 3]
                let items: [[String: Any]] = ids.map { ["id": $0, "name": "Library \($0)", "type": "movies", "sort_order": $0] }
                return (try JSONSerialization.data(withJSONObject: ["items": items]), 200)
            }
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertEqual(query, [URLQueryItem(name: "scope", value: "profile")])
            let key = try XCTUnwrap(path.split(separator: "/").last.map(String.init))
            XCTAssertTrue(values.keys.contains(key))
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: [Int]])
            let list = try XCTUnwrap(object["value"])
            XCTAssertEqual(Set(object.keys), ["value"])
            values[key] = list
            writes.append(.init(key: key, value: list))
            return (Data(#"{}"#.utf8), 200)
        }
    }
}
