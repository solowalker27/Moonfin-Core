import Foundation
import XCTest
@testable import MoonfinNative

final class SyncPlayTests: XCTestCase {
    func testAuthenticatedSocketRetainsReverseProxyPrefixAndDevice() throws {
        let client = SyncPlayClient(server: server())
        let request = try client.socketRequest()
        let parts = try XCTUnwrap(URLComponents(url: XCTUnwrap(request.url), resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.scheme, "wss")
        XCTAssertEqual(parts.path, "/jellyfin/socket")
        XCTAssertEqual(parts.queryItems?.first { $0.name.lowercased() == "apikey" }?.value, "token+key")
        XCTAssertEqual(parts.queryItems?.first { $0.name.lowercased() == "deviceid" }?.value, "moonfin-device")
    }

    func testCreateGroupAndStartQueueMatchJellyfinProviderContract() throws {
        let client = SyncPlayClient(server: server())
        let group = try client.request(.create("Movie night"))
        XCTAssertEqual(group.httpMethod, "POST")
        XCTAssertEqual(group.url?.path, "/jellyfin/SyncPlay/New")
        XCTAssertEqual(try payload(group)["GroupName"] as? String, "Movie night")

        let enqueue = try client.request(.setQueue(["first", "second"], index: 1, position: 42))
        XCTAssertEqual(enqueue.url?.path, "/jellyfin/SyncPlay/SetNewQueue")
        XCTAssertTrue(enqueue.value(forHTTPHeaderField: "Authorization")?.contains("moonfin-device") == true)
        let body = try payload(enqueue)
        XCTAssertEqual(body["PlayingQueue"] as? [String], ["first", "second"])
        XCTAssertEqual(body["PlayingItemPosition"] as? Int, 1)
        XCTAssertEqual(body["StartPositionTicks"] as? Int64, 420_000_000)
    }

    func testGroupAndQueueEventsPreserveServerAndPlaylistIdentities() throws {
        let join = try event("""
            {"MessageType":"SyncPlayGroupUpdate","Data":{"Type":"GroupJoined","GroupId":"group",
            "Data":{"GroupId":"group","GroupName":"Movie night","Participants":["Mira","Ari"],"State":"Waiting"}}}
            """)
        guard case let .joined(group) = join else { return XCTFail("Expected group join") }
        XCTAssertEqual(group.id, "group")
        XCTAssertEqual(group.name, "Movie night")
        XCTAssertEqual(group.participants, ["Mira", "Ari"])
        XCTAssertEqual(group.state, .waiting)

        let queue = try event("""
            {"MessageType":"SyncPlayGroupUpdate","Data":{"Type":"PlayQueue","GroupId":"group","Data":{
            "Reason":"SetNewQueue","PlayingItemIndex":1,"StartPositionTicks":425000000,"IsPlaying":true,
            "Playlist":[{"ItemId":"same","PlaylistItemId":"1"},{"ItemId":"same","PlaylistItemId":"2"}]}}}
            """)
        guard case let .queue(groupID, update) = queue else { return XCTFail("Expected queue update") }
        XCTAssertEqual(groupID, "group")
        XCTAssertEqual(update.currentItem?.itemID, "same")
        XCTAssertEqual(update.currentItem?.id, "2")
        XCTAssertEqual(update.startPosition, 42.5)
        XCTAssertTrue(update.isPlaying)
    }

    func testScheduledUnpauseTranslatesServerClockAndCatchesUpWhenLate() throws {
        let command = try unpause()
        let deadline = Date(timeIntervalSince1970: 1_700_000_010)
        XCTAssertEqual(command.when, deadline)
        XCTAssertEqual(command.delay(at: deadline.addingTimeInterval(-3), serverOffset: 1), 2, accuracy: 0.001)
        XCTAssertEqual(command.targetPosition(at: deadline.addingTimeInterval(-3), serverOffset: 1), 30, accuracy: 0.001)
        XCTAssertEqual(command.delay(at: deadline.addingTimeInterval(2), serverOffset: 1), 0, accuracy: 0.001)
        XCTAssertEqual(command.targetPosition(at: deadline.addingTimeInterval(2), serverOffset: 1), 33, accuracy: 0.001)
    }

    func testTimeSampleSeparatesServerProcessingFromRoundTrip() throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let sample = SyncPlayTimeSample(
            sent: start,
            received: start.addingTimeInterval(0.5),
            serverReceived: start.addingTimeInterval(3.2),
            serverSent: start.addingTimeInterval(3.3)
        )
        XCTAssertEqual(sample.offset, 3, accuracy: 0.001)
        XCTAssertEqual(sample.pingMilliseconds, 400)
    }

    // test/syncplay/syncplay_finished_next_test.dart
    func testCompletionOnlyAdvancesTheActiveQueueEntryOnce() {
        var state = SyncPlayGroupState()
        state.receive(.joined(SyncPlayGroup(id: "group", name: "Group", participants: [], state: .playing)))
        state.receive(.queue(groupID: "group", SyncPlayQueue(
            items: [SyncPlayQueueItem(itemID: "movie", id: "first"), SyncPlayQueueItem(itemID: "movie", id: "second")],
            index: 0, startPosition: 0, isPlaying: true
        )))
        XCTAssertNil(state.finish("stale"))
        XCTAssertEqual(state.finish("first"), .next("first"))
        XCTAssertNil(state.finish("first"))
    }

    func testClosedOrForeignGroupCannotApplyCommandsToPlayback() throws {
        let command = try unpause()
        var state = SyncPlayGroupState()
        XCTAssertFalse(state.accepts(command))
        state.receive(.joined(SyncPlayGroup(id: "other", name: "Other", participants: [], state: .playing)))
        XCTAssertFalse(state.accepts(command))
        state.receive(.joined(SyncPlayGroup(id: "group", name: "Group", participants: [], state: .playing)))
        state.receive(.queue(groupID: "group", SyncPlayQueue(
            items: [SyncPlayQueueItem(itemID: "movie", id: "playlist")], index: 0, startPosition: 30, isPlaying: true
        )))
        XCTAssertTrue(state.accepts(command))
        state.receive(.left(groupID: "group"))
        XCTAssertFalse(state.accepts(command))
    }

    private func server() -> MediaServer {
        MediaServer(session: ServerSession(
            baseURL: URL(string: "https://example.test/jellyfin")!,
            serverName: "Jellyfin", kind: .jellyfin, userID: "viewer", userName: "Viewer",
            token: "token+key", deviceID: "moonfin-device"
        ))
    }

    private func payload(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
    }

    private func event(_ json: String) throws -> SyncPlayEvent {
        try JSONDecoder().decode(SyncPlayEvent.self, from: Data(json.utf8))
    }

    private func unpause() throws -> SyncPlayCommand {
        let update = try event("""
            {"MessageType":"SyncPlayCommand","Data":{"GroupId":"group","Command":"Unpause","PositionTicks":300000000,
            "When":"2023-11-14T22:13:30.0000000Z","EmittedAt":"2023-11-14T22:13:29Z","PlaylistItemId":"playlist"}}
            """)
        guard case let .command(command) = update else { throw MediaServerError.invalidResponse }
        return command
    }
}
