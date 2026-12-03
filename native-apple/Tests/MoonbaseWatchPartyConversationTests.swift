import Foundation
import XCTest
@testable import MoonfinNative

final class MoonbaseWatchPartyConversationTests: XCTestCase {
    // test/watch_party/moonbase_watch_party_test.dart:
    // "a room brings chat, reactions and toasts naming who".
    func testHistoryLiveChatAndReactionsShareTheRoomCursorAndSuppressReplays() async throws {
        let fixture = PartyConversationFixture(chatEnabled: true, reactionsEnabled: true)
        let access = try await client(fixture).create()
        var state = MoonbaseWatchPartyRoomState(access: access)
        state.apply(try events(#"""
        {"cursor":1,"messages":[{"type":"chat_history","messages":[
          {"id":"c1","member_id":"host","display_name":"Maya","text":"everyone got snacks?","sent_at":"2026-11-09T21:05:00.000Z"}
        ]}]}
        """#))
        XCTAssertEqual(state.conversation.entries.map(\.text), ["everyone got snacks?"])

        let live = try events(#"""
        {"cursor":5,"messages":[
          {"type":"notice","kind":"joined","member_id":"guest","display_name":"Jordan"},
          {"type":"chat","message":{"id":"c2","member_id":"guest","display_name":"Jordan","text":"made it","sent_at":"2026-11-09T21:06:00.000Z"}},
          {"type":"reaction","member_id":"guest","display_name":"Jordan","reaction":"haha"},
          {"type":"reaction","member_id":"guest","display_name":"Jordan","reaction":"unsupported"},
          {"type":"chat","message":{"id":"c2","member_id":"guest","display_name":"Jordan","text":"made it","sent_at":"2026-11-09T21:06:00.000Z"}}
        ]}
        """#)
        state.apply(live)
        XCTAssertEqual(state.conversation.entries.filter { $0.notice == nil }.map(\.text), ["everyone got snacks?", "made it"])
        XCTAssertEqual(state.conversation.entries.first { $0.notice == .joined }?.displayName, "Jordan")
        let reaction = try XCTUnwrap(state.conversation.latestReaction)
        XCTAssertEqual(reaction.kind, .haha)
        XCTAssertEqual(reaction.displayName, "Jordan")
        state.apply(live)
        XCTAssertEqual(state.conversation.latestReaction?.id, reaction.id)
        XCTAssertEqual(state.conversation.entries.count, 3)

        state.apply(try events(#"""
        {"cursor":6,"messages":[{"type":"chat_history","messages":[
          {"id":"c4","member_id":"host","display_name":"Maya","text":"new history","sent_at":"2026-11-09T21:07:00Z"}
        ]}]}
        """#))
        XCTAssertEqual(state.conversation.entries.filter { $0.notice == nil }.map(\.text), ["new history"])
        XCTAssertEqual(state.conversation.entries.filter { $0.notice == .joined }.count, 1)
    }

    @MainActor
    func testMessagesUseTheAuthorizedMembershipAndPreserveEmojiAtTheServerBoundary() async throws {
        let fixture = PartyConversationFixture(chatEnabled: true, reactionsEnabled: true)
        let coordinator = MoonbaseWatchPartyCoordinator(client: client(fixture))
        let noRoom = await coordinator.sendChat("can’t send")
        XCTAssertFalse(noRoom)
        await coordinator.checkAvailability()
        try await coordinator.create()
        let empty = await coordinator.sendChat(" \u{0007}\n ")
        XCTAssertFalse(empty)
        let first = await coordinator.sendChat("  hi\u{0007} there\n ")
        let limited = await coordinator.sendChat(String(repeating: "a", count: 499) + "😀")
        let validEmoji = await coordinator.sendChat("👨‍👩‍👧‍👦")
        let popcorn = await coordinator.sendReaction(.popcorn)
        XCTAssertTrue(first && limited && validEmoji && popcorn)

        let posts = await fixture.messagePosts
        XCTAssertEqual(posts.count, 4)
        for request in posts {
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Moonfin-Room-Token"), "room-user-token")
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("membership-account-token") == true)
        }
        let messages = try posts.compactMap { request in
            let body = try XCTUnwrap(request.httpBody)
            return try (JSONSerialization.jsonObject(with: body) as? [String: [[String: String]]])?["messages"]?.first
        }
        XCTAssertEqual(messages, [
            ["type": "chat", "text": "hi there"],
            ["type": "chat", "text": String(repeating: "a", count: 499)],
            ["type": "chat", "text": "👨‍👩‍👧‍👦"],
            ["type": "reaction", "reaction": "popcorn"],
        ])
    }

    @MainActor
    func testRoomCapabilitiesIndependentlyGateChatAndReactions() async throws {
        let fixture = PartyConversationFixture(chatEnabled: false, reactionsEnabled: true)
        let coordinator = MoonbaseWatchPartyCoordinator(client: client(fixture))
        await coordinator.checkAvailability()
        try await coordinator.create()
        let chat = await coordinator.sendChat("disabled")
        let reaction = await coordinator.sendReaction(.love)
        XCTAssertFalse(chat)
        XCTAssertTrue(reaction)
        let expectedPosts = await fixture.messagePosts.count
        XCTAssertEqual(expectedPosts, 1)

        await coordinator.leave()
        let stale = await coordinator.sendReaction(.fire)
        XCTAssertFalse(stale)
        XCTAssertTrue(coordinator.conversation.entries.isEmpty)
        XCTAssertNil(coordinator.conversation.latestReaction)
        let finalPosts = await fixture.messagePosts.count
        XCTAssertEqual(finalPosts, 1)
    }

    private func client(_ fixture: PartyConversationFixture) -> MoonbaseWatchPartyClient {
        let session = ServerSession(baseURL: URL(string: "https://server.example/media")!,
                                    serverName: "Fixture", kind: .jellyfin, userID: "host",
                                    userName: "Host", token: "membership-account-token", deviceID: "app-test")
        return MoonbaseWatchPartyClient(server: MediaServer(session: session)) { try await fixture.send($0) }
    }

    private func events(_ json: String) throws -> MoonbaseWatchPartyEvents {
        try JSONDecoder().decode(MoonbaseWatchPartyEvents.self, from: Data(json.utf8))
    }
}

private actor PartyConversationFixture {
    let chatEnabled: Bool
    let reactionsEnabled: Bool
    private(set) var messagePosts: [URLRequest] = []

    init(chatEnabled: Bool, reactionsEnabled: Bool) {
        self.chatEnabled = chatEnabled
        self.reactionsEnabled = reactionsEnabled
    }

    func send(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        let url = try XCTUnwrap(request.url)
        let payload: [String: Any]
        switch url.lastPathComponent {
        case "Config":
            payload = ["enabled": true]
        case "Rooms" where request.httpMethod == "POST":
            payload = ["token": "room-user-token", "room": [
                "room_id": "fixture", "self_role": "host", "self_member_id": "host", "phase": "lobby",
                "members": [], "chat_enabled": chatEnabled, "reactions_enabled": reactionsEnabled,
            ]]
        case "Rooms":
            payload = ["rooms": []]
        case "Messages":
            messagePosts.append(request)
            payload = ["messages": []]
        case "Leave":
            payload = [:]
        default:
            throw URLError(.badServerResponse)
        }
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        return (try JSONSerialization.data(withJSONObject: payload), response)
    }
}
