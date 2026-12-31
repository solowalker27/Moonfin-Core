import AVFoundation
import Foundation
import XCTest
@testable import MoonfinNative

final class LiveSyncPlayTests: XCTestCase {
    @MainActor
    func testTwoJellyfinSessionsFollowTheSamePlaybackQueueAndTransport() async throws {
        let (hostSession, guestSession) = try await sessions()
        let server = MediaServer(session: hostSession)
        let title = "Moonfin Plain Fixture"
        let results = try await server.page(.search(title))
        let media = try XCTUnwrap(results.items.first { $0.name == title })
        let host = SyncPlayCoordinator(session: hostSession)
        let guest = SyncPlayCoordinator(session: guestSession)
        defer { host.closeConnection(); guest.closeConnection() }

        await host.create("Moonfin SyncPlay Test")
        let created = try XCTUnwrap(host.group, host.error ?? "Jellyfin did not create the group.")
        await guest.refresh()
        let listed = try XCTUnwrap(guest.groups.first { $0.id == created.id })
        await guest.join(listed)
        XCTAssertEqual(guest.group?.id, created.id, guest.error ?? "Jellyfin did not join the group.")

        await host.startQueue([media.id], position: 3)
        try await eventually("Both members received the shared queue") {
            host.selection != nil && guest.selection != nil
        }
        let hostSelection = try XCTUnwrap(host.selection)
        let guestSelection = try XCTUnwrap(guest.selection)
        XCTAssertEqual(hostSelection.item.itemID, media.id)
        XCTAssertEqual(hostSelection.item.id, guestSelection.item.id)
        XCTAssertEqual(hostSelection.position, 3, accuracy: 0.1)

        let first = player(for: media, session: hostSession, selection: hostSelection)
        let second = player(for: media, session: guestSession, selection: guestSelection)
        let hostPlayback = Task { await host.play(first, selection: hostSelection) }
        let guestPlayback = Task { await guest.play(second, selection: guestSelection) }
        defer {
            hostPlayback.cancel()
            guestPlayback.cancel()
            first.stop()
            second.stop()
        }
        try await eventually("Server resumed both native players after they reported ready") {
            first.player.rate > 0 && second.player.rate > 0
                && first.navigationPosition > 3.1 && second.navigationPosition > 3.1
        }
        XCTAssertEqual(first.navigationPosition, second.navigationPosition, accuracy: 1)

        await guest.perform(.pause)
        try await eventually("Pausing from the guest paused both players") {
            first.player.rate == 0 && second.player.rate == 0 && host.group?.state == .paused
        }
        await host.perform(.seek(9))
        try await eventually("The shared seek landed on both players") {
            abs(first.navigationPosition - 9) < 0.4 && abs(second.navigationPosition - 9) < 0.4
        }
        await guest.perform(.play)
        try await eventually("Resuming from the guest advanced both players") {
            first.player.rate > 0 && second.player.rate > 0
                && first.navigationPosition > 9.25 && second.navigationPosition > 9.25
        }
        await first.seekFromNavigation(to: 3)
        try await eventually("The playing host recovered from a large local clock gap") {
            first.player.rate > 0 && second.player.rate > 0 && second.navigationPosition > 10
                && abs(first.navigationPosition - second.navigationPosition) < 0.75
        }

        await guest.recoverConnection()
        XCTAssertEqual(guest.group?.id, created.id, guest.error ?? "The guest did not restore membership.")
        try await eventually("The guest resumed in sync after reconnecting") {
            first.player.rate > 0 && second.player.rate > 0
                && abs(first.navigationPosition - second.navigationPosition) < 0.75
        }

        await host.perform(.stop)
        try await eventually("Stopping cleared both players’ active selection") {
            host.selection == nil && guest.selection == nil
        }
        await guest.leave()
        XCTAssertNil(guest.group)
        await host.leave()
        XCTAssertNil(host.group)
    }

    @MainActor
    func testTwoJellyfinSessionsReceiveQueueEditsAndPlaybackModes() async throws {
        let (hostSession, guestSession) = try await sessions()
        let server = MediaServer(session: hostSession)
        let title = "Moonfin Plain Fixture"
        let results = try await server.page(.search(title))
        let media = try XCTUnwrap(results.items.first { $0.name == title })
        let host = SyncPlayCoordinator(session: hostSession)
        let guest = SyncPlayCoordinator(session: guestSession)
        defer { host.closeConnection(); guest.closeConnection() }

        await host.create("Moonfin Queue Test")
        let group = try XCTUnwrap(host.group, host.error ?? "Jellyfin did not create the group.")
        await guest.join(group)
        await host.startQueue([media.id, media.id], position: 0)
        try await eventually("Both members receive the duplicate library items as separate playlist entries") {
            host.queue?.items.count == 2 && guest.queue?.items.count == 2
        }

        let initial = try XCTUnwrap(host.queue)
        let first = try XCTUnwrap(initial.items.first)
        let second = try XCTUnwrap(initial.items.last)
        XCTAssertNotEqual(first.id, second.id)
        let selected = try XCTUnwrap(guest.selection)

        await guest.perform(.enqueue([media.id], mode: .next))
        try await eventually("The newly queued occurrence is placed directly after the current entry") {
            guard let queue = host.queue, queue.items.count == 3 else { return false }
            return queue.items.last?.id == second.id && guest.queue?.items == queue.items
        }
        let inserted = try XCTUnwrap(host.queue?.items[1])
        await host.perform(.move(second.id, index: 1))
        try await eventually("Both members observe the item moved by its playlist occurrence") {
            host.queue?.items.map(\.id) == [first.id, second.id, inserted.id] && guest.queue?.items == host.queue?.items
        }
        XCTAssertEqual(guest.selection, selected)

        await guest.perform(.remove([inserted.id], clear: false, clearPlayingItem: false))
        try await eventually("Removing a duplicate preserves the other occurrences") {
            host.queue?.items.map(\.id) == [first.id, second.id] && guest.queue?.items == host.queue?.items
        }
        await host.perform(.repeatMode(.one))
        await guest.perform(.shuffle(.shuffled))
        try await eventually("Both members observe the server's repeat and shuffle modes") {
            host.queue?.repeatMode == .one && guest.queue?.repeatMode == .one
                && host.queue?.shuffleMode == .shuffled && guest.queue?.shuffleMode == .shuffled
        }

        await host.perform(.next(first.id))
        try await eventually("Repeat One reloads the same occurrence as a new playback") {
            guest.selection?.item.id == first.id && guest.selection?.id != selected.id
        }
    }

