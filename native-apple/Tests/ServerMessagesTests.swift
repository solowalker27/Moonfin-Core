import XCTest
@testable import MoonfinNative

final class ServerMessagesTests: XCTestCase {
    func testAuthenticatedMessagesUseTheServerPrefixAndKeepArrangement() async throws {
        let session = ServerSession(baseURL: URL(string: "https://library.test/emby")!, serverName: "Home", kind: .emby,
                                    userID: "viewer", userName: "Viewer", token: "session-token", deviceID: "device")
        let data = Data(#"""
        {"Items":[{"Id":"three","Title":"Maintenance","Body":"Tonight","Color":"YELLOW","Delivery":"Popup"},
                  {"id":4,"title":"Malformed"}, {"id":"one","title":"Welcome","body":"Hello"},
                  {"id":"three","title":"Duplicate"},{"id":"empty","body":" "}]}
        """#.utf8)
        let client = ServerMessagesClient(server: MediaServer(session: session)) { request in
            XCTAssertEqual(request.url?.absoluteString, "https://library.test/emby/Moonfin/Messages")
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("session-token") == true)
            let url = try XCTUnwrap(request.url)
            return (data, try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
        }
        let result = try await client.fetch()
        let messages = try XCTUnwrap(result)
        XCTAssertEqual(messages.map(\.id), ["three", "one"])
        XCTAssertEqual(messages.first?.delivery, .popup)
        XCTAssertEqual(messages.first?.color, .yellow)
        XCTAssertEqual(messages.last?.delivery, .inbox)
    }

    func testOnlyHTTPLinksWithoutCredentialsCanOpen() {
        let rejected = ["javascript:alert(1)", "file:///tmp/book", "moonfin://admin", "//another.test/path",
                        "https://user:pass@host.test/x", "https:///bad"]
        for value in rejected { XCTAssertNil(ServerMessage.webURL(value), value) }
        XCTAssertEqual(ServerMessage.webURL(" https://example.test/update ")?.host, "example.test")
    }

    @MainActor
    func testReadStateSurvivesRestartAndPopupsOnlyMarkThePresentedBatch() async throws {
        let domain = "org.moonfin.test.messages.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        var response = try Self.messages("one", "popup")
        let inbox = ServerMessageInbox(scope: "server/profile", defaults: defaults) { response }
        await inbox.refresh()
        XCTAssertEqual(inbox.unreadCount, 2)
        XCTAssertEqual(inbox.pendingPopups.map(\.id), ["popup"])
        inbox.markRead(["popup"])
        XCTAssertEqual(inbox.unreadCount, 1)
        let restarted = ServerMessageInbox(scope: "server/profile", defaults: defaults) { response }
        XCTAssertEqual(restarted.unreadCount, 1)
        XCTAssertTrue(restarted.pendingPopups.isEmpty)
        let other = ServerMessageInbox(scope: "server/other", defaults: defaults) { response }
        XCTAssertTrue(other.messages.isEmpty)
        response = try Self.messages("new")
        await restarted.refresh()
        XCTAssertEqual(restarted.unreadCount, 1)
        XCTAssertFalse(restarted.isRead("popup"))
    }

    @MainActor
    func testFailedRefreshKeepsCacheAndExplicitDenialClearsIt() async throws {
        let domain = "org.moonfin.test.messages.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        var failure: Error?
        let messages = try Self.messages("one")
        let inbox = ServerMessageInbox(scope: "account", defaults: defaults) {
            if let failure { throw failure }
            return messages
        }
        await inbox.refresh()
        failure = URLError(.notConnectedToInternet)
        await inbox.refresh()
        XCTAssertEqual(inbox.messages.map(\.id), ["one"])
        failure = ServerMessagesError.denied
        await inbox.refresh()
        XCTAssertTrue(inbox.messages.isEmpty)
        let restarted = ServerMessageInbox(scope: "account", defaults: defaults) { [] }
        XCTAssertTrue(restarted.messages.isEmpty)
    }

    private static func messages(_ ids: String...) throws -> [ServerMessage] {
        try ServerMessagesClient.decode(try JSONSerialization.data(withJSONObject: ids.map {
            ["id": $0, "title": $0, "delivery": $0 == "popup" ? "popup" : "inbox"]
        }))
    }
}
