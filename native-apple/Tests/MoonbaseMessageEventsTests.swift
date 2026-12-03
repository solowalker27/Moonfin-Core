import Foundation
import XCTest
@testable import MoonfinNative

final class MoonbaseMessageEventsTests: XCTestCase {
    // Mirrors Moonbase plugin sync's settings-stream dispatch for the server inbox.
    func testOnlyMessageEventsTriggerARefresh() {
        XCTAssertTrue(MoonbaseMessageEvents.refreshesInbox(Data(#"data: {"type":"messagesChanged"}"#.utf8)))
        XCTAssertTrue(MoonbaseMessageEvents.refreshesInbox(Data(#"data: {"Type":"adminMessage"}"#.utf8)))
        XCTAssertFalse(MoonbaseMessageEvents.refreshesInbox(Data(#"data: {"type":"seerrNotification"}"#.utf8)))
        XCTAssertFalse(MoonbaseMessageEvents.refreshesInbox(Data(#": heartbeat"#.utf8)))
        XCTAssertFalse(MoonbaseMessageEvents.refreshesInbox(Data(#"data: incomplete"#.utf8)))
        XCTAssertFalse(MoonbaseMessageEvents.refreshesInbox(Data(repeating: 123, count: 8193)))
    }

    func testJellyfinStreamUsesTheProxyPrefixAndAuthenticatesThroughHeaders() throws {
        let session = ServerSession(baseURL: URL(string: "https://server.example/jellyfin")!, serverName: "Fixture",
                                    kind: .jellyfin, userID: "viewer", userName: "Viewer", token: "secret", deviceID: "phone")
        let request = try MoonbaseMessageEvents.request(for: MediaServer(session: session))
        XCTAssertEqual(request.url?.path, "/jellyfin/Moonfin/Settings/Stream")
        XCTAssertNil(request.url?.query)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/event-stream")
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("secret") == true)
    }
}