    @MainActor
    func testJoinOnlyGuestReconnectsToTheSamePausedOccurrenceAndLogicalPlayer() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let alternateUser = environment["MOONFIN_LIVE_SYNCPLAY_GUEST"],
              let outsiderName = environment["MOONFIN_LIVE_SYNCPLAY_OUTSIDER"],
              let outsiderPassword = environment["MOONFIN_LIVE_SYNCPLAY_OUTSIDER_PASSWORD"] else {
            throw XCTSkip("Run with separate stock owner, join-only guest, and denied viewer accounts.")
        }
        continueAfterFailure = false
        let (ownerSession, guestSession) = try await sessions()
        XCTAssertNotEqual(ownerSession.userID, guestSession.userID)
        XCTAssertNotEqual(ownerSession.deviceID, guestSession.deviceID)
        XCTAssertEqual(guestSession.userName, alternateUser)
        let outsider = try await MediaServer.signIn(baseURL: guestSession.baseURL, kind: .jellyfin, username: outsiderName,
                                                    password: outsiderPassword, deviceID: "moonfin-syncplay-denied-(UUID())")
        let ownerServer = MediaServer(session: ownerSession)
        let guestServer = MediaServer(session: guestSession)
        let title = "Moonfin Plain Fixture"
        let movie = try await ownerServer.page(.search(title)).items.first { $0.name == title }
        let media = try XCTUnwrap(movie)
        let owner = SyncPlayCoordinator(session: ownerSession)
        let guest = SyncPlayCoordinator(session: guestSession)
        defer { owner.closeConnection(); guest.closeConnection() }

        do {
            _ = try await SyncPlayClient(server: guestServer).send(.create("Guest must not create a group"))
            XCTFail("A JoinGroups viewer must not create a group.")
        } catch MediaServerError.http(let status) {
            XCTAssertEqual(status, 403)
        }

        await owner.create("Exact guest reconnect")
        let group = try XCTUnwrap(owner.group, owner.error ?? "Jellyfin did not create the owner group.")
        do {
            _ = try await SyncPlayClient(server: MediaServer(session: outsider)).send(.join(group.id))
            XCTFail("A viewer with SyncPlayAccess None must not join the group.")
        } catch MediaServerError.http(let status) {
            XCTAssertEqual(status, 403)
        }
        await guest.refresh()
        let offered = try XCTUnwrap(guest.groups.first { $0.id == group.id })
        await guest.join(offered)
        XCTAssertEqual(guest.group?.id, group.id)
        await owner.startQueue([media.id, media.id], position: 3)
        try await eventually("Both members received two distinct occurrences") {
            owner.selection != nil && owner.queue?.items.count == 2 && owner.queue?.items == guest.queue?.items
        }
        let occurrences = try XCTUnwrap(owner.queue?.items)
        let current = try XCTUnwrap(owner.queue?.currentItem)
        XCTAssertEqual(occurrences.map { $0.itemID }, [media.id, media.id])
        XCTAssertNotEqual(occurrences[0].id, occurrences[1].id)
        let ownerSelection = try XCTUnwrap(owner.selection)
        let guestSelection = try XCTUnwrap(guest.selection)
        let first = player(for: media, session: ownerSession, selection: ownerSelection)
        let second = player(for: media, session: guestSession, selection: guestSelection)
        let ownerPlayback = Task { await owner.play(first, selection: ownerSelection) }
        let guestPlayback = Task { await guest.play(second, selection: guestSelection) }
        defer {
            ownerPlayback.cancel()
            guestPlayback.cancel()
            first.stop()
            second.stop()
        }
        try await eventually("Both players started for the exact queue occurrence") {
            first.player.rate > 0 && second.player.rate > 0
        }
        await owner.perform(.pause)
        try await eventually("The group paused") {
            owner.group?.state == .paused && first.player.rate == 0 && second.player.rate == 0
        }
        await owner.perform(.seek(8))
        try await eventually("The paused clock reached eight source seconds on both players") {
            abs(first.navigationPosition - 8) < 0.4 && abs(second.navigationPosition - 8) < 0.4
        }
        let originalItem = try XCTUnwrap(second.player.currentItem)
        let logicalSession = try XCTUnwrap(second.resolvedPlaySessionID)

