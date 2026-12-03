import AVFoundation
import Foundation
import XCTest
@testable import MoonfinNative

final class LivePlexWatchPartyTests: XCTestCase {
    // Flutter PlexPlaybackApi returns a client-defined PlaySessionId. The pinned
    // Plex companion accepts and acknowledges it as the authenticated member's session.
    @MainActor
    func testTwoPlexMembersPlayAndPauseWithTheirResolvedSessions() async throws {
        let pms = try fixtureURL("MOONFIN_PLEX_PARTY_PMS")
        let companion = try PlexMoonbaseEndpoint(fixtureURL("MOONFIN_PLEX_PARTY_COMPANION").absoluteString)
        let hostServer = server(pms, user: "Host", id: "1")
        let guestServer = server(pms, user: "Guest", id: "2")
        let host = MoonbaseWatchPartyCoordinator(client: .init(server: hostServer, companion: companion))
        let guest = MoonbaseWatchPartyCoordinator(client: .init(server: guestServer, companion: companion))
        await host.checkAvailability()
        await guest.checkAvailability()
        XCTAssertTrue(host.available)
        XCTAssertTrue(guest.available)

        try await host.create()
        let postedChat = await host.sendChat("Ready for the party")
        XCTAssertTrue(postedChat)
        let roomID = try XCTUnwrap(host.room?.id)
        let movie = try await hostServer.item("100")
        await host.stage(movie)
        XCTAssertEqual(host.room?.selectedContentID, "100")
        try await guest.join(.room(roomID))
        XCTAssertTrue(host.room?.isHost == true)
        XCTAssertFalse(guest.room?.isHost ?? true)

        // The first Events request contains a snapshot and omits historical commands.
        await host.startPlayback()
        let hostMonitor = Task { await host.monitor(host.monitorID) }
        let guestMonitor = Task { await guest.monitor(guest.monitorID) }
        defer { hostMonitor.cancel(); guestMonitor.cancel() }
        try await wait("The companion did not publish the staged title to both members.") {
            host.playbackSelection != nil && guest.playbackSelection != nil
        }
        let hostSelection = try XCTUnwrap(host.playbackSelection)
        let guestSelection = try XCTUnwrap(guest.playbackSelection)
        XCTAssertEqual(hostSelection.id, guestSelection.id)
        let guestMovie = try await guestServer.item(guestSelection.contentID)
        let hostPlayer = player(movie, on: hostServer)
        let guestPlayer = player(guestMovie, on: guestServer)
        let hostParty = MoonbaseWatchPartyPlayer(coordinator: host, selection: hostSelection)
        let guestParty = MoonbaseWatchPartyPlayer(coordinator: guest, selection: guestSelection)
        let hostFollow = Task { await hostParty.follow(hostPlayer) }
        let guestFollow = Task { await guestParty.follow(guestPlayer) }
        defer {
            hostFollow.cancel()
            guestFollow.cancel()
            hostPlayer.stop()
            guestPlayer.stop()
        }

        try await wait("The companion did not acknowledge both Plex sessions.") {
            hostParty.attached && guestParty.attached
        }
        let hostSession = try XCTUnwrap(hostPlayer.resolvedPlaySessionID)
        let guestSession = try XCTUnwrap(guestPlayer.resolvedPlaySessionID)
        XCTAssertNotEqual(hostSession, guestSession)
        XCTAssertEqual(host.room?.attachedSessionID, hostSession)
        XCTAssertEqual(guest.room?.attachedSessionID, guestSession)
        XCTAssertTrue(hostParty.canControl)
        XCTAssertFalse(guestParty.canControl)

        try await wait("Both players did not report ready from the initial snapshot.", timeout: .seconds(6)) {
            host.room?.playbackState == "playing" && guest.room?.playbackState == "playing"
        }
        try await wait("Both AVPlayers did not advance after the companion's play command.") {
            hostParty.playing && guestParty.playing &&
                hostPlayer.navigationPosition > 0.3 && guestPlayer.navigationPosition > 0.3
        }
        hostParty.request(.pause)
        try await wait("The host's pause did not reach both AVPlayers.") {
            host.room?.playbackState == "paused" && guest.room?.playbackState == "paused" &&
                hostPlayer.player.timeControlStatus == .paused && guestPlayer.player.timeControlStatus == .paused
        }
        try await waitForTimeline(on: pms, hostSession: hostSession, guestSession: guestSession)
        try await wait("The guest did not receive chat history from the pinned companion.") {
            guest.conversation.entries.contains { $0.displayName == "Host" && $0.text == "Ready for the party" }
        }
        let postedReaction = await guest.sendReaction(.popcorn)
        XCTAssertTrue(postedReaction)
        try await wait("The host did not receive the guest’s reaction from the pinned companion.") {
            host.conversation.latestReaction?.displayName == "Guest" && host.conversation.latestReaction?.kind == .popcorn
        }

        await guest.leave()
        await host.leave(close: true)
    }

    private func fixtureURL(_ name: String) throws -> URL {
        guard let address = ProcessInfo.processInfo.environment[name] else {
            throw XCTSkip("Launch the pinned Plex companion integration fixture and set \(name).")
        }
        let url = try XCTUnwrap(URL(string: address))
        guard url.host() == "127.0.0.1" else { throw PlaybackFailure("Plex party fixtures must run on loopback.") }
        return url
    }

    private func server(_ pms: URL, user: String, id: String) -> MediaServer {
        MediaServer(session: ServerSession(
            baseURL: pms, serverName: "Plex Watch Party Fixture", kind: .plex, userID: id,
            userName: user, token: "pms-\(user.lowercased())", deviceID: "moonfin-party-\(id)",
            plexHome: .init(cloudToken: "cloud-\(id)", serverIdentifier: "fixture-machine")
        ))
    }

    @MainActor
    private func player(_ movie: MediaItem, on server: MediaServer) -> NativePlayerSession {
        let session = server.session
        return NativePlayerSession(request: PlaybackRequest(
            title: movie.name, itemID: movie.id, serverURL: session.baseURL, userID: session.userID,
            authorization: session.authorization, accessToken: session.token, usesJellyfinEDL: false,
            runtimeTicks: movie.runtimeTicks, deviceID: session.deviceID, serverKind: .plex
        ), startsPaused: true)
    }

    @MainActor
    private func wait(_ message: String, timeout: Duration = .seconds(12), until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        repeat {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        throw PlaybackFailure(message)
    }

    private func waitForTimeline(on pms: URL, hostSession: String, guestSession: String) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        repeat {
            let (data, _) = try await URLSession.shared.data(from: pms.appendingPathComponent("fixture-timeline"))
            let sessions = try JSONDecoder().decode([String: [String]].self, from: data)
            if sessions["pms-host"]?.contains(hostSession) == true,
               sessions["pms-guest"]?.contains(guestSession) == true { return }
            try await Task.sleep(for: .milliseconds(200))
        } while ContinuousClock.now < deadline
        XCTFail("Plex timeline did not see the same distinct sessions acknowledged by the companion.")
    }
}
