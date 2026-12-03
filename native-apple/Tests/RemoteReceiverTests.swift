import Foundation
import XCTest
@testable import MoonfinNative

final class RemoteReceiverTests: XCTestCase {
    // Translates the Play, Playstate and DisplayMessage cases from Flutter's session repository.
    func testWhitelistedPlaybackMessagesDecodeWithoutRequiringOptionalAttributes() {
        XCTAssertEqual(event(#"{"MessageType":"Playstate","Data":{"Command":"Pause"}}"#), .transport(.pause))
        XCTAssertEqual(event(#"{"MessageType":"Playstate","Data":{"Command":"Unpause"}}"#), .transport(.resume))
        XCTAssertEqual(event(#"{"MessageType":"Playstate","Data":{"Command":"Seek","SeekPositionTicks":325000000}}"#),
                       .transport(.seek(325_000_000)))
        XCTAssertEqual(event(#"{"MessageType":"Playstate","Data":{"Command":"NextTrack"}}"#), .transport(.next))
        XCTAssertEqual(event(#"{"MessageType":"Playstate","Data":{"Command":"PreviousTrack"}}"#), .transport(.previous))
        XCTAssertEqual(event(#"{"MessageType":"Playstate","Data":{"Command":"Stop"}}"#), .transport(.stop))
        XCTAssertNil(event(#"{"MessageType":"Playstate","Data":{"Command":"Seek","SeekPositionTicks":-1}}"#))
        XCTAssertNil(event(#"{"MessageType":"Playstate","Data":{"Command":"Seek"}}"#))
    }

    func testPlayNowRetainsStartIndexTicksAndSelectedMediaVersion() {
        XCTAssertEqual(event(#"{"MessageType":"Play","Data":{"ItemIds":["one","two"],"StartIndex":1,"StartPositionTicks":120,"MediaSourceId":"version","PlayCommand":"PlayNow"}}"#),
                       .playNow(.init(items: ["one", "two"], startIndex: 1, positionTicks: 120, sourceID: "version")))
        XCTAssertNil(event(#"{"MessageType":"Play","Data":{"ItemIds":["one"],"PlayCommand":"PlayLast"}}"#))
        XCTAssertNil(event(#"{"MessageType":"Play","Data":{"ItemIds":[],"PlayCommand":"PlayNow"}}"#))
    }

    func testDisplaysHumanMessagesAndRejectsUnexpectedGeneralCommands() {
        XCTAssertEqual(event(#"{"MessageType":"GeneralCommand","Data":{"Name":"DisplayMessage","Arguments":{"Header":"Family","Text":"Dinner is ready"}}}"#),
                       .message(title: "Family", body: "Dinner is ready"))
        XCTAssertNil(event(#"{"MessageType":"GeneralCommand","Data":{"Name":"OpenURL","Arguments":{"Url":"https://example.com"}}}"#))
        XCTAssertNil(event(#"{"MessageType":"GeneralCommand","Data":{"Name":"DisplayMessage","Arguments":{"Text":"  "}}}"#))
    }

    func testSocketAndCapabilitiesStayOnTheAuthenticatedServer() throws {
        for (kind, path, tokenKey) in [(ServerKind.jellyfin, "socket", "ApiKey"), (.emby, "embywebsocket", "api_key")] {
            let session = ServerSession(baseURL: URL(string: "https://device.example/prefix")!, serverName: "Server",
                                        kind: kind, userID: "user", userName: "User", token: "fixture-token", deviceID: "tv")
            let client = RemoteReceiverClient(server: MediaServer(session: session))
            let request = try client.socketRequest()
            XCTAssertEqual(request.url?.scheme, "wss")
            XCTAssertEqual(request.url?.path, "/prefix/\(path)")
            let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertTrue(query?.contains(URLQueryItem(name: tokenKey, value: "fixture-token")) == true)
            let capabilities = try client.capabilityRequest(enabled: true)
            XCTAssertEqual(capabilities.url?.path, "/prefix/Sessions/Capabilities/Full")
            XCTAssertEqual(capabilities.httpMethod, "POST")
            let body = try JSONSerialization.jsonObject(with: XCTUnwrap(capabilities.httpBody)) as? [String: Any]
            XCTAssertEqual(body?["SupportsMediaControl"] as? Bool, true)
            XCTAssertEqual(body?["SupportedCommands"] as? [String], [
                "DisplayMessage", "GoHome", "GoToSearch", "SendString", "MoveUp", "MoveDown", "MoveLeft", "MoveRight",
                "Select", "Back", "SetVolume", "VolumeUp", "VolumeDown", "Mute", "Unmute", "ToggleMute",
            ])
        }
    }

    private func event(_ json: String) -> RemoteReceiverEvent? { RemoteReceiverEvent.decode(Data(json.utf8)) }
}
