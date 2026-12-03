import Foundation
import XCTest
@testable import MoonfinNative

final class AdministrationUsersTests: XCTestCase {
    // Pulls the latest policy and keeps values that the Flutter and Swift editors do not expose.
    func testEditingUserPolicyPreservesTheWholeLatestServerPolicy() async throws {
        let client = makeClient(.jellyfin) { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/media/Users/guest"):
                return Data(#"{"Id":"guest","Name":"Guest","Policy":{"IsDisabled":false,"EnableMediaPlayback":true,"Unknown":17,"UnknownList":["A",null],"UnknownObject":{"future":true}}}"#.utf8)
            case ("POST", "/media/Users/guest/Policy"):
                let policy = try Self.body(request)
                XCTAssertEqual(policy["IsDisabled"] as? Bool, true)
                XCTAssertEqual(policy["EnableMediaPlayback"] as? Bool, true)
                XCTAssertEqual(policy["Unknown"] as? Int, 17)
                XCTAssertEqual(policy["UnknownList"] as? [NSObject], ["A" as NSString, NSNull()])
                XCTAssertEqual(policy["UnknownObject"] as? [String: Bool], ["future": true])
                return Data()
            default:
                return try Self.reject(request)
            }
        }
        try await client.updateUserPermissions(id: "guest", changes: [.disabled: true])
    }

