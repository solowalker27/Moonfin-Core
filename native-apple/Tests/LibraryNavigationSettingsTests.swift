import Foundation
import XCTest
@testable import MoonfinNative

final class LibraryNavigationSettingsTests: XCTestCase {
    // Flutter library_order_screen_test.dart reloads the server configuration before saving a move.
    func testVisibilityAndOrderUseFreshOwnerConfigurationAndDoNotTouchLatest() async throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let server = try self.server(kind)
            let storage = ConfigurationServer(owner: server.session)
            let client = LibraryNavigationSettingsClient(server: server, transport: { request in
                try await storage.send(request)
            })
            let primary = library("primary", guid: "primary-guid")
            let secondary = library("secondary")
            let archive = library("archive")

            let hidden = try await client.setVisible(false, for: primary, whileActive: { true })
            XCTAssertEqual(hidden.hiddenViews, ["archive", "primary"])
            XCTAssertEqual(hidden.orderedViews, ["primary", "secondary", "archive"])
            XCTAssertEqual(hidden.excluded, ["secondary"])

            await storage.changeLatest(to: ["primary", "secondary"])
            let ordered = try await client.setOrder([secondary, primary, archive], whileActive: { true })
            XCTAssertEqual(ordered.orderedViews, ["secondary", "primary", "archive"])
            XCTAssertEqual(ordered.hiddenViews, ["archive", "primary"])
            XCTAssertEqual(ordered.excluded, ["primary", "secondary"])

            let requests = await storage.requests
            let profile = kind == .jellyfin ? "/proxy/Users/Me" : "/proxy/Users/viewer"
            let write = kind == .jellyfin ? "/proxy/Users/Configuration" : "/proxy/Users/viewer/Configuration"
            XCTAssertEqual(requests, [profile, write, profile, write])
        }
    }

    func testVisibleNavigationUsesTheSavedOrderAndAHiddenGuidNeverLeaksIntoTheList() {
        let libraries = [library("first"), library("unranked"), library("archive", guid: "archive-guid"),
                         library("second", guid: "second-guid"), library("last")]
        let configuration = MediaServer.LatestConfiguration(excluded: ["last"], hiddenViews: ["archive-guid"],
            orderedViews: ["second-guid", "archive-guid", "first", "second-guid", "missing"])
        let all = LibraryNavigationSettingsClient.arranged(libraries, configuration: configuration, includeHidden: true)
        XCTAssertEqual(all.map(\.id), ["second", "archive", "first", "unranked", "last"])
        let visible = LibraryNavigationSettingsClient.arranged(libraries, configuration: configuration, includeHidden: false)
        XCTAssertEqual(visible.map(\.id), ["second", "first", "unranked", "last"])
    }

    @MainActor
    func testOrderCannotBeWrittenAfterTheInitiatingProfileCloses() async throws {
        let server = try self.server(.jellyfin)
        let storage = ConfigurationServer(owner: server.session)
        let account = ActiveProfile()
        let client = LibraryNavigationSettingsClient(server: server, transport: { request in
            let data = try await storage.send(request)
            await account.deactivate()
            return data
        })
        do {
            _ = try await client.setOrder([library("secondary"), library("archive"), library("primary")],
                                          whileActive: { account.active })
            XCTFail("A write from the closed profile succeeded")
        } catch MediaServerError.http(let status) {
            XCTAssertEqual(status, 403)
        }
        let requests = await storage.requests
        XCTAssertEqual(requests, ["/proxy/Users/Me"])
        XCTAssertFalse(LibraryNavigationSettingsClient.supports(.plex))
    }

    private func library(_ id: String, guid: String? = nil) -> MediaItem {
        MediaItem(id: id, name: id.capitalized, type: "CollectionFolder", collectionType: "movies", guid: guid)
    }

    private func server(_ kind: ServerKind) throws -> MediaServer {
        let address = try XCTUnwrap(URL(string: "https://fixture.example/proxy"))
        return MediaServer(session: ServerSession(baseURL: address, serverName: "Fixture", kind: kind,
            userID: "viewer", userName: "Viewer", token: "fixture-token", deviceID: "native"))
    }

    @MainActor private final class ActiveProfile {
        private(set) var active = true
        func deactivate() { active = false }
    }

    private actor ConfigurationServer {
        let owner: ServerSession
        var requests: [String] = []
        var configuration: [String: Any] = [
            "LatestItemsExcludes": ["secondary"], "myMediaExcludes": ["archive"],
            "orderedViews": ["primary", "secondary", "archive"],
            "SubtitleMode": 4, "FutureField": ["retain": true],
        ]

        init(owner: ServerSession) { self.owner = owner }

        func changeLatest(to ids: [String]) {
            configuration["LatestItemsExcludes"] = ids
        }

        func send(_ request: URLRequest) throws -> Data {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), owner.authorization)
            requests.append(try XCTUnwrap(request.url?.path))
            if request.httpMethod == "GET" {
                return try JSONSerialization.data(withJSONObject: ["Id": owner.userID, "Configuration": configuration])
            }
            XCTAssertEqual(request.httpMethod, "POST")
            let revised = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
            XCTAssertEqual(revised["LatestItemsExcludes"] as? [String], configuration["LatestItemsExcludes"] as? [String])
            XCTAssertEqual(revised["SubtitleMode"] as? Int, 4)
            XCTAssertEqual(revised["FutureField"] as? [String: Bool], ["retain": true])
            if requests.count == 2 {
                XCTAssertNil(revised["myMediaExcludes"])
                XCTAssertEqual(revised["orderedViews"] as? [String], ["primary", "secondary", "archive"])
            } else {
                XCTAssertNil(revised["orderedViews"])
                XCTAssertEqual(revised["MyMediaExcludes"] as? [String], ["archive", "primary"])
            }
            configuration = revised
            return Data()
        }
    }
}