        await guest.recoverConnection()
        XCTAssertEqual(guest.group?.id, group.id, guest.error ?? "The same guest failed to reconnect.")
        XCTAssertEqual(guest.selection?.id, guestSelection.id)
        XCTAssertEqual(guest.queue?.currentItem, current)
        XCTAssertEqual(guest.queue?.items, occurrences)
        XCTAssertTrue(second.player.currentItem === originalItem)
        XCTAssertEqual(second.resolvedPlaySessionID, logicalSession)
        try await eventually("Reconnect restored the same paused source clock") {
            owner.group?.state == .paused && first.player.rate == 0 && second.player.rate == 0
                && abs(first.navigationPosition - 8) < 0.4 && abs(second.navigationPosition - 8) < 0.4
        }

        let authoritative = try await SyncPlayClient(server: guestServer).groups()
        let actual = try XCTUnwrap(authoritative.first { $0.id == group.id })
        XCTAssertEqual(actual.participants.sorted(), [ownerSession.userName, guestSession.userName].sorted())
        await owner.perform(.seek(12))
        try await eventually("The same guest receives the next paused clock change after reconnect") {
            abs(first.navigationPosition - 12) < 0.4 && abs(second.navigationPosition - 12) < 0.4
                && first.player.rate == 0 && second.player.rate == 0
        }
        await guest.leave()
        await owner.leave()
    }

    #if os(iOS)
    @MainActor
    func testPausedIPhoneRejoinWaitsForTheExactOriginalOccurrenceAndSourceClock() async throws {
        try await verifyIPhoneRejoinWaitsForTheExactOriginal(whilePlaying: false)
    }

    @MainActor
    func testPlayingIPhoneRejoinWaitsForTheExactOccurrenceAndStockUnpause() async throws {
        try await verifyIPhoneRejoinWaitsForTheExactOriginal(whilePlaying: true)
    }

    @MainActor
    private func verifyIPhoneRejoinWaitsForTheExactOriginal(whilePlaying: Bool) async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_LIVE_JELLYFIN_URL"], let url = URL(string: address),
              url.host() == "127.0.0.1", let key = environment["MOONFIN_SYNCPLAY_REJOIN_KEY"],
              let itemID = environment["MOONFIN_SYNCPLAY_REJOIN_ITEM"] else {
            throw XCTSkip("Run with the disposable stock two-viewer SyncPlay rejoin fixture.")
        }
        continueAfterFailure = false

        struct Signal: Decodable {
            let heldOccurrence: String?
            let heldTicks: Int64?
            let acknowledgedPausedRejoin: Bool
            let acknowledgedPlayingRejoin: Bool?
            let guestReadyRequests: Int?
            struct StockUnpause: Decodable {
                let occurrence: String
                let ticks: Int64
                let readyCount: Int
                let afterAuthority: Bool
            }
            let stockUnpauses: [StockUnpause]?
            let guestReadyTicks: [Int64]
            let guestReadyOccurrences: [String]
            let guestReadyPlaying: [Bool]
            let guestWrites: [String]
            let guestJoins: Int
            let starts: [String: [String]]
            let stops: [String: [String]]
            let playbackInfo: [String: Int]
            let edlRequests: Int
            let transcodeRequests: Int
        }
        func signal(_ action: String = "state") async throws -> Signal {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Signal.self, from: data)
        }

        let (ownerSession, guestSession) = try await sessions()
        XCTAssertNotEqual(ownerSession.userID, guestSession.userID)
        XCTAssertNotEqual(ownerSession.deviceID, guestSession.deviceID)
        let owner = SyncPlayCoordinator(session: ownerSession)
        let guest = SyncPlayCoordinator(session: guestSession)
        defer { owner.closeConnection(); guest.closeConnection() }

        let hosted = try await MediaServer(session: ownerSession).item(itemID)
        let authorized = try await MediaServer(session: guestSession).item(itemID)
        XCTAssertEqual(hosted.id, itemID)
        XCTAssertEqual(authorized.id, itemID)
        XCTAssertEqual(hosted.mediaSources?.first?.id, itemID)
        XCTAssertEqual(authorized.mediaSources?.first?.id, itemID)

        await owner.create("Exact authorized original")
        let group = try XCTUnwrap(owner.group, owner.error ?? "Expected the ordinary host’s group.")
        await guest.refresh()
        try await guest.join(XCTUnwrap(guest.groups.first { $0.id == group.id }))
        XCTAssertEqual(guest.group?.id, group.id)
        let client = SyncPlayClient(server: MediaServer(session: ownerSession))
        _ = try await client.send(.setQueue([itemID, itemID], index: 1, position: 8))
        try await eventually("Both ordinary viewers received the same exact second occurrence") {
            owner.selection != nil && guest.selection != nil && owner.queue?.currentItem == guest.queue?.currentItem
        }
        let firstSelection = try XCTUnwrap(owner.selection)
        let secondSelection = try XCTUnwrap(guest.selection)
        let occurrences = try XCTUnwrap(guest.queue?.items)
        XCTAssertEqual(occurrences.map(\.itemID), [itemID, itemID])
        XCTAssertEqual(secondSelection.item, occurrences[1])
        XCTAssertNotEqual(occurrences[0].id, occurrences[1].id)
        let first = player(for: hosted, session: ownerSession, selection: firstSelection)
        let second = player(for: authorized, session: guestSession, selection: secondSelection)
        let ownerPlayback = Task { await owner.play(first, selection: firstSelection) }
        let guestPlayback = Task { await guest.play(second, selection: secondSelection) }
        defer {
            ownerPlayback.cancel()
            guestPlayback.cancel()
            first.stop()
            second.stop()
        }

        try await eventually("Both players rendered the unedited Original after stock Ready") {
            first.player.rate == 1 && second.player.rate == 1
        }
        if whilePlaying {
            try await eventually("The exact two players are active before interrupting the guest socket") {
                owner.group?.state == .playing && guest.group?.state == .playing
                    && first.player.timeControlStatus == .playing && second.player.timeControlStatus == .playing
                    && second.navigationPosition > 8.1
            }
        } else {
            await owner.perform(.pause)
            try await eventually("The owner and guest deliberately paused") {
                owner.group?.state == .paused && guest.group?.state == .paused && first.player.rate == 0 && second.player.rate == 0
            }
            await owner.perform(.seek(8))
            try await eventually("Both players parked on original source time eight") {
                owner.group?.state == .paused && guest.group?.state == .paused
                    && abs(first.navigationPosition - 8) < 0.1 && abs(second.navigationPosition - 8) < 0.1
            }
        }
        XCTAssertEqual(guest.selection?.id, secondSelection.id)
        XCTAssertEqual(second.playbackInformation?.methodTitle, "Direct Play")
        XCTAssertTrue(second.isExactJellyfinSyncPlayOriginal)
        let nativeItem = try XCTUnwrap(second.player.currentItem)
        let guestPlaybackID = try XCTUnwrap(second.resolvedPlaySessionID)
        let ownerPlaybackID = try XCTUnwrap(first.resolvedPlaySessionID)
        let baseline = try await signal()
        XCTAssertEqual(baseline.starts, ["host": [ownerPlaybackID], "guest": [guestPlaybackID]])
        XCTAssertEqual(baseline.playbackInfo, ["host": 1, "guest": 1])
        XCTAssertTrue(baseline.stops.isEmpty)

        _ = try await signal("interrupt")
        try await eventually("The actual guest socket was interrupted and native recovery parked the original") {
            guest.isReconnecting && second.player.rate == 0
        }
        let parkedGuestTime = second.navigationPosition
        await owner.perform(.seek(17))
        if whilePlaying {
            try await eventually("The uninterrupted host resumed on the same occurrence after the isolated seek") {
                owner.group?.state == .playing && first.player.rate == 1 && first.navigationPosition > 17
            }
            XCTAssertLessThan(parkedGuestTime, 16)
        } else {
            try await eventually("Only the uninterrupted host reached and parked at original time seventeen") {
                owner.group?.state == .paused && first.player.rate == 0 && abs(first.navigationPosition - 17) < 0.1
            }
            XCTAssertEqual(parkedGuestTime, 8, accuracy: 0.1)
        }
        XCTAssertEqual(second.navigationPosition, parkedGuestTime, accuracy: 0.1)
        _ = try await signal("allow-connect")

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(4)
        var held = try await signal()
        while held.heldOccurrence == nil, clock.now < deadline {
            try await clock.sleep(for: .milliseconds(75))
            held = try await signal()
        }
        if whilePlaying {
            XCTAssertEqual(held.acknowledgedPlayingRejoin, true)
        } else {
            XCTAssertTrue(held.acknowledgedPausedRejoin)
        }
        XCTAssertEqual(held.heldOccurrence, occurrences[1].id)
        let authorityTicks = try XCTUnwrap(held.heldTicks)
        if whilePlaying {
            XCTAssertTrue((170_000_000..<200_000_000).contains(authorityTicks))
        } else {
            XCTAssertEqual(authorityTicks, 170_000_000)
        }
        let authorityTime = Double(authorityTicks) / 10_000_000
        XCTAssertEqual(held.guestJoins, 1)
        try await Task.sleep(for: .milliseconds(650))
        await guest.perform(.seek(32))
        await guest.perform(.play)
        XCTAssertTrue(guest.isReconnecting)
        XCTAssertEqual(second.navigationPosition, parkedGuestTime, accuracy: 0.1)
        XCTAssertEqual(second.player.rate, 0)
        let beforeAuthority = try await signal()
        XCTAssertTrue(beforeAuthority.guestReadyTicks.isEmpty)
        if whilePlaying { XCTAssertEqual(beforeAuthority.guestReadyRequests, 0) }
        XCTAssertTrue(beforeAuthority.stockUnpauses?.isEmpty ?? true)
        XCTAssertTrue(beforeAuthority.guestWrites.isEmpty)
        XCTAssertTrue(beforeAuthority.stops.isEmpty)
        XCTAssertEqual(beforeAuthority.starts, baseline.starts)

        _ = try await signal("release-queue")
        if whilePlaying {
            try await eventually("The server resumed both originals after the recovered guest's exact Ready") {
                !guest.isReconnecting && guest.group?.state == .playing && owner.group?.state == .playing
                    && first.player.rate == 1 && second.player.rate == 1
                    && first.navigationPosition > authorityTime + 0.2 && second.navigationPosition > authorityTime + 0.2
            }
        } else {
            try await eventually("The same held guest applied the confirmed paused original clock") {
                !guest.isReconnecting && guest.group?.state == .paused
                    && second.player.rate == 0 && abs(second.navigationPosition - 17) < 0.1
            }
        }
        let readyDeadline = clock.now + .seconds(4)
        var confirmed = try await signal()
        while confirmed.guestReadyTicks.isEmpty, clock.now < readyDeadline {
            try await clock.sleep(for: .milliseconds(75))
            confirmed = try await signal()
        }
        XCTAssertEqual(confirmed.guestReadyOccurrences, [secondSelection.item.id])
        XCTAssertEqual(confirmed.guestReadyPlaying, [false])
        XCTAssertEqual(confirmed.guestReadyTicks.count, 1)
        let readyTicks = try XCTUnwrap(confirmed.guestReadyTicks.first)
        XCTAssertEqual(Double(readyTicks), Double(authorityTicks), accuracy: whilePlaying ? 20 : 500_000)
        XCTAssertEqual(guest.selection?.id, secondSelection.id)
        XCTAssertEqual(guest.queue?.items, occurrences)
        XCTAssertTrue(second.player.currentItem === nativeItem)
        XCTAssertEqual(second.resolvedPlaySessionID, guestPlaybackID)
        XCTAssertEqual(confirmed.playbackInfo, baseline.playbackInfo)
        XCTAssertEqual(confirmed.starts, baseline.starts)
        XCTAssertTrue(confirmed.stops.isEmpty)
        XCTAssertTrue(confirmed.guestWrites.isEmpty)

        if whilePlaying {
            let unpauses = try XCTUnwrap(confirmed.stockUnpauses)
            XCTAssertEqual(unpauses.count, 1)
            let unpause = try XCTUnwrap(unpauses.first)
            XCTAssertEqual(unpause.occurrence, secondSelection.item.id)
            XCTAssertEqual(unpause.ticks, authorityTicks)
            XCTAssertEqual(unpause.readyCount, 1)
            XCTAssertTrue(unpause.afterAuthority)
        } else {
            await owner.perform(.play)
            try await eventually("The host's subsequent authorized Unpause resumed both same Original sessions") {
                first.player.rate == 1 && second.player.rate == 1
                    && first.navigationPosition > 17.2 && second.navigationPosition > 17.2
            }
        }
        XCTAssertEqual(first.navigationPosition, second.navigationPosition, accuracy: 0.6)
        XCTAssertTrue(second.player.currentItem === nativeItem)
        XCTAssertEqual(second.resolvedPlaySessionID, guestPlaybackID)
        await guest.leave()
        await owner.leave()
        await first.stopAndWaitForReporting()
        await second.stopAndWaitForReporting()
        let afterClose = try await signal()
        XCTAssertEqual(afterClose.starts, baseline.starts)
        XCTAssertEqual(afterClose.stops, ["host": [ownerPlaybackID], "guest": [guestPlaybackID]])
        XCTAssertEqual(afterClose.playbackInfo, baseline.playbackInfo)
        XCTAssertEqual(afterClose.guestJoins, 1)
        XCTAssertEqual(afterClose.guestWrites, [])
        XCTAssertEqual(afterClose.edlRequests, 0)
        XCTAssertEqual(afterClose.transcodeRequests, 0)
    }

    @MainActor
    func testPausedIPhoneRejoinRetiresTheExactPredecessorBeforeTheAuthorizedSuccessor() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_LIVE_JELLYFIN_URL"], let url = URL(string: address),
              url.host() == "127.0.0.1", let key = environment["MOONFIN_SYNCPLAY_REJOIN_KEY"],
              let originalID = environment["MOONFIN_SYNCPLAY_REJOIN_ITEM"],
              let successorID = environment["MOONFIN_SYNCPLAY_REJOIN_SUCCESSOR"] else {
            throw XCTSkip("Run with the stock two-Movie missed SyncPlay occurrence fixture.")
        }
        continueAfterFailure = false

        func fixtureItem(_ type: String, container: String = "mp4", id: String = "successor") throws -> MediaItem {
            let fields: [String: Any] = [
                "Id": id, "Name": "Test successor", "Type": type, "MediaType": "Video", "LocationType": "FileSystem",
                "MediaSources": [["Id": id, "Container": container, "RunTimeTicks": 500_000_000]],
            ]
            return try JSONDecoder().decode(MediaItem.self, from: JSONSerialization.data(withJSONObject: fields))
        }
        func route(_ item: MediaItem) -> SyncPlayPausedSuccessor {
            SyncPlayPausedSuccessor(item: item, expectedID: "successor", sourcePosition: 17)
        }
        XCTAssertEqual(try route(fixtureItem("Movie")), .confirmPredecessor)
        XCTAssertEqual(try route(fixtureItem("Episode")), .legacy)
        XCTAssertEqual(try route(fixtureItem("Movie", container: "mkv")), .legacy)
        XCTAssertEqual(try route(fixtureItem("Book")), .invalid)
        XCTAssertEqual(try route(fixtureItem("Movie", id: "different")), .invalid)
        struct Stop: Decodable, Equatable {
            let item: String
            let source: String
            let session: String
        }
        struct Receipt: Decodable {
            let heldOccurrence: String?
            let heldTicks: Int64?
            let heldStop: Stop?
            let refusedStop: Stop?
            let revokedOccurrence: String?
            let approvedTargets: [String]
            let guestReadyOccurrences: [String]
            let guestReadyTicks: [Int64]
            let guestReadyPlaying: [Bool]
            let guestWrites: [String]
            let guestJoins: Int
            let starts: [String: [String]]
            let stops: [String: [String]]
            let playbackInfo: [String: Int]
            let transcodeRequests: Int
            let edlRequests: Int
        }
        func fixture(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func waitForReceipt(_ matches: (Receipt) -> Bool) async throws -> Receipt {
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(5)
            repeat {
                let receipt = try await fixture()
                if matches(receipt) { return receipt }
                try await clock.sleep(for: .milliseconds(75))
            } while clock.now < deadline
            throw PlaybackFailure("The stock fixture didn’t observe the expected rejoin action.")
        }

        let (ownerSession, guestSession) = try await sessions()
        let ownCatalog = MediaServer(session: ownerSession)
        let guestCatalog = MediaServer(session: guestSession)
        let owner = SyncPlayCoordinator(session: ownerSession)
        let guest = SyncPlayCoordinator(session: guestSession)
        defer { owner.closeConnection(); guest.closeConnection() }
        XCTAssertNotEqual(ownerSession.userID, guestSession.userID)
        XCTAssertNotEqual(ownerSession.deviceID, guestSession.deviceID)
        let first = try await ownCatalog.item(originalID)
        let second = try await ownCatalog.item(successorID)
        let firstForGuest = try await guestCatalog.item(originalID)
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertEqual(firstForGuest.mediaSources?.first?.id, originalID)
        await owner.create("Exact authorized successor")
        let group = try XCTUnwrap(owner.group)
        await guest.refresh()
        try await guest.join(XCTUnwrap(guest.groups.first { $0.id == group.id }))
        await owner.startQueue([originalID, successorID], position: 8)
        try await eventually("The group has the two exact Movie occurrences") {
            owner.selection != nil && guest.selection != nil && owner.queue?.items == guest.queue?.items
        }
        let occurrences = try XCTUnwrap(owner.queue?.items)
        XCTAssertEqual(occurrences.map(\.itemID), [originalID, successorID])
        let firstOwnerSelection = try XCTUnwrap(owner.selection)
        let firstGuestSelection = try XCTUnwrap(guest.selection)
        let firstOwner = player(for: first, session: ownerSession, selection: firstOwnerSelection)
        let firstGuest = player(for: firstForGuest, session: guestSession, selection: firstGuestSelection)
        let firstOwnerPlayback = Task { await owner.play(firstOwner, selection: firstOwnerSelection) }
        let firstGuestPlayback = Task { await guest.play(firstGuest, selection: firstGuestSelection) }
        defer {
            firstOwnerPlayback.cancel()
            firstGuestPlayback.cancel()
            firstOwner.stop()
            firstGuest.stop()
        }
        try await eventually("Both original sessions really started") {
            firstOwner.player.rate == 1 && firstGuest.player.rate == 1
        }
        await owner.perform(.pause)
        try await eventually("Both original sessions paused at the group clock") {
            owner.group?.state == .paused && guest.group?.state == .paused
                && firstOwner.player.rate == 0 && firstGuest.player.rate == 0
        }
        await owner.perform(.seek(8))
        try await eventually("The old guest is parked at original clock eight") {
            guest.group?.state == .paused && abs(firstGuest.navigationPosition - 8) < 0.1
        }
        let originalGuestItem = try XCTUnwrap(firstGuest.player.currentItem)
        let firstGuestID = try XCTUnwrap(firstGuest.resolvedPlaySessionID)
        XCTAssertTrue(firstGuest.isExactJellyfinSyncPlayOriginal)

        func moveOwner(to occurrence: SyncPlayQueueItem, media: MediaItem, previous: NativePlayerSession,
                       position: TimeInterval) async throws -> (NativePlayerSession, Task<Void, Never>) {
            await owner.perform(.select(occurrence.id))
            try await eventually("The uninterrupted host received the new exact occurrence") {
                owner.selection?.item == occurrence
            }
            await previous.stopAndWaitForReporting()
            let selection = try XCTUnwrap(owner.selection)
            let active = player(for: media, session: ownerSession, selection: selection)
            let task = Task { await owner.play(active, selection: selection) }
            try await eventually("Stock prepared the host’s new occurrence") {
                active.isReadyForSyncPlay && (owner.group?.state == .paused || owner.group?.state == .playing)
            }
            if owner.group?.state == .playing { await owner.perform(.pause) }
            try await eventually("The uninterrupted host parked the new player") {
                owner.group?.state == .paused && active.player.rate == 0
            }
            await owner.perform(.seek(position))
            try await eventually("The host reached the new exact source clock") {
                owner.group?.state == .paused && active.player.rate == 0 && abs(active.navigationPosition - position) < 0.1
            }
            return (active, task)
        }

        _ = try await fixture("interrupt")
        try await eventually("The guest’s socket is recovering") { guest.isReconnecting }
        let (secondOwner, secondOwnerPlayback) = try await moveOwner(to: occurrences[1], media: second, previous: firstOwner, position: 17)
        defer { secondOwnerPlayback.cancel(); secondOwner.stop() }
        _ = try await fixture("allow-connect")
        let frames = try await waitForReceipt { $0.heldOccurrence != nil }
        XCTAssertEqual(frames.heldOccurrence, occurrences[1].id)
        XCTAssertEqual(frames.heldTicks, 170_000_000)
        XCTAssertEqual(guest.selection?.id, firstGuestSelection.id)
        XCTAssertTrue(firstGuest.player.currentItem === originalGuestItem)
        XCTAssertTrue(frames.approvedTargets.isEmpty)
        XCTAssertNil(frames.heldStop)
        XCTAssertTrue(frames.guestReadyTicks.isEmpty)
        _ = try await fixture("release-queue")
        let retiring = try await waitForReceipt { $0.heldStop != nil }
        XCTAssertEqual(retiring.approvedTargets, [successorID])
        XCTAssertEqual(retiring.heldStop, Stop(item: originalID, source: originalID, session: firstGuestID))
        XCTAssertTrue(guest.isReconnecting)
        XCTAssertEqual(guest.selection?.id, firstGuestSelection.id)
        XCTAssertTrue(firstGuest.player.currentItem === originalGuestItem)
        XCTAssertEqual(firstGuest.player.rate, 0)
        XCTAssertEqual(firstGuest.navigationPosition, 8, accuracy: 0.1)
        XCTAssertEqual(retiring.starts["guest"], [firstGuestID])
        XCTAssertNil(retiring.stops["guest"])
        XCTAssertEqual(retiring.playbackInfo["guest"], 1)
        XCTAssertTrue(retiring.guestReadyTicks.isEmpty)
        await guest.perform(.play)
        _ = try await fixture("accept-stop")
        try await eventually("The guest published the successor only after the exact old Stop") {
            guest.selection?.item == occurrences[1] && !guest.isReconnecting
        }
        let secondGuestSelection = try XCTUnwrap(guest.selection)
        let authorizedSuccessor = try XCTUnwrap(guest.verifiedItem(for: secondGuestSelection))
        XCTAssertEqual(authorizedSuccessor.id, successorID)
        XCTAssertNil(firstGuest.player.currentItem)
        let secondGuest = player(for: authorizedSuccessor, session: guestSession, selection: secondGuestSelection)
        let secondGuestPlayback = Task { await guest.play(secondGuest, selection: secondGuestSelection) }
        defer { secondGuestPlayback.cancel(); secondGuest.stop() }
        try await eventually("Stock accepted the new guest Original at exact source seventeen while paused") {
            secondGuest.isExactJellyfinSyncPlayOriginal && guest.group?.state == .paused
                && secondGuest.player.rate == 0 && abs(secondGuest.navigationPosition - 17) < 0.1
        }
        let secondGuestItem = try XCTUnwrap(secondGuest.player.currentItem)
        let secondGuestID = try XCTUnwrap(secondGuest.resolvedPlaySessionID)
        let allowed = try await waitForReceipt { $0.guestReadyTicks.count == 1 }
        XCTAssertNotEqual(firstGuestID, secondGuestID)
        XCTAssertEqual(allowed.stops["guest"], [firstGuestID])
        XCTAssertEqual(allowed.starts["guest"], [firstGuestID, secondGuestID])
        XCTAssertEqual(allowed.guestReadyTicks, [170_000_000])
        XCTAssertEqual(allowed.guestReadyOccurrences, [occurrences[1].id])
        XCTAssertEqual(allowed.guestReadyPlaying, [false])
        XCTAssertTrue(allowed.guestWrites.isEmpty)

        _ = try await fixture("interrupt-again")
        try await eventually("The same guest’s second interruption started recovery") { guest.isReconnecting }
        let (lastOwner, lastOwnerPlayback) = try await moveOwner(to: occurrences[0], media: first, previous: secondOwner, position: 23)
        defer { lastOwnerPlayback.cancel(); lastOwner.stop() }
        _ = try await fixture("allow-connect")
        let returning = try await waitForReceipt { $0.heldOccurrence != nil }
        XCTAssertEqual(returning.heldOccurrence, occurrences[0].id)
        XCTAssertEqual(returning.heldTicks, 230_000_000)
        _ = try await fixture("release-queue")
        let blocked = try await waitForReceipt { $0.heldStop != nil }
        XCTAssertEqual(blocked.approvedTargets, [successorID, originalID])
        XCTAssertEqual(blocked.heldStop, Stop(item: successorID, source: successorID, session: secondGuestID))
        XCTAssertTrue(guest.isReconnecting)
        _ = try await fixture("refuse-stop")
        try await eventually("A refused Stop reports the error without adopting the pending Original") {
            !guest.isReconnecting && guest.error != nil
        }
        await guest.perform(.seek(32))
        await guest.perform(.play)
        XCTAssertEqual(guest.selection?.id, secondGuestSelection.id)
        XCTAssertTrue(secondGuest.player.currentItem === secondGuestItem)
        XCTAssertEqual(secondGuest.resolvedPlaySessionID, secondGuestID)
        XCTAssertEqual(secondGuest.player.rate, 0)
        XCTAssertEqual(secondGuest.navigationPosition, 17, accuracy: 0.1)
        let refused = try await fixture()
        XCTAssertEqual(refused.refusedStop, blocked.heldStop)
        XCTAssertEqual(refused.playbackInfo["guest"], 2)
        XCTAssertEqual(refused.starts["guest"], allowed.starts["guest"])
        XCTAssertEqual(refused.stops["guest"], [firstGuestID])
        XCTAssertEqual(refused.guestReadyTicks, allowed.guestReadyTicks)
        XCTAssertEqual(refused.guestJoins, 2)
        XCTAssertEqual(refused.guestWrites, [])

        _ = try await fixture("retry-refused")
        let retry = Task { await guest.recoverConnection() }
        defer { retry.cancel() }
        let retried = try await waitForReceipt { $0.heldOccurrence != nil }
        XCTAssertEqual(retried.heldOccurrence, occurrences[0].id)
        XCTAssertEqual(retried.heldTicks, 230_000_000)
        _ = try await fixture("release-queue")
        let interruptedStop = try await waitForReceipt { $0.heldStop != nil }
        XCTAssertEqual(interruptedStop.heldStop, blocked.heldStop)
        await owner.perform(.stop)
        _ = try await waitForReceipt { $0.revokedOccurrence == occurrences[0].id }
        try await Task.sleep(for: .milliseconds(250))
        _ = try await fixture("accept-stop")
        await retry.value
        XCTAssertTrue(guest.pausedVideoHandoffBlocked)
        XCTAssertFalse(guest.isReconnecting)
        XCTAssertEqual(guest.selection?.id, secondGuestSelection.id)
        XCTAssertNil(secondGuest.player.currentItem)
        let revoked = try await fixture()
        XCTAssertEqual(revoked.approvedTargets, [successorID, originalID, originalID])
        XCTAssertEqual(revoked.playbackInfo["guest"], 2)
        XCTAssertEqual(revoked.starts["guest"], allowed.starts["guest"])
        XCTAssertEqual(revoked.stops["guest"], [firstGuestID, secondGuestID])
        XCTAssertEqual(revoked.guestReadyTicks, allowed.guestReadyTicks)
        XCTAssertEqual(revoked.guestJoins, 3)
        XCTAssertEqual(revoked.guestWrites, [])

        await guest.leave()
        await owner.leave()
        await secondGuest.stopAndWaitForReporting()
        await lastOwner.stopAndWaitForReporting()
        let final = try await fixture()
        XCTAssertEqual(final.stops["guest"], [firstGuestID, secondGuestID])
        XCTAssertEqual(final.starts["guest"], allowed.starts["guest"])
        XCTAssertEqual(final.edlRequests, 0)
        XCTAssertEqual(final.transcodeRequests, 0)
    }
    #endif

    private func sessions() async throws -> (ServerSession, ServerSession) {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_LIVE_JELLYFIN_URL"] else {
            throw XCTSkip("Set MOONFIN_LIVE_JELLYFIN_URL to run the live SyncPlay integration test.")
        }
        let url = try XCTUnwrap(URL(string: address))
        guard url.host() == "127.0.0.1" || url.host() == "localhost" else {
            throw PlaybackFailure("The SyncPlay integration fixture must run on loopback.")
        }
        let user = try XCTUnwrap(environment["MOONFIN_LIVE_JELLYFIN_USER"])
        let password = try XCTUnwrap(environment["MOONFIN_LIVE_JELLYFIN_PASSWORD"])
        let host = try await MediaServer.signIn(
            baseURL: url, kind: .jellyfin, username: user, password: password,
            deviceID: "moonfin-syncplay-host-\(UUID())"
        )
        let guest = try await MediaServer.signIn(
            baseURL: url, kind: .jellyfin, username: environment["MOONFIN_LIVE_SYNCPLAY_GUEST"] ?? user,
            password: environment["MOONFIN_LIVE_SYNCPLAY_GUEST_PASSWORD"] ?? password,
            deviceID: "moonfin-syncplay-guest-\(UUID())"
        )
        return (host, guest)
    }

    @MainActor
    private func player(for item: MediaItem, session: ServerSession, selection: SyncPlaySelection) -> NativePlayerSession {
        NativePlayerSession(request: PlaybackRequest(
            title: item.name, itemID: item.id, serverURL: session.baseURL,
            userID: session.userID, authorization: session.authorization, accessToken: session.token,
            usesJellyfinEDL: false, resumeTicks: SyncPlayTime.ticks(selection.position),
            runtimeTicks: item.runtimeTicks, deviceID: session.deviceID, serverKind: .jellyfin
        ), startsPaused: true)
    }

    @MainActor
    private func eventually(_ description: String, until matches: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(20)
        while clock.now < deadline {
            if matches() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw PlaybackFailure(description)
    }
}
