import Foundation
import XCTest
@testable import MoonfinNative

final class MoonbaseWatchPartyTests: XCTestCase {
    // test/watch_party/moonbase_watch_party_test.dart
    func testInviteCodeAcceptsAnInvitationOrTheGroupedRoomCode() throws {
        for input in [
            "k7q 29m", " K7Q-29M ", "https://jf.example/Moonfin/Party/K7Q29M",
            "moonfin://party?server=abc&code=k7q29m&address=https%3A%2F%2Fjf",
        ] {
            XCTAssertEqual(try MoonbaseWatchPartyClient.code(from: input), "K7Q29M")
        }
        XCTAssertEqual(MoonbaseWatchPartyClient.displayCode("K7Q29M"), "K7Q 29M")
        XCTAssertThrowsError(try MoonbaseWatchPartyClient.code(from: "https://external.example/not-a-code"))
    }

    func testRoomsCarryUserCredentialsAndSortNewestFirstWithoutExposingRoomCodes() async throws {
        let fixture = PartyFixture()
        let client = makeClient(fixture)
        let config = try await client.configuration()
        XCTAssertEqual(config?.enabled, true)
        let rooms = try await client.rooms()
        XCTAssertEqual(rooms.map(\.id), ["new", "old"])
        XCTAssertTrue(try XCTUnwrap(rooms.first?.hasPIN))
        XCTAssertEqual(rooms.first?.title, "The Lighthouse")
        let requests = await fixture.requests
        XCTAssertEqual(requests.map { $0.url?.path }, [
            "/media/Moonfin/WatchParty/Config", "/media/Moonfin/WatchParty/Rooms",
        ])
        XCTAssertTrue(requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization")?.contains("user-token") == true })
        XCTAssertTrue(requests.allSatisfy { $0.value(forHTTPHeaderField: "X-Moonfin-Room-Token") == nil })
    }

    func testJoinByIDAndCodeKeepWrongPINReasonAndSendTokensOnlyOnMemberCalls() async throws {
        let fixture = PartyFixture()
        let client = makeClient(fixture)
        do {
            _ = try await client.join(.room("new"), pin: "9999")
            XCTFail("A wrong PIN was accepted")
        } catch let error as MoonbaseWatchPartyError {
            XCTAssertEqual(error.code, "wrong_pin")
            XCTAssertTrue(error.needsPIN)
        }

        let access = try await client.join(.code("k7q-29m"), pin: "1234")
        XCTAssertEqual(access.room.id, "new")
        XCTAssertFalse(access.room.isHost)
        XCTAssertEqual(access.room.members.map(\.name), ["Maya", "Sam"])
        XCTAssertEqual(client.inviteURL(for: access.room)?.absoluteString, "https://watch.example/Moonfin/Party/K7Q29M")
        try await client.leave(access)

        let requests = await fixture.requests
        let idBody = try body(XCTUnwrap(requests.first))
        let codeBody = try body(requests[1])
        XCTAssertEqual(idBody, ["room_id": "new", "pin": "9999"])
        XCTAssertEqual(codeBody, ["code": "K7Q29M", "pin": "1234"])
        XCTAssertNil(requests[1].value(forHTTPHeaderField: "X-Moonfin-Room-Token"))
        XCTAssertEqual(requests[2].url?.path, "/media/Moonfin/WatchParty/Rooms/new/Leave")
        XCTAssertEqual(requests[2].value(forHTTPHeaderField: "X-Moonfin-Room-Token"), "room-token")
        XCTAssertTrue(requests[2].value(forHTTPHeaderField: "Authorization")?.contains("user-token") == true)
    }

    func testHostCanCreateAndCloseWithAnOptionalPINAndServerRelativeInvite() async throws {
        let fixture = PartyFixture()
        let client = makeClient(fixture)
        let access = try await client.create(id: "new", pin: nil)
        XCTAssertTrue(access.room.isHost)
        XCTAssertEqual(client.inviteURL(for: access.room)?.absoluteString, "https://jf.example/media/Moonfin/Party/K7Q29M")
        try await client.close(access)
        let requests = await fixture.requests
        XCTAssertEqual(try body(requests[0]), ["room_id": "new"])
        XCTAssertEqual(requests[1].url?.lastPathComponent, "Close")
        XCTAssertEqual(requests[1].value(forHTTPHeaderField: "X-Moonfin-Room-Token"), "room-token")
    }

    func testLongPollStartsImmediatelyContinuesFromTheCursorAndIgnoresStaleSnapshots() async throws {
        let fixture = PartyFixture()
        let client = makeClient(fixture)
        let access = try await client.join(.room("new"), pin: "1234")
        var state = MoonbaseWatchPartyRoomState(access: access)
        let first = try await client.events(access, cursor: state.cursor, wait: 0)
        state.apply(first)
        XCTAssertEqual(state.cursor, 2)
        XCTAssertEqual(state.room.generation, 3)
        XCTAssertEqual(state.room.members.map(\.name), ["Maya", "Sam", "Jordan"])

        let deferred = try await client.events(access, cursor: state.cursor)
        state.apply(deferred)
        XCTAssertEqual(state.cursor, 4)
        XCTAssertEqual(state.room.generation, 3)
        XCTAssertEqual(state.termination, .removed)
        let requests = await fixture.requests
        let eventRequests = requests.filter { $0.url?.lastPathComponent == "Events" }
        XCTAssertEqual(eventRequests.map { $0.url?.query }, ["cursor=0&wait=0", "cursor=2&wait=25"])
        XCTAssertTrue(eventRequests.allSatisfy { $0.value(forHTTPHeaderField: "X-Moonfin-Room-Token") == "room-token" })
    }

    func testPlexCompanionUsesServerCredentialAndExcludesTheCloudAccountCredential() async throws {
        let endpoint = try PlexMoonbaseEndpoint("https://bridge.example/watch")
        func account(_ token: String) -> MediaServer {
            MediaServer(session: ServerSession(baseURL: URL(string: "https://plex.example")!, serverName: "Plex Fixture",
                      kind: .plex, userID: "sam", userName: "Sam", token: token, deviceID: "fixture",
                      plexHome: .init(cloudToken: "cloud-token", serverIdentifier: "pms")))
        }
        let client = MoonbaseWatchPartyClient(server: account("pms-token"), companion: endpoint) { request in
            XCTAssertEqual(request.url?.absoluteString, "https://bridge.example/watch/Moonfin/WatchParty/Config")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "pms-token")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            let response = try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: 200,
                                                       httpVersion: nil, headerFields: nil))
            return (Data(#"{"enabled":true}"#.utf8), response)
        }
        let enabled = try await client.configuration()
        XCTAssertEqual(enabled?.enabled, true)

        let cloud = MoonbaseWatchPartyClient(server: account("cloud-token"), companion: endpoint) { _ in
            XCTFail("The companion was contacted with a cloud account credential")
            throw URLError(.badServerResponse)
        }
        let unavailable = try await cloud.configuration()
        XCTAssertNil(unavailable)
    }

