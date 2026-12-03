import Foundation
import XCTest
@testable import MoonfinNative

final class RemoteControlTests: XCTestCase {
    func testSessionsAreRequestedForTheViewerAndOnlyControllableRemoteDevicesAreShown() async throws {
        let client = RemoteControlClient(server: server()) { request in
            XCTAssertEqual(request.url?.path, "/moon/Sessions")
            XCTAssertEqual(request.url?.query, "controllableByUserId=viewer")
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("fixture-secret") == true)
            return Data("""
            [{"Id":"same","DeviceId":"local","SupportsRemoteControl":true},
             {"Id":"living","DeviceId":"tv","DeviceName":"Living Room","SupportsRemoteControl":true},
             {"Id":"living","DeviceId":"tv","DeviceName":"Duplicate","SupportsRemoteControl":true},
             {"Id":"idle","DeviceId":"inactive"},
             {"Id":"navigation","DeviceId":"other","Capabilities":{"SupportedCommands":["MoveUp"]}},
             {"DeviceId":"missing"}]
            """.utf8)
        }
        let devices = try await client.devices()
        XCTAssertEqual(devices.map(\.sessionID), ["living", "navigation"])
        XCTAssertEqual(devices.first?.name, "Living Room")
        XCTAssertTrue(devices.last?.supports(.navigate(.up)) == true)
        XCTAssertFalse(devices.last?.supports(.pause) == true)
    }

    func testSeeksAndVolumeUseTheAdvertisedServerContract() throws {
        let device = try decode("""
        {"Id":"a b","DeviceId":"tv","SupportsRemoteControl":true,
         "SupportedCommands":["SetVolume"],
         "NowPlayingItem":{"Id":"movie","Name":"Movie","RunTimeTicks":90000000},
         "PlayState":{"CanSeek":true,"PositionTicks":20000000}}
        """)
        let client = RemoteControlClient(server: server(kind: .emby))
        let list = try client.sessionsRequest()
        XCTAssertEqual(list.url?.query, "ControllableByUserId=viewer")
        let seek = try client.commandRequest(.seek(100_000_000), to: device)
        XCTAssertEqual(seek.httpMethod, "POST")
        XCTAssertEqual(seek.url?.path, "/moon/Sessions/a b/Playing/Seek")
        XCTAssertEqual(seek.url?.query, "seekPositionTicks=90000000")
        let volume = try client.commandRequest(.volume(62), to: device)
        XCTAssertEqual(volume.url?.path, "/moon/Sessions/a b/Command")
        let body = try JSONSerialization.jsonObject(with: XCTUnwrap(volume.httpBody)) as? [String: Any]
        XCTAssertEqual(body?["Name"] as? String, "SetVolume")
        XCTAssertEqual(body?["Arguments"] as? [String: String], ["Volume": "62"])
    }

    func testCommandsRequireSupportAndRejectTheLocalDeviceAndUnsafeIDs() throws {
        let client = RemoteControlClient(server: server())
        let nav = try decode(#"{"Id":"session","DeviceId":"tv","SupportedCommands":["MoveUp"]}"#)
        XCTAssertThrowsError(try client.commandRequest(.navigate(.down), to: nav))
        XCTAssertThrowsError(try client.commandRequest(.volume(30), to: nav))
        let local = try decode(#"{"Id":"session","DeviceId":"local","SupportsRemoteControl":true}"#)
        XCTAssertThrowsError(try client.commandRequest(.pause, to: local))
        let invalid = try decode(#"{"Id":"..","DeviceId":"tv","SupportsRemoteControl":true}"#)
        XCTAssertThrowsError(try client.commandRequest(.stop, to: invalid))
    }

    private func server(kind: ServerKind = .jellyfin) -> MediaServer {
        MediaServer(session: ServerSession(baseURL: URL(string: "https://server.example/moon")!, serverName: "Server",
            kind: kind, userID: "viewer", userName: "Viewer", token: "fixture-secret", deviceID: "local"))
    }

    private func decode(_ json: String) throws -> RemoteDevice {
        try JSONDecoder().decode(RemoteDevice.self, from: Data(json.utf8))
    }
}
