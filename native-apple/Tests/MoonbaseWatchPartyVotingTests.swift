import Foundation
import XCTest
@testable import MoonfinNative

final class MoonbaseWatchPartyVotingTests: XCTestCase {
    // lib/watch_party/moonbase_watch_party_api.dart and SiloRoomSuggestion.compare.
    func testVotingAndSuggestionsUseRoomTokenAndTypedMemberActions() async throws {
        let fixture = VotingFixture()
        let session = ServerSession(baseURL: URL(string: "https://jf.example/media")!, serverName: "Fixture",
                                    kind: .jellyfin, userID: "sam", userName: "Sam", token: "user-token", deviceID: "test")
        let client = MoonbaseWatchPartyClient(server: MediaServer(session: session)) { try await fixture.send($0) }
        let access = try await client.join(.room("room"))
        let votingRoom = try await client.setVoting(true, access: access)
        XCTAssertTrue(votingRoom.isVoting)

        let listed = try await client.suggestions(access)
        XCTAssertEqual(listed.map(\.id), ["popular", "earlier", "later"])
        XCTAssertTrue(try XCTUnwrap(listed.first?.votedByMe))
        try await client.suggest("library-movie", access: access)
        try await client.vote(for: "popular", voted: false, access: access)
        try await client.removeSuggestion("later", access: access)
        let requests = await fixture.requests
        XCTAssertEqual(requests.dropFirst().map { $0.url?.path }, [
            "/media/Moonfin/WatchParty/Rooms/room/Voting",
            "/media/Moonfin/WatchParty/Rooms/room/Suggestions",
            "/media/Moonfin/WatchParty/Rooms/room/Suggestions",
            "/media/Moonfin/WatchParty/Rooms/room/Suggestions/popular/Vote",
            "/media/Moonfin/WatchParty/Rooms/room/Suggestions/later",
        ])
        XCTAssertEqual(requests.last?.httpMethod, "DELETE")
        XCTAssertTrue(requests.dropFirst().allSatisfy { $0.value(forHTTPHeaderField: "X-Moonfin-Room-Token") == "room-token" })
        XCTAssertEqual(try body(requests[1])["voting"] as? Bool, true)
        XCTAssertEqual(try body(requests[3])["content_id"] as? String, "library-movie")
        XCTAssertEqual(try body(requests[4])["voted"] as? Bool, false)
    }

    // SiloWatchPartyManager._onSuggestions preserves the member's own vote.
    func testPublicTallyBroadcastPreservesPrivateVotesAndReordersAuthors() throws {
        let data = Data(#"{"cursor":2,"messages":[{"type":"suggestions_update","suggestions":[{"id":"a","content_id":"film-a","title":"A","vote_count":5,"voted_by_me":false},{"id":"b","content_id":"film-b","title":"B","vote_count":7,"voted_by_me":false}]}]}"#.utf8)
        let events = try JSONDecoder().decode(MoonbaseWatchPartyEvents.self, from: data)
        let broadcast = try XCTUnwrap(events.messages.first?.suggestions)
        let original = Data(#"[{"id":"a","content_id":"film-a","title":"A","vote_count":1,"voted_by_me":true}]"#.utf8)
        var state = MoonbaseWatchPartySuggestionState()
        state.replaceForViewer(try JSONDecoder().decode([MoonbaseWatchPartySuggestion].self, from: original))
        state.mergeBroadcast(broadcast)

        XCTAssertEqual(state.items.map(\.id), ["b", "a"])
        XCTAssertEqual(state.items.map(\.votedByMe), [false, true])
        XCTAssertEqual(state.items.map(\.voteCount), [7, 5])
    }

    func testOverlappingPrivateReadKeepsTheAlreadyDeliveredNewerPublicTally() throws {
        let publicTally = Data(#"[{"id":"a","content_id":"film-a","title":"A","vote_count":4,"voted_by_me":false}]"#.utf8)
        let olderPrivate = Data(#"[{"id":"a","content_id":"film-a","title":"A","vote_count":2,"voted_by_me":true}]"#.utf8)
        var state = MoonbaseWatchPartySuggestionState()
        state.mergeBroadcast(try JSONDecoder().decode([MoonbaseWatchPartySuggestion].self, from: publicTally))
        state.mergeViewerVotes(try JSONDecoder().decode([MoonbaseWatchPartySuggestion].self, from: olderPrivate))
        XCTAssertEqual(state.items.map(\.voteCount), [4])
        XCTAssertEqual(state.items.map(\.votedByMe), [true])
    }

    private func body(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
    }
}

private actor VotingFixture {
    private(set) var requests: [URLRequest] = []

    func send(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let url = try XCTUnwrap(request.url)
        let body: Data = switch (request.httpMethod, url.lastPathComponent) {
        case ("POST", "Join"): Data(#"{"room":{"room_id":"room","self_role":"host","phase":"lobby","members":[]},"token":"room-token"}"#.utf8)
        case ("POST", "Voting"): Data(#"{"room":{"room_id":"room","selection_mode":"vote","self_role":"host","phase":"lobby","members":[]}}"#.utf8)
        case ("GET", "Suggestions"): Data(#"{"suggestions":[{"id":"later","content_id":"film-c","title":"C","vote_count":1,"created_at":"2026-12-03T18:01:00Z"},{"id":"popular","content_id":"film-a","title":"A","vote_count":3,"voted_by_me":true,"created_at":"2026-12-03T18:02:00Z"},{"id":"earlier","content_id":"film-b","title":"B","vote_count":1,"created_at":"2026-12-03T18:00:00Z"}]}"#.utf8)
        default: Data()
        }
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: body.isEmpty ? 204 : 200,
                                                    httpVersion: nil, headerFields: nil))
        return (body, response)
    }
}
