import Foundation
import XCTest
@testable import MoonfinNative

final class MoonbaseWatchPartyTransportTests: XCTestCase {
    // test/watch_party/moonbase_watch_party_test.dart: only send genuine PlaybackInfo session ids.
    func testAttachReadyAndTransportMessagesUseTheAuthorizedRoomAndExactSession() async throws {
        let fixture = PlaybackRoomFixture()
        let session = ServerSession(baseURL: URL(string: "https://jf.example/media")!, serverName: "Fixture", kind: .jellyfin,
                                    userID: "sam", userName: "Sam", token: "account-token", deviceID: "test")
        let client = MoonbaseWatchPartyClient(server: MediaServer(session: session)) { try await fixture.send($0) }
        let access = try await client.join(.room("fixture"))
        let replies = try await client.post([
            .attach(sessionID: "provider-play-session"),
            .report(sessionID: "provider-play-session", commandID: "wait", position: 15, paused: true, ready: true, status: "ready"),
            .transport(.play, position: 15, paused: true),
        ], access: access)
        XCTAssertEqual(replies.first?.command?.id, "go")
        let calls = await fixture.requests
        XCTAssertEqual(calls.last?.url?.path, "/media/Moonfin/WatchParty/Rooms/fixture/Messages")
        XCTAssertEqual(calls.last?.value(forHTTPHeaderField: "X-Moonfin-Room-Token"), "room-token")
        XCTAssertTrue(calls.last?.value(forHTTPHeaderField: "Authorization")?.contains("account-token") == true)
        let data = try XCTUnwrap(calls.last?.httpBody)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let messages = try XCTUnwrap(object["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.map { $0["type"] as? String }, ["attach_session", "state_report", "transport_request"])
        XCTAssertEqual(messages[0]["session_id"] as? String, "provider-play-session")
        XCTAssertEqual(messages[1]["session_id"] as? String, "provider-play-session")
        XCTAssertEqual(messages[1]["command_id"] as? String, "wait")
        XCTAssertEqual(messages[1]["is_ready"] as? Bool, true)
        XCTAssertEqual(messages[2]["action"] as? String, "play")
    }

    func testForeignAndStaleCommandsAreIgnoredAndSchedulingUsesServerTime() throws {
        let raw = #"{"command_id":"go","session_id":"provider-session","selection_revision":3,"action":"play","position_seconds":15,"execute_at":"2026-12-03T18:00:05.000Z","playback_state":"playing"}"#
        let command = try JSONDecoder().decode(MoonbaseWatchPartyCommand.self, from: Data(raw.utf8))
        let now = try Date.ISO8601FormatStyle().parse("2026-12-03T18:00:02Z")
        XCTAssertTrue(command.applies(to: "provider-session", revision: 3))
        XCTAssertFalse(command.applies(to: "another-session", revision: 3))
        XCTAssertFalse(command.applies(to: "provider-session", revision: 4))
        XCTAssertEqual(command.localExecutionTime(offset: 1).timeIntervalSince(now), 2, accuracy: 0.001)
        XCTAssertEqual(command.targetPosition(at: now.addingTimeInterval(5), offset: 1), 18, accuracy: 0.001)
    }

    func testWaitingReadyReportRequiresRealSessionAcknowledgementAndPlayableState() throws {
        let raw = #"{"room_id":"fixture","phase":"playing","playback_state":"waiting","selection_revision":3,"attached_session_id":"resolved-1","self_can_control_transport":false,"members":[]}"#
        let room = try JSONDecoder().decode(MoonbaseWatchPartyRoom.self, from: Data(raw.utf8))
        XCTAssertFalse(room.canRequestTransport(sessionID: "resolved-1", ready: true))
        XCTAssertFalse(room.canReportReady(sessionID: "another", playerReady: true, aligned: true))
        XCTAssertFalse(room.canReportReady(sessionID: "resolved-1", playerReady: false, aligned: true))
        XCTAssertFalse(room.canReportReady(sessionID: "resolved-1", playerReady: true, aligned: false))
        XCTAssertTrue(room.canReportReady(sessionID: "resolved-1", playerReady: true, aligned: true))
    }
}

private actor PlaybackRoomFixture {
    private(set) var requests: [URLRequest] = []

    func send(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let url = try XCTUnwrap(request.url)
        let body: Data
        switch url.lastPathComponent {
        case "Join":
            body = Data(#"{"token":"room-token","room":{"room_id":"fixture","members":[]}}"#.utf8)
        case "Messages":
            body = Data(#"{"messages":[{"type":"transport_command","command":{"command_id":"go","selection_revision":3,"action":"play","position_seconds":15,"execute_at":"2026-12-03T18:00:05.000Z","playback_state":"playing"}}]}"#.utf8)
        default:
            throw URLError(.badServerResponse)
        }
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        return (body, response)
    }
}
