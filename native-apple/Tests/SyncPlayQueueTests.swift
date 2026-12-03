import Foundation
import XCTest
@testable import MoonfinNative

final class SyncPlayQueueTests: XCTestCase {
    // Jellyfin's playlist occurrence ID is separate from the library item ID.
    func testQueueEditsTargetPlaylistOccurrenceAndPreserveRequestedOrder() throws {
        let client = SyncPlayClient(server: server())
        let move = try client.request(.move("occurrence-2", index: 0))
        XCTAssertEqual(move.url?.lastPathComponent, "MovePlaylistItem")
        XCTAssertEqual(try body(move)["PlaylistItemId"] as? String, "occurrence-2")
        XCTAssertEqual(try body(move)["NewIndex"] as? Int, 0)

        let queue = try client.request(.enqueue(["film-a", "film-b"], mode: .next))
        XCTAssertEqual(queue.url?.lastPathComponent, "Queue")
        XCTAssertEqual(try body(queue)["ItemIds"] as? [String], ["film-a", "film-b"])
        XCTAssertEqual(try body(queue)["Mode"] as? String, "QueueNext")

        let remove = try client.request(.remove(["occurrence-2"], clear: false, clearPlayingItem: false))
        XCTAssertEqual(remove.url?.lastPathComponent, "RemoveFromPlaylist")
        XCTAssertEqual(try body(remove)["PlaylistItemIds"] as? [String], ["occurrence-2"])
        XCTAssertEqual(try body(remove)["ClearPlayingItem"] as? Bool, false)
    }

    func testRepeatShuffleAndIgnoreWaitingUseJellyfinValues() throws {
        let client = SyncPlayClient(server: server())
        let repeatMode = try client.request(.repeatMode(.all))
        XCTAssertEqual(repeatMode.url?.lastPathComponent, "SetRepeatMode")
        XCTAssertEqual(try body(repeatMode)["Mode"] as? String, "RepeatAll")

        let shuffle = try client.request(.shuffle(.shuffled))
        XCTAssertEqual(shuffle.url?.lastPathComponent, "SetShuffleMode")
        XCTAssertEqual(try body(shuffle)["Mode"] as? String, "Shuffle")

        let ignoreWait = try client.request(.ignoreWait(true))
        XCTAssertEqual(ignoreWait.url?.lastPathComponent, "SetIgnoreWait")
        XCTAssertEqual(try body(ignoreWait)["IgnoreWait"] as? Bool, true)
    }

    func testRepeatOneCanFinishTheSamePlaylistOccurrenceAgain() {
        let occurrence = SyncPlayQueueItem(itemID: "movie", id: "occurrence")
        var state = SyncPlayGroupState()
        state.receive(.joined(SyncPlayGroup(id: "group", name: "Group", participants: [], state: .playing)))
        state.receive(.queue(groupID: "group", SyncPlayQueue(
            items: [occurrence], index: 0, startPosition: 0, isPlaying: true, reason: .newPlaylist
        )))
        XCTAssertEqual(state.finish(occurrence.id), .next(occurrence.id))
        XCTAssertNil(state.finish(occurrence.id))

        state.receive(.queue(groupID: "group", SyncPlayQueue(
            items: [occurrence], index: 0, startPosition: 0, isPlaying: true, reason: .nextItem
        )))
        XCTAssertEqual(state.finish(occurrence.id), .next(occurrence.id))
    }

    func testGroupSnapshotDoesNotDuplicateRepeatedNamesInParticipantUpdates() {
        var state = SyncPlayGroupState()
        state.receive(.joined(SyncPlayGroup(id: "group", name: "Group", participants: ["Rami"], state: .playing)))
        state.receive(.participant(groupID: "group", name: "Rami", joined: true))
        state.receive(.participant(groupID: "group", name: "Kai", joined: true))
        state.receive(.participant(groupID: "group", name: "Kai", joined: false))
        XCTAssertEqual(state.group?.participants, ["Rami"])
    }

    private func server() -> MediaServer {
        MediaServer(session: ServerSession(
            baseURL: URL(string: "https://example.test")!, serverName: "Jellyfin", kind: .jellyfin,
            userID: "viewer", userName: "Viewer", token: "token", deviceID: "moonfin-device"
        ))
    }

    private func body(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
    }
}
