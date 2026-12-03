import Foundation
import XCTest
@testable import MoonfinNative

final class ServerAdministrationTests: XCTestCase {
    func testMissingAdministratorPolicyDoesNotAuthorizeDashboardRequests() async throws {
        let client = makeClient(kind: .jellyfin) { request in
            XCTAssertEqual(request.url?.path, "/media/Users/Me")
            return Data(#"{"Id":"current","Policy":{"IsDisabled":false}}"#.utf8)
        }

        let hasAccess = await client.hasAccess()
        XCTAssertFalse(hasAccess)

        do {
            _ = try await client.load()
            XCTFail("The server must explicitly grant administrator access")
        } catch MediaServerError.http(403) {}
    }

    func testRevokedAndUnavailablePoliciesFailClosed() async {
        let disabled = makeClient(kind: .emby) { request in
            XCTAssertEqual(request.url?.path, "/media/Users/current")
            return Data(#"{"Id":"current","Policy":{"IsAdministrator":true,"IsDisabled":true}}"#.utf8)
        }
        let expired = makeClient(kind: .emby) { _ in throw MediaServerError.http(401) }

        let disabledAccess = await disabled.hasAccess()
        let expiredAccess = await expired.hasAccess()
        XCTAssertFalse(disabledAccess)
        XCTAssertFalse(expiredAccess)
    }

    // Translates the read paths from emby_admin_users_api_test.dart,
    // emby_admin_library_api_test.dart, and emby_admin_tasks_api_test.dart.
    func testEmbyDashboardReadsSystemUsersVirtualFoldersSessionsAndTasks() async throws {
        let client = makeClient(kind: .emby) { request in
            try Self.assertReadRequest(request)
            switch request.url?.path {
            case "/media/Users/current":
                return Data(#"{"Policy":{"IsAdministrator":true}}"#.utf8)
            case "/media/System/Info":
                return Data(#"{"ServerName":"My Emby","Version":"4.9.3.0","OperatingSystem":"Linux"}"#.utf8)
            case "/media/Users/Query":
                return Data(#"{"TotalRecordCount":1,"Items":[{"Id":"u1","Name":"Chris","Policy":{"IsAdministrator":true}}]}"#.utf8)
            case "/media/Library/VirtualFolders/Query":
                return Data(#"{"Items":[{"ItemId":"l1","Name":"Movies","CollectionType":"movies"}]}"#.utf8)
            case "/media/Sessions":
                XCTAssertEqual(request.url?.query, "ActiveWithinSeconds=960")
                return Data(#"[{"Id":"s1","UserName":"Chris","DeviceName":"Living Room TV","Client":"Moonfin","NowPlayingItem":{"Name":"Example Title"},"PlayState":{"PlayMethod":"DirectPlay"}}]"#.utf8)
            case "/media/ScheduledTasks":
                XCTAssertEqual(request.url?.query, "IsHidden=false")
                return Data(#"[{"Id":"t1","Name":"Scan Media Library","State":"Running","CurrentProgressPercentage":42.5}]"#.utf8)
            default:
                XCTFail("Unexpected admin path: \(request.url?.path ?? "")")
                throw MediaServerError.http(404)
            }
        }

        let dashboard = try await client.load()
        XCTAssertEqual(dashboard.system.serverName, "My Emby")
        XCTAssertEqual(dashboard.users.values.first?.name, "Chris")
        XCTAssertEqual(dashboard.users.values.first?.isAdministrator, true)
        XCTAssertEqual(dashboard.libraries.values.first?.name, "Movies")
        XCTAssertEqual(dashboard.sessions.values.first?.title, "Example Title")
        XCTAssertEqual(dashboard.scheduledTasks.values.first?.progress, 42.5)
    }

    func testJellyfinUsesUnwrappedListsAndRetainsOtherSectionsWhenOneIsUnavailable() async throws {
        let client = makeClient(kind: .jellyfin) { request in
            try Self.assertReadRequest(request)
            switch request.url?.path {
            case "/media/Users/Me":
                return Data(#"{"Policy":{"IsAdministrator":true}}"#.utf8)
            case "/media/System/Info":
                return Data(#"{"ServerName":"My Jellyfin","Version":"12.0.0"}"#.utf8)
            case "/media/Users":
                return Data(#"[{"Id":"u1","Name":"Chris"}]"#.utf8)
            case "/media/Library/VirtualFolders":
                return Data(#"[{"Name":"Movies","CollectionType":"movies"}]"#.utf8)
            case "/media/Sessions":
                XCTAssertEqual(request.url?.query, "activeWithinSeconds=960")
                throw MediaServerError.http(404)
            case "/media/ScheduledTasks":
                XCTAssertEqual(request.url?.query, "isHidden=false")
                return Data("[]".utf8)
            default:
                XCTFail("Unexpected admin path: \(request.url?.path ?? "")")
                throw MediaServerError.http(404)
            }
        }

        let dashboard = try await client.load()
        XCTAssertEqual(dashboard.system.serverName, "My Jellyfin")
        XCTAssertEqual(dashboard.users.values.first?.name, "Chris")
        XCTAssertEqual(dashboard.libraries.values.first?.name, "Movies")
        XCTAssertNotNil(dashboard.sessions.error)
        XCTAssertTrue(dashboard.scheduledTasks.values.isEmpty)
        XCTAssertNil(dashboard.scheduledTasks.error)
    }

    // Translates test/ui/screens/admin/admin_dashboard_screen_test.dart.
    func testSessionPlayMethodUsesSourcePlaybackAndTranscodingInformation() throws {
        let cases: [(String, String?)] = [
            (#"{"Id":"s"}"#, nil),
            (#"{"Id":"s","NowPlayingItem":{},"TranscodingInfo":{"IsVideoDirect":true,"IsAudioDirect":true}}"#, "Remux"),
            (#"{"Id":"s","NowPlayingItem":{},"TranscodingInfo":{"IsVideoDirect":true,"IsAudioDirect":false}}"#, "Direct Stream"),
            (#"{"Id":"s","NowPlayingItem":{},"TranscodingInfo":{"IsVideoDirect":false,"IsAudioDirect":false,"VideoCodec":"h264"},"PlayState":{"PlayMethod":"Transcode"}}"#, "Transcode"),
            (#"{"Id":"s","NowPlayingItem":{},"PlayState":{"PlayMethod":"DirectStream"}}"#, "Direct Play")
        ]

        for (response, expected) in cases {
            let session = try JSONDecoder().decode(AdministrationSession.self, from: Data(response.utf8))
            XCTAssertEqual(session.playMethod, expected)
        }
    }

    private func makeClient(
        kind: ServerKind,
        send: @escaping @Sendable (URLRequest) async throws -> Data
    ) -> ServerAdministrationClient {
        let session = ServerSession(
            baseURL: URL(string: "https://example.test/media")!, serverName: kind.name, kind: kind,
            userID: "current", userName: "Chris", token: "authenticated-token", deviceID: "test-device"
        )
        return ServerAdministrationClient(session: session, send: send)
    }

    private static func assertReadRequest(_ request: URLRequest) throws {
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertNil(request.httpBody)
        XCTAssertTrue(try XCTUnwrap(request.value(forHTTPHeaderField: "Authorization")).contains("authenticated-token"))
    }
}
