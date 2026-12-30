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
        await owner.perform(.pause)
        try await eventually("The owner and guest deliberately paused") {
            owner.group?.state == .paused && guest.group?.state == .paused && first.player.rate == 0 && second.player.rate == 0
        }
        await owner.perform(.seek(8))
        try await eventually("Both players parked on original source time eight") {
            owner.group?.state == .paused && guest.group?.state == .paused
                && abs(first.navigationPosition - 8) < 0.1 && abs(second.navigationPosition - 8) < 0.1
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
        try await eventually("The actual guest socket was interrupted and native recovery began") { guest.isReconnecting }
        await owner.perform(.seek(17))
        try await eventually("Only the uninterrupted host reached and parked at original time seventeen") {
            owner.group?.state == .paused && first.player.rate == 0 && abs(first.navigationPosition - 17) < 0.1
        }
        XCTAssertEqual(second.navigationPosition, 8, accuracy: 0.1)
        _ = try await signal("allow-connect")

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(4)
        var held = try await signal()
        while held.heldOccurrence == nil, clock.now < deadline {
            try await clock.sleep(for: .milliseconds(75))
            held = try await signal()
        }
        XCTAssertTrue(held.acknowledgedPausedRejoin)
        XCTAssertEqual(held.heldOccurrence, occurrences[1].id)
        XCTAssertEqual(held.heldTicks, 170_000_000)
        XCTAssertEqual(held.guestJoins, 1)
        try await Task.sleep(for: .milliseconds(650))
        await guest.perform(.seek(32))
        await guest.perform(.play)
        XCTAssertTrue(guest.isReconnecting)
        XCTAssertEqual(second.navigationPosition, 8, accuracy: 0.1)
        XCTAssertEqual(second.player.rate, 0)
        let beforeAuthority = try await signal()
        XCTAssertTrue(beforeAuthority.guestReadyTicks.isEmpty)
        XCTAssertTrue(beforeAuthority.guestWrites.isEmpty)
        XCTAssertTrue(beforeAuthority.stops.isEmpty)
        XCTAssertEqual(beforeAuthority.starts, baseline.starts)

        _ = try await signal("release-queue")
        try await eventually("The same held guest applied the confirmed paused original clock") {
            !guest.isReconnecting && guest.group?.state == .paused
                && second.player.rate == 0 && abs(second.navigationPosition - 17) < 0.1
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
        XCTAssertEqual(Double(readyTicks), 170_000_000, accuracy: 500_000)
        XCTAssertEqual(guest.selection?.id, secondSelection.id)
        XCTAssertEqual(guest.queue?.items, occurrences)
        XCTAssertTrue(second.player.currentItem === nativeItem)
        XCTAssertEqual(second.resolvedPlaySessionID, guestPlaybackID)
        XCTAssertEqual(confirmed.playbackInfo, baseline.playbackInfo)
        XCTAssertEqual(confirmed.starts, baseline.starts)
        XCTAssertTrue(confirmed.stops.isEmpty)
        XCTAssertTrue(confirmed.guestWrites.isEmpty)

        await owner.perform(.play)
        try await eventually("The host's subsequent authorized Unpause resumed both same Original sessions") {
            first.player.rate == 1 && second.player.rate == 1
                && first.navigationPosition > 17.2 && second.navigationPosition > 17.2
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
