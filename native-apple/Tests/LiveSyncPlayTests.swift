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
            baseURL: url, kind: .jellyfin, username: user, password: password,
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
