import Foundation
import XCTest
@testable import MoonfinNative

final class AdministrationDeviceTests: XCTestCase {
    // Translates getDevices device identity and search, including Emby's local user filtering.
    func testListsAndFiltersDevicesUsingProviderIdentity() async throws {
        let emby = makeClient(.emby) { request in
            XCTAssertEqual(request.url?.path, "/media/Devices")
            XCTAssertNil(request.url?.query)
            return Data(#"{"Items":[{"Id":11,"Name":"Mobile","ReportedDeviceId":"my-device","LastUserId":"u1"},{"Id":"12","Name":"Living Room","CustomName":"Den","AppName":"Moonfin","LastUserName":"Chris","LastUserId":"u1"},{"Id":"13","Name":"Theater","LastUserId":"u2"}]}"#.utf8)
        }
        let devices = try await emby.devices(userID: "u1")
        XCTAssertEqual(devices.map(\.id), ["11", "12"])
        XCTAssertEqual(devices.last?.displayName, "Den")
        XCTAssertEqual(devices.first?.reportedDeviceID, "my-device")
        XCTAssertTrue(try XCTUnwrap(devices.first).isCurrentDevice(id: "my-device"))
        XCTAssertEqual(AdministrationDevice.matching(devices, query: "  MOONFIN ", username: "Chris").map(\.id), ["12"])
        XCTAssertTrue(AdministrationDevice.matching(devices, query: "Den", username: "Different User").isEmpty)

        let jellyfin = makeClient(.jellyfin) { request in
            XCTAssertEqual(request.url?.path, "/media/Devices")
            XCTAssertEqual(try Self.query(request), ["userId": "Chris + ID"])
            return Data(#"{"Items":[{"Id":"my-device","Name":"This iPhone"}]}"#.utf8)
        }
        let jellyfinDevices = try await jellyfin.devices(userID: "Chris + ID")
        XCTAssertTrue(try XCTUnwrap(jellyfinDevices.first).isCurrentDevice(id: "my-device"))
    }

    // Translates rename, unchanged-name no-op, and preservation of null when resetting a custom name.
    func testRenameTrimsAndClearEncodesNullWhileUnchangedNameDoesNotSend() async throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let device = try decodeDevice(#"{"Id":"remote + id","Name":"Living room","CustomName":"Original Custom"}"#)
            let values = RequestedValues()
            let client = makeClient(kind) { request in
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.url?.path, "/media/Devices/Options")
                XCTAssertEqual(try Self.query(request), [kind == .emby ? "Id" : "id": "remote + id"])
                let body = try XCTUnwrap(request.httpBody)
                let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
                XCTAssertEqual(Set(json.keys), ["CustomName"])
                await values.append((json["CustomName"] as? String) ?? "<null>")
                return Data()
            }
            try await client.renameDevice(device, name: " Original Custom ")
            try await client.renameDevice(device, name: " Den ")
            try await client.renameDevice(device, name: "  ")
            let updates = await values.items
            XCTAssertEqual(updates, ["Den", "<null>"])
        }
    }

    // Translates the exact device targeted after a confirmed deletion and each provider's query casing.
    func testDeleteTargetsExactDevice() async throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let client = makeClient(kind) { request in
                XCTAssertEqual(request.httpMethod, "DELETE")
                XCTAssertEqual(request.url?.path, "/media/Devices")
                XCTAssertEqual(try Self.query(request), [kind == .emby ? "Id" : "id": "remote + id"])
                return Data()
            }
            try await client.deleteDevice(id: "remote + id")
        }
    }

    // Translates the Flutter bulk-delete regression and covers a stale confirmation list and partial retry.
    func testBulkDeleteSpareThisEmbyDeviceAndReportPartialSuccess() async throws {
        let requests = RequestedValues()
        let client = makeClient(.emby) { request in
            XCTAssertEqual(request.url?.path, "/media/Devices")
            if request.httpMethod == "GET" {
                return Data(#"{"Items":[{"Id":"1","Name":"Other TV","ReportedDeviceId":"external-device"},{"Id":"2","Name":"This app","ReportedDeviceId":"my-device"},{"Id":"3","Name":"Unavailable remote"},{"Id":"4","Name":"New post-confirmation device"}]}"#.utf8)
            }
            XCTAssertEqual(request.httpMethod, "DELETE")
            let id = try XCTUnwrap(Self.query(request)["Id"])
            await requests.append(id)
            if id == "3" { throw MediaServerError.http(503) }
            return Data()
        }
        let result = try await client.deleteOtherDevices(confirmedIDs: ["1", "2", "3", "expired"])
        XCTAssertEqual(result.deletedIDs, ["1"])
        XCTAssertEqual(result.failedIDs, ["3"])
        let deleted = await requests.items
        XCTAssertEqual(deleted, ["1", "3"])
    }

    func testDevicesRemainAdministratorOnly() async throws {
        let client = makeClient(.jellyfin, administrator: false) { _ in
            XCTFail("A device endpoint was reached without administrator access")
            throw MediaServerError.http(500)
        }
        do {
            _ = try await client.devices()
            XCTFail("Device list authorized a non-administrator")
        } catch MediaServerError.http(403) {}
        do {
            try await client.deleteDevice(id: "external-device")
            XCTFail("Device removal authorized a non-administrator")
        } catch MediaServerError.http(403) {}
    }

    private func decodeDevice(_ json: String) throws -> AdministrationDevice {
        try JSONDecoder().decode(AdministrationDevice.self, from: Data(json.utf8))
    }

    private func makeClient(
        _ kind: ServerKind, administrator: Bool = true,
        send: @escaping @Sendable (URLRequest) async throws -> Data
    ) -> ServerAdministrationClient {
        let session = ServerSession(
            baseURL: URL(string: "https://example.test/media")!, serverName: kind.name, kind: kind,
            userID: "current", userName: "Chris", token: "test-admin", deviceID: "my-device"
        )
        return ServerAdministrationClient(session: session) { request in
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("test-admin") == true)
            if request.url?.path == (kind == .emby ? "/media/Users/current" : "/media/Users/Me") {
                return Data("{\"Policy\":{\"IsAdministrator\":\(administrator)}}".utf8)
            }
            return try await send(request)
        }
    }

    private static func query(_ request: URLRequest) throws -> [String: String] {
        let url = try XCTUnwrap(request.url)
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        return Dictionary(uniqueKeysWithValues: items.compactMap { item in item.value.map { (item.name, $0) } })
    }

    private actor RequestedValues {
        private(set) var items: [String] = []
        func append(_ value: String) { items.append(value) }
    }
}