    // Translates the full profile rename payload and Jellyfin's legacy route fallback.
    func testRenamePreservesConfigurationAndRetainsProviderSpecificRoutes() async throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let client = makeClient(kind) { request in
                switch (request.httpMethod, request.url?.path) {
                case ("GET", "/media/Users/guest"):
                    return Data(#"{"Id":"guest","Name":"Guest","Configuration":{"DisplayMissingEpisodes":true},"Unknown":{"x":17}}"#.utf8)
                case ("POST", "/media/Users") where kind == .jellyfin:
                    XCTAssertEqual(request.url?.query, "userId=guest")
                    XCTAssertEqual(try Self.body(request)["Name"] as? String, "New Name")
                    throw MediaServerError.http(405)
                case ("POST", "/media/Users/guest"):
                    let body = try Self.body(request)
                    XCTAssertNil(request.url?.query)
                    XCTAssertEqual(body["Name"] as? String, "New Name")
                    XCTAssertEqual(body["Id"] as? String, "guest")
                    XCTAssertEqual(body["Configuration"] as? [String: Bool], ["DisplayMissingEpisodes": true])
                    XCTAssertEqual(body["Unknown"] as? [String: Int], ["x": 17])
                    return Data()
                default:
                    return try Self.reject(request)
                }
            }
            try await client.renameUser(id: "guest", name: " New Name ")
        }
    }

    // Translates create, selected library/channel grants, and partial success opening the created profile.
    func testCreateAppliesSelectedGrantsAndReturnsProfileAfterAccessFails() async throws {
        let client = makeClient(.emby) { request in
            switch (request.httpMethod, request.url?.path) {
            case ("POST", "/media/Users/New"):
                XCTAssertEqual(try Self.body(request) as? [String: String], ["Name": "New Guest"])
                return Data(#"{"Id":"new","Name":"New Guest","Policy":{"IsDisabled":false}}"#.utf8)
            case ("POST", "/media/Users/new/Password"):
                let body = try Self.body(request)
                XCTAssertEqual(body["NewPw"] as? String, "initial-password")
                XCTAssertEqual(body["ResetPassword"] as? Bool, false)
                return Data()
            case ("GET", "/media/Users/new"):
                return Data(#"{"Id":"new","Name":"New Guest","Policy":{"IsDisabled":false,"FutureAccess":3}}"#.utf8)
            case ("POST", "/media/Users/new/Policy"):
                let policy = try Self.body(request)
                XCTAssertEqual(policy["IsDisabled"] as? Bool, false)
                XCTAssertEqual(policy["FutureAccess"] as? Int, 3)
                XCTAssertEqual(policy["EnableAllFolders"] as? Bool, false)
                XCTAssertEqual(policy["EnabledFolders"] as? [String], ["library-1"])
                XCTAssertEqual(policy["EnableAllChannels"] as? Bool, false)
                XCTAssertEqual(policy["EnabledChannels"] as? [String], ["channel-1"])
                throw MediaServerError.http(503)
            default:
                return try Self.reject(request)
            }
        }
        let access = AdministrationUserAccess(allFolders: false, folders: ["library-1"], allChannels: false, channels: ["channel-1"])
        let created = try await client.createUser(name: " New Guest ", password: "initial-password", access: access)
        XCTAssertEqual(created.user.id, "new")
        XCTAssertNotNil(created.warning)
    }

    // Translates admin self-password, guest empty-password set, and explicit reset.
    func testPasswordActionsPreserveCurrentPasswordAndDistinguishEmptyFromReset() async throws {
        let calls = Invocations()
        let client = makeClient(.jellyfin) { request in
            if request.httpMethod == "GET", request.url?.path == "/media/Users/guest" {
                return Data(#"{"Id":"guest","Name":"Guest","Policy":{"IsAdministrator":false}}"#.utf8)
            }
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/media/Users/Password")
            let values = try Self.body(request)
            let record = PasswordCall(
                path: request.url?.query ?? "", current: values["CurrentPw"] as? String,
                password: values["NewPw"] as? String, reset: values["ResetPassword"] as? Bool
            )
            await calls.record(record)
            return Data()
        }
        try await client.changeUserPassword(id: "current", change: .set(new: "a new password", current: "current password"))
        try await client.changeUserPassword(id: "guest", change: .set(new: "", current: nil))
        try await client.changeUserPassword(id: "guest", change: .reset)
        let recordedCalls = await calls.calls
        XCTAssertEqual(recordedCalls, [
            PasswordCall(path: "userId=current", current: "current password", password: "a new password", reset: false),
            PasswordCall(path: "userId=guest", current: nil, password: "", reset: false),
            PasswordCall(path: "userId=guest", current: nil, password: nil, reset: true)
        ])
    }

    func testSelfDeletionAndEmptyAdministratorPasswordDoNotSendMutation() async throws {
        let client = makeClient(.jellyfin) { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/media/Users/different-admin")
            return Data(#"{"Id":"different-admin","Name":"Second Admin","Policy":{"IsAdministrator":true}}"#.utf8)
        }
        do {
            try await client.deleteUser(id: "current")
            XCTFail("The application allowed deleting the signed-in administrator")
        } catch AdministrationUsersError.currentUserDeletion {}
        do {
            try await client.changeUserPassword(id: "different-admin", change: .set(new: "", current: nil))
            XCTFail("The application set a blank password for an administrator")
        } catch AdministrationUsersError.emptyAdministratorPassword {}
    }

    private func makeClient(
        _ kind: ServerKind, send: @escaping @Sendable (URLRequest) async throws -> Data
    ) -> ServerAdministrationClient {
        let session = ServerSession(
            baseURL: URL(string: "https://example.test/media")!, serverName: kind.name, kind: kind,
            userID: "current", userName: "Chris", token: "test-admin", deviceID: "device"
        )
        return ServerAdministrationClient(session: session) { request in
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("test-admin") == true)
            if request.url?.path == "/media/Users/Me" || request.url?.path == "/media/Users/current" {
                XCTAssertEqual(request.httpMethod, "GET")
                return Data(#"{"Id":"current","Name":"Chris","Policy":{"IsAdministrator":true}}"#.utf8)
            }
            return try await send(request)
        }
    }

    private static func reject(_ request: URLRequest) throws -> Data {
        XCTFail("Unexpected \(request.httpMethod ?? "") to \(request.url?.path ?? "")")
        throw MediaServerError.http(404)
    }

    private static func body(_ request: URLRequest) throws -> [String: Any] {
        let data = try XCTUnwrap(request.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private struct PasswordCall: Equatable, Sendable {
        let path: String
        let current: String?
        let password: String?
        let reset: Bool?
    }

    private actor Invocations {
        private(set) var calls: [PasswordCall] = []
        func record(_ call: PasswordCall) { calls.append(call) }
    }
}