    private func makeClient(_ fixture: PartyFixture) -> MoonbaseWatchPartyClient {
        let session = ServerSession(baseURL: URL(string: "https://jf.example/media")!, serverName: "Fixture",
                                    kind: .jellyfin, userID: "sam", userName: "Sam", token: "user-token", deviceID: "test")
        return MoonbaseWatchPartyClient(server: MediaServer(session: session)) { try await fixture.send($0) }
    }

    private func body(_ request: URLRequest) throws -> [String: String] {
        let data = try XCTUnwrap(request.httpBody)
        return try JSONDecoder().decode([String: String].self, from: data)
    }
}

private actor PartyFixture {
    private(set) var requests: [URLRequest] = []

    func send(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let url = try XCTUnwrap(request.url)
        let payload = request.httpBody.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        func answer(_ status: Int, _ json: [String: Any]) throws -> (Data, HTTPURLResponse) {
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
            return (try JSONSerialization.data(withJSONObject: json), response)
        }
        switch (request.httpMethod, url.path) {
        case ("GET", "/media/Moonfin/WatchParty/Config"):
            return try answer(200, ["enabled": true])
        case ("GET", "/media/Moonfin/WatchParty/Rooms"):
            return try answer(200, ["rooms": [
                ["room_id": "old", "host_name": "Leo", "member_count": 1, "created_at": "2026-11-09T20:00:00Z"],
                ["room_id": "new", "host_name": "Maya", "member_count": 3, "created_at": "2026-11-09T21:00:00.000Z",
                 "has_pin": true, "phase": "playing", "content_title": "The Lighthouse"],
            ]])
        case ("POST", "/media/Moonfin/WatchParty/Join"):
            if payload["pin"] != "1234" { return try answer(403, ["code": "wrong_pin", "message": "Wrong PIN"]) }
            var room = room(generation: 1)
            room["invite_url"] = "https://watch.example/Moonfin/Party/K7Q29M"
            return try answer(200, ["token": "room-token", "room": room])
        case ("POST", "/media/Moonfin/WatchParty/Rooms"):
            var room = room(generation: 1)
            room["self_role"] = "host"
            return try answer(200, ["token": "room-token", "room": room])
        case ("POST", "/media/Moonfin/WatchParty/Rooms/new/Leave"),
             ("POST", "/media/Moonfin/WatchParty/Rooms/new/Close"):
            return try answer(204, [:])
        case ("GET", "/media/Moonfin/WatchParty/Rooms/new/Events"):
            if url.query == "cursor=0&wait=0" {
                return try answer(200, ["cursor": 2, "messages": [["type": "snapshot", "room": room(generation: 3)]]])
            }
            return try answer(200, ["cursor": 4, "messages": [
                ["type": "snapshot", "room": room(generation: 2)],
                ["type": "removed", "reason": "removed"],
            ]])
        default:
            XCTFail("Unexpected Watch Party request: \(request)")
            return try answer(404, [:])
        }
    }

    private func room(generation: Int) -> [String: Any] {
        var members: [[String: Any]] = [
            ["profile_id": "m-maya", "display_name": "Maya", "is_host": true, "connected": true],
            ["profile_id": "m-sam", "display_name": "Sam", "is_self": true, "connected": true],
        ]
        if generation == 3 { members.append(["profile_id": "m-jordan", "display_name": "Jordan", "connected": true]) }
        return [
            "room_id": "new", "self_role": "guest", "phase": "lobby", "generation": generation,
            "code": "K7Q29M", "invite_path": "/Moonfin/Party/K7Q29M", "members": members,
        ]
    }
}
