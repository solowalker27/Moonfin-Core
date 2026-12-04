import Foundation
import XCTest
@testable import MoonfinNative

final class LatestLibraryVisibilityTests: XCTestCase {
    // Flutter jellyfin_users_api_test.dart and emby_user_views_api_test.dart exercise authenticated profile writes.
    func testWritesOnlyTheLatestPreferenceThroughTheOwnersProviderRoute() async throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let server = try self.server(kind)
            let configurationPath = kind == .jellyfin ? "/proxy/Users/Configuration" : "/proxy/Users/viewer/Configuration"
            let profilePath = kind == .jellyfin ? "/proxy/Users/Me" : "/proxy/Users/viewer"
            let events = Requests()
            let client = LatestLibraryVisibilityClient(server: server, transport: { request in
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), server.session.authorization)
                let path = try XCTUnwrap(request.url?.path)
                await events.record(path)
                if request.httpMethod == "GET" {
                    XCTAssertEqual(path, profilePath)
                    return Self.profile
                }
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(path, configurationPath)
                let body = try XCTUnwrap(request.httpBody)
                let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
                XCTAssertEqual(raw["LatestItemsExcludes"] as? [String], ["other"])
                XCTAssertNil(raw["latestItemsExcludes"])
                XCTAssertEqual(raw["MyMediaExcludes"] as? [String], ["hidden"])
                XCTAssertEqual(raw["orderedViews"] as? [String], ["hidden", "saved"])
                XCTAssertEqual(raw["SubtitleMode"] as? Int, 4)
                XCTAssertEqual(raw["FutureField"] as? [String: Bool], ["newFlag": true])
                return Data()
            })
            let library = MediaItem(id: "saved", name: "Cinema", type: "CollectionFolder", collectionType: "movies", guid: "saved-guid")
            let saved = try await client.setVisible(true, for: library, whileActive: { true })
            XCTAssertEqual(saved, ["other"])
            let paths = await events.paths
            XCTAssertEqual(paths, [profilePath, configurationPath])
        }
    }

    func testHideAddsOnlyTheSelectedLibraryAndNeverRepeatsAnAcceptedExclusion() async throws {
        let server = try self.server(.jellyfin)
        let include = MediaItem(id: "included", name: "Cinema", type: "CollectionFolder", collectionType: "movies")
        let exclude = MediaItem(id: "saved", name: "Archive", type: "CollectionFolder", collectionType: "movies", guid: "saved-guid")
        let events = Requests()
        let client = LatestLibraryVisibilityClient(server: server, transport: { request in
            await events.record(request.httpMethod ?? "")
            if request.httpMethod == "GET" { return Self.profile }
            let body = try XCTUnwrap(request.httpBody)
            let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(raw["LatestItemsExcludes"] as? [String], ["other", "saved-guid", "included"])
            return Data()
        })
        let added = try await client.setVisible(false, for: include, whileActive: { true })
        XCTAssertEqual(added, ["other", "saved-guid", "included"])
        let unchanged = try await client.setVisible(false, for: exclude, whileActive: { true })
        XCTAssertEqual(unchanged, ["other", "saved-guid"])
        let requests = await events.paths
        XCTAssertEqual(requests, ["GET", "POST", "GET"])
    }

    @MainActor
    func testSettingsFailureOrAChangedProfileNeverWrites() async throws {
        let server = try self.server(.jellyfin)
        let library = MediaItem(id: "saved", name: "Archive", type: "CollectionFolder", collectionType: "movies", guid: "saved-guid")
        let events = Requests()
        let active = ActiveProfile()
        let client = LatestLibraryVisibilityClient(server: server, transport: { request in
            await events.record(request.httpMethod ?? "")
            await active.signOut()
            return Self.profile
        })
        await XCTAssertThrowsErrorAsync {
            _ = try await client.setVisible(true, for: library, whileActive: { active.isActive })
        }
        let denied = await events.paths
        XCTAssertEqual(denied, ["GET"])

        let missingConfiguration = LatestLibraryVisibilityClient(server: server, transport: { request in
            XCTAssertEqual(request.httpMethod, "GET")
            return Data(#"{"Id":"viewer","Name":"Viewer"}"#.utf8)
        })
        await XCTAssertThrowsErrorAsync {
            _ = try await missingConfiguration.setVisible(false, for: library, whileActive: { true })
        }
    }

    func testRecentVisibilityOmitsLibrariesWithoutARecentShelfAndUnsupportedProviders() throws {
        XCTAssertTrue(LatestLibraryVisibilityClient.supports(.jellyfin))
        XCTAssertTrue(LatestLibraryVisibilityClient.supports(.emby))
        XCTAssertFalse(LatestLibraryVisibilityClient.supports(.plex))
        for type in ["playlists", "boxsets", "livetv"] {
            XCTAssertFalse(LatestLibraryVisibilityClient.isEligible(
                MediaItem(id: "id", name: "Item", type: "CollectionFolder", collectionType: type)))
        }
        XCTAssertTrue(LatestLibraryVisibilityClient.isEligible(
            MediaItem(id: "id", name: "Item", type: "CollectionFolder", collectionType: "music")))
        XCTAssertTrue(try MediaServer.LatestConfiguration.decode(Self.profile).excludes(
            MediaItem(id: "saved", name: "Item", type: "CollectionFolder", guid: "saved-guid")))
    }

    private static let profile = Data("""
        {"Id":"viewer","Configuration":{"latestItemsExcludes":["other","saved-guid"],"MyMediaExcludes":["hidden"],
          "orderedViews":["hidden","saved"],"SubtitleMode":4,"FutureField":{"newFlag":true}}}
        """.utf8)

    private func server(_ kind: ServerKind) throws -> MediaServer {
        let base = try XCTUnwrap(URL(string: "https://fixture.example/proxy"))
        return MediaServer(session: ServerSession(baseURL: base, serverName: "Fixture", kind: kind,
            userID: "viewer", userName: "Viewer", token: "fixture-token", deviceID: "native"))
    }

    private func XCTAssertThrowsErrorAsync(_ action: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await action()
            XCTFail("Expected the visibility update to fail", file: file, line: line)
        } catch {}
    }

    private actor Requests {
        var paths: [String] = []
        func record(_ path: String) { paths.append(path) }
    }

    @MainActor private final class ActiveProfile {
        private(set) var isActive = true
        func signOut() { isActive = false }
    }
}
