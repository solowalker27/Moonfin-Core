import AVFoundation
import AudioToolbox
import XCTest

#if os(iOS)
import UIKit

final class SiloPlaybackUITests: XCTestCase {
    @MainActor
    func testSiloWatchTogetherHostStartsFixedHLSAndAcknowledgesTheAuthoritativeSourceClock() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_WATCH_TOGETHER_PLAYBACK_FIXTURE_URL"],
              let address = URL(string: input), address.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the local HLS Silo Watch Together playback fixture.")
        }
        continueAfterFailure = false
        let app = openSiloRoomPlayer(at: address)
        let open = app.buttons["silo.watchTogether.open"]
        let start = app.buttons["silo.watchTogether.start"]
        let room = app.navigationBars["Watch Together"]
        struct Receipt: Decodable {
            struct Start: Decodable, Equatable { let file: String; let profile: String; let position: Double }
            struct Sample: Decodable {
                let sessionID: String
                let position: Double
                let command: String
                enum CodingKeys: String, CodingKey {
                    case sessionID = "session_id", position = "position_seconds", command = "command_id"
                }
            }
            let hostID: String
            let roomStarts: [String]
            let playbackStarts: [Start]
            let attached: [String]
            let readySample: Sample?
            let progressSample: Sample?
            let stopSamples: [Double?]
            let media: [String]
            let rejected: [String]
            let foreignCommand: Bool
            let clockSamples: Int
        }
        func receipt() async throws -> Receipt {
            let path = address.appendingPathComponent("fixture/watch-together-playback")
            let (data, _) = try await URLSession.shared.data(from: path)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        let closePlayer = app.buttons["silo.watchTogether.player.close"]

        var playing = try await receipt()
        for _ in 0..<54 where playing.progressSample == nil {
            try await Task.sleep(for: .milliseconds(300))
            playing = try await receipt()
        }
        let ready = try XCTUnwrap(playing.readySample, "The actual HLS seek must complete before acknowledging readiness.")
        let progress = try XCTUnwrap(playing.progressSample, "The room’s play command must advance the HLS timebase.")
        XCTAssertEqual(playing.roomStarts, [playing.hostID])
        XCTAssertEqual(playing.playbackStarts, [.init(file: "edition-premiere", profile: "fixture-family", position: 0)])
        XCTAssertEqual(playing.attached, ["room-profile-playback"])
        XCTAssertEqual(ready.sessionID, playing.attached.first)
        XCTAssertEqual(ready.command, "initial-seek")
        XCTAssertEqual(ready.position, 45, accuracy: 0.4)
        XCTAssertEqual(progress.command, "authoritative-play")
        XCTAssertGreaterThan(progress.position, 45.35)
        XCTAssertTrue(playing.foreignCommand)
        XCTAssertGreaterThan(playing.clockSamples, 0)
        XCTAssertFalse(playing.media.isEmpty)
        XCTAssertTrue(playing.rejected.isEmpty)

        if !closePlayer.exists { app.windows.firstMatch.tap() }
        tap(closePlayer)
        var stopped = try await receipt()
        for _ in 0..<28 where stopped.stopSamples.isEmpty {
            try await Task.sleep(for: .milliseconds(250))
            stopped = try await receipt()
        }
        XCTAssertEqual(stopped.stopSamples.count, 1, "Closing must release exactly the accepted profile playback session.")
        let finalPosition = try XCTUnwrap(stopped.stopSamples.first ?? nil)
        XCTAssertGreaterThanOrEqual(finalPosition, 45)
        if !room.exists { tap(open) }
        tap(app.buttons["silo.watchTogether.end"])
        tap(app.alerts["End Room?"].buttons["End Room"])
        let join = app.buttons["silo.watchTogether.join"]
        XCTAssertTrue(join.waitForExistence(timeout: 12))
        type("JOIN1234", into: app.textFields["silo.watchTogether.code"])
        tap(join)
        XCTAssertTrue(app.staticTexts["Remote Host"].waitForExistence(timeout: 15))
        XCTAssertFalse(start.exists, "A staged guest room must have no host Start action.")
        let guest = try await receipt()
        XCTAssertEqual(guest.roomStarts, [guest.hostID])
        XCTAssertEqual(guest.playbackStarts.count, 1)
        XCTAssertTrue(guest.rejected.isEmpty)
    }

    @MainActor
    func testSiloWatchTogetherHostPausesSeeksAndResumesTheRoomPlayer() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_ROOM_TRANSPORT_FIXTURE_URL"],
              let address = URL(string: input), address.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the local Silo Watch Together transport fixture.")
        }
        continueAfterFailure = false
        let app = openSiloRoomPlayer(at: address)
        let status = app.staticTexts["silo.watchTogether.player.status"]
        let transport = app.buttons["silo.watchTogether.player.transport"]
        let position = app.sliders["silo.watchTogether.player.position"]
        struct Receipt: Decodable {
            struct Request: Decodable {
                let action: String
                let position: Double
                let paused: Bool
                enum CodingKeys: String, CodingKey {
                    case action, position = "position_seconds", paused = "is_paused"
                }
            }
            let transportRequests: [Request]
            let appliedRequests: [String]
            let rejected: [String]
        }
        func readReceipt() async throws -> Receipt {
            let path = address.appendingPathComponent("fixture/watch-together-playback")
            let (data, _) = try await URLSession.shared.data(from: path)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        XCTAssertTrue(transport.waitForExistence(timeout: 15), "An attached host must be able to pause room playback.")
        XCTAssertTrue(transport.wait(for: \.isEnabled, toEqual: true, timeout: 15))
        XCTAssertEqual(transport.label, "Pause")

        tap(transport)
        XCTAssertTrue(status.wait(for: \.label, toEqual: "Room Paused", timeout: 12))
        XCTAssertTrue(position.waitForExistence(timeout: 5))
        XCTAssertTrue(position.isEnabled)
        position.adjust(toNormalizedSliderPosition: 0.47)
        let jump = app.buttons["silo.watchTogether.player.jump"]
        XCTAssertTrue(jump.wait(for: \.isEnabled, toEqual: true, timeout: 6))
        let previewPosition = try XCTUnwrap(position.value as? String)
        let preview = try await readReceipt()
        XCTAssertEqual(preview.transportRequests.map(\.action), ["pause"], "Previewing a position must not seek the room.")
        tap(jump)
        var sought = try await readReceipt()
        for _ in 0..<30 where !sought.appliedRequests.contains("room-seek") {
            try await Task.sleep(for: .milliseconds(200))
            sought = try await readReceipt()
        }
        XCTAssertEqual(sought.transportRequests.map(\.action), ["pause", "seek"])
        XCTAssertTrue(sought.appliedRequests.contains("room-seek"))
        XCTAssertTrue(transport.wait(for: \.isEnabled, toEqual: true, timeout: 12))
        XCTAssertEqual(transport.label, "Play")
        tap(transport)
        XCTAssertTrue(status.wait(for: \.label, toEqual: "Room Playback", timeout: 12))

        var receipt = try await readReceipt()
        for _ in 0..<30 where receipt.appliedRequests.count != 3 {
            try await Task.sleep(for: .milliseconds(200))
            receipt = try await readReceipt()
        }
        XCTAssertEqual(receipt.transportRequests.map(\.action), ["pause", "seek", "play"])
        XCTAssertEqual(receipt.transportRequests.map(\.paused), [false, true, true])
        let seek = try XCTUnwrap(receipt.transportRequests.first { $0.action == "seek" })
        let play = try XCTUnwrap(receipt.transportRequests.first { $0.action == "play" })
        XCTAssertGreaterThan(seek.position, 40)
        XCTAssertLessThan(seek.position, 65)
        XCTAssertEqual(previewPosition, Duration.seconds(seek.position).formatted(.time(pattern: .hourMinuteSecond)))
        XCTAssertEqual(play.position, seek.position, accuracy: 0.01)
        XCTAssertEqual(receipt.appliedRequests, ["room-pause", "room-seek", "room-play"])
        XCTAssertTrue(receipt.rejected.isEmpty)
        let close = app.buttons["silo.watchTogether.player.close"]
        if !close.exists { app.windows.firstMatch.tap() }
        tap(close)
    }

    @MainActor
    func testSiloWatchTogetherHostStopsPlaybackAndReturnsToTheSameLobby() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_ROOM_STOP_FIXTURE_URL"],
              let address = URL(string: input), address.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated Silo Watch Together Stop fixture.")
        }
        continueAfterFailure = false
        let app = openSiloRoomPlayer(at: address)
        let stop = app.buttons["silo.watchTogether.player.stop"]
        XCTAssertTrue(stop.waitForExistence(timeout: 12), "The host must be able to stop playback and keep the room open.")
        XCTAssertEqual(stop.label, "Back to Lobby")
        tap(stop)

        let start = app.buttons["silo.watchTogether.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 15), "Silo kept the staged edition available to replay.")
        XCTAssertTrue(start.wait(for: \.isEnabled, toEqual: true, timeout: 15))
        XCTAssertTrue(app.staticTexts["Remote Guest"].exists)
        let roomCode = app.descendants(matching: .any)["silo.watchTogether.roomCode"].firstMatch
        XCTAssertEqual(roomCode.value as? String, "HOST1234")
        XCTAssertFalse(app.buttons["silo.watchTogether.player.close"].exists)

        struct Receipt: Decodable {
            let hostID: String
            let roomStops: [String]
            let stopSamples: [Double?]
            let ended: [String]
            let rejected: [String]
        }
        let url = address.appendingPathComponent("fixture/watch-together-playback")
        let (data, _) = try await URLSession.shared.data(from: url)
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        XCTAssertEqual(receipt.roomStops, [receipt.hostID])
        XCTAssertEqual(receipt.stopSamples.count, 1)
        XCTAssertTrue(receipt.ended.isEmpty)
        XCTAssertTrue(receipt.rejected.isEmpty)
    }

    @MainActor
    func testSiloWatchTogetherHostChoosesGuestPlaybackPolicyAndGuestsCannotEdit() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_GUEST_POLICY_FIXTURE_URL"],
              let address = URL(string: input), address.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated Silo guest playback policy fixture.")
        }
        continueAfterFailure = false
        let app = signIntoCredentialFixture(at: address)
        tap(app.buttons["silo.watchTogether.open"])
        tap(app.buttons["silo.watchTogether.create"])
        XCTAssertTrue(app.staticTexts["Remote Guest"].waitForExistence(timeout: 15))
        let toggle = app.switches["silo.watchTogether.guestPolicy"]
        if !toggle.exists { app.swipeUp() }
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), "The stock room host must have the guest play and pause switch.")
        XCTAssertEqual(toggle.label, "Guests can play and pause")
        XCTAssertEqual(toggle.value as? String, "0")
        func tapSwitch() {
            XCTAssertTrue(toggle.wait(for: \.isEnabled, toEqual: true, timeout: 8))
            let control = toggle.switches.firstMatch
            if control.exists && control.isHittable {
                control.tap()
            } else {
                toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
            }
        }
        tapSwitch()
        let granted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: toggle)
        XCTAssertEqual(XCTWaiter.wait(for: [granted], timeout: 8), .completed)
        tapSwitch()
        let revoked = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "0"), object: toggle)
        XCTAssertEqual(XCTWaiter.wait(for: [revoked], timeout: 8), .completed)

        tap(app.buttons["silo.watchTogether.end"])
        tap(app.alerts["End Room?"].buttons["End Room"])
        let join = app.buttons["silo.watchTogether.join"]
        XCTAssertTrue(join.waitForExistence(timeout: 12))
        type("JOIN1234", into: app.textFields["silo.watchTogether.code"])
        tap(join)
        XCTAssertTrue(app.staticTexts["Remote Host"].waitForExistence(timeout: 15))
        XCTAssertFalse(toggle.exists)

        struct Receipt: Decodable {
            struct Request: Decodable, Equatable { let room: String; let policy: String }
            let hostID: String
            let policy: String
            let policyRequests: [Request]
            let rejected: [String]
        }
        let path = address.appendingPathComponent("fixture/watch-together-policy")
        let (data, _) = try await URLSession.shared.data(from: path)
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        XCTAssertEqual(receipt.policyRequests, [.init(room: receipt.hostID, policy: "guest_play_pause"),
                                                .init(room: receipt.hostID, policy: "host_only")])
        XCTAssertEqual(receipt.policy, "host_only")
        XCTAssertTrue(receipt.rejected.isEmpty)
    }

    @MainActor
    func testSiloWatchTogetherHostSuggestsOneCanonicalMovieAndGuestReceivesRoomUpdates() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_ROOM_SUGGESTIONS_FIXTURE_URL"],
              let address = URL(string: input), address.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated stock Silo vote-lobby suggestion fixture.")
        }
        continueAfterFailure = false

        let host = signIntoCredentialFixture(at: address)
        joinFixtureVoteRoom(host)
        let suggest = host.buttons["silo.watchTogether.suggest"]
        if !suggest.exists { host.swipeUp() }
        XCTAssertTrue(suggest.waitForExistence(timeout: 12), "A host reopening a vote lobby needs a native movie suggestion action.")
        XCTAssertTrue(host.staticTexts["Second Page Movie"].waitForExistence(timeout: 8))
        let confirm = selectFixtureMovieSuggestion(in: host)
        tap(confirm)
        tap(host.alerts["Couldn’t Suggest Movie"].buttons["OK"])
        tap(confirm)
        XCTAssertTrue(host.staticTexts["The Long Way Home"].waitForExistence(timeout: 14))
        XCTAssertFalse(confirm.exists, "The picker closes after the authoritative list confirms the proposal.")
        host.terminate()

        let guest = signIntoCredentialFixture(at: address, username: "guest", profileID: "fixture-guest", pin: "2468")
        joinFixtureVoteRoom(guest)
        XCTAssertTrue(guest.staticTexts["The Long Way Home"].waitForExistence(timeout: 12))
        XCTAssertTrue(guest.staticTexts["Second Page Movie"].exists)
        XCTAssertFalse(guest.buttons["silo.watchTogether.suggest"].exists)
        let update = address.appendingPathComponent("fixture/watch-together-peer-suggestion")
        let (_, response) = try await URLSession.shared.data(from: update)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        XCTAssertTrue(guest.staticTexts["Suggested from Another Client"].waitForExistence(timeout: 12))

        struct Receipt: Decodable {
            struct Read: Decodable { let role: String; let cursor: String? }
            struct Submission: Decodable, Equatable {
                let id: UUID
                let contentID: String
                let kind: String
                let title: String
                let subtitle: String
                enum CodingKeys: String, CodingKey {
                    case id = "suggestion_id", contentID = "content_id", kind = "content_type", title, subtitle
                }
            }
            let reads: [Read]
            let submissions: [Submission]
            let acknowledged: [UUID]
            let rejected: [String]
        }
        let endpoint = address.appendingPathComponent("fixture/watch-together-suggestions")
        let (data, _) = try await URLSession.shared.data(from: endpoint)
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        XCTAssertEqual(receipt.submissions.count, 2)
        let draft = try XCTUnwrap(receipt.submissions.first)
        XCTAssertEqual(receipt.submissions.last, draft)
        XCTAssertEqual(draft.contentID, "901")
        XCTAssertEqual(draft.kind, "movie")
        XCTAssertEqual(draft.title, "The Long Way Home")
        XCTAssertEqual(draft.subtitle, "2026")
        XCTAssertEqual(receipt.acknowledged, [draft.id])
        XCTAssertEqual(Set(receipt.reads.filter { $0.cursor == "vote-page-two" }.map(\.role)), ["host", "guest"])
        XCTAssertTrue(receipt.rejected.isEmpty)
    }

    @MainActor
    func testSiloWatchTogetherCreatesVoteRoomAndConfirmsGuestVoteMembership() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_CREATE_VOTE_ROOM_FIXTURE_URL"],
              let address = URL(string: input), address.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the stock Silo vote room fixture.")
        }
        continueAfterFailure = false
        struct Receipt: Decodable {
            struct Creation: Decodable {
                let roomID: UUID
                let mode: String
                enum CodingKeys: String, CodingKey { case roomID = "room_id", mode = "selection_mode" }
            }
            struct Vote: Decodable, Equatable { let role: String; let method: String; let suggestion: UUID }
            struct Read: Decodable { let role: String; let votedIDs: [UUID] }
            let creations: [Creation]
            let acknowledged: [UUID]
            let voteRequests: [Vote]
            let voteConfirmed: [Vote]
            let reads: [Read]
            let rejected: [String]
        }
        func receipt() async throws -> Receipt {
            let url = address.appendingPathComponent("fixture/watch-together-suggestions")
            let (data, _) = try await URLSession.shared.data(from: url)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func confirmVote() async throws {
            let url = address.appendingPathComponent("fixture/watch-together-confirm-vote")
            let (_, response) = try await URLSession.shared.data(from: url)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        }
        func waitForRequests(_ count: Int) async throws -> Receipt {
            var state = try await receipt()
            for _ in 0..<25 where state.voteRequests.count != count {
                try await Task.sleep(for: .milliseconds(200))
                state = try await receipt()
            }
            XCTAssertEqual(state.voteRequests.count, count)
            return state
        }

        let host = signIntoCredentialFixture(at: address)
        tap(host.buttons["silo.watchTogether.open"])
        let mode = host.descendants(matching: .any)["silo.watchTogether.create.mode"].firstMatch
        XCTAssertTrue(mode.waitForExistence(timeout: 12), "A capable stock Silo server must expose a vote-room creation choice.")
        let selectedMode = [mode.label, mode.value as? String].compactMap { $0 }.joined(separator: " ")
        XCTAssertTrue(selectedMode.contains("Host Picks") || host.staticTexts["Host Picks"].exists,
                      "Host Picks stays the default choice.")
        tap(mode)
        tap(host.buttons["Vote on Movies"])
        tap(host.buttons["silo.watchTogether.create"])
        XCTAssertTrue(host.staticTexts["No movies suggested yet"].waitForExistence(timeout: 12))
        tap(selectFixtureMovieSuggestion(in: host))
        XCTAssertTrue(host.staticTexts["The Long Way Home"].waitForExistence(timeout: 14))
        let created = try await receipt()
        XCTAssertEqual(created.creations.count, 1)
        XCTAssertEqual(created.creations.first?.mode, "vote")
        let suggestion = try XCTUnwrap(created.acknowledged.first)
        XCTAssertEqual(created.acknowledged.count, 1)
        host.terminate()

        let guest = signIntoCredentialFixture(at: address, username: "guest", profileID: "fixture-guest", pin: "2468")
        joinFixtureVoteRoom(guest)
        let vote = guest.buttons["silo.watchTogether.vote.\(suggestion.uuidString.lowercased())"]
        XCTAssertTrue(vote.waitForExistence(timeout: 12))
        XCTAssertEqual(vote.label, "Vote")
        tap(vote)
        let adding = try await waitForRequests(1)
        XCTAssertEqual(adding.voteRequests, [.init(role: "guest", method: "POST", suggestion: suggestion)])
        XCTAssertTrue(adding.voteConfirmed.isEmpty)
        XCTAssertEqual(vote.label, "Vote", "The button keeps the last confirmed membership until Silo responds.")
        XCTAssertFalse(vote.isEnabled)
        try await confirmVote()
        XCTAssertTrue(vote.wait(for: \.label, toEqual: "Remove Vote", timeout: 10))
        XCTAssertTrue(guest.staticTexts["1 vote"].exists)
        XCTAssertTrue(vote.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        tap(vote)
        let removing = try await waitForRequests(2)
        XCTAssertEqual(removing.voteRequests.last, .init(role: "guest", method: "DELETE", suggestion: suggestion))
        XCTAssertEqual(removing.voteConfirmed.count, 1)
        XCTAssertEqual(vote.label, "Remove Vote")
        try await confirmVote()
        XCTAssertTrue(vote.wait(for: \.label, toEqual: "Vote", timeout: 10))
        XCTAssertFalse(guest.staticTexts["1 vote"].exists)
        let final = try await receipt()
        XCTAssertEqual(final.voteConfirmed, final.voteRequests)
        let guestReads = final.reads.filter { $0.role == "guest" }
        XCTAssertTrue(guestReads.contains { $0.votedIDs == [suggestion] })
        XCTAssertEqual(guestReads.last?.votedIDs, [])
        XCTAssertTrue(final.rejected.isEmpty)
    }

    @MainActor
    func testSiloWatchTogetherPicksSuggestionWithoutAutoplay() async throws {
        try await verifyPickingSiloSuggestion(denied: false)
    }

    @MainActor
    func testSiloWatchTogetherPicksSuggestionWhenStagingIsDenied() async throws {
        try await verifyPickingSiloSuggestion(denied: true)
    }

    @MainActor
    private func verifyPickingSiloSuggestion(denied: Bool) async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_PICK_SUGGESTION_FIXTURE_URL"],
              let address = URL(string: input), address.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated stock Silo suggestion staging fixture.")
        }
        continueAfterFailure = false
        let suggestion = "5a1189ef-831e-4428-9caf-1a5dc42f331e"
        let action = "silo.watchTogether.pick.\(suggestion)"

        if !denied {
            let guest = signIntoCredentialFixture(at: address, username: "guest", profileID: "fixture-guest", pin: "2468")
            joinFixtureVoteRoom(guest)
            XCTAssertTrue(guest.staticTexts["The Long Way Home"].waitForExistence(timeout: 12))
            XCTAssertEqual(guest.buttons["silo.watchTogether.vote.\(suggestion)"].label, "Remove Vote")
            XCTAssertFalse(guest.buttons[action].exists, "A guest can vote but cannot choose the room title.")
            guest.terminate()
        }

        let host = signIntoCredentialFixture(at: address)
        joinFixtureVoteRoom(host)
        let pick = host.buttons[action]
        XCTAssertTrue(pick.waitForExistence(timeout: 12), "A host must be able to stage an existing movie suggestion.")
        if !pick.isHittable { host.swipeUp() }
        if denied {
            let (_, reply) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/watch-together-deny-stage"))
            XCTAssertEqual((reply as? HTTPURLResponse)?.statusCode, 204)
        }
        tap(pick)
        let editions = host.descendants(matching: .any)["silo.watchTogether.stage.edition"].firstMatch
        XCTAssertTrue(editions.waitForExistence(timeout: 12))
        tap(editions)
        tap(host.buttons["Premiere"])
        tap(host.buttons["silo.watchTogether.stage.confirm"])

        let start = host.buttons["silo.watchTogether.start"]
        let selection = host.descendants(matching: .any)["silo.watchTogether.selection"].firstMatch
        if denied {
            tap(host.alerts["Couldn’t Stage Title"].buttons["OK"])
            XCTAssertFalse(start.exists)
            XCTAssertFalse(selection.exists)
            XCTAssertFalse(pick.exists, "Only the confirmed Host Picks mode remains after a rejected stage.")
        } else {
            XCTAssertTrue(selection.waitForExistence(timeout: 12))
            let staged = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "The Long Way Home · Premiere"), object: selection)
            XCTAssertEqual(XCTWaiter.wait(for: [staged], timeout: 12), .completed)
            XCTAssertTrue(start.exists, "The host can explicitly start the staged title.")
        }
        let status = host.descendants(matching: .any)["silo.watchTogether.status"].firstMatch
        XCTAssertEqual(status.value as? String, "Lobby")
        let roomCode = host.descendants(matching: .any)["silo.watchTogether.roomCode"].firstMatch
        XCTAssertEqual(roomCode.value as? String, "VOTE1234")
        XCTAssertFalse(host.buttons["silo.watchTogether.player.close"].exists)

        struct Receipt: Decodable {
            struct Write: Decodable, Equatable {
                let action: String
                let room: UUID
                let generation: Int
                let body: [String: String]
            }
            struct Row: Decodable {
                let id: String
                let count: Int
                enum CodingKeys: String, CodingKey { case id, count = "vote_count" }
            }
            let room: UUID
            let mode: String
            let generation: Int
            let revision: Int
            let selected: [String: String]?
            let writes: [Write]
            let rows: [Row]
            let guestVotes: [String]
            let rejected: [String]
        }
        let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/watch-together-pick"))
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        let expectedEdition = ["content_id": "901", "file_id": "392"]
        XCTAssertEqual(receipt.writes, [
            .init(action: "selection-mode", room: receipt.room, generation: 11, body: ["selection_mode": "host_pick"]),
            .init(action: "staged-selection", room: receipt.room, generation: 12, body: expectedEdition),
        ])
        XCTAssertEqual(receipt.mode, "host_pick")
        XCTAssertEqual(receipt.generation, denied ? 12 : 13)
        XCTAssertEqual(receipt.revision, 7)
        XCTAssertEqual(receipt.selected, denied ? nil : expectedEdition)
        XCTAssertEqual(receipt.rows.count, 2)
        XCTAssertEqual(receipt.rows.first(where: { $0.id == suggestion })?.count, 1)
        XCTAssertEqual(receipt.guestVotes, [suggestion])
        XCTAssertTrue(receipt.rejected.isEmpty)
    }

    @MainActor
    func testSiloWatchTogetherHostConfirmsRemovalAndReconcilesAnUncertainReply() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_REMOVE_SUGGESTION_FIXTURE_URL"],
              let address = URL(string: input), address.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated stock Silo suggestion removal fixture.")
        }
        continueAfterFailure = false
        let removed = "5a1189ef-831e-4428-9caf-1a5dc42f331e"
        let retained = "5a1189ef-831e-4428-9caf-1a5dc42f331f"
        let removalID = "silo.watchTogether.remove.\(removed)"
        let retainedRemovalID = "silo.watchTogether.remove.\(retained)"
        let retainedVoteID = "silo.watchTogether.vote.\(retained)"

        struct Receipt: Decodable {
            struct Write: Decodable, Equatable { let room: UUID; let role: String; let suggestion: String }
            struct Row: Decodable {
                let id: String
                let count: Int
                enum CodingKeys: String, CodingKey { case id, count = "vote_count" }
            }
            let room: UUID
            let writes: [Write]
            let heldReads: Int
            let rows: [Row]
            let votes: [String: [String]]
            let voteRequests: [String]
            let rejected: [String]
        }
        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/watch-together-removal"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        let host = signIntoCredentialFixture(at: address)
        joinFixtureVoteRoom(host)
        let remove = host.buttons[removalID]
        XCTAssertTrue(remove.waitForExistence(timeout: 12), "Only the room host should see an action to remove this suggestion.")
        if !remove.isHittable { host.swipeUp() }
        tap(remove)
        let confirm = host.alerts["Remove Suggestion?"]
        XCTAssertTrue(confirm.staticTexts["Existing Suggestion"].waitForExistence(timeout: 6))
        tap(confirm.buttons["Cancel"])
        let canceled = try await receipt()
        XCTAssertTrue(canceled.writes.isEmpty)
        XCTAssertEqual(canceled.rows.count, 2)

        tap(remove)
        tap(confirm.buttons["Remove Suggestion"])
        let failure = host.alerts["Watch Together Error"]
        tap(failure.buttons["OK"])
        let retry = host.buttons["Retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        let queued = try await receipt()
        XCTAssertEqual(queued.writes, [.init(room: queued.room, role: "host", suggestion: removed)])
        XCTAssertGreaterThan(queued.heldReads, 0)
        let remainingVote = host.buttons[retainedVoteID]
        let remainingRemoval = host.buttons[retainedRemovalID]
        XCTAssertTrue(remainingVote.exists)
        XCTAssertTrue(remainingRemoval.exists)
        XCTAssertFalse(remainingVote.isEnabled)
        XCTAssertFalse(remainingRemoval.isEnabled)

        let release = address.appendingPathComponent("fixture/watch-together-release-removal-list")
        let (_, reply) = try await URLSession.shared.data(from: release)
        XCTAssertEqual((reply as? HTTPURLResponse)?.statusCode, 204)
        tap(retry)
        XCTAssertTrue(remove.waitForNonExistence(timeout: 12))
        XCTAssertTrue(host.staticTexts["Second Page Movie"].exists)
        XCTAssertTrue(host.buttons[retainedVoteID].wait(for: \.isEnabled, toEqual: true, timeout: 8))
        host.terminate()

        let guest = signIntoCredentialFixture(at: address, username: "guest", profileID: "fixture-guest", pin: "2468")
        joinFixtureVoteRoom(guest)
        XCTAssertTrue(guest.staticTexts["Second Page Movie"].waitForExistence(timeout: 12))
        XCTAssertEqual(guest.buttons[retainedVoteID].label, "Remove Vote")
        XCTAssertFalse(guest.staticTexts["Existing Suggestion"].exists)
        XCTAssertFalse(guest.buttons[retainedRemovalID].exists)

        let current = try await receipt()
        XCTAssertEqual(current.writes, queued.writes)
        XCTAssertEqual(current.rows.map(\.id), [retained])
        XCTAssertEqual(current.rows.first?.count, 1)
        XCTAssertEqual(current.votes, [retained: ["guest"]])
        XCTAssertTrue(current.voteRequests.isEmpty)
        XCTAssertTrue(current.rejected.isEmpty)
    }

    @MainActor
    private func joinFixtureVoteRoom(_ app: XCUIApplication) {
        tap(app.buttons["silo.watchTogether.open"])
        type("VOTE1234", into: app.textFields["silo.watchTogether.code"])
        tap(app.buttons["silo.watchTogether.join"])
        XCTAssertTrue(app.staticTexts["Guest"].waitForExistence(timeout: 15))
    }

    @MainActor
    private func selectFixtureMovieSuggestion(in app: XCUIApplication) -> XCUIElement {
        tap(app.buttons["silo.watchTogether.suggest"])
        type("Long", into: app.searchFields["Search Movies"])
        let movie = app.buttons["silo.watchTogether.suggest.movie.901"]
        XCTAssertTrue(movie.waitForExistence(timeout: 12))
        XCTAssertFalse(app.staticTexts["Long Series"].exists)
        tap(movie)
        return app.buttons["silo.watchTogether.suggest.confirm"]
    }

    @MainActor
    func testSiloWatchTogetherOffersExactSharedResumeAndExplicitStartFromBeginning() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_ROOM_RESUME_UI_FIXTURE_URL"],
              let address = URL(string: input), address.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated stock Silo staged-lobby history fixture.")
        }
        continueAfterFailure = false
        let app = prepareStagedSiloRoom(at: address)
        let resume = app.buttons["silo.watchTogether.resume"]
        XCTAssertTrue(resume.waitForExistence(timeout: 15), "The staged host lobby needs a scoped Resume option.")
        XCTAssertTrue(resume.label.contains("0:45"))
        let beginning = app.buttons["silo.watchTogether.start"]
        XCTAssertEqual(beginning.label, "Start from Beginning")

        tap(resume)
        tap(app.alerts["Resume Room Playback?"].buttons["Cancel"])
        tap(beginning)
        tap(app.alerts["Start Room Playback?"].buttons["Cancel"])
        XCTAssertTrue(resume.exists)
        XCTAssertFalse(app.buttons["silo.watchTogether.player.close"].exists)

        struct Receipt: Decodable {
            struct Read: Decodable, Equatable { let room: UUID; let content: [String] }
            let room: UUID
            let reads: [Read]
            let rejected: [String]
        }
        let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/watch-together-resume"))
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        XCTAssertFalse(receipt.reads.isEmpty)
        XCTAssertTrue(receipt.reads.allSatisfy { $0 == .init(room: receipt.room, content: ["movie-fixture"]) })
        XCTAssertTrue(receipt.rejected.isEmpty)
    }

    @MainActor
    private func prepareStagedSiloRoom(at address: URL) -> XCUIApplication {
        let app = signIntoCredentialFixture(at: address)
        let open = app.buttons["silo.watchTogether.open"]
        let room = app.navigationBars["Watch Together"]
        let title = app.navigationBars["Fixture Movie"]
        let library = app.navigationBars["Movies"]
        tap(open)
        tap(app.buttons["silo.watchTogether.create"])
        XCTAssertTrue(app.staticTexts["Remote Guest"].waitForExistence(timeout: 15))
        tap(room.buttons["Done"])
        tap(app.buttons["silo.library.1"])
        tap(app.buttons["silo.title.movie-fixture"])
        tap(app.buttons["silo.watchTogether.stage"])
        tap(app.buttons["silo.watchTogether.stage.edition"])
        tap(app.buttons["Premiere"])
        tap(app.buttons["silo.watchTogether.stage.confirm"])
        XCTAssertTrue(title.waitForExistence(timeout: 12))
        tap(title.buttons.firstMatch)
        if library.exists { tap(library.buttons.firstMatch) }
        tap(open)
        return app
    }

    @MainActor
    private func openSiloRoomPlayer(at address: URL) -> XCUIApplication {
        let app = prepareStagedSiloRoom(at: address)
        let start = app.buttons["silo.watchTogether.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 15), "The connected host needs an explicit room Start after staging.")
        tap(start)
        tap(app.alerts["Start Room Playback?"].buttons["Start"])
        let closePlayer = app.buttons["silo.watchTogether.player.close"]
        XCTAssertTrue(closePlayer.waitForExistence(timeout: 20), app.debugDescription)
        return app
    }

    @MainActor
    func testSiloWatchTogetherShowsPersonalCaptionsOnTheSourceClockAndTurnsThemOff() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_ROOM_CAPTION_UI_FIXTURE_URL"],
              let address = URL(string: input), address.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated stock Silo playback caption fixture.")
        }
        continueAfterFailure = false
        let enable = address.appendingPathComponent("fixture/watch-together-enable-captions")
        let (_, reply) = try await URLSession.shared.data(from: enable)
        XCTAssertEqual((reply as? HTTPURLResponse)?.statusCode, 204)
        let app = openSiloRoomPlayer(at: address)
        let menu = app.buttons["silo.watchTogether.player.subtitles"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10), "The room player must expose its authorized personal caption options.")
        if !menu.isHittable { app.windows.firstMatch.tap() }
        tap(menu)
        XCTAssertFalse(app.buttons["Wrong playback session"].exists)
        tap(app.buttons["Room English"])
        let caption = app.descendants(matching: .any)["silo.watchTogether.player.caption"].firstMatch
        XCTAssertTrue(caption.waitForExistence(timeout: 12))
        XCTAssertEqual(caption.label, "Room English captions")
        if !menu.isHittable { app.windows.firstMatch.tap() }
        tap(menu)
        tap(app.buttons["Off"])
        XCTAssertTrue(caption.waitForNonExistence(timeout: 8))

        struct Receipt: Decodable {
            let captionReads: [Int]
            let transportRequests: [String]
            let rejected: [String]
        }
        let url = address.appendingPathComponent("fixture/watch-together-playback")
        let (data, _) = try await URLSession.shared.data(from: url)
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        XCTAssertEqual(receipt.captionReads, [2])
        XCTAssertTrue(receipt.transportRequests.isEmpty)
        XCTAssertTrue(receipt.rejected.isEmpty)
    }

    @MainActor
    func testSiloWatchTogetherStagesTheConfirmedEditionAndAcknowledgesSameRoomReadiness() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_WATCH_TOGETHER_STAGE_FIXTURE_URL"],
              let address = URL(string: input), address.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated Silo Watch Together staging fixture.")
        }
        continueAfterFailure = false
        let app = signIntoCredentialFixture(at: address)
        let open = app.buttons["silo.watchTogether.open"]
        let stage = app.buttons["silo.watchTogether.stage"]
        let submit = app.buttons["silo.watchTogether.stage.confirm"]
        let ready = app.buttons["silo.watchTogether.ready"]
        let room = app.navigationBars["Watch Together"]
        let title = app.navigationBars["Fixture Movie"]
        let library = app.navigationBars["Movies"]
        struct Receipt: Decodable {
            struct Selection: Decodable, Equatable {
                let roomID: String
                let body: [String: String]
            }
            struct Readiness: Decodable, Equatable {
                let roomID: String
                let ready: Bool
            }
            let hostID: String
            let stages: [Selection]
            let readiness: [Readiness]
            let rejected: [String]
        }
        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/watch-together-stage"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func changeEdition(_ route: String) async throws {
            let (_, reply) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/\(route)"))
            XCTAssertEqual((reply as? HTTPURLResponse)?.statusCode, 204)
        }
        func arriveAtTitle() {
            if !library.exists { tap(app.buttons["silo.library.1"]) }
            tap(app.buttons["silo.title.movie-fixture"])
            XCTAssertTrue(title.waitForExistence(timeout: 10))
        }
        func leaveTitle() {
            tap(title.buttons.firstMatch)
            if library.exists { tap(library.buttons.firstMatch) }
        }
        func expectReadyLabel(_ label: String) {
            XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@",
                "silo.watchTogether.ready", label)).firstMatch.waitForExistence(timeout: 12), app.debugDescription)
        }

        tap(open)
        tap(app.buttons["silo.watchTogether.create"])
        XCTAssertTrue(app.staticTexts["Remote Guest"].waitForExistence(timeout: 15))
        tap(room.buttons["Done"])
        arriveAtTitle()
        XCTAssertTrue(stage.waitForExistence(timeout: 12), "The connected host needs staging for an authorized title.")
        tap(stage)
        tap(app.buttons["silo.watchTogether.stage.edition"])
        tap(app.buttons["Premiere"])
        try await changeEdition("retire-edition")
        tap(submit)
        XCTAssertTrue(app.alerts["Couldn’t Stage Title"].waitForExistence(timeout: 12))
        let refused = try await receipt()
        XCTAssertTrue(refused.stages.isEmpty, "A retired edition must fail before the room write.")
        tap(app.alerts.buttons["OK"])
        try await changeEdition("restore-edition")
        tap(submit)
        XCTAssertTrue(title.waitForExistence(timeout: 12))
        leaveTitle()

        tap(open)
        let selection = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@ AND value == %@",
            "silo.watchTogether.selection", "Fixture Movie · Premiere")).firstMatch
        XCTAssertTrue(selection.waitForExistence(timeout: 15), app.debugDescription)
        expectReadyLabel("Mark Ready")
        tap(ready)
        expectReadyLabel("Mark Not Ready")
        tap(ready)
        expectReadyLabel("Mark Ready")
        tap(app.buttons["silo.watchTogether.end"])
        tap(app.alerts["End Room?"].buttons["End Room"])
        let join = app.buttons["silo.watchTogether.join"]
        XCTAssertTrue(join.waitForExistence(timeout: 10))

        type("JOIN1234", into: app.textFields["silo.watchTogether.code"])
        tap(join)
        XCTAssertTrue(app.staticTexts["Remote Host"].waitForExistence(timeout: 15))
        expectReadyLabel("Mark Ready")
        tap(ready)
        expectReadyLabel("Mark Not Ready")
        tap(room.buttons["Done"])
        arriveAtTitle()
        XCTAssertFalse(stage.exists, "The room guest may mark readiness but must not stage a title.")

        let accepted = try await receipt()
        let guestID = "277037a0-b1ca-4cf7-8e87-e66baa653701"
        XCTAssertEqual(accepted.stages, [.init(roomID: accepted.hostID,
                                              body: ["content_id": "movie-fixture", "file_id": "edition-premiere"])])
        XCTAssertEqual(accepted.readiness, [.init(roomID: accepted.hostID, ready: true),
                                          .init(roomID: accepted.hostID, ready: false), .init(roomID: guestID, ready: true)])
        XCTAssertTrue(accepted.rejected.isEmpty)
    }

    @MainActor
    func testSiloWatchTogetherConnectsAuthoritativeMembersAndDistinguishesEndFromLeave() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_WATCH_TOGETHER_FIXTURE_URL"],
              let address = URL(string: input), address.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated Silo Watch Together fixture.")
        }
        continueAfterFailure = false
        let app = signIntoCredentialFixture(at: address)
        let openLobby = app.buttons["silo.watchTogether.open"]
        XCTAssertTrue(openLobby.waitForExistence(timeout: 12), "An available Silo v2 room capability needs a native lobby.")
        tap(openLobby)
        let create = app.buttons["silo.watchTogether.create"]
        let join = app.buttons["silo.watchTogether.join"]
        tap(create)

        struct Receipt: Decodable {
            struct Disconnect: Decodable, Equatable {
                let id: String
                let code: Int
            }
            let hostID: String
            let created: [[String: String]]
            let joined: [[String: String]]
            let ended: [String]
            let tickets: [String]
            let handshakes: [String]
            let disconnected: [Disconnect]
            let rejected: [String]
        }
        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/watch-together"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func change(_ command: String) async throws {
            let (_, response) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/\(command)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        }
        func waitForDisconnects(_ count: Int) async throws -> Receipt {
            var current = try await receipt()
            for _ in 0..<24 where current.disconnected.count != count {
                try await Task.sleep(for: .milliseconds(250))
                current = try await receipt()
            }
            return current
        }

        XCTAssertTrue(app.staticTexts["Remote Guest"].waitForExistence(timeout: 15))
        let status = app.descendants(matching: .any)["silo.watchTogether.status"].firstMatch
        let connection = app.descendants(matching: .any)["silo.watchTogether.connection"].firstMatch
        let roomCode = app.descendants(matching: .any)["silo.watchTogether.roomCode"].firstMatch
        XCTAssertEqual(status.value as? String, "Lobby", app.debugDescription)
        XCTAssertEqual(connection.value as? String, "Connected")
        XCTAssertEqual(roomCode.value as? String, "HOST1234")
        XCTAssertFalse(app.staticTexts["Wrong Room Member"].exists)
        let end = app.buttons["silo.watchTogether.end"]
        tap(end)
        let confirm = app.alerts["End Room?"]
        tap(confirm.buttons["Cancel"])
        let cancel = try await receipt()
        XCTAssertTrue(cancel.ended.isEmpty)
        tap(end)
        tap(confirm.buttons["End Room"])
        XCTAssertTrue(create.waitForExistence(timeout: 10))
        let ended = try await waitForDisconnects(1)
        XCTAssertEqual(ended.ended, [ended.hostID])
        XCTAssertEqual(ended.created, [["room_id": ended.hostID, "selection_mode": "host_pick"]])
        XCTAssertEqual(ended.disconnected, [.init(id: ended.hostID, code: 1000)])

        let inputField = app.textFields["silo.watchTogether.code"]
        type("join1234", into: inputField)
        try await change("disable-watch-together")
        tap(join)
        XCTAssertTrue(app.alerts["Watch Together Unavailable"].waitForExistence(timeout: 10))
        tap(app.alerts.buttons["OK"])
        let disabled = try await receipt()
        XCTAssertTrue(disabled.joined.isEmpty)
        try await change("enable-watch-together")
        tap(join)
        XCTAssertTrue(app.staticTexts["Remote Host"].waitForExistence(timeout: 15))
        XCTAssertEqual(status.value as? String, "Paused", app.debugDescription)
        XCTAssertEqual(connection.value as? String, "Connected")
        XCTAssertFalse(end.exists)
        tap(app.buttons["silo.watchTogether.leave"])

        let departed = try await waitForDisconnects(2)
        let guest = "277037a0-b1ca-4cf7-8e87-e66baa653701"
        XCTAssertEqual(departed.joined, [["code": "JOIN1234"]])
        XCTAssertEqual(departed.ended, [departed.hostID])
        XCTAssertEqual(departed.tickets, [departed.hostID, guest])
        XCTAssertEqual(departed.handshakes, departed.tickets)
        XCTAssertEqual(departed.disconnected, [.init(id: departed.hostID, code: 1000), .init(id: guest, code: 1000)])
        XCTAssertTrue(departed.rejected.isEmpty)
    }

    @MainActor
    func testSiloIdentifySeriesFromSeasonRechecksTheExactParentAndKeepsSeasonOpen() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_SEASON_IDENTIFY_FIXTURE_URL"],
              let address = URL(string: input), address.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated Silo season Identify Series fixture.")
        }
        continueAfterFailure = false
        let app = openFixtureSiloSeason(at: address)
        let identify = app.buttons["silo.identify.open"]
        XCTAssertTrue(identify.waitForExistence(timeout: 12), "An authorized Silo season needs Identify Series.")
        XCTAssertEqual(identify.label, "Identify Series")
        XCTAssertFalse(app.buttons["silo.artwork.edit"].exists)
        XCTAssertFalse(app.buttons["silo.metadata.refresh"].exists)
        tap(identify)
        let title = app.textFields["silo.identify.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.value as? String, "Fixture Parent Series")

        struct Receipt: Decodable {
            struct SeasonRead: Decodable { let fresh: Bool; let season: String }
            struct Request: Decodable {
                struct Body: Decodable {
                    let title: String?
                    let year: Int?
                    let providerIDs: [String: String]?
                    enum CodingKeys: String, CodingKey { case title, year, providerIDs = "provider_ids" }
                }
                let path: String
                let body: Body
            }
            let seasonReads: [SeasonRead]
            let parentReads: [Bool]
            let searches: [Request]
            let applies: [Request]
            let replacements: [String]
            let rejected: [String]
        }
        func receipt() async throws -> Receipt {
            let url = address.appendingPathComponent("fixture/season-identify")
            let (data, _) = try await URLSession.shared.data(from: url)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func change(_ state: String) async throws {
            let url = address.appendingPathComponent("fixture/season-identify-state/\(state)")
            let (_, response) = try await URLSession.shared.data(from: url)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        }
        func select() {
            let candidate = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@",
                "silo.identify.candidate", "Exact Series Candidate")).firstMatch
            XCTAssertTrue(candidate.waitForExistence(timeout: 10))
            XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@",
                "silo.identify.candidate", "Wrong Movie Candidate")).firstMatch.exists)
            tap(candidate)
            XCTAssertTrue(app.alerts["Apply Match?"].waitForExistence(timeout: 10))
        }
        func failAfter(_ state: String, restoring restored: String) async throws {
            select()
            try await change(state)
            tap(app.alerts["Apply Match?"].buttons["Apply Match"])
            tap(app.alerts["Couldn’t Identify Title"].buttons["OK"])
            let denied = try await receipt()
            XCTAssertTrue(denied.applies.isEmpty)
            XCTAssertTrue(denied.rejected.isEmpty)
            try await change(restored)
        }

        tap(app.buttons["silo.identify.search"])
        try await failAfter("replace-season-parent", restoring: "restore-season")
        try await failAfter("deny-role", restoring: "allow-role")
        select()
        tap(app.alerts["Apply Match?"].buttons["Apply Match"])
        XCTAssertTrue(app.alerts["Match Applied"].staticTexts["Silo applied the match to the series."].waitForExistence(timeout: 10))
        tap(app.alerts["Match Applied"].buttons["Done"])
        XCTAssertTrue(app.navigationBars["Season 1"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["silo.title.episode-imdb-tt9401-1-1"].exists)

        let result = try await receipt()
        let parent = "/api/v2/admin/items/series-imdb-tt9401/match/"
        XCTAssertEqual(result.searches.map(\.path), [parent + "search", parent + "search"])
        XCTAssertEqual(result.searches.map(\.body.title), ["Fixture Parent Series", "Fixture Parent Series"])
        XCTAssertEqual(result.applies.map(\.path), [parent + "apply"])
        XCTAssertEqual(result.applies.first?.body.providerIDs, ["tmdb": "9812", "tvdb": "519"])
        XCTAssertTrue(result.seasonReads.contains { $0.fresh && $0.season == "mismatched" })
        XCTAssertTrue(result.seasonReads.filter { $0.fresh && $0.season == "current" }.count >= 4)
        XCTAssertTrue(result.parentReads.contains(true))
        XCTAssertEqual(result.replacements, ["series-tmdb-9812"])
        XCTAssertTrue(result.rejected.isEmpty)
    }

    @MainActor
    func testSiloSeasonIdentifySeriesIsHiddenForANonAdministrator() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_SEASON_IDENTIFY_FIXTURE_URL"],
              let address = URL(string: input), address.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated Silo season Identify Series fixture.")
        }
        continueAfterFailure = false
        let deny = address.appendingPathComponent("fixture/season-identify-state/deny-role")
        let (_, response) = try await URLSession.shared.data(from: deny)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        let app = openFixtureSiloSeason(at: address)
        XCTAssertFalse(app.buttons["silo.identify.open"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["silo.artwork.edit"].exists)
        XCTAssertFalse(app.buttons["silo.metadata.refresh"].exists)
    }

    @MainActor
    private func openFixtureSiloSeason(at address: URL) -> XCUIApplication {
        let app = signIntoCredentialFixture(at: address)
        tap(app.buttons["silo.library.1"])
        tap(app.buttons["silo.title.series-imdb-tt9401"])
        tap(app.buttons["silo.title.season-imdb-tt9401-1"])
        XCTAssertTrue(app.navigationBars["Season 1"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.buttons["silo.title.episode-imdb-tt9401-1-1"].waitForExistence(timeout: 10))
        return app
    }

    @MainActor
    func testSiloIdentifyConfirmsExactProviderIDsAndFollowsOnlyAnAuthorizedReplacement() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_IDENTIFY_FIXTURE_URL"],
              let address = URL(string: input), address.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated Silo Identify Match fixture.")
        }
        continueAfterFailure = false
        let app = signIntoCredentialFixture(at: address)
        tap(app.buttons["silo.library.1"])
        tap(app.buttons["silo.title.movie-fixture"])
        let identify = app.buttons["silo.identify.open"]
        XCTAssertTrue(identify.waitForExistence(timeout: 12), "The primary Silo administrator needs Identify Match.")

        struct Receipt: Decodable {
            struct Choice: Codable, Equatable {
                let providerIDs: [String: String]
                enum CodingKeys: String, CodingKey { case providerIDs = "provider_ids" }
            }
            let applies: [Choice]
            let readback: [[String]]
            let rejected: [String]
        }

        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/identify-receipt"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func change(_ state: String) async throws {
            let (_, response) = try await URLSession.shared.data(
                from: address.appendingPathComponent("fixture/identify-state/\(state)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        }
        func selectMatch() {
            let candidate = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@",
                "silo.identify.candidate", "Exact Provider Result")).firstMatch
            XCTAssertTrue(candidate.waitForExistence(timeout: 10))
            let wrongKind = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@",
                "silo.identify.candidate", "Wrong Content Type")).firstMatch
            XCTAssertFalse(wrongKind.exists)
            tap(candidate)
            XCTAssertTrue(app.alerts["Apply Match?"].waitForExistence(timeout: 10))
        }
        func applyMatch() {
            tap(app.alerts["Apply Match?"].buttons["Apply Match"])
        }
        func expectNoWrite() async throws {
            XCTAssertTrue(app.alerts["Couldn’t Identify Title"].waitForExistence(timeout: 10))
            let observed = try await receipt()
            XCTAssertTrue(observed.applies.isEmpty)
            tap(app.alerts.buttons["OK"])
        }

        tap(identify)
        tap(app.buttons["silo.identify.search"])
        selectMatch()
        tap(app.alerts["Apply Match?"].buttons["Cancel"])
        let cancelled = try await receipt()
        XCTAssertTrue(cancelled.applies.isEmpty)
        selectMatch()
        try await change("replace-candidate")
        applyMatch()
        try await expectNoWrite()

        tap(app.buttons["silo.identify.search"])
        selectMatch()
        try await change("deny-role")
        applyMatch()
        try await expectNoWrite()
        try await change("allow-role")
        selectMatch()
        applyMatch()
        let kept = app.alerts["Match Applied"]
        XCTAssertTrue(kept.waitForExistence(timeout: 10))
        XCTAssertTrue(kept.staticTexts["Moonfin couldn’t verify the updated title. The original title remains open."].exists)
        tap(kept.buttons["Done"])
        XCTAssertTrue(app.navigationBars["Fixture Movie"].waitForExistence(timeout: 12))
        XCTAssertFalse(app.staticTexts["Unverified Decoy"].exists)
        let unverified = try await receipt()
        XCTAssertEqual(unverified.readback, [["movie-tmdb-unverified"]], "Read only the returned ID. Do not fall back to another title.")

        try await change("restore-readback")
        tap(identify)
        tap(app.buttons["silo.identify.search"])
        selectMatch()
        applyMatch()
        XCTAssertTrue(app.navigationBars["Verified Rematched Movie"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.buttons["silo.play"].exists)
        let verified = try await receipt()
        let choice = Receipt.Choice(providerIDs: ["tmdb": "9812", "imdb": "tt0295701"])
        XCTAssertEqual(verified.applies, [choice, choice])
        XCTAssertEqual(verified.readback.first?.first, "movie-tmdb-unverified")
        XCTAssertEqual(verified.readback.last?.first, "movie-tmdb-9812")
        XCTAssertTrue(verified.readback.last?.allSatisfy { $0 == "movie-tmdb-9812" } == true)
        XCTAssertTrue(verified.rejected.isEmpty)
    }

    @MainActor
    func testSiloRefreshQueuesOnlyTheConfirmedModeWithFreshAdministratorAndTitle() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_REFRESH_FIXTURE_URL"],
              let address = URL(string: input), address.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated Silo metadata refresh fixture.")
        }
        continueAfterFailure = false
        let app = signIntoCredentialFixture(at: address)
        tap(app.buttons["silo.library.1"])
        tap(app.buttons["silo.title.movie-fixture"])
        let refresh = app.buttons["silo.metadata.refresh"]
        XCTAssertTrue(refresh.waitForExistence(timeout: 12), "The primary Silo administrator needs metadata refresh.")
        XCTAssertFalse(app.buttons["Edit Metadata"].exists)

        struct Receipt: Decodable {
            let writes: [[String: String]]
            let jobs: [String]
            let unexpectedRequests: [String]
            let accountReads: Int
        }
        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/refresh-receipt"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func change(_ state: String) async throws {
            let (_, response) = try await URLSession.shared.data(
                from: address.appendingPathComponent("fixture/refresh-state/\(state)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        }
        func expectPermissionFailure(_ state: String) async throws {
            try await change(state)
            tap(app.buttons["silo.metadata.refresh.submit"])
            XCTAssertTrue(app.alerts["Couldn’t Request Refresh"].waitForExistence(timeout: 10))
            let declined = try await receipt()
            XCTAssertTrue(declined.writes.isEmpty, "Authorization and canonical title checks must run before POST.")
            tap(app.alerts.buttons["OK"])
        }
        func expectJobRequest() {
            XCTAssertTrue(app.alerts["Refresh Requested"].waitForExistence(timeout: 12))
            XCTAssertTrue(app.staticTexts["Silo accepted the job. Metadata will appear as the server updates the title."].exists)
            tap(app.alerts.buttons["Done"])
        }

        tap(refresh)
        tap(app.buttons["silo.metadata.refresh.cancel"])
        let cancelled = try await receipt()
        XCTAssertTrue(cancelled.writes.isEmpty)

        tap(refresh)
        tap(app.buttons["silo.metadata.refresh.mode"])
        tap(app.buttons["Complete"])
        try await expectPermissionFailure("not-admin")
        try await expectPermissionFailure("wrong-kind")
        try await change("correct-kind")
        tap(app.buttons["silo.metadata.refresh.submit"])
        expectJobRequest()

        tap(refresh)
        tap(app.buttons["silo.metadata.refresh.submit"])
        expectJobRequest()

        tap(refresh)
        try await change("bad-ack")
        tap(app.buttons["silo.metadata.refresh.submit"])
        XCTAssertTrue(app.alerts["Couldn’t Request Refresh"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.alerts["Refresh Requested"].exists)
        let recorded = try await receipt()
        XCTAssertEqual(recorded.writes, [["mode": "complete"], ["mode": "quick"], ["mode": "quick"]])
        XCTAssertEqual(recorded.jobs, ["job-complete", "job-quick"])
        XCTAssertTrue(recorded.unexpectedRequests.isEmpty)
        XCTAssertGreaterThanOrEqual(recorded.accountReads, 6)
    }

    @MainActor
    func testSiloPrimaryAdministratorAppliesOnlyFreshCanonicalArtwork() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_ARTWORK_FIXTURE_URL"],
              let address = URL(string: input), address.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated Silo artwork fixture.")
        }
        continueAfterFailure = false
        let app = signIntoCredentialFixture(at: address)
        tap(app.buttons["silo.library.1"])
        tap(app.buttons["silo.title.movie-fixture"])
        let edit = app.buttons["silo.artwork.edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 12), "The primary Silo administrator needs an artwork picker.")
        tap(edit)
        tap(app.buttons["artwork.remote.category"])
        XCTAssertFalse(app.buttons["Banner"].exists)
        tap(app.buttons["Backdrop"])
        let choice = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@",
            "artwork.remote.option", "TheMovieDb")).firstMatch

        struct Receipt: Decodable {
            let applied: [[String: String]]
            let writes: [[String: String]]
            let previews: [String]
            let rejected: [String]
            let routes: [String]
            let profiles: [String]
            let accountReads: Int
        }
        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/silo-artwork"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func change(_ state: String) async throws {
            let (_, response) = try await URLSession.shared.data(
                from: address.appendingPathComponent("fixture/artwork-state/\(state)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        }
        func expectRejected(_ state: String, expecting explanation: String? = nil) async throws {
            try await change(state)
            tap(app.buttons["artwork.remote.apply"])
            XCTAssertTrue(app.alerts["Couldn’t Apply Artwork"].waitForExistence(timeout: 10))
            if let explanation { XCTAssertTrue(app.staticTexts[explanation].exists) }
            let refused = try await receipt()
            XCTAssertTrue(refused.writes.isEmpty, "A stale choice or unauthorized profile must fail before sending POST.")
            tap(app.alerts.buttons["OK"])
        }

        tap(choice)
        XCTAssertTrue(app.images["artwork.remote.preview"].waitForExistence(timeout: 10))
        tap(app.buttons["artwork.remote.cancel"])
        let cancelled = try await receipt()
        XCTAssertTrue(cancelled.writes.isEmpty)
        tap(choice)
        try await expectRejected("replace",
            expecting: "The artwork changed on the server. Refresh the list and review the image again.")
        tap(app.buttons["artwork.remote.cancel"])
        tap(app.buttons["artwork.remote.refresh"])
        tap(choice)
        try await expectRejected("denied")
        try await expectRejected("wrong-kind")
        try await change("true-kind")
        tap(app.buttons["artwork.remote.apply"])
        XCTAssertTrue(edit.waitForExistence(timeout: 12))

        let saved = try await receipt()
        XCTAssertEqual(saved.applied, [["original_url": "tmdb://backdrop/1%2Bstill", "type": "backdrop",
                                       "provider_id": "tmdb"]])
        XCTAssertEqual(saved.writes, saved.applied)
        XCTAssertTrue(saved.previews.contains("/backdrop.png?sig=test%2Braw+tail"))
        XCTAssertTrue(saved.rejected.isEmpty)
        XCTAssertTrue(saved.routes.contains("/api/v2/admin/items/movie-fixture/images?limit=200&cursor=page-two"))
        XCTAssertEqual(Set(saved.profiles), ["fixture-family"])
        XCTAssertGreaterThan(saved.accountReads, 4)
    }

    @MainActor
    func testSiloChromecastOwnsItsSourceClockAndPlaybackLease() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_CHROMECAST_FIXTURE_URL"],
              let address = URL(string: input), address.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated Silo Chromecast fixture.")
        }
        continueAfterFailure = false
        let app = signIntoCredentialFixture(at: address, castFixture: address)
        tap(app.buttons["silo.library.1"])
        tap(app.buttons["silo.title.movie-fixture"])
        tap(app.buttons["silo.play"])
        XCTAssertTrue(app.buttons["silo.playback.close"].waitForExistence(timeout: 10))
        let cast = app.buttons["silo.playback.googleCast"]
        if !cast.waitForExistence(timeout: 4) || !cast.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.6)).tap()
        }
        XCTAssertTrue(cast.waitForExistence(timeout: 8), "An authorized Silo title needs a Chromecast destination.")

        struct Receipt: Decodable {
            struct Start: Decodable {
                let position: Double
                let file: String
                let receiver: Bool
            }
            struct Report: Decodable {
                let session: String
                let event: String
                let position: Double
                let paused: Bool
                let sequence: Int
            }
            struct Command: Decodable {
                let command: String
                let position: Double?
            }
            let starts: [Start]
            let commands: [Command]
            let reports: [Report]
            let reads: Int
        }
        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/silo-cast-receipt"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        tap(cast)
        let offered = try await receipt()
        XCTAssertEqual(offered.starts.map(\.receiver), [false])
        tap(app.buttons["cast.receiver.fixture-receiver"])
        XCTAssertTrue(app.staticTexts["Casting to Fixture Receiver"].waitForExistence(timeout: 15))
        tap(app.buttons["Done"])
        XCTAssertTrue(app.staticTexts["cast.cover.receiver"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["silo.playback.close"].exists)
        tap(app.buttons["cast.cover.controls"])
        tap(app.buttons["cast.forward"])
        tap(app.buttons["cast.pause"])

        var current = try await receipt()
        for _ in 0..<20 where !current.reports.contains(where: { $0.session == "fixture-cast-session" && $0.paused }) {
            try await Task.sleep(for: .milliseconds(700))
            current = try await receipt()
        }
        let paused = try XCTUnwrap(current.reports.last { $0.session == "fixture-cast-session" && $0.paused })
        let receiverSeek = try XCTUnwrap(current.commands.first { $0.command == "seek" }?.position)
        XCTAssertEqual(paused.position, receiverSeek + 40, accuracy: 0.01)
        XCTAssertEqual(current.starts.map(\.file), ["fixture-file", "fixture-file"])
        XCTAssertEqual(current.starts.map(\.receiver), [false, true])
        XCTAssertGreaterThan(current.reads, 0)
        XCTAssertGreaterThanOrEqual(current.starts[1].position, 60)
        tap(app.buttons["cast.stop"])
        XCTAssertTrue(app.buttons["silo.play"].waitForExistence(timeout: 12), app.debugDescription)
        let stopped = try await receipt()
        let stops = stopped.reports.filter { $0.event == "stop" }
        XCTAssertEqual(stops.map(\.session), ["fixture-session", "fixture-cast-session"])
        let final = try XCTUnwrap(stops.last)
        XCTAssertGreaterThan(final.sequence, paused.sequence)
        XCTAssertEqual(final.position, paused.position, accuracy: 0.01)
        XCTAssertEqual(stopped.commands.map(\.command), ["seek", "pause", "stop"])
    }

    @MainActor
    func testSiloChromecastAbortsOnRefusedLocalStopAndTheTitleCanPlayAgain() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_CHROMECAST_REFUSAL_FIXTURE_URL"],
              let address = URL(string: input), address.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated Silo Chromecast Stop refusal fixture.")
        }
        continueAfterFailure = false
        let app = signIntoCredentialFixture(at: address, castFixture: address)
        tap(app.buttons["silo.library.1"])
        tap(app.buttons["silo.title.movie-fixture"])
        tap(app.buttons["silo.play"])
        XCTAssertTrue(app.buttons["silo.playback.close"].waitForExistence(timeout: 10))
        let cast = app.buttons["silo.playback.googleCast"]
        if !cast.waitForExistence(timeout: 4) || !cast.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.6)).tap()
        }
        tap(cast)
        tap(app.buttons["cast.receiver.fixture-receiver"])
        let failure = app.staticTexts["Silo couldn’t finish playback on this device. Open the title again to play here."]
        XCTAssertTrue(failure.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Casting to Fixture Receiver"].exists)

        struct Receipt: Decodable {
            struct Start: Decodable { let session: String }
            struct Report: Decodable { let session: String }
            struct Command: Decodable { let command: String }
            let refusedStops: Int
            let abortedReceiverStops: Int
            let starts: [Start]
            let reports: [Report]
            let commands: [Command]
        }
        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/silo-cast-receipt"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        let aborted = try await receipt()
        XCTAssertEqual(aborted.refusedStops, 1)
        XCTAssertEqual(aborted.abortedReceiverStops, 1)
        XCTAssertEqual(aborted.commands.map(\.command), ["stop"])
        XCTAssertFalse(aborted.reports.contains { $0.session == "fixture-cast-session" })
        tap(app.buttons["Done"])
        let play = app.buttons["silo.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 12), app.debugDescription)
        tap(play)
        XCTAssertTrue(app.buttons["silo.playback.close"].waitForExistence(timeout: 12), app.debugDescription)
        var reopened = try await receipt()
        for _ in 0..<12 where reopened.starts.count < 3 {
            try await Task.sleep(for: .milliseconds(500))
            reopened = try await receipt()
        }
        XCTAssertEqual(reopened.starts.map(\.session), ["fixture-session", "fixture-cast-session", "fixture-reopened-session"])
        tap(app.buttons["silo.playback.close"])
    }

    @MainActor
    func testSignsInWithHouseholdPINAndPlaysFromTheLibrary() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let input = environment["MOONFIN_SILO_FIXTURE_URL"], let address = URL(string: input) else {
            throw XCTSkip("Run this opt-in test with the local Silo fixture server.")
        }
        continueAfterFailure = false
        let app = signIntoCredentialFixture(at: address)
        tap(app.buttons["silo.library.1"])
        tap(app.buttons["silo.title.movie-fixture"])
        XCTAssertTrue(app.staticTexts["A short native playback fixture."].waitForExistence(timeout: 10))
        tap(app.buttons["silo.play"])
        XCTAssertTrue(app.otherElements["silo.playback"].firstMatch.waitForExistence(timeout: 10) ||
                      app.buttons["silo.playback.close"].waitForExistence(timeout: 5))

        let fixture = address.appendingPathComponent("fixture/playback")
        var readMedia = false
        for _ in 0..<30 {
            let (data, _) = try await URLSession.shared.data(from: fixture)
            let result = try JSONDecoder().decode(Receipt.self, from: data)
            if result.mediaRequests > 0 {
                readMedia = true
                break
            }
            try await Task.sleep(for: .milliseconds(300))
        }
        XCTAssertTrue(readMedia, "AVPlayer should read the signed media URL over HTTP.")
        try await Task.sleep(for: .seconds(2))
        tap(app.descendants(matching: .any)["silo.playback.quality"].firstMatch)
        tap(app.buttons["4 Mbps"])
        var switched = false
        for _ in 0..<30 {
            let (data, _) = try await URLSession.shared.data(from: fixture)
            let result = try JSONDecoder().decode(Receipt.self, from: data)
            if result.replannedMediaRequests > 0 {
                XCTAssertEqual(result.qualityCap, 4_000)
                XCTAssertGreaterThan(result.replanPosition ?? 0, 0)
                switched = true
                break
            }
            try await Task.sleep(for: .milliseconds(300))
        }
        XCTAssertTrue(switched, "The player should read the replacement stream after replanning.")
        tap(app.buttons["silo.playback.close"])

        for _ in 0..<30 {
            let (data, _) = try await URLSession.shared.data(from: fixture)
            let result = try JSONDecoder().decode(Receipt.self, from: data)
            if let position = result.position {
                XCTAssertGreaterThan(position, 0)
                return
            }
            try await Task.sleep(for: .milliseconds(300))
        }
        XCTFail("The server should receive a final playback sample.")
    }

    @MainActor
    func testDeviceCodeShowsApprovalPageAndOpensHouseholdProfiles() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_FIXTURE_URL"],
              let address = URL(string: input) else {
            throw XCTSkip("Run this opt-in test with the local Silo fixture server.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()

        if app.buttons["setup.continue"].exists { tap(app.buttons["setup.continue"]) }
        tap(app.descendants(matching: .any)["login.silo"].firstMatch)
        type(address.absoluteString, into: app.textFields["silo.address"])
        tap(app.buttons["silo.deviceSignIn"])
        let code = app.staticTexts["silo.deviceCode"]
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        XCTAssertEqual(code.label, "4821-7730")
        XCTAssertTrue(app.descendants(matching: .any)["silo.deviceCode.link"].firstMatch.exists)

        var approval = URLRequest(url: address.appendingPathComponent("fixture/approve-device"))
        approval.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: approval)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        XCTAssertTrue(app.buttons["silo.profile.fixture-family"].waitForExistence(timeout: 15))
        XCTAssertFalse(code.exists)
    }

    @MainActor
    func testSiloLibraryAlphabetUsesTheSignedWindowAndRetainsEarlierPages() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1",
              ProcessInfo.processInfo.environment["MOONFIN_SILO_LETTERS_FIXTURE"] == "1" else {
            throw XCTSkip("Run this opt-in test with the local Silo library letters fixture.")
        }
        struct Receipt: Decodable {
            let letterRequests: [String]
            let seekOffsets: [Int]
            let nextLibraries: [String]
            let refreshedWindow: Bool
            let rejected: Int
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        let connect = app.descendants(matching: .any)["login.silo"].firstMatch
        for _ in 0..<16 where !connect.isHittable { app.swipeUp(velocity: .fast) }
        tap(connect)
        type(address.absoluteString, into: app.textFields["silo.address"])
        type("viewer", into: app.textFields["silo.username"])
        type("fixture-password", into: app.secureTextFields["silo.password"])
        tap(app.buttons["silo.signIn"])
        tap(app.buttons["silo.profile.fixture-family"])
        type("1234", into: app.secureTextFields["silo.pin"])
        tap(app.buttons["silo.unlock"])
        tap(app.buttons["silo.library.1"])

        let first = app.buttons["silo.title.movie-first"]
        let last = app.buttons["silo.title.movie-zebra"]
        let jump = app.buttons["catalog.alphabet.jump"]
        XCTAssertTrue(first.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(last.exists)
        XCTAssertFalse(jump.exists)
        tap(app.buttons["silo.library.view-options"])
        tap(app.descendants(matching: .any)["Show Alphabet"].firstMatch)
        tap(app.buttons["catalog.alphabet.rail.Z"])
        XCTAssertTrue(last.waitForExistence(timeout: 12) && last.isHittable, app.debugDescription)
        XCTAssertEqual(last.label, "A Later Film")

        tap(jump)
        tap(app.buttons["catalog.alphabet.pick.ALL"])
        XCTAssertTrue(first.waitForExistence(timeout: 5) && first.isHittable, app.debugDescription)

        tap(app.navigationBars["Movies"].buttons["BackButton"])
        tap(app.buttons["silo.library.2"])
        let olderFirst = app.buttons["silo.title.movie-older-first"]
        XCTAssertTrue(olderFirst.waitForExistence(timeout: 10))
        XCTAssertFalse(jump.exists)
        tap(app.buttons["silo.library.view-options"])
        tap(app.descendants(matching: .any)["Show Alphabet"].firstMatch)
        tap(app.buttons["catalog.alphabet.rail.Z"])
        let olderLast = app.buttons["silo.title.movie-older-zebra"]
        XCTAssertTrue(olderLast.waitForExistence(timeout: 12) && olderLast.isHittable, app.debugDescription)

        tap(app.navigationBars["Archive"].buttons["BackButton"])
        tap(app.buttons["silo.library.3"])
        XCTAssertTrue(app.buttons["silo.title.movie-expiring-first"].waitForExistence(timeout: 10))
        tap(app.buttons["silo.library.view-options"])
        tap(app.descendants(matching: .any)["Show Alphabet"].firstMatch)
        tap(app.buttons["catalog.alphabet.rail.Z"])
        let recovered = app.buttons["silo.title.movie-recovered-zebra"]
        XCTAssertTrue(recovered.waitForExistence(timeout: 12) && recovered.isHittable, app.debugDescription)
        XCTAssertFalse(app.buttons["silo.title.movie-expiring-first"].exists)

        let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/library-letters"))
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        XCTAssertEqual(receipt.letterRequests, ["fixture-family:1", "fixture-family:2", "fixture-family:3"])
        XCTAssertEqual(receipt.seekOffsets.sorted(), [100, 200])
        XCTAssertEqual(receipt.nextLibraries, ["2", "3"])
        XCTAssertTrue(receipt.refreshedWindow)
        XCTAssertEqual(receipt.rejected, 0)
    }

    @MainActor
    func testSiloLibrarySortAndRulesPreserveTheAlphabetQuery() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1",
              ProcessInfo.processInfo.environment["MOONFIN_SILO_BROWSE_OPTIONS_FIXTURE"] == "1" else {
            throw XCTSkip("Run this test with the local Silo library browse-options fixture.")
        }
        struct Receipt: Decodable {
            let sortedCatalogs: [String]
            let filteredLetters: Int
            let filteredSeeks: [Int]
            let rejected: Int
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        let connect = app.descendants(matching: .any)["login.silo"].firstMatch
        for _ in 0..<16 where !connect.isHittable { app.swipeUp(velocity: .fast) }
        tap(connect)
        type(address.absoluteString, into: app.textFields["silo.address"])
        type("viewer", into: app.textFields["silo.username"])
        type("fixture-password", into: app.secureTextFields["silo.password"])
        tap(app.buttons["silo.signIn"])
        tap(app.buttons["silo.profile.fixture-family"])
        type("1234", into: app.secureTextFields["silo.pin"])
        tap(app.buttons["silo.unlock"])
        tap(app.buttons["silo.library.1"])

        let options = app.buttons["silo.library.view-options"]
        let jump = app.buttons["catalog.alphabet.jump"]
        XCTAssertTrue(app.buttons["silo.title.movie-title-order"].waitForExistence(timeout: 10), app.debugDescription)
        tap(options)
        tap(app.descendants(matching: .any)["Show Alphabet"].firstMatch)
        XCTAssertTrue(jump.waitForExistence(timeout: 8))

        func choose(_ option: String, from section: String) {
            tap(options)
            let choice = app.buttons[option].firstMatch
            if !choice.exists { tap(app.buttons[section].firstMatch) }
            tap(choice)
        }
        for (sort, title) in [("Date Added", "newest"), ("Release Date", "released"), ("Rating", "rated")] {
            choose(sort, from: "Sort By")
            XCTAssertTrue(app.buttons["silo.title.movie-\(title)"].waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(jump.waitForNonExistence(timeout: 5))
        }
        choose("Title", from: "Sort By")
        XCTAssertTrue(jump.waitForExistence(timeout: 8))
        choose("Played", from: "Filter")
        XCTAssertTrue(app.buttons["silo.title.movie-watched"].waitForExistence(timeout: 10), app.debugDescription)
        choose("Unplayed", from: "Filter")
        XCTAssertTrue(app.buttons["silo.title.movie-unwatched"].waitForExistence(timeout: 10), app.debugDescription)
        choose("In Progress", from: "Filter")
        XCTAssertTrue(app.buttons["silo.title.movie-resumable"].waitForExistence(timeout: 10), app.debugDescription)
        tap(options)
        tap(app.descendants(matching: .any)["Favorites Only"].firstMatch)

        let target = app.buttons["silo.title.movie-rules-zebra"]
        XCTAssertTrue(app.buttons["silo.title.movie-rules-first"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(target.exists)
        tap(app.buttons["catalog.alphabet.rail.Z"])
        XCTAssertTrue(target.waitForExistence(timeout: 12) && target.isHittable, app.debugDescription)

        let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/library-browse-options"))
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        XCTAssertEqual(receipt.sortedCatalogs, ["-added_at", "-release_date", "-rating_tmdb"])
        XCTAssertEqual(receipt.filteredLetters, 1)
        XCTAssertEqual(receipt.filteredSeeks.sorted(), [100, 200])
        XCTAssertEqual(receipt.rejected, 0)
    }

    @MainActor
    func testSiloLibraryFacetsKeepWatchRulesOnTheSignedAlphabetWindow() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1",
              ProcessInfo.processInfo.environment["MOONFIN_SILO_FACETS_FIXTURE"] == "1" else {
            throw XCTSkip("Run this test with the local Silo catalog facets fixture.")
        }
        struct Receipt: Decodable {
            let facetRequests: [String]
            let indexedFacetQueries: Int
            let facetWindowOffsets: [Int]
            let rejected: Int
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        let connect = app.descendants(matching: .any)["login.silo"].firstMatch
        for _ in 0..<18 where !connect.isHittable { app.swipeUp(velocity: .fast) }
        tap(connect)
        type(address.absoluteString, into: app.textFields["silo.address"])
        type("viewer", into: app.textFields["silo.username"])
        type("fixture-password", into: app.secureTextFields["silo.password"])
        tap(app.buttons["silo.signIn"])
        tap(app.buttons["silo.profile.fixture-family"])
        type("1234", into: app.secureTextFields["silo.pin"])
        tap(app.buttons["silo.unlock"])
        tap(app.buttons["silo.library.1"])

        let options = app.buttons["silo.library.view-options"]
        XCTAssertTrue(app.buttons["silo.title.movie-facet-initial"].waitForExistence(timeout: 10), app.debugDescription)
        func choose(_ label: String, in category: String) {
            tap(options)
            let choice = app.descendants(matching: .any)[label].firstMatch
            if !choice.exists { tap(app.buttons[category].firstMatch) }
            tap(choice)
        }

        choose("In Progress", in: "Filter")
        tap(options)
        tap(app.descendants(matching: .any)["Favorites Only"].firstMatch)
        choose("Drama", in: "Genres")
        choose("Comedy", in: "Genres")
        choose("PG", in: "Content Ratings")
        choose("English", in: "Audio Language")
        choose("Japanese", in: "Subtitle Language")

        XCTAssertTrue(app.buttons["silo.title.movie-facet-first"].waitForExistence(timeout: 10), app.debugDescription)
        tap(options)
        tap(app.descendants(matching: .any)["Show Alphabet"].firstMatch)
        tap(app.buttons["catalog.alphabet.rail.Z"])
        let result = app.buttons["silo.title.movie-facet-zebra"]
        XCTAssertTrue(result.waitForExistence(timeout: 12) && result.isHittable, app.debugDescription)

        let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/library-facets"))
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        XCTAssertEqual(receipt.facetRequests, ["fixture-family:1:movie"])
        XCTAssertEqual(receipt.indexedFacetQueries, 1)
        XCTAssertEqual(receipt.facetWindowOffsets.sorted(), [100, 200])
        XCTAssertEqual(receipt.rejected, 0)
    }

    @MainActor
    func testSelectsSiloSidecarsOnTheSourceClockAndAcrossPlansAndProfiles() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_FIXTURE_URL"],
              let address = URL(string: input) else {
            throw XCTSkip("Run this opt-in test with the local Silo subtitle fixture.")
        }
        let fixture = address.appendingPathComponent("fixture/playback")
        func receipt() async throws -> SubtitleReceipt {
            let (data, _) = try await URLSession.shared.data(from: fixture)
            let counters = try JSONDecoder().decode(SubtitleReceipt.self, from: data)
            guard counters.subtitleFixture else { throw XCTSkip("Run the fixture with --subtitles.") }
            return counters
        }
        let initial = try await receipt()
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()

        if app.buttons["setup.continue"].exists { tap(app.buttons["setup.continue"]) }
        let connect = app.descendants(matching: .any)["login.silo"].firstMatch
        for _ in 0..<12 {
            if connect.exists && connect.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        tap(connect)
        type(address.absoluteString, into: app.textFields["silo.address"])
        type("viewer", into: app.textFields["silo.username"])
        type("fixture-password", into: app.secureTextFields["silo.password"])
        tap(app.buttons["silo.signIn"])
        tap(app.buttons["silo.profile.fixture-family"])
        type("1234", into: app.secureTextFields["silo.pin"])
        tap(app.buttons["silo.unlock"])

        func play() {
            tap(app.buttons["silo.library.1"])
            tap(app.buttons["silo.title.movie-fixture"])
            tap(app.buttons["silo.play"])
            XCTAssertTrue(app.buttons["silo.playback.close"].waitForExistence(timeout: 10))
        }
        let menu = app.descendants(matching: .any)["silo.playback.subtitles"].firstMatch
        func selectFamilyCaption() {
            tap(menu)
            XCTAssertFalse(app.buttons["Bitmap sidecar"].exists)
            XCTAssertFalse(app.buttons["Other file"].exists)
            XCTAssertFalse(app.buttons["Built-in caption"].exists)
            tap(app.buttons["English (external)"])
        }
        play()
        selectFamilyCaption()
        XCTAssertTrue(app.staticTexts["Family sidecar cue"].waitForExistence(timeout: 10))
        let selected = try await receipt()
        XCTAssertGreaterThan(selected.mediaRequests, 0)
        XCTAssertEqual(Array(selected.subtitleRequests.dropFirst(initial.subtitleRequests.count)), ["family-1"])
        XCTAssertEqual(Array(selected.startFiles.dropFirst(initial.startFiles.count)), ["fixture-file"])
        XCTAssertEqual(selected.replannedMediaRequests, 0)
        XCTAssertEqual(selected.rejectedSubtitleRequests, initial.rejectedSubtitleRequests)

        tap(app.descendants(matching: .any)["silo.playback.quality"].firstMatch)
        tap(app.buttons["4 Mbps"])
        XCTAssertTrue(app.staticTexts["Family replacement cue"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Family sidecar cue"].exists)
        let replaced = try await receipt()
        XCTAssertEqual(Array(replaced.subtitleRequests.dropFirst(initial.subtitleRequests.count)), ["family-1", "family-2"])
        XCTAssertEqual(Array(replaced.startFiles.dropFirst(initial.startFiles.count)), ["fixture-file"])
        XCTAssertGreaterThan(replaced.replannedMediaRequests, 0)

        tap(menu)
        tap(app.buttons["Off"])
        XCTAssertFalse(app.staticTexts["Family replacement cue"].exists)
        tap(app.buttons["silo.playback.close"])
        tap(app.navigationBars["Fixture Movie"].buttons["BackButton"])
        tap(app.navigationBars["Movies"].buttons["BackButton"])
        tap(app.descendants(matching: .any)["silo.accountMenu"].firstMatch)
        tap(app.buttons["Switch Profile"])
        tap(app.buttons["silo.profile.fixture-open"])

        play()
        XCTAssertFalse(app.staticTexts["Family replacement cue"].exists)
        tap(menu)
        XCTAssertFalse(app.buttons["English (external)"].exists)
        tap(app.buttons["French (external)"])
        XCTAssertTrue(app.staticTexts["Open profile cue"].waitForExistence(timeout: 10))
        let switched = try await receipt()
        XCTAssertEqual(Array(switched.subtitleRequests.dropFirst(initial.subtitleRequests.count)), ["family-1", "family-2", "open-1"])
        XCTAssertEqual(Array(switched.startFiles.dropFirst(initial.startFiles.count)), ["fixture-file", "fixture-open-file"])
        XCTAssertEqual(switched.rejectedSubtitleRequests, initial.rejectedSubtitleRequests)
        tap(app.buttons["silo.playback.close"])
    }

    @MainActor
    func testDownloadsRemoteSiloCaptionForTheEffectiveFileAndActivatesItDuringPlayback() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_FIXTURE_URL"],
              let address = URL(string: input) else {
            throw XCTSkip("Run this opt-in test with the local Silo remote subtitle fixture.")
        }
        let fixture = address.appendingPathComponent("fixture/playback")
        func receipt() async throws -> RemoteSubtitleReceipt {
            let (data, _) = try await URLSession.shared.data(from: fixture)
            let counters = try JSONDecoder().decode(RemoteSubtitleReceipt.self, from: data)
            guard counters.remoteFixture else { throw XCTSkip("Run with --remote-subtitles.") }
            return counters
        }
        let before = try await receipt()
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()

        let connect = app.descendants(matching: .any)["login.silo"].firstMatch
        for _ in 0..<22 {
            if connect.exists && connect.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        tap(connect)
        type(address.absoluteString, into: app.textFields["silo.address"])
        type("viewer", into: app.textFields["silo.username"])
        type("fixture-password", into: app.secureTextFields["silo.password"])
        tap(app.buttons["silo.signIn"])
        let save = app.sheets["Save Password?"].buttons["Not Now"]
        if save.exists { save.tap() }
        tap(app.buttons["silo.profile.fixture-family"])
        type("1234", into: app.secureTextFields["silo.pin"])
        tap(app.buttons["silo.unlock"])
        tap(app.buttons["silo.library.1"])
        tap(app.buttons["silo.title.movie-fixture"])
        tap(app.buttons["silo.play"])
        XCTAssertTrue(app.buttons["silo.playback.close"].waitForExistence(timeout: 10))
        let menu = app.descendants(matching: .any)["silo.playback.subtitles"].firstMatch
        tap(menu)
        tap(app.buttons["Download Subtitles"])
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Other provider")).firstMatch.waitForExistence(timeout: 10))
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Fixture English Online")).firstMatch)
        XCTAssertTrue(app.staticTexts["Downloaded Silo cue"].waitForExistence(timeout: 20))
        XCTAssertFalse(app.staticTexts["Incorrect Silo cue"].exists)

        let after = try await receipt()
        XCTAssertEqual(after.remoteSearches - before.remoteSearches, 1)
        XCTAssertEqual(after.remoteDownloads - before.remoteDownloads, 1)
        XCTAssertEqual(after.remoteListings, 2)
        XCTAssertEqual(after.remoteReplans, 1)
        XCTAssertGreaterThan(after.remoteReplanPosition ?? 0, 21)
        XCTAssertGreaterThan(after.mediaRequests, 0)
        XCTAssertEqual(after.replannedMediaRequests, 0)
        XCTAssertEqual(Array(after.startFiles.dropFirst(before.startFiles.count)), ["fixture-file"])
        XCTAssertEqual(Array(after.subtitleRequests.dropFirst(before.subtitleRequests.count)), ["saved-59"])
        tap(menu)
        tap(app.buttons["Off"])
        XCTAssertFalse(app.staticTexts["Downloaded Silo cue"].exists)
        tap(app.buttons["silo.playback.close"])
    }

    @MainActor
    func testReplansSiloEmbeddedCaptionsAndOffOnTheCurrentHLSClock() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_EMBEDDED_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run this opt-in test with the local Silo embedded subtitle fixture.")
        }
        let fixture = address.appendingPathComponent("fixture/embedded")
        func receipt() async throws -> EmbeddedSubtitleReceipt {
            let (data, _) = try await URLSession.shared.data(from: fixture)
            return try JSONDecoder().decode(EmbeddedSubtitleReceipt.self, from: data)
        }
        let before = try await receipt()
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        let connect = app.descendants(matching: .any)["login.silo"].firstMatch
        for _ in 0..<22 {
            if connect.exists && connect.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        tap(connect)
        type(address.absoluteString, into: app.textFields["silo.address"])
        type("viewer", into: app.textFields["silo.username"])
        type("fixture-password", into: app.secureTextFields["silo.password"])
        tap(app.buttons["silo.signIn"])
        let save = app.sheets["Save Password?"].buttons["Not Now"]
        if save.exists { save.tap() }
        tap(app.buttons["silo.profile.fixture-family"])
        type("1234", into: app.secureTextFields["silo.pin"])
        tap(app.buttons["silo.unlock"])
        tap(app.buttons["silo.library.1"])
        tap(app.buttons["silo.title.movie-fixture"])
        tap(app.buttons["silo.play"])
        XCTAssertTrue(app.buttons["silo.playback.close"].waitForExistence(timeout: 10))

        let menu = app.descendants(matching: .any)["silo.playback.subtitles"].firstMatch
        tap(menu)
        XCTAssertFalse(app.buttons["Wrong-file track"].exists)
        XCTAssertFalse(app.buttons["Unsupported bitmap"].exists)
        let original = try await receipt()
        XCTAssertEqual(original.mediaRevisions, [0])
        XCTAssertTrue(original.subtitleRequests.isEmpty)
        tap(app.buttons["Embedded English"])
        XCTAssertTrue(app.staticTexts["English extracted cue"].waitForExistence(timeout: 16))
        XCTAssertFalse(app.staticTexts["French extracted cue"].exists)
        tap(menu)
        tap(app.buttons["Embedded French"])
        XCTAssertTrue(app.staticTexts["French extracted cue"].waitForExistence(timeout: 16))
        XCTAssertFalse(app.staticTexts["English extracted cue"].exists)
        tap(menu)
        tap(app.buttons["Off"])
        var positions = try await receipt()
        for _ in 0..<30 where positions.mediaRevisions != [0, 1, 2, 3] {
            try await Task.sleep(for: .milliseconds(300))
            positions = try await receipt()
        }
        XCTAssertEqual(positions.mediaRevisions, [0, 1, 2, 3])
        XCTAssertEqual(Array(positions.openedFiles.dropFirst(before.openedFiles.count)), ["fixture-file"])
        XCTAssertEqual(positions.replans.map(\.index), [3, 5, nil])
        XCTAssertEqual(positions.subtitleRequests, [3, 5])
        XCTAssertEqual(positions.replans.map(\.position), positions.replans.map(\.position).sorted())
        XCTAssertGreaterThan(positions.replans.first?.position ?? 0, 82)
        XCTAssertFalse(app.staticTexts["French extracted cue"].exists)
        tap(app.buttons["silo.playback.close"])
        for _ in 0..<30 {
            let stopped = try await receipt()
            if let sourcePosition = stopped.position {
                XCTAssertGreaterThanOrEqual(sourcePosition, positions.replans.last?.position ?? .infinity)
                XCTAssertEqual(stopped.mediaRevisions, [0, 1, 2, 3])
                return
            }
            try await Task.sleep(for: .milliseconds(300))
        }
        XCTFail("The Silo session should stop at its original source position.")
    }

    @MainActor
    func testSiloSubtitleDelayUsesTheSourceClockAndSurvivesASameItemReplan() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_SUBTITLE_DELAY_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the local Silo subtitle delay fixture.")
        }
        continueAfterFailure = false
        struct Receipt: Decodable {
            struct Replan: Decodable { let index: Int?; let position: Double }
            let openedFiles: [String]
            let replans: [Replan]
            let mediaRevisions: [Int]
            let subtitleRequests: [Int]
            let delayPreferenceWrites: Int
        }
        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/embedded"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        let before = try await receipt()
        let app = openCredentialFixtureTitle(at: address)
        tap(app.buttons["silo.play"])
        let menu = app.descendants(matching: .any)["silo.playback.subtitles"].firstMatch
        let delay = app.buttons["silo.playback.subtitleDelay.open"]
        let pause = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "Play/Pause", "Pause")).firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 12), app.debugDescription)
        tap(menu)
        XCTAssertFalse(delay.exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.42)).tap()
        try await Task.sleep(for: .seconds(2))
        for _ in 0..<2 where !pause.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.42)).tap()
        }
        XCTAssertTrue(pause.isHittable, app.debugDescription)
        tap(pause)
        tap(menu)
        tap(app.buttons["Embedded English"])
        let english = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "English ")).firstMatch
        XCTAssertTrue(english.waitForExistence(timeout: 12), app.debugDescription)

        let earlier = app.buttons["playback.primarySubtitleDelay.earlier"]
        let later = app.buttons["playback.primarySubtitleDelay.later"]
        let reset = app.buttons["playback.primarySubtitleDelay.reset"]
        let done = app.buttons["playback.primarySubtitleDelay.done"]
        let value = app.staticTexts["playback.primarySubtitleDelay.value"]
        let ruler = app.descendants(matching: .any)["playback.primarySubtitleDelay.timeline"].firstMatch
        tap(menu)
        tap(delay)
        XCTAssertEqual(value.label, "0 ms")
        tap(later)
        XCTAssertEqual(value.label, "+100 ms")
        XCTAssertTrue(app.staticTexts["English before anchor"].waitForExistence(timeout: 8))
        XCTAssertEqual(ruler.value as? String, "English before anchor")
        tap(reset)
        tap(earlier)
        XCTAssertEqual(value.label, "-100 ms")
        XCTAssertTrue(app.staticTexts["English after anchor"].waitForExistence(timeout: 8))
        XCTAssertEqual(ruler.value as? String, "English after anchor")
        tap(done)

        tap(menu)
        tap(app.buttons["Embedded French"])
        XCTAssertTrue(app.staticTexts["French after anchor"].waitForExistence(timeout: 12))
        tap(menu)
        tap(delay)
        XCTAssertEqual(value.label, "-100 ms")
        tap(later)
        tap(later)
        XCTAssertEqual(value.label, "+100 ms")
        XCTAssertTrue(app.staticTexts["French before anchor"].waitForExistence(timeout: 8))
        XCTAssertEqual(ruler.value as? String, "French before anchor")
        tap(done)

        tap(menu)
        tap(app.buttons["Off"])
        XCTAssertTrue(app.staticTexts["French before anchor"].waitForNonExistence(timeout: 10))
        tap(menu)
        XCTAssertFalse(delay.exists)
        var result = try await receipt()
        for _ in 0..<20 where result.mediaRevisions != [0, 1, 2, 3] {
            try await Task.sleep(for: .milliseconds(250))
            result = try await receipt()
        }
        XCTAssertEqual(Array(result.openedFiles.dropFirst(before.openedFiles.count)), ["fixture-file"])
        XCTAssertEqual(result.replans.map(\.index), [3, 5, nil])
        let sourceClock = try XCTUnwrap(result.replans.first?.position)
        XCTAssertGreaterThan(sourceClock, 82)
        for replan in result.replans {
            XCTAssertEqual(replan.position, sourceClock, accuracy: 0.1)
        }
        XCTAssertEqual(result.mediaRevisions, [0, 1, 2, 3])
        XCTAssertEqual(result.subtitleRequests, [3, 5])
        XCTAssertEqual(result.delayPreferenceWrites, 0)
    }

    @MainActor
    func testSwitchesAuthorizedSiloHLSTonesAndKeepsBothKindsOfCaption() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_AUDIO_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run this opt-in test with the local Silo audio fixture.")
        }
        let fixture = address.appendingPathComponent("fixture/audio")
        func receipt() async throws -> AudioSwitchReceipt {
            let (data, _) = try await URLSession.shared.data(from: fixture)
            return try JSONDecoder().decode(AudioSwitchReceipt.self, from: data)
        }
        let before = try await receipt()
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        let connect = app.descendants(matching: .any)["login.silo"].firstMatch
        for _ in 0..<22 {
            if connect.exists && connect.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        tap(connect)
        type(address.absoluteString, into: app.textFields["silo.address"])
        type("viewer", into: app.textFields["silo.username"])
        type("fixture-password", into: app.secureTextFields["silo.password"])
        tap(app.buttons["silo.signIn"])
        let save = app.sheets["Save Password?"].buttons["Not Now"]
        if save.exists { save.tap() }
        tap(app.buttons["silo.profile.fixture-family"])
        type("1234", into: app.secureTextFields["silo.pin"])
        tap(app.buttons["silo.unlock"])
        tap(app.buttons["silo.library.1"])
        tap(app.buttons["silo.title.movie-fixture"])
        tap(app.buttons["silo.play"])
        XCTAssertTrue(app.staticTexts["Original embedded cue"].waitForExistence(timeout: 12))

        let audio = app.descendants(matching: .any)["silo.playback.audio"].firstMatch
        tap(audio)
        XCTAssertTrue(app.buttons["English Tone"].exists)
        XCTAssertFalse(app.buttons["Wrong-file audio"].exists)
        tap(app.buttons["French Tone"])
        for _ in 0..<30 {
            let state = try await receipt()
            if state.mediaRevisions.contains(1), state.captions == [4, 4] { break }
            try await Task.sleep(for: .milliseconds(300))
        }
        let french = try await receipt()
        XCTAssertTrue(french.mediaRevisions.contains(1))
        XCTAssertEqual(french.captions, [4, 4])
        XCTAssertTrue(app.staticTexts["Original embedded cue"].waitForExistence(timeout: 10))
        let englishFrequency = try await measureSiloAudio(fixture.appendingPathComponent("probe/0"))
        let frenchFrequency = try await measureSiloAudio(fixture.appendingPathComponent("probe/1"))
        XCTAssertEqual(englishFrequency, 440, accuracy: 25)
        XCTAssertEqual(frenchFrequency, 880, accuracy: 25)

        tap(app.descendants(matching: .any)["silo.playback.subtitles"].firstMatch)
        tap(app.buttons["Downloaded Spanish"])
        XCTAssertTrue(app.staticTexts["Downloaded Spanish cue"].waitForExistence(timeout: 12))
        XCTAssertFalse(app.staticTexts["Original embedded cue"].exists)
        tap(audio)
        tap(app.buttons["English Tone"])
        for _ in 0..<30 {
            let state = try await receipt()
            if state.mediaRevisions == [0, 1, 2, 3], state.captions == [4, 4, 7, 9] { break }
            try await Task.sleep(for: .milliseconds(300))
        }
        let changed = try await receipt()
        XCTAssertEqual(Array(changed.openedFiles.dropFirst(before.openedFiles.count)), ["fixture-file"])
        XCTAssertEqual(changed.versionReads, 1)
        XCTAssertEqual(changed.mediaRevisions, [0, 1, 2, 3])
        XCTAssertEqual(changed.replans.map(\.audio), [1, 1, 0])
        XCTAssertEqual(changed.replans.map(\.embedded), [true, false, false])
        XCTAssertEqual(changed.replans.map(\.position), changed.replans.map(\.position).sorted())
        XCTAssertGreaterThan(changed.replans.first?.position ?? 0, 73)
        XCTAssertEqual(changed.captions, [4, 4, 7, 9])
        XCTAssertTrue(app.staticTexts["Downloaded Spanish cue"].waitForExistence(timeout: 10))
        let returnedFrequency = try await measureSiloAudio(fixture.appendingPathComponent("probe/3"))
        XCTAssertEqual(returnedFrequency, 440, accuracy: 25)
        tap(app.buttons["silo.playback.close"])
        for _ in 0..<30 {
            let stopped = try await receipt()
            if let position = stopped.position {
                XCTAssertGreaterThanOrEqual(position, changed.replans.last?.position ?? .infinity)
                return
            }
            try await Task.sleep(for: .milliseconds(300))
        }
        XCTFail("The Silo session should stop at the original source position.")
    }

    @MainActor
    func testSiloRemembersExactSeriesAudioAcrossAReorderedEpisode() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_SERIES_AUDIO_PREFERENCE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the local Silo series audio preference fixture.")
        }
        continueAfterFailure = false
        struct Receipt: Decodable {
            struct Start: Decodable, Equatable { let session: String; let index: Int }
            let starts: [Start]
            let stops: [String]
            let preferenceReads: Int
            let writes: [Write]
            let deniedReplans: Int
            let mediaRevisions: [Int]
            let unexpected: Int

            struct Write: Decodable {
                let audioTrackIndex: Int
                let audioLanguage: String

                enum CodingKeys: String, CodingKey {
                    case audioTrackIndex = "audio_track_index", audioLanguage = "audio_language"
                }
            }
        }
        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/series-audio"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func waitForRevision(_ revision: Int) async throws -> Receipt {
            var result = try await receipt()
            for _ in 0..<30 where !result.mediaRevisions.contains(revision) {
                try await Task.sleep(for: .milliseconds(200))
                result = try await receipt()
            }
            XCTAssertTrue(result.mediaRevisions.contains(revision))
            return result
        }
        let app = signIntoCredentialFixture(at: address, additionalArguments: ["-autoplayNextEpisode", "NO"])
        tap(app.buttons["silo.library.1"])
        tap(app.descendants(matching: .any)["silo.title.series-imdb-tt940"].firstMatch)
        tap(app.buttons["silo.title.season-imdb-tt940-1"])
        tap(app.buttons["silo.title.episode-imdb-tt940-1-1"])
        tap(app.buttons["silo.play"])
        let close = app.buttons["silo.playback.close"]
        let audio = app.descendants(matching: .any)["silo.playback.audio"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 10), app.debugDescription)
        _ = try await waitForRevision(0)
        try await Task.sleep(for: .milliseconds(1100))
        if !audio.isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.42)).tap() }
        tap(audio)
        XCTAssertFalse(app.buttons["Wrong File Mix"].exists)
        tap(app.buttons["Unplayable Alternate"])
        tap(app.alerts["Couldn’t Change Audio Track"].buttons["OK"])
        let denied = try await receipt()
        XCTAssertEqual(denied.deniedReplans, 1)
        XCTAssertEqual(denied.preferenceReads, 0)
        XCTAssertTrue(denied.writes.isEmpty)

        if !audio.isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.42)).tap() }
        tap(audio)
        tap(app.buttons["French Mix"])
        var saved = try await waitForRevision(1)
        for _ in 0..<30 where saved.writes.isEmpty {
            try await Task.sleep(for: .milliseconds(200))
            saved = try await receipt()
        }
        XCTAssertEqual(saved.preferenceReads, 1)
        XCTAssertEqual(saved.writes.map(\.audioTrackIndex), [1])
        XCTAssertEqual(saved.writes.map(\.audioLanguage), ["fr"])
        let firstFrequency = try await measureSiloAudio(address.appendingPathComponent("fixture/audio/probe/1"))
        XCTAssertEqual(firstFrequency, 880, accuracy: 25)

        if !close.isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.42)).tap() }
        tap(close)
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        tap(app.navigationBars["Audio Episode 1"].buttons["BackButton"])
        tap(app.buttons["silo.title.episode-imdb-tt940-1-2"])
        tap(app.buttons["silo.play"])
        XCTAssertTrue(close.waitForExistence(timeout: 10), app.debugDescription)
        let continued = try await waitForRevision(2)
        let nextFrequency = try await measureSiloAudio(address.appendingPathComponent("fixture/audio/probe/2"))
        XCTAssertEqual(nextFrequency, 880, accuracy: 25)
        XCTAssertEqual(continued.starts, [.init(session: "audio-first", index: 0), .init(session: "audio-next", index: 0)])
        XCTAssertEqual(continued.writes.map(\.audioTrackIndex), [1])
        XCTAssertEqual(continued.preferenceReads, 1)
        XCTAssertEqual(continued.stops, ["audio-first"])
        XCTAssertEqual(continued.unexpected, 0)
        if !close.isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.42)).tap() }
        tap(close)
    }

    @MainActor
    func testPreplaySelectsTracksForTheExtendedSiloEditionAndCanStartWithSubtitlesOff() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_PREPLAY_FIXTURE_URL"],
              let address = URL(string: input), address.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authorized Silo pre-play fixture.")
        }
        struct Receipt: Decodable {
            struct Start: Decodable, Equatable {
                let file: String
                let audio: Int?
                let subtitle: Int?
                let position: Double
            }
            let starts: [Start]
            let stops: [Double?]
            let captions: [Int]
            let mediaReads: Int
            let preferenceWrites: Int
        }
        let endpoint = address.appendingPathComponent("fixture/preplay")
        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: endpoint)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        let connect = app.descendants(matching: .any)["login.silo"].firstMatch
        for _ in 0..<22 {
            if connect.exists && connect.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        tap(connect)
        type(address.absoluteString, into: app.textFields["silo.address"])
        type("viewer", into: app.textFields["silo.username"])
        type("fixture-password", into: app.secureTextFields["silo.password"])
        tap(app.buttons["silo.signIn"])
        let save = app.sheets["Save Password?"].buttons["Not Now"]
        if save.exists { save.tap() }
        tap(app.buttons["silo.profile.fixture-family"])
        type("1234", into: app.secureTextFields["silo.pin"])
        tap(app.buttons["silo.unlock"])
        tap(app.buttons["silo.library.1"])
        tap(app.buttons["silo.title.movie-fixture"])

        let versions = app.descendants(matching: .any)["silo.versions"].firstMatch
        let audio = app.descendants(matching: .any)["silo.preplay.audio"].firstMatch
        let subtitles = app.descendants(matching: .any)["silo.preplay.subtitles"].firstMatch
        let play = app.buttons["silo.play"]
        let close = app.buttons["silo.playback.close"]
        func closePlayback() {
            if !close.isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.42)).tap() }
            tap(close)
            XCTAssertTrue(close.waitForNonExistence(timeout: 6), app.debugDescription)
        }
        tap(versions)
        tap(app.buttons["Extended Cut"])
        for _ in 0..<6 where !audio.isHittable { app.swipeUp() }
        tap(audio)
        XCTAssertFalse(app.buttons["Standard Commentary"].exists)
        tap(app.buttons["French Tone"])
        tap(subtitles)
        tap(app.buttons["Embedded Choice"])
        for _ in 0..<6 where !versions.isHittable { app.swipeDown() }
        tap(versions)
        tap(app.buttons["Standard Cut"])
        tap(versions)
        tap(app.buttons["Extended Cut"])
        for _ in 0..<6 where !audio.isHittable { app.swipeUp() }
        XCTAssertTrue((audio.value as? String)?.contains("Automatic") == true || audio.label.contains("Automatic"))
        XCTAssertTrue((subtitles.value as? String)?.contains("Automatic") == true || subtitles.label.contains("Automatic"))
        tap(audio)
        tap(app.buttons["French Tone"])
        tap(subtitles)
        tap(app.buttons["Embedded Choice"])
        for _ in 0..<6 where !play.isHittable { app.swipeDown() }
        tap(play)
        XCTAssertTrue(app.staticTexts["Preselected native cue"].waitForExistence(timeout: 12), app.debugDescription)
        var first = try await receipt()
        for _ in 0..<24 where first.mediaReads == 0 {
            try await Task.sleep(for: .milliseconds(250))
            first = try await receipt()
        }
        XCTAssertEqual(first.starts, [.init(file: "audio-effective", audio: 1, subtitle: 2, position: 75)])
        XCTAssertEqual(first.captions, [2])
        XCTAssertGreaterThan(first.mediaReads, 0)
        XCTAssertEqual(first.preferenceWrites, 0)
        let heard = try await measureSiloAudio(endpoint.appendingPathComponent("probe"))
        XCTAssertEqual(heard, 880, accuracy: 25)
        closePlayback()

        for _ in 0..<6 where !subtitles.isHittable { app.swipeUp() }
        XCTAssertTrue((audio.value as? String)?.contains("French Tone") == true || audio.label.contains("French Tone"))
        for _ in 0..<6 where !versions.isHittable { app.swipeDown() }
        tap(versions)
        tap(app.buttons["Standard Cut"])
        tap(versions)
        tap(app.buttons["Extended Cut"])
        for _ in 0..<6 where !subtitles.isHittable { app.swipeUp() }
        tap(subtitles)
        tap(app.buttons["Off"])
        for _ in 0..<6 where !play.isHittable { app.swipeDown() }
        tap(play)
        XCTAssertTrue(close.waitForExistence(timeout: 10), app.debugDescription)
        var second = try await receipt()
        for _ in 0..<24 where second.starts.count < 2 || second.mediaReads == 0 {
            try await Task.sleep(for: .milliseconds(250))
            second = try await receipt()
        }
        XCTAssertEqual(second.starts, first.starts + [.init(file: "audio-effective", audio: nil, subtitle: nil, position: 75)])
        XCTAssertEqual(second.captions, [2])
        XCTAssertGreaterThan(second.mediaReads, 0)
        XCTAssertFalse(app.staticTexts["Preselected native cue"].exists)
        closePlayback()
        var stopped = try await receipt()
        for _ in 0..<24 where stopped.stops.count < 2 {
            try await Task.sleep(for: .milliseconds(250))
            stopped = try await receipt()
        }
        XCTAssertEqual(stopped.preferenceWrites, 0)
        XCTAssertEqual(stopped.stops.count, 2)
        XCTAssertTrue(stopped.stops.allSatisfy { ($0 ?? 0) >= 75 })
    }

    @MainActor
    private func measureSiloAudio(_ probe: URL) async throws -> Double {
        let (data, response) = try await URLSession.shared.data(from: probe)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let clip = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        try data.write(to: clip, options: .atomic)
        defer { try? FileManager.default.removeItem(at: clip) }
        let asset = AVURLAsset(url: clip)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let track = try XCTUnwrap(tracks.first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false
        ])
        XCTAssertTrue(reader.canAdd(output))
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        defer { reader.cancelReading() }
        var samplesRead = 0
        var crossings = 0
        var firstCrossing: Int?
        var lastCrossing = 0
        var belowThreshold = false
        var sampleRate = 0.0
        while samplesRead < 24_000, let sample = output.copyNextSampleBuffer() {
            let format = try XCTUnwrap(CMSampleBufferGetFormatDescription(sample))
            let details = try XCTUnwrap(CMAudioFormatDescriptionGetStreamBasicDescription(format))
            sampleRate = details.pointee.mSampleRate
            XCTAssertEqual(details.pointee.mChannelsPerFrame, 1)
            let bytes = try XCTUnwrap(CMSampleBufferGetDataBuffer(sample))
            let length = CMBlockBufferGetDataLength(bytes)
            guard length > 0, length.isMultiple(of: MemoryLayout<Int16>.size) else { continue }
            var pcm = [Int16](repeating: 0, count: length / MemoryLayout<Int16>.size)
            let status = pcm.withUnsafeMutableBytes { contents -> OSStatus in
                guard let destination = contents.baseAddress else { return -1 }
                return CMBlockBufferCopyDataBytes(bytes, atOffset: 0, dataLength: length, destination: destination)
            }
            XCTAssertEqual(status, noErr)
            for (index, value) in pcm.enumerated() {
                if value < -500 {
                    belowThreshold = true
                } else if value > 500, belowThreshold {
                    belowThreshold = false
                    lastCrossing = samplesRead + index
                    if firstCrossing == nil { firstCrossing = lastCrossing }
                    crossings += 1
                }
            }
            samplesRead += pcm.count
        }
        XCTAssertGreaterThanOrEqual(samplesRead, 12_000, "The observed stream must contain decodable audible samples.")
        XCTAssertGreaterThan(crossings, 100)
        let first = try XCTUnwrap(firstCrossing)
        XCTAssertGreaterThan(lastCrossing, first)
        return Double(crossings - 1) * sampleRate / Double(lastCrossing - first)
    }

    @MainActor
    func testRendersSiloBitmapInTheVideoAndTurnsItOffOnTheSameManifest() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_BITMAP_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run this opt-in test with the local Silo bitmap subtitle fixture.")
        }
        let fixture = address.appendingPathComponent("fixture/bitmap")
        func receipt() async throws -> BitmapSubtitleReceipt {
            let (data, _) = try await URLSession.shared.data(from: fixture)
            return try JSONDecoder().decode(BitmapSubtitleReceipt.self, from: data)
        }
        let before = try await receipt()
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        let connect = app.descendants(matching: .any)["login.silo"].firstMatch
        for _ in 0..<22 {
            if connect.exists && connect.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        tap(connect)
        type(address.absoluteString, into: app.textFields["silo.address"])
        type("viewer", into: app.textFields["silo.username"])
        type("fixture-password", into: app.secureTextFields["silo.password"])
        tap(app.buttons["silo.signIn"])
        let save = app.sheets["Save Password?"].buttons["Not Now"]
        if save.exists { save.tap() }
        tap(app.buttons["silo.profile.fixture-family"])
        type("1234", into: app.secureTextFields["silo.pin"])
        tap(app.buttons["silo.unlock"])
        tap(app.buttons["silo.library.1"])
        tap(app.buttons["silo.title.movie-fixture"])
        tap(app.buttons["silo.play"])
        XCTAssertTrue(app.buttons["silo.playback.close"].waitForExistence(timeout: 10))

        let startedPlain = try await waitsForBitmapPixels(burned: false)
        XCTAssertTrue(startedPlain, "The original playing video has no PGS bitmap.")
        let media = address.appendingPathComponent("fixture/audio")
        let originalFrequency = try await measureSiloAudio(media.appendingPathComponent("probe/0"))
        XCTAssertEqual(originalFrequency, 660, accuracy: 25)

        let menu = app.descendants(matching: .any)["silo.playback.subtitles"].firstMatch
        tap(menu)
        XCTAssertFalse(app.buttons["Wrong-file PGS"].exists)
        tap(app.buttons["Bitmap PGS"])
        let renderedBitmap = try await waitsForBitmapPixels(burned: true)
        XCTAssertTrue(renderedBitmap, "The decoded video must display the yellow PGS glyphs.")
        let burned = try await receipt()
        XCTAssertEqual(Set(burned.manifestRevisions), [0, 1])
        XCTAssertEqual(burned.mediaRevisions, [0, 1])
        XCTAssertEqual(burned.sidecarReads, 0)
        let burnedFrequency = try await measureSiloAudio(media.appendingPathComponent("probe/1"))
        XCTAssertEqual(burnedFrequency, 660, accuracy: 25)

        tap(menu)
        XCTAssertFalse(app.buttons["silo.playback.subtitleDelay.open"].exists)
        tap(app.buttons["Off"])
        let clearedBitmap = try await waitsForBitmapPixels(burned: false)
        XCTAssertTrue(clearedBitmap, "Off must restore the playing video without bitmap pixels.")
        let cleared = try await receipt()
        XCTAssertEqual(Array(cleared.openedFiles.dropFirst(before.openedFiles.count)), ["fixture-file"])
        XCTAssertEqual(cleared.replans.map(\.subtitle), [7, nil])
        XCTAssertEqual(cleared.replans.map(\.audio), [1, 1])
        XCTAssertEqual(cleared.replans.map(\.position), cleared.replans.map(\.position).sorted())
        XCTAssertGreaterThan(cleared.replans.first?.position ?? 0, 82)
        XCTAssertEqual(Set(cleared.manifestRevisions), [0, 1, 2])
        XCTAssertEqual(cleared.mediaRevisions, [0, 1, 2])
        XCTAssertEqual(cleared.sidecarReads, 0)
        let clearedFrequency = try await measureSiloAudio(media.appendingPathComponent("probe/2"))
        XCTAssertEqual(clearedFrequency, 660, accuracy: 25)
        tap(app.buttons["silo.playback.close"])
        for _ in 0..<30 {
            let ended = try await receipt()
            if let finalPosition = ended.position {
                XCTAssertGreaterThanOrEqual(finalPosition, cleared.replans.last?.position ?? .infinity)
                return
            }
            try await Task.sleep(for: .milliseconds(300))
        }
        XCTFail("The Silo session should close at the original source position.")
    }

    @MainActor
    private func waitsForBitmapPixels(burned: Bool, minimumYellow: Int = 160) async throws -> Bool {
        let width = 160
        let height = 320
        for _ in 0..<24 {
            let screenshot = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
                guard let context = CGContext(
                    data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                ) else { return false }
                context.interpolationQuality = .none
                context.draw(screenshot, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
                return true
            }
            XCTAssertTrue(drawn)
            var yellow = 0
            var navy = 0
            for y in 97..<223 {
                for x in 32..<128 {
                    let offset = (y * width + x) * 4
                    let red = Int(pixels[offset])
                    let green = Int(pixels[offset + 1])
                    let blue = Int(pixels[offset + 2])
                    if red > minimumYellow, green > minimumYellow, blue < 100 { yellow += 1 }
                    if blue > red + 50, blue > green + 45 { navy += 1 }
                }
            }
            if navy > 400, burned ? yellow > 60 : yellow < 10 { return true }
            try await Task.sleep(for: .milliseconds(300))
        }
        return false
    }

    private struct BitmapSubtitleReceipt: Decodable {
        struct Replan: Decodable {
            let audio: Int
            let subtitle: Int?
            let position: Double
        }

        let openedFiles: [String]
        let replans: [Replan]
        let manifestRevisions: [Int]
        let mediaRevisions: [Int]
        let sidecarReads: Int
        let position: Double?
    }

    @MainActor
    func testRenewsSiloHLSCredentialsAndKeepsPausedSourcePositionAndTracks() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_RENEWAL_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run this opt-in test with the local Silo credential renewal fixture.")
        }
        continueAfterFailure = false
        let app = openCredentialFixtureTitle(at: address)
        try await verifyCredentialPlayback(app: app, address: address, fileID: "fixture-file")
    }

    @MainActor
    func testSelectsSiloEditionAndKeepsItsExactFileThroughLeaseRenewal() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_VERSION_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run this opt-in test with the local Silo edition fixture.")
        }
        continueAfterFailure = false
        let app = openCredentialFixtureTitle(at: address)
        let choices = app.descendants(matching: .any)["silo.versions"].firstMatch
        tap(choices)
        let edition = app.buttons["silo.version.bitmap-effective"].firstMatch
        XCTAssertTrue(edition.waitForExistence(timeout: 5))
        XCTAssertTrue(edition.label.contains("Director's Cut"))
        XCTAssertTrue(edition.label.contains("1080p"))
        tap(edition)
        let fixture = address.appendingPathComponent("fixture/version")
        let (data, _) = try await URLSession.shared.data(from: fixture)
        let authenticatedReads = try JSONDecoder().decode(VersionReceipt.self, from: data)
        XCTAssertGreaterThan(authenticatedReads.versionReads, 0)
        try await verifyCredentialPlayback(app: app, address: address, fileID: "bitmap-effective")
    }

    @MainActor
    func testPlaysSiloLocalTrailerAndFeatureWithoutChangingParentWatchStateOrEdition() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_EXTRAS_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run this opt-in test with the local Silo extras fixture.")
        }
        continueAfterFailure = false
        let fixture = address.appendingPathComponent("fixture/extras")
        func receipt() async throws -> SiloExtrasReceipt {
            let (data, _) = try await URLSession.shared.data(from: fixture)
            return try JSONDecoder().decode(SiloExtrasReceipt.self, from: data)
        }
        let app = openCredentialFixtureTitle(at: address)
        let versions = app.descendants(matching: .any)["silo.versions"].firstMatch
        tap(versions)
        tap(app.buttons["silo.version.parent-extended"])
        XCTAssertTrue(versions.label.contains("Extended Cut"))
        XCTAssertTrue(app.buttons["silo.favorite"].label.contains("Remove Favorite"))
        XCTAssertEqual(app.buttons["silo.play"].label, "Resume")

        let trailer = app.buttons["silo.extra.trailer-local"]
        XCTAssertTrue(trailer.waitForExistence(timeout: 8), "The parent's authorized local trailer should be available.")
        XCTAssertTrue(app.staticTexts["Trailers"].exists)
        XCTAssertFalse(app.buttons["silo.extra.teaser-missing"].exists)
        tap(trailer)
        try await verifySiloExtraMedia(app: app, address: fixture, clip: "trailer", frequency: 440)
        XCTAssertTrue(versions.label.contains("Extended Cut"))
        XCTAssertEqual(app.buttons["silo.play"].label, "Resume")

        let feature = app.buttons["silo.extra.feature-local"]
        for _ in 0..<5 where !feature.isHittable { app.swipeUp() }
        XCTAssertTrue(app.staticTexts["Special Features"].exists)
        tap(feature)
        try await verifySiloExtraMedia(app: app, address: fixture, clip: "feature", frequency: 660)
        for _ in 0..<5 where !versions.isHittable { app.swipeDown() }
        XCTAssertTrue(versions.label.contains("Extended Cut"))
        XCTAssertTrue(app.buttons["silo.favorite"].label.contains("Remove Favorite"))
        XCTAssertEqual(app.buttons["silo.play"].label, "Resume")

        let extras = try await receipt()
        XCTAssertEqual(extras.starts, [.init(file: "71", position: 0), .init(file: "92", position: 0)])
        XCTAssertEqual(extras.childDetails, 0)
        XCTAssertEqual(extras.watchUpdates, 0)
        XCTAssertEqual(extras.stops.map(\.clip), ["trailer", "feature"])
        XCTAssertTrue(extras.stops.allSatisfy { (0..<16).contains($0.position ?? -1) })

        tap(app.buttons["silo.play"])
        try await verifySiloExtraMedia(app: app, address: fixture, clip: "parent", frequency: 880)
        let parent = try await receipt()
        XCTAssertEqual(parent.starts.last, .init(file: "parent-extended", position: 24))
        XCTAssertGreaterThan(parent.stops.last?.position ?? 0, 24)
        XCTAssertEqual(parent.childDetails, 0)
        XCTAssertEqual(parent.watchUpdates, 0)
    }

    @MainActor
    private func verifySiloExtraMedia(app: XCUIApplication, address: URL, clip: String, frequency: Double) async throws {
        let close = app.buttons["silo.playback.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        let probe = address.appendingPathComponent("probe/\(clip)")
        var found = false
        for _ in 0..<30 {
            let (data, _) = try await URLSession.shared.data(from: address)
            let receipt = try JSONDecoder().decode(SiloExtrasReceipt.self, from: data)
            if receipt.media.contains(clip) {
                found = true
                break
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTAssertTrue(found, "The signed player should fetch \(clip)'s actual video.")
        let playedAudio = try await measureSiloAudio(probe)
        XCTAssertEqual(playedAudio, frequency, accuracy: 25)
        tap(close)
        for _ in 0..<30 {
            let (data, _) = try await URLSession.shared.data(from: address)
            let receipt = try JSONDecoder().decode(SiloExtrasReceipt.self, from: data)
            if receipt.stops.contains(where: { $0.clip == clip }) { return }
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTFail("Closing should stop only the active \(clip) playback session.")
    }

    private struct SiloExtrasReceipt: Decodable {
        struct Start: Decodable, Equatable {
            let file: String
            let position: Double
        }

        struct Stop: Decodable {
            let clip: String
            let position: Double?
        }

        let starts: [Start]
        let media: [String]
        let stops: [Stop]
        let childDetails: Int
        let watchUpdates: Int
    }

    @MainActor
    func testOpensSiloCastAndLoadsOwnedFilmographyPages() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_PEOPLE_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run this opt-in test with the local Silo person fixture.")
        }
        continueAfterFailure = false
        let app = openCredentialFixtureTitle(at: address)
        let lead = app.descendants(matching: .any)["silo.credit.cast.123004"].firstMatch
        for _ in 0..<6 where !lead.isHittable { app.swipeUp() }
        XCTAssertTrue(lead.waitForExistence(timeout: 8), "The authenticated title should show its lead cast credit.")
        XCTAssertTrue(lead.label.contains("Alex Vale"))
        XCTAssertTrue(lead.label.contains("Captain Meridian"))
        XCTAssertTrue(app.staticTexts["Cast"].exists)
        XCTAssertFalse(app.staticTexts["Duplicate Lead"].exists)
        XCTAssertFalse(app.staticTexts["Camera Only"].exists)
        XCTAssertFalse(app.buttons["Unlinked Narrator"].exists)
        tap(lead)
        XCTAssertTrue(app.navigationBars["Alex Vale"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Captain Meridian led the second expedition."].waitForExistence(timeout: 8))
        let birthplace = app.descendants(matching: .any)["silo.person.birthplace"].firstMatch
        XCTAssertTrue(birthplace.waitForExistence(timeout: 5))
        let renderedBirthplace = birthplace.label.contains("Cedar Point") ||
            (birthplace.value as? String)?.contains("Cedar Point") == true || birthplace.staticTexts["Cedar Point"].exists
        XCTAssertTrue(renderedBirthplace, "The native birthplace row should expose the verified provider value.")
        let imdb = app.descendants(matching: .any)["silo.person.link.imdb"].firstMatch
        let tmdb = app.descendants(matching: .any)["silo.person.link.tmdb"].firstMatch
        XCTAssertTrue(imdb.waitForExistence(timeout: 8))
        XCTAssertTrue(tmdb.waitForExistence(timeout: 8))
        XCTAssertTrue(imdb.isHittable)
        XCTAssertTrue(tmdb.isHittable)
        XCTAssertTrue(imdb.label.contains("IMDb"))
        XCTAssertTrue(tmdb.label.contains("TMDB"))
        XCTAssertTrue(app.staticTexts["Filmography"].exists)
        let first = app.descendants(matching: .any)["silo.person.title.movie-crew-first"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        let loadMore = app.buttons["silo.person.more"]
        for _ in 0..<5 where !loadMore.isHittable { app.swipeUp() }
        tap(loadMore)
        let second = app.descendants(matching: .any)["silo.person.title.movie-crew-next"].firstMatch
        XCTAssertTrue(second.waitForExistence(timeout: 8))
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "silo.person.title.movie-crew-first").count, 1)
        XCTAssertFalse(app.staticTexts["Season Container"].exists)
        XCTAssertFalse(loadMore.exists, "A repeated cursor must not leave an endless Load More action.")
        for _ in 0..<5 where !second.isHittable { app.swipeUp() }
        tap(second)
        XCTAssertTrue(app.staticTexts["The profile's older expedition is available in the local library."].waitForExistence(timeout: 8))
        let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/people"))
        let receipt = try JSONDecoder().decode(SiloPeopleReceipt.self, from: data)
        XCTAssertEqual(receipt.people, ["123004"])
        XCTAssertEqual(receipt.cursors, [nil, "older-person-page"])
        XCTAssertEqual(receipt.openedTitles, ["movie-crew-next"])
        XCTAssertEqual(receipt.rejections, 0)
    }

    @MainActor
    func testSiloRequestsSearchOpensTypedDetailsAndRechecksAccess() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_REQUESTS_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run this opt-in test with the local Silo Requests fixture.")
        }
        continueAfterFailure = false
        let app = signIntoCredentialFixture(at: address)
        let entry = app.buttons["silo.requests.open"]
        XCTAssertTrue(entry.waitForExistence(timeout: 12), app.debugDescription)
        tap(entry)
        let search = app.searchFields["Search Requests"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8), app.debugDescription)
        tap(search)
        search.typeText("Heat & Smoke\n")

        let movie = app.buttons["silo.requests.result.movie.949"]
        let series = app.buttons["silo.requests.result.series.949"]
        XCTAssertTrue(movie.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(series.exists, app.debugDescription)
        XCTAssertFalse(app.staticTexts["Owned Heat"].exists)
        tap(app.buttons["silo.requests.more"])
        XCTAssertTrue(app.buttons["silo.requests.result.movie.71"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.buttons.matching(identifier: "silo.requests.result.movie.949").count, 1)

        tap(series)
        XCTAssertTrue(app.staticTexts["Details of the exact series."].waitForExistence(timeout: 8), app.debugDescription)
        let status = app.descendants(matching: .any)["silo.requests.detail.status"].firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 8), app.debugDescription)
        let showsPending = status.label.contains("Pending") || (status.value as? String)?.contains("Pending") == true
            || status.staticTexts["Pending"].exists
        XCTAssertTrue(showsPending, status.debugDescription)
        XCTAssertTrue(app.navigationBars["Heat: The Series"].exists)
        tap(app.navigationBars["Heat: The Series"].buttons["BackButton"])

        var deny = URLRequest(url: address.appendingPathComponent("fixture/deny-requests"))
        deny.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: deny)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        tap(movie)
        XCTAssertTrue(app.staticTexts["Requests Unavailable"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Details of the exact series."].exists)
        let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/requests"))
        let receipt = try JSONDecoder().decode(SiloRequestsReceipt.self, from: data)
        XCTAssertEqual(receipt.searchPages, [1, 2])
        XCTAssertEqual(receipt.details, ["series:949"])
        XCTAssertGreaterThanOrEqual(receipt.statusChecks, 5)
        XCTAssertEqual(receipt.rejections, 0)
        XCTAssertEqual(receipt.writes, 0)
    }

    @MainActor
    func testSiloMovieRequestConfirmsExplicitlyAndReconcilesTheLostResponse() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_MOVIE_REQUEST_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Silo movie request fixture.")
        }
        continueAfterFailure = false
        func receipt() async throws -> SiloRequestsReceipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/requests"))
            return try JSONDecoder().decode(SiloRequestsReceipt.self, from: data)
        }
        let app = signIntoCredentialFixture(at: address)
        tap(app.buttons["silo.requests.open"])
        let search = app.searchFields["Search Requests"].firstMatch
        tap(search)
        search.typeText("Heat & Smoke\n")
        tap(app.buttons["silo.requests.result.movie.949"])
        XCTAssertTrue(app.staticTexts["Verified movie synopsis."].waitForExistence(timeout: 8))
        let submit = app.buttons["silo.requests.movie.submit"]
        let dialog = app.alerts["Request Movie?"]
        tap(submit)
        XCTAssertTrue(dialog.waitForExistence(timeout: 8))
        let awaitingConfirmation = try await receipt()
        XCTAssertEqual(awaitingConfirmation.writes, 0)
        tap(dialog.buttons["Cancel"])
        let cancelled = try await receipt()
        XCTAssertEqual(cancelled.writes, 0)

        tap(submit)
        tap(dialog.buttons["Request Movie"])
        let status = app.descendants(matching: .any)["silo.requests.detail.status"].firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 12), app.debugDescription)
        let pending = status.label.contains("Pending") || (status.value as? String)?.contains("Pending") == true
            || status.staticTexts["Pending"].exists
        XCTAssertTrue(pending, status.debugDescription)
        XCTAssertFalse(submit.exists)
        let completed = try await receipt()
        XCTAssertEqual(completed.writes, 1)
        XCTAssertEqual(completed.details, ["movie:949", "movie:949", "movie:949"])
        XCTAssertEqual(completed.rejections, 0)
    }

    @MainActor
    func testSiloSeriesRequestsOnlyTheConfirmedEligibleSeasonsAndReconcilesResponse() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_SERIES_REQUEST_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Silo series request fixture.")
        }
        continueAfterFailure = false
        func receipt() async throws -> SiloRequestsReceipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/requests"))
            return try JSONDecoder().decode(SiloRequestsReceipt.self, from: data)
        }
        let app = signIntoCredentialFixture(at: address)
        tap(app.buttons["silo.requests.open"])
        let search = app.searchFields["Search Requests"].firstMatch
        tap(search)
        search.typeText("Heat & Smoke\n")
        tap(app.buttons["silo.requests.result.series.949"])
        let chooseSeasons = app.buttons["silo.requests.series.choose"]
        tap(chooseSeasons)

        let confirm = app.buttons["silo.requests.series.confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(confirm.isEnabled)
        for season in [1, 3, 4, 7] {
            let option = app.buttons["silo.requests.season.pick.\(season)"]
            XCTAssertTrue(option.exists, app.debugDescription)
            XCTAssertFalse(option.isEnabled, option.debugDescription)
        }
        let second = app.buttons["silo.requests.season.pick.2"]
        let fifth = app.buttons["silo.requests.season.pick.5"]
        tap(second)
        XCTAssertTrue(second.wait(for: \.isSelected, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertTrue(confirm.isEnabled)
        tap(app.buttons["silo.requests.series.cancel"])
        let cancelled = try await receipt()
        XCTAssertEqual(cancelled.writes, 0)

        tap(chooseSeasons)
        XCTAssertTrue(confirm.waitForExistence(timeout: 8))
        XCTAssertFalse(confirm.isEnabled, "Reopening the picker should start with no selected seasons.")
        tap(fifth)
        tap(second)
        XCTAssertTrue(fifth.isSelected)
        XCTAssertTrue(second.isSelected)
        let selections = XCTAttachment(screenshot: app.screenshot())
        selections.name = "Silo series season selection"
        selections.lifetime = .keepAlways
        add(selections)
        let beforeConfirmation = try await receipt()
        XCTAssertEqual(beforeConfirmation.writes, 0)
        tap(confirm)

        let status = app.descendants(matching: .any)["silo.requests.detail.status"].firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 12), app.debugDescription)
        let pending = status.label.contains("Pending") || (status.value as? String)?.contains("Pending") == true
            || status.staticTexts["Pending"].exists
        XCTAssertTrue(pending, status.debugDescription)
        let completed = try await receipt()
        XCTAssertEqual(completed.requestedSeasons, [2, 5])
        XCTAssertEqual(completed.writes, 1)
        XCTAssertEqual(completed.details, ["series:949", "series:949", "series:949"])
        XCTAssertEqual(completed.rejections, 0)
    }

    @MainActor
    func testSiloMyRequestsRestoresDurableStatusAndRetainsAuthorizedTypedHistory() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_REQUEST_HISTORY_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run with the local Silo Requests history fixture.")
        }
        continueAfterFailure = false
        let app = signIntoCredentialFixture(at: address)
        tap(app.buttons["silo.requests.open"])
        let history = app.buttons["silo.requests.history.open"]
        tap(history)
        let movie = app.buttons["silo.requests.history.row.request-movie"]
        let series = app.buttons["silo.requests.history.row.request-series"]
        XCTAssertTrue(movie.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(movie.label.contains("Pending"), movie.debugDescription)
        XCTAssertTrue(series.label.contains("Approved"), series.debugDescription)
        XCTAssertTrue(series.label.contains("2, 5"), series.debugDescription)

        let more = app.buttons["silo.requests.history.more"]
        tap(more)
        XCTAssertTrue(app.buttons["silo.requests.history.row.earlier-series"].waitForExistence(timeout: 8))
        XCTAssertTrue(movie.label.contains("Processing"), movie.debugDescription)
        XCTAssertFalse(more.exists)

        tap(series)
        XCTAssertTrue(app.staticTexts["Details of the exact series."].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.navigationBars["Heat: The Series"].exists)
        XCTAssertFalse(app.buttons["silo.requests.series.choose"].exists)
        tap(app.navigationBars["Heat: The Series"].buttons["BackButton"])
        XCTAssertTrue(movie.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(movie.label.contains("Processing"), movie.debugDescription)
        tap(app.navigationBars["My Requests"].buttons["BackButton"])

        var completion = URLRequest(url: address.appendingPathComponent("fixture/complete-history"))
        completion.httpMethod = "POST"
        let (_, completionResponse) = try await URLSession.shared.data(for: completion)
        XCTAssertEqual((completionResponse as? HTTPURLResponse)?.statusCode, 204)
        tap(history)
        XCTAssertTrue(movie.waitForExistence(timeout: 8))
        XCTAssertTrue(movie.label.contains("Available"), movie.debugDescription)

        var deny = URLRequest(url: address.appendingPathComponent("fixture/deny-requests"))
        deny.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: deny)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        tap(movie)
        XCTAssertTrue(app.staticTexts["Requests Unavailable"].waitForExistence(timeout: 8), app.debugDescription)
        let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/requests"))
        let receipt = try JSONDecoder().decode(SiloRequestsReceipt.self, from: data)
        XCTAssertEqual(receipt.historyCursors, [nil, "next/+== ?cursor&", nil])
        XCTAssertEqual(receipt.details, ["series:949"])
        XCTAssertEqual(receipt.rejections, 0)
        XCTAssertEqual(receipt.writes, 0)
    }

    @MainActor
    func testSiloCancelsOnlyTheConfirmedOwnedRequestAndReconcilesLostResponse() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_CANCEL_REQUEST_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run with the local Silo Requests cancellation fixture.")
        }
        continueAfterFailure = false
        func receipt() async throws -> SiloRequestsReceipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/requests"))
            return try JSONDecoder().decode(SiloRequestsReceipt.self, from: data)
        }
        let app = signIntoCredentialFixture(at: address)
        tap(app.buttons["silo.requests.open"])
        let history = app.buttons["silo.requests.history.open"]
        tap(history)
        let id = "7390012345678901234"
        let movie = app.buttons["silo.requests.history.row." + id]
        let approvedSeries = app.buttons["silo.requests.history.row.request-series"]
        XCTAssertTrue(movie.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(movie.label.contains("Pending"), movie.debugDescription)
        XCTAssertTrue(approvedSeries.label.contains("Approved"), approvedSeries.debugDescription)

        let cancel = app.buttons["silo.requests.history.cancel." + id]
        movie.swipeLeft()
        tap(cancel)
        let confirmation = app.alerts["Cancel Request?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5), app.debugDescription)
        let beforeConfirmation = try await receipt()
        XCTAssertEqual(beforeConfirmation.writes, 0)
        tap(confirmation.buttons["Keep Request"])
        let retained = try await receipt()
        XCTAssertEqual(retained.writes, 0)

        movie.swipeLeft()
        tap(cancel)
        tap(confirmation.buttons["Cancel Request"])
        let cancelled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "Cancelled"),
                                                  object: movie)
        await fulfillment(of: [cancelled], timeout: 12)
        XCTAssertTrue(approvedSeries.label.contains("Approved"))
        XCTAssertFalse(cancel.exists)
        tap(app.navigationBars["My Requests"].buttons["BackButton"])
        tap(history)
        XCTAssertTrue(movie.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(movie.label.contains("Cancelled"), movie.debugDescription)

        let result = try await receipt()
        XCTAssertEqual(result.writes, 1)
        XCTAssertEqual(result.cancelledRequestID, id)
        XCTAssertEqual(result.cancellationRecords, ["pending", "cancelled"])
        XCTAssertEqual(result.cancellationViewerChecks, 2)
        XCTAssertEqual(result.rejections, 0)
    }

    @MainActor
    func testSiloRequestsDiscoverPagesMoviesAndSeriesAndOpensTheExactTitle() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_REQUESTS_DISCOVER_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run with the local Silo Requests Discover fixture.")
        }
        continueAfterFailure = false
        func receipt() async throws -> SiloRequestsReceipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/requests"))
            return try JSONDecoder().decode(SiloRequestsReceipt.self, from: data)
        }
        let app = signIntoCredentialFixture(at: address)
        tap(app.buttons["silo.requests.open"])
        tap(app.buttons["silo.requests.discover.open"])
        let movie = app.buttons["silo.requests.discover.trending_movies.movie.949"]
        let series = app.buttons["silo.requests.discover.trending_series.series.949"]
        XCTAssertTrue(movie.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(series.waitForExistence(timeout: 8), app.debugDescription)
        let initial = try await receipt()
        XCTAssertEqual(initial.discoverPages, ["trending_movies": [1], "trending_series": [1]])
        XCTAssertEqual(initial.details, [])

        let movieMore = app.buttons["silo.requests.discover.trending_movies.more"]
        let seriesMore = app.buttons["silo.requests.discover.trending_series.more"]
        tap(movieMore)
        XCTAssertTrue(app.buttons["silo.requests.discover.trending_movies.movie.71"].waitForExistence(timeout: 8))
        XCTAssertFalse(movieMore.exists)
        XCTAssertEqual(app.buttons.matching(identifier: "silo.requests.discover.trending_movies.movie.949").count, 1)
        let moviesPaged = try await receipt()
        XCTAssertEqual(moviesPaged.discoverPages, ["trending_movies": [1, 3], "trending_series": [1]])
        tap(seriesMore)
        XCTAssertTrue(app.buttons["silo.requests.discover.trending_series.series.77"].waitForExistence(timeout: 8))
        XCTAssertFalse(seriesMore.exists)

        tap(series)
        XCTAssertTrue(app.staticTexts["Details of the exact series."].waitForExistence(timeout: 8))
        tap(app.navigationBars["Heat: The Series"].buttons["BackButton"])
        let popular = app.segmentedControls["silo.requests.discover.group"].buttons["Popular"]
        tap(popular)
        XCTAssertTrue(app.buttons["silo.requests.discover.popular_movies.movie.81"].waitForExistence(timeout: 8))
        let popularSeries = app.buttons["silo.requests.discover.popular_series.series.82"]
        XCTAssertTrue(popularSeries.waitForExistence(timeout: 8))
        let browsing = try await receipt()
        XCTAssertEqual(browsing.discoverPages, ["trending_movies": [1, 3], "trending_series": [1, 2],
                                                 "popular_movies": [1], "popular_series": [1]])
        XCTAssertEqual(browsing.details, ["series:949"])
        tap(app.segmentedControls["silo.requests.discover.group"].buttons["Trending"])
        XCTAssertTrue(app.buttons["silo.requests.discover.trending_movies.movie.71"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["silo.requests.discover.trending_series.series.77"].exists)
        tap(popular)
        XCTAssertTrue(popularSeries.waitForExistence(timeout: 8))

        var deny = URLRequest(url: address.appendingPathComponent("fixture/deny-requests"))
        deny.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: deny)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        tap(popularSeries)
        XCTAssertTrue(app.staticTexts["Requests Unavailable"].waitForExistence(timeout: 8), app.debugDescription)
        let completed = try await receipt()
        XCTAssertEqual(completed.discoverPages, browsing.discoverPages)
        XCTAssertEqual(completed.details, ["series:949"])
        XCTAssertEqual(completed.rejections, 0)
        XCTAssertEqual(completed.writes, 0)
    }

    @MainActor
    func testSiloRequestsWatchlistReopensCurrentTitlesAndUsesTypedDetails() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_REQUESTS_WATCHLIST_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run with the local Silo Requests Watchlist fixture.")
        }
        continueAfterFailure = false
        func receipt() async throws -> SiloRequestsReceipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/requests"))
            return try JSONDecoder().decode(SiloRequestsReceipt.self, from: data)
        }
        func fixtureChange(_ path: String) async throws {
            var change = URLRequest(url: address.appendingPathComponent(path))
            change.httpMethod = "POST"
            let (_, response) = try await URLSession.shared.data(for: change)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        }
        let app = signIntoCredentialFixture(at: address)
        tap(app.buttons["silo.requests.open"])
        let open = app.buttons["silo.requests.watchlist.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 8), app.debugDescription)
        let unopened = try await receipt()
        XCTAssertEqual(unopened.watchlistReads, [])
        tap(open)

        let movie = app.buttons["silo.requests.watchlist.movie.949"]
        let series = app.buttons["silo.requests.watchlist.series.949"]
        XCTAssertTrue(movie.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(series.exists)
        XCTAssertTrue(series.label.contains("2022"))
        XCTAssertTrue(series.label.contains("TV-MA"))
        XCTAssertEqual(app.buttons.matching(identifier: "silo.requests.watchlist.movie.949").count, 1)
        let initial = try await receipt()
        XCTAssertEqual(initial.watchlistReads, [0])
        XCTAssertEqual(initial.details, [])

        tap(series)
        XCTAssertTrue(app.staticTexts["Details of the exact series."].waitForExistence(timeout: 8))
        tap(app.navigationBars["Heat: The Series"].buttons["BackButton"])
        tap(app.navigationBars["Watchlist"].buttons["BackButton"])
        try await fixtureChange("fixture/update-watchlist")
        tap(open)
        XCTAssertTrue(app.buttons["silo.requests.watchlist.movie.71"].waitForExistence(timeout: 8))
        XCTAssertTrue(series.exists)
        XCTAssertFalse(movie.exists)

        tap(app.navigationBars["Watchlist"].buttons["BackButton"])
        try await fixtureChange("fixture/deny-requests")
        tap(open)
        XCTAssertTrue(app.staticTexts["Requests Unavailable"].waitForExistence(timeout: 8), app.debugDescription)
        let completed = try await receipt()
        XCTAssertEqual(completed.watchlistReads, [0, 1])
        XCTAssertEqual(completed.details, ["series:949"])
        XCTAssertEqual(completed.rejections, 0)
        XCTAssertEqual(completed.writes, 0)
    }

    @MainActor
    func testSiloWatchlistAddsAndConfirmsRemovalOfTheExactSeries() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_WATCHLIST_EDIT_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run with the local Silo Watchlist change fixture.")
        }
        continueAfterFailure = false
        func receipt() async throws -> SiloRequestsReceipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/requests"))
            return try JSONDecoder().decode(SiloRequestsReceipt.self, from: data)
        }
        let app = signIntoCredentialFixture(at: address)
        tap(app.buttons["silo.requests.open"])
        tap(app.buttons["silo.requests.discover.open"])
        tap(app.buttons["silo.requests.discover.trending_series.series.949"])
        XCTAssertTrue(app.staticTexts["Details of the exact series."].waitForExistence(timeout: 8))
        let add = app.buttons["silo.requests.watchlist.change.add"]
        let remove = app.buttons["silo.requests.watchlist.change.remove"]
        let before = try await receipt()
        XCTAssertEqual(before.writes, 0)
        tap(add)
        XCTAssertTrue(remove.waitForExistence(timeout: 10), app.debugDescription)
        let added = try await receipt()
        XCTAssertEqual(added.watchlistOperations, ["PUT:series:949"])
        XCTAssertEqual(added.watchlistMembershipReads.map { Array($0.suffix(2)) }, [false, true])

        tap(app.navigationBars["Heat: The Series"].buttons["BackButton"])
        tap(app.navigationBars["Discover"].buttons["BackButton"])
        tap(app.buttons["silo.requests.watchlist.open"])
        let matchingMovie = app.buttons["silo.requests.watchlist.movie.949"]
        let matchingSeries = app.buttons["silo.requests.watchlist.series.949"]
        XCTAssertTrue(matchingMovie.waitForExistence(timeout: 8))
        tap(matchingSeries)
        tap(remove)
        let confirmation = app.alerts["Remove from Watchlist?"]
        tap(confirmation.buttons["Cancel"])
        let kept = try await receipt()
        XCTAssertEqual(kept.writes, 1)
        tap(remove)
        tap(confirmation.buttons["Remove from Watchlist"])
        XCTAssertTrue(add.waitForExistence(timeout: 10), app.debugDescription)
        tap(app.navigationBars["Heat: The Series"].buttons["BackButton"])
        XCTAssertTrue(matchingMovie.waitForExistence(timeout: 8))
        let disappeared = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: matchingSeries)
        await fulfillment(of: [disappeared], timeout: 8)

        let completed = try await receipt()
        XCTAssertEqual(completed.watchlistOperations, ["PUT:series:949", "DELETE:series:949"])
        XCTAssertEqual(completed.watchlistMembershipReads.map { Array($0.suffix(2)) }, [true, false])
        XCTAssertEqual(completed.details, Array(repeating: "series:949", count: 6))
        XCTAssertEqual(completed.rejections, 0)
        XCTAssertEqual(completed.writes, 2)
    }

    @MainActor
    func testSiloRequestsOpensAndPlaysTheExactLinkedLibraryMovie() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_REQUESTS_LIBRARY_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run with the local Silo Requests linked-library fixture.")
        }
        continueAfterFailure = false
        func requestsReceipt() async throws -> SiloRequestsReceipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/requests"))
            return try JSONDecoder().decode(SiloRequestsReceipt.self, from: data)
        }
        struct Playback: Decodable { let mediaRequests: Int; let startFiles: [String]; let position: Double? }
        func playbackReceipt() async throws -> Playback {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/playback"))
            return try JSONDecoder().decode(Playback.self, from: data)
        }
        let app = signIntoCredentialFixture(at: address)
        tap(app.buttons["silo.requests.open"])
        tap(app.buttons["silo.requests.discover.open"])
        tap(app.buttons["silo.requests.discover.trending_movies.movie.949"])
        let open = app.buttons["silo.requests.library.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 8), app.debugDescription)
        let visible = try await requestsReceipt()
        XCTAssertEqual(visible.libraryReads, [])
        tap(open)
        XCTAssertTrue(app.staticTexts["Exact playable title from the Silo library."].waitForExistence(timeout: 8), app.debugDescription)

        let versions = app.descendants(matching: .any)["silo.versions"].firstMatch
        tap(versions)
        let original = app.buttons["silo.version.fixture-file"]
        XCTAssertTrue(original.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(original.label.contains("Library Fixture Original"))
        tap(original)
        let beforePlay = try await playbackReceipt()
        XCTAssertEqual(beforePlay.startFiles, [])
        XCTAssertEqual(beforePlay.mediaRequests, 0)
        tap(app.buttons["silo.play"])
        let close = app.buttons["silo.playback.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 12), app.debugDescription)
        var playback = try await playbackReceipt()
        for _ in 0..<30 where playback.mediaRequests == 0 {
            try await Task.sleep(for: .milliseconds(150))
            playback = try await playbackReceipt()
        }
        XCTAssertEqual(playback.startFiles, ["fixture-file"])
        XCTAssertGreaterThan(playback.mediaRequests, 0)
        try await Task.sleep(for: .seconds(2))
        if !close.isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.42)).tap() }
        tap(close)
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        for _ in 0..<30 where (playback.position ?? 0) <= 0 {
            try await Task.sleep(for: .milliseconds(150))
            playback = try await playbackReceipt()
        }
        XCTAssertGreaterThan(playback.position ?? 0, 0)
        tap(app.navigationBars["Linked Library Movie"].buttons["BackButton"])
        XCTAssertTrue(open.waitForExistence(timeout: 8))
        let authorized = try await requestsReceipt()
        let confirmedLibraryReads = try XCTUnwrap(authorized.libraryReads)
        XCTAssertGreaterThanOrEqual(confirmedLibraryReads.count, 2)
        XCTAssertEqual(Set(confirmedLibraryReads), ["movie-fixture"])

        var revoke = URLRequest(url: address.appendingPathComponent("fixture/deny-requests"))
        revoke.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: revoke)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        tap(open)
        XCTAssertTrue(app.staticTexts["Requests Unavailable"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["silo.play"].exists)
        let rejected = try await requestsReceipt()
        XCTAssertEqual(rejected.libraryReads, authorized.libraryReads)
        XCTAssertEqual(rejected.rejections, 0)
        XCTAssertEqual(rejected.writes, 0)
        let finalPlayback = try await playbackReceipt()
        XCTAssertEqual(finalPlayback.startFiles, ["fixture-file"])
    }

    @MainActor
    func testSiloLinkedLibraryPlayWaitsForTheVerifiedCatalogDetail() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_REQUESTS_LIBRARY_FENCE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the local Silo linked-library verification fixture.")
        }
        continueAfterFailure = false
        func requestsReceipt() async throws -> SiloRequestsReceipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/requests"))
            return try JSONDecoder().decode(SiloRequestsReceipt.self, from: data)
        }
        struct Playback: Decodable { let startFiles: [String]; let mediaRequests: Int }
        func playbackReceipt() async throws -> Playback {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/playback"))
            return try JSONDecoder().decode(Playback.self, from: data)
        }
        let app = signIntoCredentialFixture(at: address)
        tap(app.buttons["silo.requests.open"])
        tap(app.buttons["silo.requests.discover.open"])
        tap(app.buttons["silo.requests.discover.trending_movies.movie.949"])
        tap(app.buttons["silo.requests.library.open"])
        let play = app.buttons["silo.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        var receipt = try await requestsReceipt()
        for _ in 0..<30 where receipt.libraryVerificationWaiting != true {
            try await Task.sleep(for: .milliseconds(150))
            receipt = try await requestsReceipt()
        }
        XCTAssertEqual(receipt.libraryVerificationWaiting, true)
        XCTAssertFalse(play.isEnabled)
        let before = try await playbackReceipt()
        XCTAssertEqual(before.startFiles, [])
        XCTAssertEqual(before.mediaRequests, 0)

        var release = URLRequest(url: address.appendingPathComponent("fixture/release-library-verification"))
        release.httpMethod = "POST"
        let (_, released) = try await URLSession.shared.data(for: release)
        XCTAssertEqual((released as? HTTPURLResponse)?.statusCode, 204)
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: play)
        await fulfillment(of: [enabled], timeout: 8)
        XCTAssertTrue(app.descendants(matching: .any)["silo.versions"].firstMatch.waitForExistence(timeout: 8))
        let after = try await playbackReceipt()
        XCTAssertEqual(after.startFiles, [])
        XCTAssertEqual(after.mediaRequests, 0)
    }

    private struct SiloRequestsReceipt: Decodable {
        let statusChecks: Int
        let searchPages: [Int]
        let details: [String]
        let rejections: Int
        let writes: Int
        let requestedSeasons: [Int]?
        let historyCursors: [String?]?
        let discoverPages: [String: [Int]]?
        let watchlistReads: [Int]?
        let libraryReads: [String]?
        let libraryVerificationWaiting: Bool?
        let watchlistOperations: [String]?
        let watchlistMembershipReads: [Bool]?
        let cancelledRequestID: String?
        let cancellationRecords: [String]?
        let cancellationViewerChecks: Int?
    }

    private struct SiloPeopleReceipt: Decodable {
        let people: [String]
        let cursors: [String?]
        let openedTitles: [String]
        let rejections: Int
    }

    @MainActor
    func testSearchesSiloPeopleWithoutLosingTitlesAndOpensTheExistingPersonPage() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_PEOPLE_SEARCH_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run this opt-in test with the local Silo People search fixture.")
        }
        continueAfterFailure = false
        let fixture = address.appendingPathComponent("fixture/people-search")
        func receipt() async throws -> SiloPeopleSearchReceipt {
            let (data, _) = try await URLSession.shared.data(from: fixture)
            return try JSONDecoder().decode(SiloPeopleSearchReceipt.self, from: data)
        }
        let app = signIntoCredentialFixture(at: address)
        let search = app.searchFields.firstMatch
        if !search.isHittable { app.swipeDown() }
        type("blocked", into: search)
        let title = app.buttons["silo.title.movie-blocked-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        let scopes = app.segmentedControls["silo.search.scope"]
        let people = scopes.buttons["People"]
        let titles = scopes.buttons["Titles"]
        XCTAssertTrue(people.waitForExistence(timeout: 8), "The normal Silo search should have a People's result scope.")
        tap(people)
        XCTAssertTrue(app.staticTexts["People Search Unavailable"].waitForExistence(timeout: 8))
        tap(titles)
        XCTAssertTrue(title.waitForExistence(timeout: 8), "An unavailable People route must leave title results accessible.")

        tap(search)
        search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 7) + "ale")
        tap(people)
        var calls = try await receipt()
        for _ in 0..<30 where !calls.queries.contains("ale") {
            try await Task.sleep(for: .milliseconds(150))
            calls = try await receipt()
        }
        XCTAssertTrue(calls.queries.contains("ale"))
        tap(search)
        search.typeText("x")
        let match = app.buttons["silo.search.person.123004"]
        XCTAssertTrue(match.waitForExistence(timeout: 8), "The latest exact-search person should replace the held query.")
        let (_, release) = try await URLSession.shared.data(from: fixture.appendingPathComponent("release"))
        XCTAssertEqual((release as? HTTPURLResponse)?.statusCode, 204)
        XCTAssertFalse(app.staticTexts["Stale Search Credit"].exists)
        XCTAssertFalse(app.staticTexts["Duplicate Person"].exists)
        XCTAssertFalse(app.staticTexts["Missing Identity"].exists)
        tap(match)
        XCTAssertTrue(app.navigationBars["Alex Vale"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Captain Meridian led the second expedition."].waitForExistence(timeout: 8))
        XCTAssertTrue(app.descendants(matching: .any)["silo.person.title.movie-crew-first"].firstMatch.waitForExistence(timeout: 8))
        let completed = try await receipt()
        XCTAssertTrue(completed.queries.contains("blocked"))
        XCTAssertTrue(completed.queries.contains("alex"))
        XCTAssertTrue(completed.titleQueries.contains("blocked"))
        XCTAssertEqual(completed.people, ["123004"])
        XCTAssertEqual(completed.cursors, [nil])
        XCTAssertEqual(completed.rejections, 0)
    }

    @MainActor
    func testSiloPersonOpensAuthorizedRequestsSearchWithExplicitTypedResults() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_PERSON_REQUESTS_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run with the local Silo person Requests fixture.")
        }
        continueAfterFailure = false
        let endpoint = address.appendingPathComponent("fixture/person-requests")
        func receipt() async throws -> SiloPersonRequestsReceipt {
            let (data, _) = try await URLSession.shared.data(from: endpoint)
            return try JSONDecoder().decode(SiloPersonRequestsReceipt.self, from: data)
        }
        let app = signIntoCredentialFixture(at: address)
        let search = app.searchFields.firstMatch
        if !search.isHittable { app.swipeDown() }
        type("alex", into: search)
        tap(app.segmentedControls["silo.search.scope"].buttons["People"])
        let person = app.buttons["silo.search.person.123004"]
        let namesake = app.buttons["silo.search.person.123005"]
        XCTAssertTrue(namesake.waitForExistence(timeout: 8), app.debugDescription)
        tap(person)
        XCTAssertTrue(app.staticTexts["Captain Meridian led the second expedition."].waitForExistence(timeout: 8))
        XCTAssertTrue(app.descendants(matching: .any)["silo.person.title.movie-crew-first"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(app.descendants(matching: .any)["silo.person.link.imdb"].firstMatch.exists)
        let entry = app.buttons["silo.person.requests.open"]
        XCTAssertTrue(entry.waitForExistence(timeout: 8), app.debugDescription)
        let beforeOpen = try await receipt()
        XCTAssertEqual(beforeOpen.people, ["123004"])
        XCTAssertTrue(beforeOpen.statusChecks.contains(true))
        XCTAssertEqual(beforeOpen.queries, [])
        XCTAssertEqual(beforeOpen.details, [])

        tap(entry)
        let movie = app.buttons["silo.requests.result.movie.949"]
        let series = app.buttons["silo.requests.result.series.949"]
        XCTAssertTrue(series.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(movie.exists)
        XCTAssertEqual(app.searchFields.firstMatch.value as? String, "Alex Vale")
        let beforeSelection = try await receipt()
        XCTAssertEqual(beforeSelection.queries, ["Alex Vale"])
        XCTAssertEqual(beforeSelection.details, [])

        tap(series)
        XCTAssertTrue(app.staticTexts["The exact matching series in Requests."].waitForExistence(timeout: 8))
        tap(app.navigationBars["Expedition"].buttons["BackButton"])
        tap(app.navigationBars["Requests"].buttons["Close"])
        XCTAssertTrue(app.navigationBars["Alex Vale"].waitForExistence(timeout: 8))
        tap(app.navigationBars["Alex Vale"].buttons["BackButton"])

        var revoke = URLRequest(url: endpoint.appendingPathComponent("revoke"))
        revoke.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: revoke)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        tap(person)
        XCTAssertTrue(app.staticTexts["Captain Meridian led the second expedition."].waitForExistence(timeout: 8))
        var completed = try await receipt()
        for _ in 0..<35 where !completed.statusChecks.contains(false) {
            try await Task.sleep(for: .milliseconds(150))
            completed = try await receipt()
        }
        XCTAssertTrue(completed.statusChecks.contains(false))
        XCTAssertFalse(entry.exists)
        XCTAssertTrue(app.descendants(matching: .any)["silo.person.link.imdb"].firstMatch.exists)
        XCTAssertEqual(completed.people, ["123004", "123004"])
        XCTAssertEqual(completed.queries, ["Alex Vale"])
        XCTAssertEqual(completed.details, ["series:949"])
        XCTAssertEqual(completed.rejections, 0)
        XCTAssertEqual(completed.writes, 0)
    }

    private struct SiloPersonRequestsReceipt: Decodable {
        let people: [String]
        let statusChecks: [Bool]
        let queries: [String]
        let details: [String]
        let rejections: Int
        let writes: Int
    }

    private struct SiloPeopleSearchReceipt: Decodable {
        let queries: [String]
        let titleQueries: [String]
        let people: [String]
        let cursors: [String?]
        let rejections: Int
    }

    @MainActor
    func testOpensSiloRelatedTitlesAndHidesUnavailableOrEmptyRecommendations() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_SIMILAR_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run this opt-in test with the local Silo recommendations fixture.")
        }
        continueAfterFailure = false
        let fixture = address.appendingPathComponent("fixture/similar")
        func receipt() async throws -> SiloSimilarReceipt {
            let (data, _) = try await URLSession.shared.data(from: fixture)
            return try JSONDecoder().decode(SiloSimilarReceipt.self, from: data)
        }
        func expectRequest(_ title: String) async throws {
            var counters = try await receipt()
            for _ in 0..<30 where !counters.requests.contains(title) {
                try await Task.sleep(for: .milliseconds(200))
                counters = try await receipt()
            }
            XCTAssertTrue(counters.requests.contains(title))
            XCTAssertEqual(counters.rejections, 0)
        }
        let app = openCredentialFixtureTitle(at: address)
        let shelf = app.staticTexts["More Like This"]
        let related = app.descendants(matching: .any)["silo.related.movie-recommended-detail"].firstMatch
        for _ in 0..<6 where !related.isHittable { app.swipeUp() }
        XCTAssertTrue(related.waitForExistence(timeout: 8), "The authorized title should show its Silo More Like This row.")
        XCTAssertTrue(shelf.exists)
        XCTAssertTrue(related.label.contains("Related Feature"))
        XCTAssertFalse(app.staticTexts["Self Recommendation"].exists)
        XCTAssertFalse(app.staticTexts["Unsupported Book"].exists)
        XCTAssertFalse(app.staticTexts["Duplicate Feature"].exists)
        tap(related)
        XCTAssertTrue(app.staticTexts["The recommended feature has its own authorized detail."].waitForExistence(timeout: 8))
        try await expectRequest("movie-recommended-detail")
        XCTAssertFalse(shelf.exists)
        XCTAssertTrue(app.buttons["silo.play"].exists)
        tap(app.navigationBars.buttons.firstMatch)

        let series = app.descendants(matching: .any)["silo.related.series-recommended-detail"].firstMatch
        for _ in 0..<6 where !series.isHittable { app.swipeUp() }
        tap(series)
        XCTAssertTrue(app.staticTexts["The recommended series still loads without more recommendations."].waitForExistence(timeout: 8))
        try await expectRequest("series-recommended-detail")
        XCTAssertFalse(shelf.exists)
        let completed = try await receipt()
        XCTAssertEqual(completed.opened, ["movie-recommended-detail", "series-recommended-detail"])
        XCTAssertEqual(completed.rejections, 0)
    }

    private struct SiloSimilarReceipt: Decodable {
        let requests: [String]
        let opened: [String]
        let rejections: Int
    }

    @MainActor
    func testBrowsesSiloPersonalAndLibraryCollectionsWithSeparateMemberCursors() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_COLLECTIONS_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run this opt-in test with the local Silo collections fixture.")
        }
        continueAfterFailure = false
        let app = signIntoCredentialFixture(at: address)
        let personal = app.descendants(matching: .any)["silo.collections.personal"].firstMatch
        XCTAssertTrue(personal.waitForExistence(timeout: 8), "The authorized Silo profile should have a Collections entry.")
        tap(personal)
        let personalCard = app.descendants(matching: .any)["silo.collection.personal.same-collection"].firstMatch
        XCTAssertTrue(personalCard.waitForExistence(timeout: 8))
        XCTAssertTrue(personalCard.label.contains("Weekend Films"))
        XCTAssertFalse(app.staticTexts["Studio Collection"].exists)
        tap(personalCard)
        XCTAssertTrue(app.staticTexts["A personal list for the household profile."].waitForExistence(timeout: 8))
        let first = app.descendants(matching: .any)["silo.title.movie-personal-first"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        let more = app.buttons["Load More"]
        for _ in 0..<5 where !more.isHittable { app.swipeUp() }
        tap(more)
        let next = app.descendants(matching: .any)["silo.title.movie-personal-next"].firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 8))
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "silo.title.movie-personal-first").count, 1)
        XCTAssertFalse(more.exists)
        tap(next)
        XCTAssertTrue(app.staticTexts["A personal collection member opens its authorized title detail."].waitForExistence(timeout: 8))
        tap(app.navigationBars.buttons.firstMatch)
        tap(app.navigationBars.buttons.firstMatch)
        tap(app.navigationBars.buttons.firstMatch)

        tap(app.buttons["silo.library.1"])
        let library = app.descendants(matching: .any)["silo.collections.library.1"].firstMatch
        tap(library)
        let curated = app.descendants(matching: .any)["silo.collection.library.1.same-collection"].firstMatch
        XCTAssertTrue(curated.waitForExistence(timeout: 8))
        XCTAssertTrue(curated.label.contains("Studio Collection"))
        XCTAssertFalse(app.staticTexts["Weekend Films"].exists)
        tap(curated)
        XCTAssertTrue(app.staticTexts["A collection curated for this library."].waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["Personal First Film"].exists)
        tap(app.descendants(matching: .any)["silo.title.movie-library-first"].firstMatch)
        XCTAssertTrue(app.staticTexts["This curated collection member belongs to the selected library."].waitForExistence(timeout: 8))

        let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/collections"))
        let receipt = try JSONDecoder().decode(SiloCollectionsReceipt.self, from: data)
        XCTAssertTrue(receipt.lists.contains("personal"))
        XCTAssertEqual(receipt.lists.last, "library")
        XCTAssertTrue(receipt.pages.contains(.init(source: "user_collection", id: "same-collection", library: nil, cursor: nil)))
        XCTAssertTrue(receipt.pages.contains(.init(source: "user_collection", id: "same-collection", library: nil, cursor: "personal-next")))
        XCTAssertEqual(receipt.pages.last, .init(source: "library_collection", id: "same-collection", library: "1", cursor: nil))
        XCTAssertEqual(receipt.opened, ["movie-personal-next", "movie-library-first"])
        XCTAssertEqual(receipt.rejections, 0)
    }

    @MainActor
    func testAddsSiloTitleToExistingAndNewAuthorizedCollections() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_COLLECTION_EDIT_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the local Silo collection-edit fixture.")
        }
        continueAfterFailure = false
        func receipt() async throws -> SiloCollectionEditReceipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/collection-edit"))
            return try JSONDecoder().decode(SiloCollectionEditReceipt.self, from: data)
        }

        let app = openCredentialFixtureTitle(at: address)
        let add = app.buttons["silo.collection.add"]
        XCTAssertTrue(add.waitForExistence(timeout: 8), "An authorized Silo movie needs Add to Collection.")
        let showCreate = app.buttons["silo.collection.create"]
        let createName = app.textFields["silo.collection.create.name"]
        let cancel = app.buttons["silo.collection.cancel"]
        let existing = app.buttons["silo.collection.add.owned-open"]

        tap(add)
        XCTAssertTrue(existing.waitForExistence(timeout: 8))
        for denied in ["Smart Picks", "Imported Picks", "Shared Picks"] {
            XCTAssertFalse(app.buttons[denied].exists)
            XCTAssertFalse(app.staticTexts[denied].exists)
        }
        tap(showCreate)
        XCTAssertTrue(createName.waitForExistence(timeout: 8))
        tap(cancel)
        let canceled = try await receipt()
        XCTAssertTrue(canceled.writes.isEmpty)

        tap(add)
        tap(app.buttons["silo.collection.add.owned-locked"])
        XCTAssertTrue(app.descendants(matching: .any)["silo.collection.error"].firstMatch.waitForExistence(timeout: 8))
        tap(existing)
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 8))

        tap(add)
        tap(showCreate)
        type("Rainy Night", into: createName)
        tap(app.buttons["silo.collection.create.save"])
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 8))
        let newMembership = app.descendants(matching: .any)["silo.membership.personal.created"].firstMatch
        for _ in 0..<3 where !newMembership.exists { app.swipeUp() }
        XCTAssertTrue(newMembership.waitForExistence(timeout: 8), "The open title should refresh its memberships after adding.")

        tap(app.navigationBars.buttons.firstMatch)
        tap(app.navigationBars.buttons.firstMatch)
        tap(app.descendants(matching: .any)["silo.collections.personal"].firstMatch)
        let created = app.descendants(matching: .any)["silo.collection.personal.created"].firstMatch
        tap(created)
        XCTAssertTrue(app.descendants(matching: .any)["silo.title.movie-fixture"].firstMatch.waitForExistence(timeout: 8))
        let saved = try await receipt()
        XCTAssertEqual(saved.writes, [
            .init(method: "PUT", collection: "owned-locked", status: 409),
            .init(method: "PUT", collection: "owned-open", status: 204),
            .init(method: "POST", collection: "created", status: 201),
            .init(method: "PUT", collection: "created", status: 204),
        ])
        XCTAssertEqual(saved.readBack, ["created"])
        XCTAssertEqual(saved.unexpected, 0)
    }

    @MainActor
    func testRemovesSiloMemberOnlyAfterConfirmationAndRefreshesItsCollection() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_COLLECTION_REMOVAL_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the local Silo collection-removal fixture.")
        }
        continueAfterFailure = false
        func receipt() async throws -> SiloCollectionRemovalReceipt {
            let url = address.appendingPathComponent("fixture/collection-removal")
            let (data, _) = try await URLSession.shared.data(from: url)
            return try JSONDecoder().decode(SiloCollectionRemovalReceipt.self, from: data)
        }

        let app = signIntoCredentialFixture(at: address)
        tap(app.descendants(matching: .any)["silo.collections.personal"].firstMatch)
        tap(app.descendants(matching: .any)["silo.collection.personal.owned"].firstMatch)
        let member = app.descendants(matching: .any)["silo.title.movie-fixture"].firstMatch
        let survivor = app.descendants(matching: .any)["silo.title.movie-kept"].firstMatch
        XCTAssertTrue(member.waitForExistence(timeout: 8))
        tap(app.buttons["Load More"])
        XCTAssertTrue(survivor.waitForExistence(timeout: 8))

        @MainActor
        func prompt() {
            XCTAssertTrue(member.isHittable)
            member.press(forDuration: 0.8)
            let removeAction = app.buttons["Remove from Collection"].firstMatch
            XCTAssertTrue(removeAction.waitForExistence(timeout: 6), "The owned manual collection needs a contextual removal action.")
            tap(removeAction)
            XCTAssertTrue(app.alerts["Remove from Collection?"].waitForExistence(timeout: 8))
        }

        prompt()
        tap(app.alerts["Remove from Collection?"].buttons["Cancel"])
        XCTAssertTrue(member.exists)
        var state = try await receipt()
        XCTAssertEqual(state.pages.count, 2)
        XCTAssertTrue(state.writes.isEmpty)

        prompt()
        tap(app.alerts["Remove from Collection?"].buttons["Remove"])
        let rejection = app.alerts["Couldn’t Remove Title"]
        XCTAssertTrue(rejection.waitForExistence(timeout: 8))
        tap(rejection.buttons["OK"])
        XCTAssertTrue(member.exists)
        XCTAssertTrue(survivor.exists)
        state = try await receipt()
        XCTAssertEqual(state.pages.count, 2)
        XCTAssertEqual(state.writes, [.init(collection: "owned", title: "movie-fixture", status: 409)])

        prompt()
        tap(app.alerts["Remove from Collection?"].buttons["Remove"])
        XCTAssertTrue(member.waitForNonExistence(timeout: 8))
        XCTAssertTrue(survivor.exists)
        XCTAssertTrue(app.staticTexts["1 Title"].waitForExistence(timeout: 8))
        state = try await receipt()
        XCTAssertEqual(state.pages, [
            .init(source: "user_collection", collection: "owned", cursor: nil),
            .init(source: "user_collection", collection: "owned", cursor: "second"),
            .init(source: "user_collection", collection: "owned", cursor: nil),
        ])
        XCTAssertEqual(state.writes, [
            .init(collection: "owned", title: "movie-fixture", status: 409),
            .init(collection: "owned", title: "movie-fixture", status: 204),
        ])

        tap(app.navigationBars.buttons.firstMatch)
        tap(app.descendants(matching: .any)["silo.collection.personal.shared"].firstMatch)
        XCTAssertTrue(member.waitForExistence(timeout: 8))
        member.press(forDuration: 0.8)
        XCTAssertFalse(app.buttons["Remove from Collection"].exists)
        if app.navigationBars["Fixture Movie"].exists { tap(app.navigationBars.buttons.firstMatch) }
        tap(app.navigationBars.buttons.firstMatch)
        tap(app.navigationBars.buttons.firstMatch)

        tap(app.buttons["silo.library.1"])
        tap(app.descendants(matching: .any)["silo.collections.library.1"].firstMatch)
        tap(app.descendants(matching: .any)["silo.collection.library.1.owned"].firstMatch)
        XCTAssertTrue(member.waitForExistence(timeout: 8))
        member.press(forDuration: 0.8)
        XCTAssertFalse(app.buttons["Remove from Collection"].exists)
        let final = try await receipt()
        XCTAssertEqual(final.writes, state.writes)
        XCTAssertEqual(Array(final.pages.suffix(2)), [
            .init(source: "user_collection", collection: "shared", cursor: nil),
            .init(source: "library_collection", collection: "owned", cursor: nil),
        ])
        XCTAssertEqual(final.unexpected, 0)
    }

    private struct SiloCollectionRemovalReceipt: Decodable {
        struct Write: Decodable, Equatable {
            let collection: String
            let title: String
            let status: Int
        }

        struct Page: Decodable, Equatable {
            let source: String
            let collection: String
            let cursor: String?
        }

        let writes: [Write]
        let pages: [Page]
        let unexpected: Int
    }

    private struct SiloCollectionEditReceipt: Decodable {
        struct Write: Decodable, Equatable {
            let method: String
            let collection: String
            let status: Int
        }

        let writes: [Write]
        let readBack: [String]
        let unexpected: Int
    }

    @MainActor
    func testEnablesSiloHomeCollectionsAndOpensExactPersonalAndCuratedTitles() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_HOME_COLLECTIONS_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the local Silo Home Collections fixture.")
        }
        continueAfterFailure = false
        func receipt() async throws -> SiloHomeCollectionsReceipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/home-collections"))
            return try JSONDecoder().decode(SiloHomeCollectionsReceipt.self, from: data)
        }

        let app = signIntoCredentialFixture(at: address)
        let edit = app.buttons["silo.editHome"]
        let personal = app.descendants(matching: .any)["silo.home.collection.personal.same-home-id"].firstMatch
        let curated = app.descendants(matching: .any)["silo.home.collection.library.1.same-home-id"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 8))
        XCTAssertFalse(personal.exists)
        let off = try await receipt()
        XCTAssertTrue(off.collections.isEmpty)
        tap(edit)

        let row = app.switches["home.row.silo:collections"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8), "Silo Edit Home should offer the optional Collections shelf.")
        let toggle = row.switches.firstMatch
        let value = toggle.exists ? toggle : row
        XCTAssertEqual(value.value as? String, "0")
        if toggle.exists { toggle.tap() }
        else { row.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap() }
        XCTAssertEqual(value.value as? String, "1")
        tap(app.buttons["Done"])

        XCTAssertTrue(curated.waitForExistence(timeout: 8))
        XCTAssertTrue(personal.waitForExistence(timeout: 8))
        XCTAssertTrue(personal.label.contains("Personal Home Collection"))
        XCTAssertTrue(curated.label.contains("Curated Home Collection"))
        XCTAssertFalse(app.buttons["silo.library.3"].exists)

        tap(personal)
        tap(app.descendants(matching: .any)["silo.title.movie-home-personal"].firstMatch)
        XCTAssertTrue(app.staticTexts["The Home shelf used the personal collection scope."].waitForExistence(timeout: 8))
        tap(app.navigationBars.buttons.firstMatch)
        tap(app.navigationBars.buttons.firstMatch)
        tap(curated)
        tap(app.descendants(matching: .any)["silo.title.movie-home-curated"].firstMatch)
        XCTAssertTrue(app.staticTexts["The Home shelf kept the curated library scope."].waitForExistence(timeout: 8))
        let enabled = try await receipt()
        XCTAssertEqual(Set(enabled.collections), [
            "/api/v2/collections", "/api/v2/library/1/collections", "/api/v2/library/2/collections",
        ])
        XCTAssertEqual(enabled.members, ["user_collection", "library_collection"])
        XCTAssertEqual(enabled.unexpected, 0)

        tap(app.navigationBars.buttons.firstMatch)
        tap(app.navigationBars.buttons.firstMatch)
        tap(edit)
        if toggle.exists { toggle.tap() }
        else { row.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap() }
        XCTAssertEqual(value.value as? String, "0")
        tap(app.buttons["Done"])
        XCTAssertTrue(curated.waitForNonExistence(timeout: 8))
        XCTAssertFalse(personal.exists)
    }

    private struct SiloHomeCollectionsReceipt: Decodable {
        let collections: [String]
        let members: [String]
        let unexpected: Int
    }

    @MainActor
    func testOpensConfirmedSiloTitleMembershipAndKeepsUnavailableTitleUsable() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_TITLE_MEMBERSHIP_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the local Silo title-membership fixture.")
        }
        continueAfterFailure = false
        func receipt() async throws -> SiloTitleMembershipReceipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/title-memberships"))
            return try JSONDecoder().decode(SiloTitleMembershipReceipt.self, from: data)
        }

        let app = openCredentialFixtureTitle(at: address)
        let section = app.staticTexts["Collection Membership"]
        for _ in 0..<3 where !section.exists { app.swipeUp() }
        XCTAssertTrue(section.waitForExistence(timeout: 8), "The authorized movie should show confirmed collection membership.")
        let owned = app.descendants(matching: .any)["silo.membership.personal.movie-club"].firstMatch
        XCTAssertTrue(owned.waitForExistence(timeout: 8))
        XCTAssertTrue(owned.label.contains("Movie Club"))
        XCTAssertTrue(app.descendants(matching: .any)["silo.membership.personal.legacy-list"].firstMatch.exists)
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "silo.membership.personal.movie-club").count, 1)
        for denied in ["False Membership", "Missing Membership", "Inexact Membership", "Foreign Collection",
                       "Foreign Duplicate", "Curated Collection"] {
            XCTAssertFalse(app.staticTexts[denied].exists)
            XCTAssertFalse(app.buttons[denied].exists)
        }
        let beforeOpen = try await receipt()
        XCTAssertTrue(beforeOpen.members.isEmpty)
        XCTAssertTrue(beforeOpen.lookups.contains(.init(title: "movie-fixture", status: 200)))

        tap(owned)
        tap(app.descendants(matching: .any)["silo.title.movie-membership-sibling"].firstMatch)
        XCTAssertTrue(app.staticTexts["The title membership link used the authorized personal collection."].waitForExistence(timeout: 8))
        tap(app.navigationBars.buttons.firstMatch)
        tap(app.navigationBars.buttons.firstMatch)
        tap(app.navigationBars.buttons.firstMatch)
        tap(app.descendants(matching: .any)["silo.title.movie-membership-unavailable"].firstMatch)
        XCTAssertTrue(app.staticTexts["The details remain available when Silo cannot check memberships."].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["silo.play"].exists)
        var final = try await receipt()
        for _ in 0..<16 where !final.lookups.contains(.init(title: "movie-membership-unavailable", status: 503)) {
            try await Task.sleep(for: .milliseconds(250))
            final = try await receipt()
        }
        XCTAssertTrue(final.lookups.contains(.init(title: "movie-membership-unavailable", status: 503)))
        XCTAssertFalse(section.exists)
        XCTAssertFalse(owned.exists)
        XCTAssertEqual(final.members, ["movie-club"])
        XCTAssertEqual(final.unexpected, 0)
    }

    private struct SiloTitleMembershipReceipt: Decodable {
        struct Lookup: Decodable, Equatable {
            let title: String
            let status: Int
        }

        let lookups: [Lookup]
        let members: [String]
        let unexpected: Int
    }

    @MainActor
    func testSiloHomeDefaultActionPlaysOnlyTheAuthorizedActivityEpisode() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_HOME_ACTIVITY_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the local Silo Home activity playback fixture.")
        }
        continueAfterFailure = false
        let app = signIntoCredentialFixture(at: address)
        let resume = app.buttons["Saved Episode"]
        let next = app.buttons["Currently Playing"]
        let denied = app.buttons["Unavailable at Selection"]
        let close = app.buttons["silo.playback.close"]
        let manualPlay = app.buttons["silo.play"]
        let edit = app.buttons["silo.editHome"]
        let back = { (title: String) in app.navigationBars[title].buttons["BackButton"].firstMatch }

        tap(resume)
        XCTAssertTrue(manualPlay.waitForExistence(timeout: 8))
        XCTAssertFalse(close.exists)
        let initial = try await siloHomePlaybackReceipt(address)
        XCTAssertTrue(initial.events.isEmpty)
        tap(back("Saved Episode"))
        for _ in 0..<4 where !edit.isHittable { app.swipeUp() }
        tap(edit)
        let action = app.descendants(matching: .any)["home.activity.default-action"].firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 8), "Silo Edit Home needs a Default Action picker.")
        tap(action)
        tap(app.buttons["Play immediately"].firstMatch)
        tap(app.buttons["Done"])

        for _ in 0..<4 where !resume.isHittable { app.swipeDown() }
        tap(resume)
        XCTAssertTrue(close.waitForExistence(timeout: 12), app.debugDescription)
        let resumed = try await siloHomePlaybackReceipt(address, untilStreaming: "browser-target")
        let resumeStarts = resumed.events.filter { $0.kind == "start" }
        XCTAssertEqual(resumeStarts.map(\.file), ["file-browser-target"])
        XCTAssertEqual(resumeStarts.map(\.position), [9.5])
        XCTAssertTrue(app.buttons["silo.playback.episodes"].waitForExistence(timeout: 8), app.debugDescription)
        tap(close)
        XCTAssertTrue(manualPlay.waitForExistence(timeout: 10))
        tap(back("Saved Episode"))

        for _ in 0..<4 where !resume.isHittable { app.swipeDown() }
        resume.press(forDuration: 0.8)
        tap(app.buttons["home.activity.open-details"])
        XCTAssertTrue(manualPlay.waitForExistence(timeout: 8))
        XCTAssertFalse(close.exists)
        let details = try await siloHomePlaybackReceipt(address)
        XCTAssertEqual(details.events.filter { $0.kind == "start" }.map(\.file), ["file-browser-target"])
        tap(back("Saved Episode"))

        tap(next)
        XCTAssertTrue(close.waitForExistence(timeout: 12), app.debugDescription)
        let started = try await siloHomePlaybackReceipt(address, untilStreaming: "browser-current")
        let starts = started.events.filter { $0.kind == "start" }
        XCTAssertEqual(starts.map(\.file), ["file-browser-target", "file-browser-current"])
        XCTAssertEqual(starts.map(\.position), [9.5, 0])
        tap(close)
        tap(back("Currently Playing"))
        tap(denied)
        XCTAssertTrue(app.buttons["Try Again"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(close.exists)
        let final = try await siloHomePlaybackReceipt(address)
        XCTAssertEqual(final.events.filter { $0.kind == "start" }.map(\.file), starts.map(\.file))
        XCTAssertTrue(final.lookups.contains(where: { $0.id == "episode-imdb-tt921-2-1" && $0.status == 403 }))
        XCTAssertEqual(final.unexpected, 0)
    }

    private struct SiloHomeActivityReceipt: Decodable {
        struct Event: Decodable {
            let kind: String
            let file: String?
            let position: Double?
        }

        struct Lookup: Decodable {
            let id: String
            let status: Int
        }

        let events: [Event]
        let media: [String: Int]
        let lookups: [Lookup]
        let unexpected: Int
    }

    private func siloHomePlaybackReceipt(_ fixture: URL, untilStreaming session: String? = nil) async throws -> SiloHomeActivityReceipt {
        let deadline = ContinuousClock.now + .seconds(12)
        repeat {
            let (data, response) = try await URLSession.shared.data(from: fixture.appending(path: "fixture/episode-browser"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let receipt = try JSONDecoder().decode(SiloHomeActivityReceipt.self, from: data)
            if session == nil || (session.flatMap { receipt.media[$0] } ?? 0) > 0 { return receipt }
            try await Task.sleep(for: .milliseconds(200))
        } while ContinuousClock.now < deadline
        throw NSError(domain: "Silo Home activity playback fixture", code: 1)
    }

    @MainActor
    func testDismissesExactSiloHomeCardsAfterAStaleResponseAndPreservesOtherShelves() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_HOME_DISMISSALS_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the local Silo Home dismissal fixture.")
        }
        continueAfterFailure = false
        func receipt() async throws -> SiloHomeDismissalReceipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/home-dismissals"))
            return try JSONDecoder().decode(SiloHomeDismissalReceipt.self, from: data)
        }

        let app = signIntoCredentialFixture(at: address)
        let resume = app.buttons["Dismiss This Movie"]
        let next = app.buttons["Hide This Episode"]
        let unrelatedResume = app.buttons["Keep Watching This Movie"]
        let crossShelf = app.buttons["Same Show in Continue Watching"]
        let unrelatedNext = app.buttons["Keep This Next Episode"]
        let gem = app.buttons["Keep This Hidden Gem"]
        XCTAssertTrue(resume.waitForExistence(timeout: 8))
        let edit = app.buttons["silo.editHome"]
        for _ in 0..<4 where !edit.isHittable { app.swipeUp() }
        tap(edit)
        let row = app.switches["Hidden Gems"]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        let toggle = row.switches.firstMatch
        if toggle.exists { toggle.tap() }
        else { row.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap() }
        tap(app.buttons["Done"])
        XCTAssertTrue(gem.waitForExistence(timeout: 8))
        let before = try await receipt()
        XCTAssertTrue(before.writes.isEmpty)

        @MainActor
        func hide(_ card: XCUIElement, action: String) {
            for _ in 0..<4 where !card.isHittable { app.swipeDown() }
            XCTAssertTrue(card.isHittable)
            card.press(forDuration: 0.8)
            let hide = app.buttons[action].firstMatch
            XCTAssertTrue(hide.waitForExistence(timeout: 6), "The Silo Home card should offer its authenticated Hide action.")
            tap(hide)
        }

        hide(resume, action: "Hide from Continue Watching")
        let stale = app.alerts["Couldn’t Hide Title"]
        XCTAssertTrue(stale.waitForExistence(timeout: 8))
        tap(stale.buttons["OK"])
        XCTAssertTrue(resume.exists)
        let refreshed = try await receipt()
        XCTAssertEqual(refreshed.writes, [
            .init(path: "/api/v2/home/dismissals/continue_watching/movie-dismiss-target",
                  body: ["progress_updated_at": "2026-10-14T20:15:00.125Z"], status: 409),
        ])
        XCTAssertGreaterThan(refreshed.watchReads, before.watchReads)
        XCTAssertEqual(refreshed.curatedReads, before.curatedReads)

        hide(resume, action: "Hide from Continue Watching")
        XCTAssertTrue(resume.waitForNonExistence(timeout: 8))
        XCTAssertTrue(unrelatedResume.exists)
        hide(next, action: "Hide from Next Up")
        XCTAssertTrue(next.waitForNonExistence(timeout: 8))
        XCTAssertTrue(crossShelf.waitForNonExistence(timeout: 8))
        XCTAssertTrue(unrelatedNext.exists)
        XCTAssertTrue(unrelatedResume.exists)
        XCTAssertTrue(gem.exists)

        let saved = try await receipt()
        XCTAssertEqual(saved.writes, refreshed.writes + [
            .init(path: "/api/v2/home/dismissals/continue_watching/movie-dismiss-target",
                  body: ["progress_updated_at": "2026-10-14T20:16:12.500Z"], status: 204),
            .init(path: "/api/v2/home/dismissals/next_up/episode-imdb-tt0472954-17-1",
                  body: ["series_id": "series-imdb-tt0472954"], status: 204),
        ])
        XCTAssertEqual(saved.curatedReads, before.curatedReads)
        XCTAssertEqual(saved.unexpected, 0)
    }

    private struct SiloHomeDismissalReceipt: Decodable {
        struct Write: Decodable, Equatable {
            let path: String
            let body: [String: String]
            let status: Int
        }
        let writes: [Write]
        let watchReads: Int
        let curatedReads: Int
        let unexpected: Int
    }

    @MainActor
    func testPlaysTheAuthorizedSiloSeriesEpisodeAndItsFirstEpisodeFromTheBeginning() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_SERIES_PLAY_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the local Silo series playback fixture.")
        }
        continueAfterFailure = false
        func receipt() async throws -> SiloSeriesPlayReceipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/series-play"))
            return try JSONDecoder().decode(SiloSeriesPlayReceipt.self, from: data)
        }

        let app = signIntoCredentialFixture(at: address)
        tap(app.buttons["silo.library.1"])
        tap(app.descendants(matching: .any)["silo.title.series-imdb-tt800"].firstMatch)
        let resume = app.buttons["silo.series.play"]
        let beginning = app.buttons["silo.series.beginning"]
        XCTAssertTrue(resume.waitForExistence(timeout: 8), "The series needs a native control for Silo’s next episode.")
        XCTAssertTrue(resume.label.contains("Resume"))
        XCTAssertTrue(app.staticTexts["S1E3 Saved Episode"].exists)

        func playAndClose(_ control: XCUIElement, session: String, start: Double) async throws {
            tap(control)
            let close = app.buttons["silo.playback.close"]
            XCTAssertTrue(close.waitForExistence(timeout: 10))
            var playing = try await receipt()
            for _ in 0..<24 where (playing.media[session] ?? 0) == 0 {
                try await Task.sleep(for: .milliseconds(250))
                playing = try await receipt()
            }
            XCTAssertGreaterThan(playing.media[session] ?? 0, 0)
            try await Task.sleep(for: .milliseconds(1_800))
            tap(close)
            for _ in 0..<24 where !playing.stops.contains(where: { $0.session == session }) {
                try await Task.sleep(for: .milliseconds(250))
                playing = try await receipt()
            }
            let stopped = try XCTUnwrap(playing.stops.first(where: { $0.session == session })?.position)
            XCTAssertGreaterThan(stopped, start + 0.25)
        }

        try await playAndClose(resume, session: "series-1", start: 4.25)
        let resumed = try await receipt()
        XCTAssertTrue(resumed.seasonReads.isEmpty, "Resume should use the exact advertised episode without browsing other seasons.")
        try await playAndClose(beginning, session: "series-2", start: 0)

        tap(app.navigationBars.buttons.firstMatch)
        tap(app.descendants(matching: .any)["silo.title.series-imdb-tt801"].firstMatch)
        XCTAssertTrue(app.staticTexts["Series detail for Watched Candidate Series."].waitForExistence(timeout: 8))
        XCTAssertTrue(beginning.waitForExistence(timeout: 8))
        XCTAssertFalse(resume.exists)
        tap(app.navigationBars.buttons.firstMatch)
        tap(app.descendants(matching: .any)["silo.title.series-imdb-tt802"].firstMatch)
        XCTAssertTrue(app.staticTexts["Series detail for Denied Candidate Series."].waitForExistence(timeout: 8))
        var final = try await receipt()
        for _ in 0..<24 where !final.lookups.contains(.init(id: "episode-imdb-tt802-1-3", status: 403)) {
            try await Task.sleep(for: .milliseconds(250))
            final = try await receipt()
        }
        XCTAssertTrue(final.lookups.contains(.init(id: "episode-imdb-tt802-1-3", status: 403)))
        XCTAssertFalse(resume.exists)
        XCTAssertFalse(beginning.exists)
        XCTAssertTrue(app.staticTexts["Seasons"].exists)
        XCTAssertEqual(final.starts, [
            .init(session: "series-1", file: "episode-resume-file", start: 4.25),
            .init(session: "series-2", file: "episode-first-file", start: 0),
        ])
        XCTAssertEqual(final.seasonReads, ["season-imdb-tt800-1"])
        XCTAssertEqual(final.unexpected, 0)
    }

    @MainActor
    func testSiloSeasonResumesItsExactEpisodeAndReplaysFromZeroWhenComplete() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_SEASON_PRIMARY_PLAY_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the local Silo season primary playback fixture.")
        }
        continueAfterFailure = false
        func receipt() async throws -> SiloSeriesPlayReceipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/series-play"))
            return try JSONDecoder().decode(SiloSeriesPlayReceipt.self, from: data)
        }
        func change(_ path: String) async throws {
            var request = URLRequest(url: address.appendingPathComponent(path))
            request.httpMethod = "POST"
            let (_, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        }

        let app = signIntoCredentialFixture(at: address, additionalArguments: ["-autoplayNextEpisode", "NO"])
        tap(app.buttons["silo.library.1"])
        tap(app.descendants(matching: .any)["silo.title.series-imdb-tt800"].firstMatch)
        tap(app.buttons["silo.title.season-imdb-tt800-1"])
        let action = app.buttons["silo.season.play"]
        let close = app.buttons["silo.playback.close"]
        XCTAssertTrue(action.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(action.label.contains("Resume"))
        XCTAssertTrue(app.buttons["silo.title.episode-imdb-tt800-1-1"].exists)
        XCTAssertTrue(app.buttons["silo.title.episode-imdb-tt800-1-3"].exists)
        let initial = try await receipt()
        XCTAssertEqual(initial.starts, [])

        func play(session: String) async throws {
            tap(action)
            XCTAssertTrue(close.waitForExistence(timeout: 10), app.debugDescription)
            var playing = try await receipt()
            for _ in 0..<28 where (playing.media[session] ?? 0) == 0 {
                try await Task.sleep(for: .milliseconds(200))
                playing = try await receipt()
            }
            XCTAssertGreaterThan(playing.media[session] ?? 0, 0)
            try await Task.sleep(for: .milliseconds(1800))
        }
        func closePlayback(session: String, start: Double) async throws {
            if !close.isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.42)).tap() }
            tap(close)
            var stopped = try await receipt()
            for _ in 0..<28 where !stopped.stops.contains(where: { $0.session == session }) {
                try await Task.sleep(for: .milliseconds(200))
                stopped = try await receipt()
            }
            XCTAssertGreaterThan(try XCTUnwrap(stopped.stops.first(where: { $0.session == session })?.position), start + 0.25)
        }

        try await play(session: "series-1")
        try await change("fixture/complete-season")
        try await closePlayback(session: "series-1", start: 4.25)
        let replay = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "Replay"), object: action)
        await fulfillment(of: [replay], timeout: 10)
        try await play(session: "series-2")
        try await closePlayback(session: "series-2", start: 0)
        XCTAssertTrue(action.waitForExistence(timeout: 8))

        try await change("fixture/deny-season")
        tap(action)
        XCTAssertTrue(app.alerts["Couldn’t Play Season"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(close.exists)
        let final = try await receipt()
        XCTAssertEqual(final.starts, [
            .init(session: "series-1", file: "episode-resume-file", start: 4.25),
            .init(session: "series-2", file: "episode-first-file", start: 0),
        ])
        XCTAssertTrue(final.seasonReads.allSatisfy { $0 == "season-imdb-tt800-1" })
        XCTAssertEqual(final.seasonDenials, 1)
        XCTAssertEqual(final.unexpected, 0)
    }

    private struct SiloSeriesPlayReceipt: Decodable {
        struct Start: Decodable, Equatable {
            let session: String
            let file: String
            let start: Double
        }
        struct Stop: Decodable {
            let session: String
            let position: Double?
        }
        struct Lookup: Decodable, Equatable {
            let id: String
            let status: Int
        }
        let starts: [Start]
        let stops: [Stop]
        let media: [String: Int]
        let lookups: [Lookup]
        let seasonReads: [String]
        let seasonDenials: Int?
        let unexpected: Int
    }

    @MainActor
    func testSiloSeasonPlaybackAdvancesAtEndAndStopsAtCloseOrDeniedEpisode() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_SEASON_QUEUE_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the local Silo season-queue fixture.")
        }
        continueAfterFailure = false
        func receipt() async throws -> SiloSeasonQueueReceipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/season-queue"))
            return try JSONDecoder().decode(SiloSeasonQueueReceipt.self, from: data)
        }

        let app = signIntoCredentialFixture(at: address, additionalArguments: ["-autoplayNextEpisode", "YES"])
        let close = app.buttons["silo.playback.close"]
        func play(_ series: String) {
            tap(app.descendants(matching: .any)["silo.title.series-imdb-tt\(series)"].firstMatch)
            tap(app.buttons["silo.series.play"])
            XCTAssertTrue(close.waitForExistence(timeout: 10))
        }
        func waitFor(_ description: String, matching predicate: (SiloSeasonQueueReceipt) -> Bool) async throws -> SiloSeasonQueueReceipt {
            var state = try await receipt()
            for _ in 0..<64 where !predicate(state) {
                try await Task.sleep(for: .milliseconds(250))
                state = try await receipt()
            }
            XCTAssertTrue(predicate(state), description)
            return state
        }

        tap(app.buttons["silo.library.1"])
        play("901")
        let advanced = try await waitFor("Natural EOF must start the exact same-season successor.") {
            ($0.media["901-2"] ?? 0) > 0
        }
        XCTAssertEqual(advanced.events.map { "\($0.kind):\($0.session)" }, ["start:901-1", "stop:901-1", "start:901-2"])
        XCTAssertEqual(advanced.events.first?.position, 22.25)
        XCTAssertEqual(try XCTUnwrap(advanced.events[1].position), 27, accuracy: 0.25)
        XCTAssertEqual(advanced.events.last?.position, 0)
        XCTAssertEqual(advanced.events.last?.file, "file-901-2")
        XCTAssertGreaterThan(advanced.media["901-1"] ?? 0, 0)
        tap(close)
        _ = try await waitFor("Closing the second episode must stop its own session.") {
            $0.events.contains { $0.kind == "stop" && $0.session == "901-2" }
        }
        XCTAssertTrue(close.waitForNonExistence(timeout: 8))
        tap(app.navigationBars.buttons.firstMatch)

        play("902")
        _ = try await waitFor("The manually closed episode must deliver media first.") { ($0.media["902-1"] ?? 0) > 0 }
        tap(close)
        _ = try await waitFor("Closing the episode must stop without resolving a successor.") {
            $0.events.contains { $0.kind == "stop" && $0.session == "902-1" }
        }
        XCTAssertTrue(close.waitForNonExistence(timeout: 8))
        tap(app.navigationBars.buttons.firstMatch)

        play("903")
        let denied = try await waitFor("The immediate successor should be checked and its denial respected.") {
            $0.lookups.contains(.init(id: "episode-imdb-tt903-1-2", status: 403))
                && $0.events.contains { $0.kind == "stop" && $0.session == "903-1" }
        }
        XCTAssertTrue(close.waitForNonExistence(timeout: 8))
        XCTAssertEqual(denied.events.filter { $0.kind == "start" }.compactMap(\.file),
                       ["file-901-1", "file-901-2", "file-902-1", "file-903-1"])
        XCTAssertEqual(denied.events.filter { $0.kind == "stop" }.map(\.session), ["901-1", "901-2", "902-1", "903-1"])
        XCTAssertEqual(denied.seasons, ["season-imdb-tt901-1", "season-imdb-tt903-1"])
        XCTAssertFalse(denied.lookups.contains { $0.id == "episode-imdb-tt903-1-3" })
        XCTAssertEqual(denied.unexpected, 0)
    }

    @MainActor
    func testSiloZeroTimeoutHoldsTheFinishedEpisodeUntilPlayNext() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_ZERO_NEXT_UP_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the local Silo season-queue fixture with --hold-first-stop.")
        }
        continueAfterFailure = false
        func receipt() async throws -> SiloSeasonQueueReceipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/season-queue"))
            return try JSONDecoder().decode(SiloSeasonQueueReceipt.self, from: data)
        }
        func waitFor(_ description: String, matching predicate: (SiloSeasonQueueReceipt) -> Bool) async throws -> SiloSeasonQueueReceipt {
            var state = try await receipt()
            for _ in 0..<64 where !predicate(state) {
                try await Task.sleep(for: .milliseconds(250))
                state = try await receipt()
            }
            XCTAssertTrue(predicate(state), description)
            return state
        }
        let app = signIntoCredentialFixture(at: address, additionalArguments: [
            "-autoplayNextEpisode", "YES", "-playback.nextUpDisplay", "extended", "-playback.nextUpTimeout", "0",
        ])
        let close = app.buttons["silo.playback.close"]
        let playNext = app.buttons["silo.playback.natural-next-up.play"]
        func play(_ series: String) {
            tap(app.descendants(matching: .any)["silo.title.series-imdb-tt\(series)"].firstMatch)
            tap(app.buttons["silo.series.play"])
            XCTAssertTrue(close.waitForExistence(timeout: 10))
        }

        tap(app.buttons["silo.library.1"])
        play("901")
        _ = try await waitFor("The current episode must stream on the native player.") { ($0.media["901-1"] ?? 0) > 0 }
        XCTAssertTrue(playNext.waitForExistence(timeout: 14), "The finished episode should stay open with Play Next.")
        XCTAssertTrue(app.staticTexts["Episode 2 of Advance This Season"].exists)
        try await Task.sleep(for: .seconds(8))
        XCTAssertTrue(playNext.isHittable)
        let finishedFrame = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        finishedFrame.name = "Silo finished frame with Play Next"
        finishedFrame.lifetime = .keepAlways
        add(finishedFrame)
        let waiting = try await receipt()
        XCTAssertEqual(waiting.events.map(\.kind), ["start"])
        XCTAssertNil(waiting.pendingStop)
        XCTAssertNil(waiting.media["901-2"])

        tap(playNext)
        let stopping = try await waitFor("Explicit Play Next should send the old source clock first.") { $0.pendingStop != nil }
        XCTAssertEqual(stopping.pendingStop?.session, "901-1")
        XCTAssertEqual(try XCTUnwrap(stopping.pendingStop?.position), 27, accuracy: 0.25)
        XCTAssertEqual(stopping.events.map(\.kind), ["start"])
        XCTAssertNil(stopping.media["901-2"])
        XCTAssertTrue(close.exists)
        XCTAssertTrue(app.staticTexts["Opening Next Episode…"].exists)

        var release = URLRequest(url: address.appendingPathComponent("fixture/release-stop"))
        release.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: release)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        let resumed = try await waitFor("Only the authorized immediate successor may stream after Stop.") { ($0.media["901-2"] ?? 0) > 0 }
        XCTAssertEqual(resumed.events.map { "\($0.kind):\($0.session)" }, ["start:901-1", "stop:901-1", "start:901-2"])
        XCTAssertEqual(resumed.events.last?.file, "file-901-2")
        XCTAssertEqual(resumed.events.last?.position, 0)
        XCTAssertEqual(resumed.lookups.filter { $0.id == "episode-imdb-tt901-1-2" }.count, 1)
        tap(close)
        XCTAssertTrue(close.waitForNonExistence(timeout: 8))
        tap(app.navigationBars.buttons.firstMatch)

        play("902")
        _ = try await waitFor("Early Close should occur during real playback.") { ($0.media["902-1"] ?? 0) > 0 }
        tap(close)
        _ = try await waitFor("Early Close stops the current episode.") { $0.events.contains { $0.kind == "stop" && $0.session == "902-1" } }
        XCTAssertTrue(close.waitForNonExistence(timeout: 8))
        tap(app.navigationBars.buttons.firstMatch)

        play("903")
        let denied = try await waitFor("A denied successor never becomes a choice.") {
            $0.lookups.contains(.init(id: "episode-imdb-tt903-1-2", status: 403))
                && $0.events.contains { $0.kind == "stop" && $0.session == "903-1" }
        }
        XCTAssertTrue(close.waitForNonExistence(timeout: 8))
        XCTAssertFalse(playNext.exists)
        XCTAssertEqual(denied.seasons, ["season-imdb-tt901-1", "season-imdb-tt903-1"])
        XCTAssertFalse(denied.lookups.contains { $0.id == "episode-imdb-tt903-1-3" })
        XCTAssertEqual(denied.events.filter { $0.kind == "start" }.compactMap(\.file),
                       ["file-901-1", "file-901-2", "file-902-1", "file-903-1"])
        XCTAssertEqual(denied.unexpected, 0)
    }

    @MainActor
    func testSiloWaitForPlayNextSettingPersistsWithAutoplayOffAndDoneStopsOnlyTheCurrentEpisode() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_WAIT_FOR_NEXT_UP_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run a separate local Silo season-queue fixture.")
        }
        continueAfterFailure = false
        func receipt() async throws -> SiloSeasonQueueReceipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/season-queue"))
            return try JSONDecoder().decode(SiloSeasonQueueReceipt.self, from: data)
        }
        func set(_ toggle: XCUIElement, to value: String) {
            XCTAssertTrue(toggle.waitForExistence(timeout: 8))
            if toggle.value as? String != value {
                toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
            }
            if toggle.value as? String != value {
                let control = toggle.switches.firstMatch
                if control.exists { tap(control) }
            }
            XCTAssertEqual(toggle.value as? String, value)
        }
        func settings(_ app: XCUIApplication) {
            tap(app.buttons["silo.accountMenu"])
            tap(app.buttons["silo.playback.settings"])
        }

        let app = signIntoCredentialFixture(at: address)
        settings(app)
        set(app.switches["silo.playback.autoplayNextEpisode"], to: "0")
        set(app.switches["silo.playback.waitForPlayNext"], to: "1")
        tap(app.buttons["Done"])
        app.terminate()

        let reopened = signIntoCredentialFixture(at: address)
        settings(reopened)
        XCTAssertEqual(reopened.switches["silo.playback.autoplayNextEpisode"].value as? String, "0")
        XCTAssertEqual(reopened.switches["silo.playback.waitForPlayNext"].value as? String, "1")
        tap(reopened.buttons["Done"])
        tap(reopened.buttons["silo.library.1"])
        tap(reopened.descendants(matching: .any)["silo.title.series-imdb-tt901"].firstMatch)
        tap(reopened.buttons["silo.series.play"])
        let playNext = reopened.buttons["silo.playback.natural-next-up.play"]
        XCTAssertTrue(playNext.waitForExistence(timeout: 22))
        let waiting = try await receipt()
        XCTAssertGreaterThan(waiting.media["901-1"] ?? 0, 0)
        XCTAssertEqual(waiting.events.map(\.kind), ["start"])
        tap(reopened.buttons["silo.playback.natural-next-up.done"])
        XCTAssertTrue(reopened.buttons["silo.playback.close"].waitForNonExistence(timeout: 8))
        var done = try await receipt()
        for _ in 0..<20 where done.events.count < 2 {
            try await Task.sleep(for: .milliseconds(200))
            done = try await receipt()
        }
        XCTAssertEqual(done.events.map { "\($0.kind):\($0.session)" }, ["start:901-1", "stop:901-1"])
        XCTAssertEqual(try XCTUnwrap(done.events.last?.position), 27, accuracy: 0.25)
        // The title screen refreshes the current series and episode on return.
        let otherEpisodes = done.lookups.filter { $0.id.hasPrefix("episode-") && $0.id != "episode-imdb-tt901-1-1" }
        XCTAssertEqual(otherEpisodes, [.init(id: "episode-imdb-tt901-1-2", status: 200)])
        XCTAssertEqual(done.seasons, waiting.seasons)
        XCTAssertEqual(done.unexpected, 0)
    }

    @MainActor
    func testSiloTimedNextUpPersistsAndExpiresWithoutStartingWhenAutoplayIsOff() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_TIMED_NEXT_UP_NO_AUTOPLAY_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run a separate local Silo season-queue fixture.")
        }
        continueAfterFailure = false
        let arguments = ["-autoplayNextEpisode", "NO"]
        let firstLaunch = signIntoCredentialFixture(at: address, additionalArguments: arguments)
        setSiloNextUpTiming("8 seconds", in: firstLaunch)
        firstLaunch.terminate()

        let app = signIntoCredentialFixture(at: address, additionalArguments: arguments)
        tap(app.buttons["silo.accountMenu"])
        tap(app.buttons["silo.playback.settings"])
        let timing = app.descendants(matching: .any)["silo.playback.nextUpTiming"].firstMatch
        XCTAssertTrue(timing.waitForExistence(timeout: 8))
        XCTAssertTrue(timing.label.contains("8 seconds") || (timing.value as? String)?.contains("8 seconds") == true
                      || app.staticTexts["8 seconds"].exists, app.debugDescription)
        tap(app.buttons["Done"])
        tap(app.buttons["silo.library.1"])
        tap(app.descendants(matching: .any)["silo.title.series-imdb-tt901"].firstMatch)

        let countdown = app.descendants(matching: .any)["silo.playback.natural-next-up.countdown"].firstMatch
        let close = app.buttons["silo.playback.close"]
        tap(app.buttons["silo.series.play"])
        XCTAssertTrue(countdown.waitForExistence(timeout: 22))
        let beforeDone = try await siloSeasonQueueReceipt(at: address)
        XCTAssertEqual(beforeDone.events.map(\.kind), ["start"])
        XCTAssertGreaterThan(beforeDone.media["901-1"] ?? 0, 0)
        tap(app.buttons["silo.playback.natural-next-up.done"])
        XCTAssertTrue(close.waitForNonExistence(timeout: 8))
        let done = try await waitForSiloSeasonQueue(at: address) { $0.events.count >= 2 }
        XCTAssertEqual(done.events.map(\.kind), ["start", "stop"])
        XCTAssertEqual(try XCTUnwrap(done.events.last?.position), 27, accuracy: 0.25)

        tap(app.buttons["silo.series.play"])
        XCTAssertTrue(countdown.waitForExistence(timeout: 22))
        let beforeExpiry = try await siloSeasonQueueReceipt(at: address)
        XCTAssertEqual(beforeExpiry.events.map(\.kind), ["start", "stop", "start"])
        XCTAssertTrue(close.waitForNonExistence(timeout: 15))
        let expired = try await waitForSiloSeasonQueue(at: address) { $0.events.count >= 4 }
        XCTAssertEqual(expired.events.map { "\($0.kind):\($0.session)" },
                       ["start:901-1", "stop:901-1", "start:901-1", "stop:901-1"])
        XCTAssertEqual(try XCTUnwrap(expired.events.last?.position), 27, accuracy: 0.25)
        XCTAssertEqual(expired.lookups.filter { $0.id == "episode-imdb-tt901-1-2" }.count, 2)
        XCTAssertNil(expired.media["901-2"])
        XCTAssertEqual(expired.unexpected, 0)
    }

    @MainActor
    func testSiloTimedNextUpAutoplayWaitsForTheOldStopBeforeStartingTheSuccessor() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_TIMED_NEXT_UP_AUTOPLAY_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the local Silo season-queue fixture with --hold-first-stop.")
        }
        continueAfterFailure = false
        let app = signIntoCredentialFixture(at: address, additionalArguments: ["-autoplayNextEpisode", "YES"])
        setSiloNextUpTiming("6 seconds", in: app)
        tap(app.buttons["silo.library.1"])
        tap(app.descendants(matching: .any)["silo.title.series-imdb-tt901"].firstMatch)
        tap(app.buttons["silo.series.play"])

        let countdown = app.descendants(matching: .any)["silo.playback.natural-next-up.countdown"].firstMatch
        XCTAssertTrue(countdown.waitForExistence(timeout: 22))
        let beforeExpiry = try await siloSeasonQueueReceipt(at: address)
        XCTAssertEqual(beforeExpiry.events.map(\.kind), ["start"])
        XCTAssertNil(beforeExpiry.pendingStop)
        XCTAssertGreaterThan(beforeExpiry.media["901-1"] ?? 0, 0)
        let pending = try await waitForSiloSeasonQueue(at: address) { $0.pendingStop != nil }
        XCTAssertEqual(pending.pendingStop?.session, "901-1")
        XCTAssertEqual(try XCTUnwrap(pending.pendingStop?.position), 27, accuracy: 0.25)
        XCTAssertEqual(pending.events.map(\.kind), ["start"])
        XCTAssertNil(pending.media["901-2"])

        var release = URLRequest(url: address.appendingPathComponent("fixture/release-stop"))
        release.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: release)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        let advanced = try await waitForSiloSeasonQueue(at: address) { ($0.media["901-2"] ?? 0) > 0 }
        XCTAssertEqual(advanced.events.map { "\($0.kind):\($0.session)" }, ["start:901-1", "stop:901-1", "start:901-2"])
        XCTAssertEqual(advanced.events.last?.file, "file-901-2")
        XCTAssertEqual(advanced.events.last?.position, 0)
        XCTAssertEqual(advanced.lookups.filter { $0.id == "episode-imdb-tt901-1-2" }.count, 1)
        XCTAssertEqual(advanced.unexpected, 0)
        tap(app.buttons["silo.playback.close"])
    }

    @MainActor
    private func setSiloNextUpTiming(_ value: String, in app: XCUIApplication) {
        tap(app.buttons["silo.accountMenu"])
        tap(app.buttons["silo.playback.settings"])
        tap(app.descendants(matching: .any)["silo.playback.nextUpTiming"].firstMatch)
        tap(app.buttons[value])
        tap(app.buttons["Done"])
    }

    private func siloSeasonQueueReceipt(at address: URL) async throws -> SiloSeasonQueueReceipt {
        let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/season-queue"))
        return try JSONDecoder().decode(SiloSeasonQueueReceipt.self, from: data)
    }

    private func waitForSiloSeasonQueue(at address: URL,
                                        matching predicate: (SiloSeasonQueueReceipt) -> Bool) async throws -> SiloSeasonQueueReceipt {
        var state = try await siloSeasonQueueReceipt(at: address)
        for _ in 0..<64 where !predicate(state) {
            try await Task.sleep(for: .milliseconds(250))
            state = try await siloSeasonQueueReceipt(at: address)
        }
        XCTAssertTrue(predicate(state))
        return state
    }

    @MainActor
    func testSiloExtendedShowsTheAuthorizedEpisodeBeforeEndAndEarlyCloseDoesNotLookAhead() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_EXTENDED_NEXT_UP_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the Silo season-queue fixture with the longer preview media.")
        }
        continueAfterFailure = false
        let app = signIntoCredentialFixture(at: address, additionalArguments: [
            "-autoplayNextEpisode", "NO", "-playback.nextUpDisplay", "extended", "-playback.nextUpTimeout", "0",
        ])
        let close = app.buttons["silo.playback.close"]
        tap(app.buttons["silo.library.1"])
        tap(app.descendants(matching: .any)["silo.title.series-imdb-tt902"].firstMatch)
        tap(app.buttons["silo.series.play"])
        _ = try await waitForSiloSeasonQueue(at: address) { ($0.media["902-1"] ?? 0) > 0 }
        tap(close)
        XCTAssertTrue(close.waitForNonExistence(timeout: 8))
        let earlyClose = try await waitForSiloSeasonQueue(at: address) { $0.events.count >= 2 }
        XCTAssertEqual(earlyClose.events.map { "\($0.kind):\($0.session)" }, ["start:902-1", "stop:902-1"])
        XCTAssertTrue(earlyClose.seasons.isEmpty)
        tap(app.navigationBars.buttons.firstMatch)

        tap(app.descendants(matching: .any)["silo.title.series-imdb-tt901"].firstMatch)
        tap(app.buttons["silo.series.play"])
        slowSiloPlayback(in: app)
        let preview = app.buttons["silo.playback.preview-next-up.play"]
        XCTAssertTrue(preview.waitForExistence(timeout: 45), "Extended Next Up appears over the still-playing episode.")
        XCTAssertTrue(preview.label.contains("Episode 2 of Advance This Season"))
        let detail = app.staticTexts["silo.playback.next-up.episode-number"]
        XCTAssertTrue(detail.exists)
        let terminal = app.buttons["silo.playback.natural-next-up.play"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 8))
        let held = try await siloSeasonQueueReceipt(at: address)
        XCTAssertEqual(held.events.map { "\($0.kind):\($0.session)" }, ["start:902-1", "stop:902-1", "start:901-1"])
        XCTAssertEqual(held.lookups.filter { $0.id == "episode-imdb-tt901-1-2" }.count, 1)
        XCTAssertEqual(held.seasons, ["season-imdb-tt901-1"])
        XCTAssertEqual(held.unexpected, 0)
        tap(app.buttons["silo.playback.natural-next-up.done"])
    }

    @MainActor
    func testSiloMinimalPreviewUsesTheCompactCardAndDisabledSkipsTheOffer() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_MINIMAL_NEXT_UP_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run a separate Silo season-queue fixture with the longer preview media.")
        }
        continueAfterFailure = false
        let app = signIntoCredentialFixture(at: address, additionalArguments: [
            "-autoplayNextEpisode", "NO", "-playback.nextUpTimeout", "0",
        ])
        setSiloNextUpDisplay("Minimal", in: app)
        tap(app.buttons["silo.library.1"])
        tap(app.descendants(matching: .any)["silo.title.series-imdb-tt901"].firstMatch)
        tap(app.buttons["silo.series.play"])
        slowSiloPlayback(in: app)

        let preview = app.buttons["silo.playback.preview-next-up.play"]
        var sawPreview = false
        for _ in 0..<150 {
            if preview.exists {
                sawPreview = true
                break
            }
            try await Task.sleep(for: .milliseconds(180))
        }
        XCTAssertTrue(sawPreview, "Minimal Next Up appears before EOF.")
        XCTAssertFalse(app.staticTexts["silo.playback.next-up.episode-number"].exists)
        XCTAssertTrue(app.buttons["silo.playback.natural-next-up.play"].waitForExistence(timeout: 8))
        tap(app.buttons["silo.playback.natural-next-up.done"])
        XCTAssertTrue(app.buttons["silo.playback.close"].waitForNonExistence(timeout: 8))
        _ = try await waitForSiloSeasonQueue(at: address) { $0.events.count == 2 }

        tap(app.navigationBars.buttons.firstMatch)
        tap(app.navigationBars.buttons.firstMatch)
        setSiloNextUpDisplay("Disabled", in: app)
        tap(app.buttons["silo.library.1"])
        tap(app.descendants(matching: .any)["silo.title.series-imdb-tt901"].firstMatch)
        tap(app.buttons["silo.series.play"])
        XCTAssertTrue(app.buttons["silo.playback.close"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["silo.playback.close"].waitForNonExistence(timeout: 40))
        let finished = try await waitForSiloSeasonQueue(at: address) { $0.events.count == 4 }
        XCTAssertFalse(preview.exists)
        XCTAssertEqual(finished.events.map(\.kind), ["start", "stop", "start", "stop"])
        XCTAssertEqual(try XCTUnwrap(finished.events.last?.position), 36, accuracy: 0.3)
        XCTAssertEqual(finished.lookups.filter { $0.id == "episode-imdb-tt901-1-2" }.count, 1)
        XCTAssertEqual(finished.seasons, ["season-imdb-tt901-1"])
        XCTAssertEqual(finished.unexpected, 0)
    }

    @MainActor
    func testSiloPlayingNextFromThePreviewStopsAtTheCompletedSourceClock() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_PLAY_FROM_PREVIEW_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the Silo season-queue fixture with --hold-first-stop and the longer preview media.")
        }
        continueAfterFailure = false
        let app = signIntoCredentialFixture(at: address, additionalArguments: [
            "-autoplayNextEpisode", "NO", "-playback.nextUpDisplay", "extended",
        ])
        tap(app.buttons["silo.library.1"])
        tap(app.descendants(matching: .any)["silo.title.series-imdb-tt901"].firstMatch)
        tap(app.buttons["silo.series.play"])
        slowSiloPlayback(in: app)
        let preview = app.buttons["silo.playback.preview-next-up.play"]
        var sawPreview = false
        for _ in 0..<150 {
            if preview.exists {
                sawPreview = true
                break
            }
            try await Task.sleep(for: .milliseconds(180))
        }
        XCTAssertTrue(sawPreview)
        preview.tap()
        let stopping = try await waitForSiloSeasonQueue(at: address) { $0.pendingStop != nil }
        XCTAssertEqual(stopping.pendingStop?.session, "901-1")
        XCTAssertEqual(try XCTUnwrap(stopping.pendingStop?.position), 36, accuracy: 0.3)
        XCTAssertEqual(stopping.events.map(\.kind), ["start"])
        XCTAssertNil(stopping.media["901-2"])

        var release = URLRequest(url: address.appendingPathComponent("fixture/release-stop"))
        release.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: release)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        let advanced = try await waitForSiloSeasonQueue(at: address) { ($0.media["901-2"] ?? 0) > 0 }
        XCTAssertEqual(advanced.events.map { "\($0.kind):\($0.session)" }, ["start:901-1", "stop:901-1", "start:901-2"])
        XCTAssertEqual(advanced.lookups.filter { $0.id == "episode-imdb-tt901-1-2" }.count, 1)
        XCTAssertEqual(advanced.events.last?.position, 0)
        XCTAssertEqual(advanced.unexpected, 0)
        tap(app.buttons["silo.playback.close"])
    }

    @MainActor
    private func slowSiloPlayback(in app: XCUIApplication) {
        tap(app.descendants(matching: .any)["silo.playback.speed"].firstMatch)
        tap(app.buttons["0.5×"])
    }

    @MainActor
    private func setSiloNextUpDisplay(_ value: String, in app: XCUIApplication) {
        tap(app.buttons["silo.accountMenu"])
        tap(app.buttons["silo.playback.settings"])
        tap(app.descendants(matching: .any)["silo.playback.nextUpDisplay"].firstMatch)
        tap(app.buttons[value])
        tap(app.buttons["Done"])
    }

    @MainActor
    func testSiloStillWatchingGatesTimerHandoffsAndCanContinueOrFinish() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_STILL_WATCHING_TIMER_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the Silo Still Watching fixture with --hold-second-stop.")
        }
        continueAfterFailure = false
        let app = signIntoCredentialFixture(at: address, additionalArguments: ["-autoplayNextEpisode", "YES"])
        setSiloStillWatchingAfterTwo(in: app, countdown: "1 second")
        playSiloStillWatchingFixture(in: app)
        let prompt = app.alerts["Still Watching?"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 40))
        let waiting = try await siloSeasonQueueReceipt(at: address)
        XCTAssertEqual(waiting.events.map { "\($0.kind):\($0.session)" }, ["start:901-1", "stop:901-1", "start:901-2"])
        XCTAssertGreaterThan(waiting.media["901-2"] ?? 0, 0)
        XCTAssertNil(waiting.pendingStop)
        XCTAssertNil(waiting.media["901-3"])
        try await Task.sleep(for: .seconds(2))
        XCTAssertTrue(prompt.exists)
        tap(prompt.buttons["Continue"])
        let stopping = try await waitForSiloSeasonQueue(at: address) { $0.pendingStop != nil }
        XCTAssertEqual(stopping.pendingStop?.session, "901-2")
        XCTAssertEqual(try XCTUnwrap(stopping.pendingStop?.position), 9, accuracy: 0.3)
        XCTAssertNil(stopping.media["901-3"])

        var release = URLRequest(url: address.appendingPathComponent("fixture/release-stop"))
        release.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: release)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        let resumed = try await waitForSiloSeasonQueue(at: address) { ($0.media["901-3"] ?? 0) > 0 }
        XCTAssertEqual(resumed.events.prefix(5).map { "\($0.kind):\($0.session)" },
                       ["start:901-1", "stop:901-1", "start:901-2", "stop:901-2", "start:901-3"])

        _ = try await waitForSiloSeasonQueue(at: address) { ($0.media["901-4"] ?? 0) > 0 }
        XCTAssertTrue(prompt.waitForExistence(timeout: 22), "Continue resets the count for the next two episodes.")
        let waitingAgain = try await siloSeasonQueueReceipt(at: address)
        XCTAssertEqual(waitingAgain.events.last?.session, "901-4")
        XCTAssertEqual(waitingAgain.events.last?.kind, "start")
        XCTAssertNil(waitingAgain.media["901-5"])
        tap(prompt.buttons["Done"])
        XCTAssertTrue(app.buttons["silo.playback.close"].waitForNonExistence(timeout: 10))
        let finished = try await waitForSiloSeasonQueue(at: address) {
            $0.events.contains { $0.kind == "stop" && $0.session == "901-4" }
        }
        XCTAssertEqual(finished.events.filter { $0.kind == "start" }.compactMap(\.file),
                       ["file-901-1", "file-901-2", "file-901-3", "file-901-4"])
        XCTAssertEqual(try XCTUnwrap(finished.events.last?.position), 9, accuracy: 0.3)
        XCTAssertEqual(finished.unexpected, 0)
    }

    @MainActor
    func testSiloStillWatchingPausesAnExplicitPreEndChoiceAndDoneCompletesOnlyThatEpisode() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_STILL_WATCHING_PREVIEW_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run a separate Silo Still Watching fixture.")
        }
        continueAfterFailure = false
        let app = signIntoCredentialFixture(at: address, additionalArguments: [
            "-autoplayNextEpisode", "NO", "-playback.nextUpDisplay", "extended", "-playback.nextUpTimeout", "0",
        ])
        setSiloStillWatchingAfterTwo(in: app)
        playSiloStillWatchingFixture(in: app)
        slowSiloPlayback(in: app)
        let terminal = app.buttons["silo.playback.natural-next-up.play"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 25))
        tap(terminal)
        _ = try await waitForSiloSeasonQueue(at: address) { ($0.media["901-2"] ?? 0) > 0 }
        let prompt = app.alerts["Still Watching?"]
        XCTAssertFalse(prompt.exists, "One episode is below the two-episode threshold.")

        let preview = app.buttons["silo.playback.preview-next-up.play"]
        var sawPreview = false
        for _ in 0..<110 {
            if preview.exists {
                sawPreview = true
                break
            }
            try await Task.sleep(for: .milliseconds(180))
        }
        XCTAssertTrue(sawPreview)
        preview.tap()
        XCTAssertTrue(prompt.waitForExistence(timeout: 8))
        try await Task.sleep(for: .seconds(2))
        let waiting = try await waitForSiloSeasonQueue(at: address) {
            $0.pausedSamples?.contains { sample in
                sample.session == "901-2" && (8..<9.08).contains(sample.position ?? 0)
            } == true
        }
        XCTAssertEqual(waiting.events.map { "\($0.kind):\($0.session)" }, ["start:901-1", "stop:901-1", "start:901-2"])
        XCTAssertNil(waiting.media["901-3"])
        tap(prompt.buttons["Done"])
        XCTAssertTrue(app.buttons["silo.playback.close"].waitForNonExistence(timeout: 10))
        let closed = try await waitForSiloSeasonQueue(at: address) { $0.events.count == 4 }
        XCTAssertEqual(closed.events.last?.session, "901-2")
        XCTAssertEqual(closed.events.last?.kind, "stop")
        XCTAssertEqual(try XCTUnwrap(closed.events.last?.position), 9, accuracy: 0.3)
        XCTAssertNil(closed.media["901-3"])
        XCTAssertEqual(closed.unexpected, 0)
    }

    @MainActor
    private func setSiloStillWatchingAfterTwo(in app: XCUIApplication, countdown: String? = nil) {
        tap(app.buttons["silo.accountMenu"])
        tap(app.buttons["silo.playback.settings"])
        if let countdown {
            tap(app.descendants(matching: .any)["silo.playback.nextUpTiming"].firstMatch)
            tap(app.buttons[countdown])
        }
        tap(app.descendants(matching: .any)["silo.playback.stillWatching"].firstMatch)
        tap(app.buttons["After 2 Episodes"])
        tap(app.buttons["Done"])
    }

    @MainActor
    private func playSiloStillWatchingFixture(in app: XCUIApplication) {
        tap(app.buttons["silo.library.1"])
        tap(app.descendants(matching: .any)["silo.title.series-imdb-tt901"].firstMatch)
        tap(app.buttons["silo.series.play"])
    }

    @MainActor
    func testSiloAutoplayCrossesOnlyTheNearestAuthorizedSeason() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_CROSS_SEASON_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the local Silo cross-season fixture.")
        }
        continueAfterFailure = false
        func receipt() async throws -> SiloSeasonQueueReceipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/season-queue"))
            return try JSONDecoder().decode(SiloSeasonQueueReceipt.self, from: data)
        }

        let app = signIntoCredentialFixture(at: address, additionalArguments: ["-autoplayNextEpisode", "YES"])
        let close = app.buttons["silo.playback.close"]
        func play(_ series: String) {
            tap(app.descendants(matching: .any)["silo.title.series-imdb-tt\(series)"].firstMatch)
            tap(app.buttons["silo.series.play"])
            XCTAssertTrue(close.waitForExistence(timeout: 10))
        }
        func waitFor(_ description: String, matching predicate: (SiloSeasonQueueReceipt) -> Bool) async throws -> SiloSeasonQueueReceipt {
            var state = try await receipt()
            for _ in 0..<64 where !predicate(state) {
                try await Task.sleep(for: .milliseconds(250))
                state = try await receipt()
            }
            XCTAssertTrue(predicate(state), description)
            return state
        }

        tap(app.buttons["silo.library.1"])
        play("911")
        let advanced = try await waitFor("Natural EOF must start the exact first episode in the closest subsequent season.") {
            ($0.media["911-2-1"] ?? 0) > 0
        }
        XCTAssertEqual(advanced.events.map { "\($0.kind):\($0.session)" }, ["start:911-1", "stop:911-1", "start:911-2-1"])
        XCTAssertEqual(advanced.events.first?.position, 22.25)
        XCTAssertEqual(try XCTUnwrap(advanced.events[1].position), 27, accuracy: 0.25)
        XCTAssertEqual(advanced.events.last?.position, 0)
        XCTAssertEqual(advanced.events.last?.file, "file-911-2-1")
        XCTAssertGreaterThan(advanced.media["911-1"] ?? 0, 0)
        tap(close)
        _ = try await waitFor("Closing the second episode must stop its own session.") {
            $0.events.contains { $0.kind == "stop" && $0.session == "911-2-1" }
        }
        XCTAssertTrue(close.waitForNonExistence(timeout: 8))
        tap(app.navigationBars.buttons.firstMatch)

        play("912")
        _ = try await waitFor("The nearest advertised but empty season must still be checked.") {
            $0.seasons.contains("season-imdb-tt912-2")
        }
        XCTAssertTrue(close.waitForNonExistence(timeout: 8))
        tap(app.navigationBars.buttons.firstMatch)

        play("914")
        _ = try await waitFor("The manually closed finale must first deliver its own authorized media.") {
            ($0.media["914-1"] ?? 0) > 0
        }
        tap(close)
        _ = try await waitFor("Closing the finale must stop that session without looking up another season.") {
            $0.events.contains { $0.kind == "stop" && $0.session == "914-1" }
        }
        XCTAssertTrue(close.waitForNonExistence(timeout: 8))
        tap(app.navigationBars.buttons.firstMatch)

        play("913")
        let denied = try await waitFor("The immediate successor should be checked and its denial respected.") {
            $0.lookups.contains(.init(id: "episode-imdb-tt913-2-1", status: 403))
                && $0.events.contains { $0.kind == "stop" && $0.session == "913-1" }
        }
        XCTAssertTrue(close.waitForNonExistence(timeout: 8))
        XCTAssertEqual(denied.events.filter { $0.kind == "start" }.compactMap(\.file),
                       ["file-911-1", "file-911-2-1", "file-912-1", "file-914-1", "file-913-1"])
        XCTAssertEqual(denied.events.filter { $0.kind == "stop" }.map(\.session), ["911-1", "911-2-1", "912-1", "914-1", "913-1"])
        XCTAssertEqual(denied.seasons, ["season-imdb-tt911-1", "season-imdb-tt911-2", "season-imdb-tt912-1",
                                       "season-imdb-tt912-2", "season-imdb-tt913-1", "season-imdb-tt913-2"])
        XCTAssertTrue(denied.seasons.allSatisfy { !$0.hasSuffix("-3") && !$0.hasSuffix("-0") })
        XCTAssertFalse(denied.lookups.contains { $0.id == "episode-imdb-tt913-3-1" })
        XCTAssertEqual(denied.unexpected, 0)
    }

    @MainActor
    func testDisablingSiloEpisodeAutoplayStopsAtNaturalEnd() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_SEASON_QUEUE_DISABLED_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run a separate local Silo season-queue fixture for disabled autoplay.")
        }
        continueAfterFailure = false
        let app = signIntoCredentialFixture(at: address)
        tap(app.buttons["silo.accountMenu"])
        tap(app.buttons["silo.playback.settings"])
        let autoplay = app.switches["silo.playback.autoplayNextEpisode"]
        XCTAssertTrue(autoplay.waitForExistence(timeout: 8), app.debugDescription)
        if autoplay.value as? String == "1" {
            autoplay.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        }
        if autoplay.value as? String == "1", autoplay.switches.firstMatch.exists {
            tap(autoplay.switches.firstMatch)
        }
        XCTAssertEqual(autoplay.value as? String, "0")
        tap(app.buttons["Done"])
        tap(app.buttons["silo.library.1"])
        tap(app.descendants(matching: .any)["silo.title.series-imdb-tt901"].firstMatch)
        tap(app.buttons["silo.series.play"])
        let close = app.buttons["silo.playback.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        XCTAssertTrue(close.waitForNonExistence(timeout: 20))
        let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/season-queue"))
        let report = try JSONDecoder().decode(SiloSeasonQueueReceipt.self, from: data)
        XCTAssertEqual(report.events.map(\.kind), ["start", "stop"])
        XCTAssertGreaterThan(report.media["901-1"] ?? 0, 0)
        XCTAssertEqual(report.seasons, ["season-imdb-tt901-1"])
        XCTAssertEqual(report.lookups.filter { $0.id == "episode-imdb-tt901-1-2" }.count, 1)
        XCTAssertEqual(report.unexpected, 0)
    }

    @MainActor
    func testSiloEpisodeBrowserKeepsPlayingAndResumesTheAuthorizedPick() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_EPISODE_BROWSER_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the local Silo episode-browser fixture.")
        }
        continueAfterFailure = false
        func receipt() async throws -> SiloSeasonQueueReceipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/episode-browser"))
            return try JSONDecoder().decode(SiloSeasonQueueReceipt.self, from: data)
        }
        func waitFor(_ description: String, matching predicate: (SiloSeasonQueueReceipt) -> Bool) async throws -> SiloSeasonQueueReceipt {
            var state = try await receipt()
            for _ in 0..<64 where !predicate(state) {
                try await Task.sleep(for: .milliseconds(250))
                state = try await receipt()
            }
            XCTAssertTrue(predicate(state), description)
            return state
        }

        let app = signIntoCredentialFixture(at: address, additionalArguments: ["-autoplayNextEpisode", "NO"])
        tap(app.buttons["silo.library.1"])
        tap(app.descendants(matching: .any)["silo.title.series-imdb-tt921"].firstMatch)
        tap(app.buttons["silo.series.play"])
        let browser = app.buttons["silo.playback.episodes"]
        let playing = app.buttons["silo.episodes.episode-imdb-tt921-1-1"]
        let seasonTwo = app.buttons["silo.episodes.season-imdb-tt921-2"]
        let close = app.buttons["silo.playback.close"]

        let original = try await waitFor("The original episode must deliver actual media.") {
            ($0.media["browser-current"] ?? 0) > 0
        }
        XCTAssertEqual(original.events.map(\.kind), ["start"])
        XCTAssertTrue(browser.waitForExistence(timeout: 8), "A playing Silo episode needs an Episodes browser.")
        tap(browser)
        XCTAssertTrue(playing.waitForExistence(timeout: 10), "Current episodes remain available during a season-list outage.")
        _ = try await waitFor("The optional seasons request must fail independently.") { $0.seasonLists == [503] }
        XCTAssertFalse(seasonTwo.exists)
        XCTAssertFalse(app.buttons["silo.episodes.episode-imdb-tt921-1-2"].exists)
        XCTAssertFalse(app.buttons["silo.episodes.episode-imdb-tt999-1-1"].exists)
        XCTAssertFalse(app.buttons["silo.episodes.episode-imdb-tt921-3-1"].exists)
        tap(playing)
        XCTAssertTrue(playing.waitForNonExistence(timeout: 10))
        let unchanged = try await receipt()
        XCTAssertEqual(unchanged.events.map(\.kind), ["start"])
        XCTAssertEqual(unchanged.lookups, original.lookups)

        tap(browser)
        tap(seasonTwo)
        XCTAssertFalse(app.buttons["silo.episodes.season-imdb-tt999-7"].exists)
        tap(app.buttons["silo.episodes.episode-imdb-tt921-2-1"])
        XCTAssertTrue(app.descendants(matching: .any)["silo.episodes.selection-error"].firstMatch.waitForExistence(timeout: 10))
        let denied = try await receipt()
        XCTAssertEqual(denied.events.map(\.kind), ["start"])
        XCTAssertTrue(denied.lookups.contains(.init(id: "episode-imdb-tt921-2-1", status: 403)))

        tap(app.buttons["silo.episodes.episode-imdb-tt921-2-2"])
        let picked = try await waitFor("The authorized version must deliver its own actual media after the previous stop.") {
            ($0.media["browser-target"] ?? 0) > 0
        }
        XCTAssertEqual(picked.events.map { "\($0.kind):\($0.session)" },
                       ["start:browser-current", "stop:browser-current", "start:browser-target"])
        XCTAssertEqual(picked.events.last?.file, "file-browser-target")
        XCTAssertEqual(picked.events.last?.position, 9.5)
        XCTAssertGreaterThan(picked.events[1].position ?? 0, 0)
        XCTAssertEqual(picked.seasonLists, [503, 200])
        XCTAssertEqual(picked.unexpected, 0)
        tap(browser)
        tap(app.buttons["silo.episodes.episode-imdb-tt921-2-3"])
        let refused = try await waitFor("A new plan may be refused after the prior stop.") {
            $0.events.last?.kind == "denied"
        }
        XCTAssertEqual(refused.events.map { "\($0.kind):\($0.session)" },
                       ["start:browser-current", "stop:browser-current", "start:browser-target",
                        "stop:browser-target", "denied:browser-forbidden"])
        XCTAssertGreaterThanOrEqual(refused.events[3].position ?? 0, 9.5)
        XCTAssertNil(refused.media["browser-forbidden"])
        XCTAssertEqual(refused.unexpected, 0)
        XCTAssertTrue(app.staticTexts["This Silo account doesn’t have permission for that action."].waitForExistence(timeout: 10))
        tap(close)
        XCTAssertTrue(close.waitForNonExistence(timeout: 8))
        let finished = try await receipt()
        XCTAssertEqual(finished.events.count, 5)
    }

    @MainActor
    func testRemembersNumberedSiloSeriesSubtitlesAndOffAcrossAuthorizedEpisodes() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_TRACK_PREFERENCES_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the local Silo series track preferences fixture.")
        }
        struct Receipt: Decodable {
            struct Write: Decodable {
                let session: String
                let kind: String
            }
            let events: [SiloSeasonQueueReceipt.Event]
            let media: [String: Int]
            let writes: [Write]
            let captionReads: [Int]
            let unexpected: Int

            enum CodingKeys: String, CodingKey {
                case events, media, writes, unexpected
                case captionReads = "caption_reads"
            }
        }
        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/track-preferences"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func waitFor(_ description: String, matching predicate: (Receipt) -> Bool) async throws -> Receipt {
            var state = try await receipt()
            for _ in 0..<48 where !predicate(state) {
                try await Task.sleep(for: .milliseconds(250))
                state = try await receipt()
            }
            XCTAssertTrue(predicate(state), description)
            return state
        }

        continueAfterFailure = false
        let app = signIntoCredentialFixture(at: address, additionalArguments: ["-autoplayNextEpisode", "NO"])
        tap(app.buttons["silo.library.1"])
        tap(app.descendants(matching: .any)["silo.title.series-imdb-tt940"].firstMatch)
        tap(app.buttons["silo.series.play"])
        let menu = app.descendants(matching: .any)["silo.playback.subtitles"].firstMatch
        let started = try await waitFor("The authenticated native player should deliver the first episode.") {
            ($0.media["pref-first"] ?? 0) > 0
        }
        XCTAssertTrue(started.writes.isEmpty)
        tap(menu)
        tap(app.buttons["French SDH"])
        XCTAssertTrue(app.staticTexts["First series subtitle"].waitForExistence(timeout: 12))
        let saved = try await waitFor("Explicitly selecting the active episode's numbered sidecar must write the three series preferences.") {
            $0.writes.count == 3
        }
        XCTAssertEqual(Set(saved.writes.map(\.kind)), ["row", "language", "mode"])
        XCTAssertTrue(saved.writes.allSatisfy { $0.session == "pref-first" })

        tap(menu)
        tap(app.buttons["French SDH"])
        tap(menu)
        tap(app.buttons["Downloaded French"])
        XCTAssertTrue(app.staticTexts["Downloaded fixture cue"].waitForExistence(timeout: 12))
        let downloaded = try await receipt()
        XCTAssertEqual(downloaded.writes.count, 3)
        XCTAssertEqual(downloaded.events.map(\.kind), ["start"])

        tap(app.buttons["silo.playback.episodes"])
        tap(app.buttons["silo.episodes.episode-imdb-tt940-1-2"])
        XCTAssertTrue(app.staticTexts["Remembered series subtitle"].waitForExistence(timeout: 12))
        let carried = try await receipt()
        XCTAssertEqual(carried.events.map { "\($0.kind):\($0.session)" },
                       ["start:pref-first", "stop:pref-first", "start:pref-next"])
        XCTAssertEqual(carried.events[0].position, 18)
        XCTAssertGreaterThan(carried.events[1].position ?? 0, 18)
        XCTAssertEqual(carried.events[2].position, 11.5)
        XCTAssertGreaterThan(carried.media["pref-next"] ?? 0, 0)
        XCTAssertEqual(carried.writes.count, 3)
        XCTAssertTrue(Set([3, 7, 9]).isSubset(of: carried.captionReads))

        tap(menu)
        tap(app.buttons["Off"])
        XCTAssertTrue(app.staticTexts["Remembered series subtitle"].waitForNonExistence(timeout: 10))
        let off = try await waitFor("Off must clear the numbered row and series language, and set the series mode.") { $0.writes.count == 6 }
        XCTAssertEqual(Set(off.writes.suffix(3).map(\.kind)), ["row", "language", "mode"])
        XCTAssertTrue(off.writes.suffix(3).allSatisfy { $0.session == "pref-next" })
        tap(menu)
        tap(app.buttons["Off"])
        tap(app.buttons["silo.playback.close"])
        let stopped = try await waitFor("Stopping the selected episode must keep the provider source clock.") {
            $0.events.last?.kind == "stop" && $0.events.last?.session == "pref-next"
        }
        XCTAssertGreaterThan(stopped.events.last?.position ?? 0, 11.5)
        XCTAssertEqual(stopped.writes.count, 6)
        XCTAssertEqual(stopped.unexpected, 0)
    }

    @MainActor
    func testSiloMarkerSkipsUseTheEffectiveFileAndSourceTimeline() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_MARKER_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the local Silo marker fixture.")
        }
        struct Receipt: Decodable {
            let events: [SiloSeasonQueueReceipt.Event]
            let media: [String: Int]
            let markerFiles: [String]
            let progress: [Double]
            let unexpected: Int

            enum CodingKeys: String, CodingKey {
                case events, media, progress, unexpected
                case markerFiles = "marker_files"
            }
        }
        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/markers"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func waitFor(_ description: String, matching predicate: (Receipt) -> Bool) async throws -> Receipt {
            var state = try await receipt()
            for _ in 0..<48 where !predicate(state) {
                try await Task.sleep(for: .milliseconds(250))
                state = try await receipt()
            }
            XCTAssertTrue(predicate(state), description)
            return state
        }
        func reached(_ end: Double, in state: Receipt) -> Bool {
            state.progress.contains { abs($0 - end) < 0.35 }
        }

        continueAfterFailure = false
        let app = signIntoCredentialFixture(at: address, additionalArguments: [
            "-siloMediaSegmentActions", "intro:askToSkip,recap:skip,preview:doNothing,outro:askToSkip"
        ])
        tap(app.buttons["silo.accountMenu"])
        tap(app.buttons["silo.playback.settings"])
        XCTAssertTrue(app.descendants(matching: .any)["silo.marker-settings.recap"].firstMatch.waitForExistence(timeout: 10))
        tap(app.buttons["Done"])
        tap(app.buttons["silo.library.1"])
        tap(app.descendants(matching: .any)["silo.title.movie-marker-fixture"].firstMatch)
        tap(app.buttons["silo.play"])
        _ = try await waitFor("The native player must deliver the server's actual negotiated file.") {
            ($0.media["marker"] ?? 0) > 0
        }

        let intro = app.buttons["silo.playback.skip-marker"]
        XCTAssertTrue(intro.waitForExistence(timeout: 12), "The effective file's first intro should offer a skip.")
        XCTAssertEqual(intro.label, "Skip Intro")
        tap(intro)
        let first = try await waitFor("The first intro should seek to its end on the source clock.") { reached(55, in: $0) }
        XCTAssertEqual(first.markerFiles, ["marker-effective-alternate"])
        XCTAssertTrue(intro.waitForNonExistence(timeout: 2))
        XCTAssertTrue(intro.waitForExistence(timeout: 10), "The next real intro should offer its own skip.")
        tap(intro)
        _ = try await waitFor("The second intro should seek to its own endpoint.") { reached(65, in: $0) }
        let skipped = try await waitFor("Automatic recap skipping should reach the recap's source endpoint.") {
            reached(82, in: $0)
        }
        XCTAssertEqual(skipped.events.map(\.kind), ["start"])
        XCTAssertFalse(intro.waitForExistence(timeout: 5), "Disabled previews should not show a prompt.")
        tap(app.buttons["silo.playback.close"])
        let stopped = try await waitFor("Stop should report the same session on its current source clock.") { $0.events.last?.kind == "stop" }
        XCTAssertEqual(stopped.events.first?.position, 34)
        let stop = try XCTUnwrap(stopped.events.last?.position)
        XCTAssertGreaterThan(stop, 85)
        XCTAssertLessThan(stop, 93)
        XCTAssertFalse(reached(92, in: stopped))
        XCTAssertEqual(stopped.markerFiles, ["marker-effective-alternate"])
        XCTAssertEqual(stopped.unexpected, 0)
    }

    @MainActor
    func testSiloCreditSkipsCompleteOnlyTheAuthorizedTitleAndAdvanceAfterStop() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_CREDIT_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the local Silo credits fixture.")
        }
        struct Receipt: Decodable {
            struct Progress: Decodable {
                let session: String
                let position: Double
                let status: Int
            }
            struct Watched: Decodable {
                let item: String
                let session: String
                let status: Int
            }
            let events: [SiloSeasonQueueReceipt.Event]
            let media: [String: Int]
            let markers: [String]
            let progress: [Progress]
            let watched: [Watched]
            let unexpected: Int
        }
        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/credits"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func waitFor(_ description: String, matching predicate: (Receipt) -> Bool) async throws -> Receipt {
            var state = try await receipt()
            for _ in 0..<48 where !predicate(state) {
                try await Task.sleep(for: .milliseconds(250))
                state = try await receipt()
            }
            XCTAssertTrue(predicate(state), description)
            return state
        }

        continueAfterFailure = false
        let app = signIntoCredentialFixture(at: address, additionalArguments: [
            "-siloMediaSegmentActions", "outro:askToSkip", "-siloCreditsReplaceWithNextUp", "YES", "-autoplayNextEpisode", "NO"
        ])
        let close = app.buttons["silo.playback.close"]
        let skip = app.buttons["silo.playback.skip-marker"]
        func play(_ title: String, series: Bool = false) {
            tap(app.descendants(matching: .any)["silo.title.\(title)"].firstMatch)
            tap(app.buttons[series ? "silo.series.play" : "silo.play"])
        }
        func returnToCatalog(_ session: String) async throws {
            tap(close)
            _ = try await waitFor("This player should stop its own session.") {
                $0.events.last?.kind == "stop" && $0.events.last?.session == session
            }
            XCTAssertTrue(close.waitForNonExistence(timeout: 8))
            tap(app.navigationBars.buttons.firstMatch)
        }

        tap(app.buttons["silo.library.1"])
        play("movie-credit-partial")
        XCTAssertTrue(skip.waitForExistence(timeout: 12))
        let before = try await receipt()
        XCTAssertTrue(before.watched.isEmpty, "Showing a credit prompt cannot change watched state.")
        XCTAssertEqual(skip.label, "Skip Credits")
        tap(skip)
        let partial = try await waitFor("A real seek across partial credits must mark the exact current title watched.") {
            $0.watched.contains { $0.item == "movie-credit-partial" && $0.status == 204 }
        }
        XCTAssertEqual(partial.events.map(\.kind), ["start", "watched"])
        XCTAssertGreaterThan(partial.media["partial"] ?? 0, 0)
        XCTAssertTrue(close.exists, "A post-credit scene keeps playing in the same session.")
        try await returnToCatalog("partial")

        play("movie-credit-progress-denied")
        tap(skip)
        let progressDenied = try await waitFor("The fixture must deny the actual progress report following the seek.") {
            $0.progress.contains { $0.session == "progress-denied" && $0.status == 403 }
        }
        XCTAssertFalse(progressDenied.watched.contains { $0.session == "progress-denied" })
        try await returnToCatalog("progress-denied")

        play("movie-credit-watched-denied")
        tap(skip)
        let watchedDenied = try await waitFor("A refused watched write must be sent once.") {
            $0.watched.contains { $0.item == "movie-credit-watched-denied" && $0.status == 403 }
        }
        XCTAssertEqual(watchedDenied.watched.filter { $0.session == "watched-denied" }.count, 1)
        XCTAssertTrue(close.exists)
        try await returnToCatalog("watched-denied")

        play("movie-credit-terminal")
        tap(skip)
        let terminal = try await waitFor("Terminal movie credits must stop and mark that movie without starting anything else.") {
            $0.watched.contains { $0.item == "movie-credit-terminal" && $0.status == 204 }
        }
        XCTAssertEqual(terminal.events.suffix(3).map { "\($0.kind):\($0.session)" },
                       ["start:solo-finale", "stop:solo-finale", "watched:solo-finale"])
        XCTAssertTrue(close.waitForNonExistence(timeout: 10))
        tap(app.navigationBars.buttons.firstMatch)

        play("series-imdb-tt951", series: true)
        let next = app.buttons["silo.playback.next-up"]
        XCTAssertTrue(next.waitForExistence(timeout: 15), "Terminal credits should offer the exact authorized next episode when configured.")
        XCTAssertTrue(app.staticTexts["Authorized Next Episode"].exists)
        let beforeNext = try await receipt()
        XCTAssertFalse(beforeNext.watched.contains { $0.session == "finale" })
        tap(next)
        let advanced = try await waitFor("The confirmed stop must precede the exact next episode's own media.") {
            ($0.media["next"] ?? 0) > 0
        }
        XCTAssertEqual(advanced.events.suffix(4).map { "\($0.kind):\($0.session)" },
                       ["start:finale", "stop:finale", "watched:finale", "start:next"])
        XCTAssertEqual(advanced.events.last?.position, 0)
        XCTAssertGreaterThan(advanced.events.last(where: { $0.kind == "stop" && $0.session == "finale" })?.position ?? 0, 156)
        XCTAssertEqual(advanced.watched.filter { $0.session == "finale" }.map(\.item), ["episode-imdb-tt951-1-1"])
        XCTAssertFalse(advanced.watched.contains { $0.session == "progress-denied" || $0.session == "next" })
        XCTAssertEqual(advanced.unexpected, 0)
        tap(close)
        _ = try await waitFor("The replacement remains normally closeable.") {
            $0.events.last?.kind == "stop" && $0.events.last?.session == "next"
        }
    }

    @MainActor
    func testSiloChapterReanchorsTheSameSessionAndRetainsTheOldVideoOnFailedMedia() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_LOCAL_REANCHOR_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the chapter fixture with --local-reanchor.")
        }
        continueAfterFailure = false
        struct Receipt: Decodable {
            struct Progress: Decodable { let revision: Int; let position: Double; let paused: Bool? }
            let starts: [String]
            let mediaRevisions: [Int]
            let subtitleRevisions: [Int]
            let reanchors: [Double]
            let brokenReads: Int
            let progress: [Progress]
            let stops: [Double]
        }
        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/local-reanchor"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func cleanLanding(_ position: Double, revision: Int) async throws {
            for _ in 0..<46 {
                let state = try await receipt()
                if state.progress.contains(where: {
                    $0.revision == revision && abs($0.position - position) < 0.4 && $0.paused == true
                }) { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTFail("The same Silo session should report its exact paused source landing.")
        }

        let before = try await receipt()
        let app = openCredentialFixtureTitle(at: address)
        tap(app.buttons["silo.play"])
        let caption = app.staticTexts["Selected source caption"]
        XCTAssertTrue(caption.waitForExistence(timeout: 12))
        let pause = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "Play/Pause", "Pause")).firstMatch
        if !pause.isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.6)).tap() }
        XCTAssertTrue(pause.waitForExistence(timeout: 5) && pause.isHittable)
        pause.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let chapters = app.buttons["silo.playback.chapters"]
        let chapterSheet = app.navigationBars["Chapters"]
        func openChapters() {
            for _ in 0..<3 where !chapterSheet.exists {
                XCTAssertTrue(chapters.wait(for: \.isEnabled, toEqual: true, timeout: 8))
                chapters.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                if chapterSheet.waitForExistence(timeout: 2) { break }
            }
            XCTAssertTrue(chapterSheet.exists, app.debugDescription)
        }

        let subtitleMenu = app.descendants(matching: .any)["silo.playback.subtitles"].firstMatch
        let delay = app.buttons["silo.playback.subtitleDelay.open"]
        let delayValue = app.staticTexts["playback.primarySubtitleDelay.value"]
        let done = app.buttons["playback.primarySubtitleDelay.done"]
        tap(subtitleMenu)
        tap(delay)
        tap(app.buttons["playback.primarySubtitleDelay.later"])
        XCTAssertEqual(delayValue.label, "+100 ms")
        tap(done)

        openChapters()
        let previous = app.buttons["silo.playback.chapter.0"]
        XCTAssertTrue(previous.waitForExistence(timeout: 5) && previous.isEnabled)
        XCTAssertTrue(previous.label.contains("Before the stream window"))
        tap(previous)
        try await cleanLanding(70, revision: 1)
        XCTAssertTrue(caption.waitForExistence(timeout: 10))
        tap(subtitleMenu)
        tap(delay)
        XCTAssertEqual(delayValue.label, "+100 ms")
        tap(done)

        openChapters()
        let unavailable = app.buttons["silo.playback.chapter.2"]
        XCTAssertTrue(unavailable.waitForExistence(timeout: 5) && unavailable.isEnabled)
        tap(unavailable)
        let error = app.alerts["Couldn’t Seek"]
        XCTAssertTrue(error.waitForExistence(timeout: 25))
        tap(error.buttons["OK"])
        XCTAssertTrue(caption.waitForExistence(timeout: 5), "The old displayed video and selected caption must remain.")

        openChapters()
        tap(app.buttons["silo.playback.chapter.1"])
        try await cleanLanding(105, revision: 1)
        let play = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "Play/Pause", "Play")).firstMatch
        if !play.isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.6)).tap() }
        XCTAssertTrue(play.waitForExistence(timeout: 5) && play.isHittable)
        play.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        var result = try await receipt()
        for _ in 0..<60 where !result.progress.contains(where: { $0.revision == 1 && $0.position > 105.5 && $0.paused == false }) {
            try await Task.sleep(for: .milliseconds(250))
            result = try await receipt()
        }
        XCTAssertTrue(result.progress.contains { $0.revision == 1 && $0.position > 105.5 && $0.paused == false },
                      "The active player's periodic progress observer must survive the failed replacement.")
        let close = app.buttons["silo.playback.close"]
        if !close.isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.6)).tap() }
        tap(close)
        for _ in 0..<20 where result.stops.isEmpty {
            try await Task.sleep(for: .milliseconds(250))
            result = try await receipt()
        }
        XCTAssertEqual(result.stops.count, 1, "Only closing the player may end the original server session.")
        XCTAssertGreaterThan(result.stops.first ?? 0, 105)
        XCTAssertEqual(Array(result.starts.dropFirst(before.starts.count)), ["fixture-file"])
        XCTAssertEqual(result.reanchors, [70, 155])
        XCTAssertEqual(result.mediaRevisions, [0, 1])
        XCTAssertEqual(result.subtitleRevisions, [0, 1])
        XCTAssertGreaterThan(result.brokenReads, 0)
    }

    @MainActor
    func testSiloInlineStoryboardDrawsWhileHeldAndDiscardsItOnReleaseAndEditionChange() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_INLINE_STORYBOARD_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the storyboard fixture with --capture-device and a booted iPhone simulator.")
        }
        continueAfterFailure = false
        struct Receipt: Decodable {
            struct Progress: Decodable {
                let position: Double
                let paused: Bool
                let responsePending: Bool
            }
            let progress: [Progress]
        }
        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: address.appending(path: "fixture/storyboards"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        let settings = "settings.playback.videoTimeline"
        let app = signIntoCredentialFixture(at: address)
        tap(app.descendants(matching: .any)["silo.accountMenu"].firstMatch)
        tap(app.buttons["silo.playback.settings"])
        for _ in 0..<5 where !app.buttons[settings].isHittable { app.swipeUp() }
        tap(app.buttons[settings])
        let enable = app.switches["settings.videoTimeline.enabled"]
        XCTAssertTrue(enable.waitForExistence(timeout: 8))
        if enable.value as? String != "1" {
            let toggle = enable.switches.firstMatch
            if toggle.exists && toggle.isHittable {
                toggle.tap()
            } else {
                enable.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
            }
        }
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: enable)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 5), .completed, app.debugDescription)
        tap(app.navigationBars["Video Timeline"].buttons.firstMatch)
        tap(app.navigationBars["Playback Settings"].buttons["Done"])

        tap(app.buttons["silo.library.1"])
        tap(app.buttons["silo.title.movie-fixture"])
        tap(app.buttons["silo.play"])
        let slider = app.sliders["playback.videoTimeline.slider"]
        let inline = app.images["playback.videoTimeline.storyboard"]
        XCTAssertTrue(slider.waitForExistence(timeout: 12), app.debugDescription)
        let nativePause = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "Play/Pause", "Pause")).firstMatch
        if !nativePause.isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.6)).tap() }
        XCTAssertTrue(nativePause.waitForExistence(timeout: 6) && nativePause.isHittable)
        let nativePlay = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "Play/Pause", "Play")).firstMatch
        let before = try await receipt()
        func videoBrightness() throws -> Int {
            try videoFrameBrightness(XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage))
        }
        let playingBrightness = try videoBrightness()
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertGreaterThan(abs(try videoBrightness() - playingBrightness), 8, "The HLS picture should be playing before the drag.")

        let initialRegion = siloInlineStoryboardRegion(in: app)
        XCTAssertFalse(inline.exists)
        let original = try await holdSiloInlineStoryboard(in: app, at: address, file: "fixture-file", startOfWindow: 81, target: 0.66)
        for frame in [original.early, original.late] {
            XCTAssertGreaterThan(try storyboardPreviewColors(frame, in: initialRegion, window: app.frame).green, 150,
                                 "Both snapshots must show the actual green sprite during the held scrub.")
        }
        XCTAssertGreaterThan(try siloStoryboardBounds(original.early, window: app.frame).midX, app.frame.midX + 15,
                             "The default preview should follow the thumb to the right.")
        XCTAssertLessThanOrEqual(abs(try videoFrameBrightness(original.early) - videoFrameBrightness(original.late)), 2,
                                 "The continuously changing HLS picture must freeze during the held preview.")
        XCTAssertTrue(inline.waitForNonExistence(timeout: 6), "The preview must be removed on release.")
        let releasedBrightness = try videoBrightness()
        var resumed = false
        for _ in 0..<8 where !resumed {
            try await Task.sleep(for: .milliseconds(300))
            resumed = abs(try videoBrightness() - releasedBrightness) > 8
        }
        XCTAssertTrue(resumed, "Releasing the drag should restore the moving picture for a previously playing session.")
        let after = try await receipt()
        let seekProgress = after.progress.dropFirst(before.progress.count)
        XCTAssertFalse(seekProgress.contains(where: \.paused), "A scrub hold must never report a viewer pause to Silo.")
        XCTAssertTrue(seekProgress.contains { (105..<135).contains($0.position) && $0.responsePending },
                      "The local player must resume before Silo acknowledges the source seek.")
        let released = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
        XCTAssertLessThan(try storyboardPreviewColors(released, in: initialRegion, window: app.frame).green, 25)

        if !nativePause.exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.6)).tap() }
        XCTAssertTrue(nativePause.waitForExistence(timeout: 5) && nativePause.isHittable)
        nativePause.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(nativePlay.waitForExistence(timeout: 6))
        tap(app.buttons["silo.playback.quality"])
        tap(app.buttons["4 Mbps"])
        XCTAssertTrue(slider.wait(for: \.isEnabled, toEqual: true, timeout: 15))
        XCTAssertFalse(inline.exists, "The retired edition must not show its last thumbnail.")
        let replacementRegion = siloInlineStoryboardRegion(in: app)
        let replacement = try await holdSiloInlineStoryboard(in: app, at: address, file: "chapter-alternate", startOfWindow: 85, target: 0.88)
        let new = try storyboardPreviewColors(replacement.early, in: replacementRegion, window: app.frame)
        XCTAssertGreaterThan(new.blue, 150)
        XCTAssertLessThan(new.green, 25)
        XCTAssertTrue(inline.waitForNonExistence(timeout: 6))
        XCTAssertTrue(nativePlay.waitForExistence(timeout: 8), "A user-paused session must remain paused after release.")
    }

    @MainActor
    func testSiloPauseWhileScrubbingOffKeepsMovingPreviewAndIsProfileLocal() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_SCRUB_PREFERENCE_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the chapter fixture with --storyboards --capture-device on a booted iPhone simulator.")
        }
        continueAfterFailure = false
        let app = signIntoCredentialFixture(at: address)
        let accountMenu = app.descendants(matching: .any)["silo.accountMenu"].firstMatch
        let enable = app.switches["settings.videoTimeline.enabled"]
        let pauseWhileScrubbing = app.switches["settings.videoTimeline.pauseWhileScrubbing"]
        func openTimelineSettings() {
            tap(accountMenu)
            tap(app.buttons["silo.playback.settings"])
            let settings = app.buttons["settings.playback.videoTimeline"]
            for _ in 0..<5 where !settings.isHittable { app.swipeUp() }
            tap(settings)
            XCTAssertTrue(enable.waitForExistence(timeout: 8))
        }
        func leaveTimelineSettings() {
            tap(app.navigationBars["Video Timeline"].buttons.firstMatch)
            tap(app.navigationBars["Playback Settings"].buttons["Done"])
        }
        func setSwitch(_ control: XCUIElement, enabled: Bool) async {
            let expected = enabled ? "1" : "0"
            if control.value as? String != expected {
                let toggle = control.switches.firstMatch
                if toggle.exists && toggle.isHittable {
                    toggle.tap()
                } else {
                    control.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
                }
            }
            let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected), object: control)
            let result = await XCTWaiter.fulfillment(of: [changed], timeout: 5)
            XCTAssertEqual(result, .completed, app.debugDescription)
        }
        func switchBackToFamily() {
            tap(accountMenu)
            tap(app.buttons["Switch Profile"])
            tap(app.buttons["silo.profile.fixture-family"])
            let pin = app.secureTextFields["silo.pin"]
            if pin.waitForExistence(timeout: 3) {
                type("1234", into: pin)
                tap(app.buttons["silo.unlock"])
            }
        }

        openTimelineSettings()
        XCTAssertEqual(enable.value as? String, "0")
        XCTAssertFalse(pauseWhileScrubbing.exists, "The option belongs to the supplemental timeline.")
        await setSwitch(enable, enabled: true)
        XCTAssertTrue(pauseWhileScrubbing.waitForExistence(timeout: 6), "The Silo timeline needs a Pause While Scrubbing choice.")
        XCTAssertEqual(pauseWhileScrubbing.value as? String, "1", "The source default is On for an existing profile without this field.")
        await setSwitch(pauseWhileScrubbing, enabled: false)
        leaveTimelineSettings()

        tap(accountMenu)
        tap(app.buttons["Switch Profile"])
        tap(app.buttons["silo.profile.fixture-open"])
        openTimelineSettings()
        XCTAssertEqual(enable.value as? String, "0")
        await setSwitch(enable, enabled: true)
        XCTAssertTrue(pauseWhileScrubbing.waitForExistence(timeout: 6))
        XCTAssertEqual(pauseWhileScrubbing.value as? String, "1", "A second profile must still default to On.")
        leaveTimelineSettings()

        switchBackToFamily()
        openTimelineSettings()
        XCTAssertEqual(enable.value as? String, "1")
        XCTAssertTrue(pauseWhileScrubbing.waitForExistence(timeout: 6))
        XCTAssertEqual(pauseWhileScrubbing.value as? String, "0", "Returning to the first profile should restore Off.")
        leaveTimelineSettings()

        tap(app.buttons["silo.library.1"])
        tap(app.buttons["silo.title.movie-fixture"])
        tap(app.buttons["silo.play"])
        XCTAssertTrue(app.sliders["playback.videoTimeline.slider"].waitForExistence(timeout: 12), app.debugDescription)
        let region = siloInlineStoryboardRegion(in: app)
        let capture = try await holdSiloInlineStoryboard(in: app, at: address, file: "fixture-file", startOfWindow: 81, target: 0.66)
        for frame in [capture.early, capture.late] {
            XCTAssertGreaterThan(try storyboardPreviewColors(frame, in: region, window: app.frame).green, 150,
                                 "Turning off pause should still show the authorized thumbnail throughout the hold.")
        }
        XCTAssertGreaterThan(abs(try videoFrameBrightness(capture.early) - videoFrameBrightness(capture.late)), 8,
                             "With the setting Off, the signed HLS picture should advance while the drag is held.")
        let inline = app.images["playback.videoTimeline.storyboard"]
        XCTAssertTrue(inline.waitForNonExistence(timeout: 6))
    }

    @MainActor
    func testSiloStoryboardLayoutChangesTheSignedThumbnailBounds() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_STORYBOARD_LAYOUT_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the chapter fixture with --storyboards --capture-device on a booted iPhone simulator.")
        }
        continueAfterFailure = false
        let app = signIntoCredentialFixture(at: address)
        tap(app.descendants(matching: .any)["silo.accountMenu"].firstMatch)
        tap(app.buttons["silo.playback.settings"])
        let settings = app.buttons["settings.playback.videoTimeline"]
        for _ in 0..<5 where !settings.isHittable { app.swipeUp() }
        tap(settings)
        let enable = app.switches["settings.videoTimeline.enabled"]
        XCTAssertTrue(enable.waitForExistence(timeout: 8))
        if enable.value as? String != "1" {
            let control = enable.switches.firstMatch
            if control.exists && control.isHittable { control.tap() }
            else { enable.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap() }
        }
        let expectedEnabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: enable)
        let enabled = await XCTWaiter.fulfillment(of: [expectedEnabled], timeout: 5)
        XCTAssertEqual(enabled, .completed)

        let size = app.sliders["settings.videoTimeline.storyboard.size"]
        XCTAssertTrue(size.waitForExistence(timeout: 6), "The Silo timeline needs the Preview Size slider.")
        XCTAssertEqual(size.value as? String, "30%")
        size.adjust(toNormalizedSliderPosition: 0.56)
        let selectedSize = try XCTUnwrap((size.value as? String).flatMap { Int($0.filter(\.isNumber)) })
        XCTAssertTrue((55...70).contains(selectedSize) && selectedSize.isMultiple(of: 5))
        let distance = app.sliders["settings.videoTimeline.storyboard.distance"]
        XCTAssertTrue(distance.waitForExistence(timeout: 6))
        XCTAssertEqual(distance.value as? String, "0%")
        distance.adjust(toNormalizedSliderPosition: 0.50)
        let selectedDistance = try XCTUnwrap((distance.value as? String).flatMap { Int($0.filter(\.isNumber)) })
        XCTAssertTrue((40...60).contains(selectedDistance) && selectedDistance.isMultiple(of: 5))
        let follow = app.switches["settings.videoTimeline.storyboard.follow"]
        XCTAssertTrue(follow.waitForExistence(timeout: 6))
        XCTAssertEqual(follow.value as? String, "1")
        let followControl = follow.switches.firstMatch
        if followControl.exists && followControl.isHittable { followControl.tap() }
        else { follow.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap() }
        let expectedCentered = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "0"), object: follow)
        let centered = await XCTWaiter.fulfillment(of: [expectedCentered], timeout: 5)
        XCTAssertEqual(centered, .completed)
        XCTAssertEqual(app.switches["settings.videoTimeline.pauseWhileScrubbing"].value as? String, "1")
        tap(app.navigationBars["Video Timeline"].buttons.firstMatch)
        tap(app.navigationBars["Playback Settings"].buttons["Done"])

        tap(app.buttons["silo.library.1"])
        tap(app.buttons["silo.title.movie-fixture"])
        tap(app.buttons["silo.play"])
        let slider = app.sliders["playback.videoTimeline.slider"]
        XCTAssertTrue(slider.waitForExistence(timeout: 12), app.debugDescription)
        let track = slider.frame
        let hold = try await holdSiloInlineStoryboard(in: app, at: address, file: "fixture-file", startOfWindow: 81, target: 0.79)
        let tile = try siloStoryboardBounds(hold.early, window: app.frame)
        XCTAssertEqual(tile.midX, track.midX, accuracy: 7, "The tile should be centered even while the scrub thumb is far right.")
        let expectedWidth = track.width * (0.5 + CGFloat(selectedSize - 10) / 90 * 1.5) / 2
        XCTAssertEqual(tile.width, expectedWidth, accuracy: 12, "The chosen larger size should visibly enlarge the tile.")
        XCTAssertLessThanOrEqual(tile.width, track.width + 5, "The tile must fit the seek track.")
        XCTAssertGreaterThan(tile.minY, track.maxY + 55, "The tile should move farther from the seekbar.")
        XCTAssertLessThanOrEqual(tile.maxY, app.frame.maxY)
        let laterTile = try siloStoryboardBounds(hold.late, window: app.frame)
        XCTAssertEqual(laterTile.midX, tile.midX, accuracy: 4)
        XCTAssertLessThanOrEqual(abs(try videoFrameBrightness(hold.early, sampleX: 0.08)
                                      - videoFrameBrightness(hold.late, sampleX: 0.08)), 2)
        XCTAssertTrue(app.images["playback.videoTimeline.storyboard"].waitForNonExistence(timeout: 6))
    }

    @MainActor
    func testSiloStoryboardFilmstripUsesAdjacentTilesAndRetiresThePreviousEdition() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_STORYBOARD_STRIP_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the chapter fixture with --storyboards --filmstrip --capture-device.")
        }
        continueAfterFailure = false
        let app = signIntoCredentialFixture(at: address)
        tap(app.descendants(matching: .any)["silo.accountMenu"].firstMatch)
        tap(app.buttons["silo.playback.settings"])
        let settings = app.buttons["settings.playback.videoTimeline"]
        for _ in 0..<5 where !settings.isHittable { app.swipeUp() }
        tap(settings)
        let enable = app.switches["settings.videoTimeline.enabled"]
        XCTAssertTrue(enable.waitForExistence(timeout: 8))
        if enable.value as? String != "1" {
            let control = enable.switches.firstMatch
            if control.exists && control.isHittable { control.tap() }
            else { enable.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap() }
        }
        let expectedEnabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: enable)
        let enabled = await XCTWaiter.fulfillment(of: [expectedEnabled], timeout: 5)
        XCTAssertEqual(enabled, .completed)

        let mode = app.buttons["settings.videoTimeline.storyboard.mode"]
        XCTAssertTrue(mode.waitForExistence(timeout: 6), "The Silo timeline needs a Single Thumbnail or Filmstrip choice.")
        tap(mode)
        XCTAssertTrue(app.buttons["Single Thumbnail"].waitForExistence(timeout: 5))
        tap(app.buttons["Filmstrip"])
        let follow = app.switches["settings.videoTimeline.storyboard.follow"]
        for _ in 0..<4 where !follow.isHittable { app.swipeUp() }
        XCTAssertTrue(follow.isHittable)
        let control = follow.switches.firstMatch
        if control.exists && control.isHittable { control.tap() }
        else { follow.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap() }
        let expectedCentered = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "0"), object: follow)
        let centered = await XCTWaiter.fulfillment(of: [expectedCentered], timeout: 5)
        XCTAssertEqual(centered, .completed)
        tap(app.navigationBars["Video Timeline"].buttons.firstMatch)
        tap(app.navigationBars["Playback Settings"].buttons["Done"])

        tap(app.buttons["silo.library.1"])
        tap(app.buttons["silo.title.movie-fixture"])
        tap(app.buttons["silo.play"])
        let slider = app.sliders["playback.videoTimeline.slider"]
        XCTAssertTrue(slider.waitForExistence(timeout: 12), app.debugDescription)
        let nativePause = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "Play/Pause", "Pause")).firstMatch
        if !nativePause.isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.6)).tap() }
        XCTAssertTrue(nativePause.waitForExistence(timeout: 6) && nativePause.isHittable)
        let track = revealSiloInlineSlider(in: app).frame
        let inline = app.images["playback.videoTimeline.storyboard"]
        let before = try await holdSiloInlineStoryboard(in: app, at: address, file: "fixture-file", startOfWindow: 81, target: 0.57)
        for image in [before.early, before.late] {
            XCTAssertEqual(try siloStripColorSamples(image, track: track, window: app.frame), [6, 4, 2],
                           "The highlighted real title tile should be between its authored before and after tiles.")
        }
        XCTAssertLessThanOrEqual(abs(try videoFrameBrightness(before.early) - videoFrameBrightness(before.late)), 2)
        XCTAssertTrue(inline.waitForNonExistence(timeout: 6))
        let released = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
        XCTAssertEqual(try siloStripColorSamples(released, track: track, window: app.frame), [0, 0, 0])

        if !nativePause.exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.6)).tap() }
        XCTAssertTrue(nativePause.waitForExistence(timeout: 5) && nativePause.isHittable)
        nativePause.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        tap(app.buttons["silo.playback.quality"])
        tap(app.buttons["4 Mbps"])
        XCTAssertTrue(slider.wait(for: \.isEnabled, toEqual: true, timeout: 15))
        XCTAssertFalse(inline.exists, "The retired plan cannot leave its preview on the next edition.")
        let after = try await holdSiloInlineStoryboard(in: app, at: address, file: "chapter-alternate", startOfWindow: 85, target: 0.43)
        for image in [after.early, after.late] {
            XCTAssertEqual(try siloStripColorSamples(image, track: track, window: app.frame), [3, 1, 5],
                           "The next edition must show only its own three distinct tiles.")
        }
        XCTAssertTrue(inline.waitForNonExistence(timeout: 6))
        let nextReleased = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
        XCTAssertEqual(try siloStripColorSamples(nextReleased, track: track, window: app.frame), [0, 0, 0])

        struct Receipt: Decodable {
            let manifests: [String]
            let sprites: [String]
            let rejectedSprites: Int
        }
        let (data, _) = try await URLSession.shared.data(from: address.appending(path: "fixture/storyboards"))
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        XCTAssertEqual(receipt.manifests, ["fixture-file", "chapter-alternate"])
        XCTAssertEqual(Set(receipt.sprites), ["fixture-file/fresh/0", "fixture-file/fresh/1",
                                              "chapter-alternate/fresh/0", "chapter-alternate/fresh/1"])
        XCTAssertEqual(receipt.sprites.count, 4, "Each signed sheet should only be fetched once per authorized edition.")
        XCTAssertEqual(receipt.rejectedSprites, 0)
    }

    @MainActor
    private func siloStripColorSamples(_ frame: CGImage, track: CGRect, window: CGRect) throws -> [Int] {
        let xScale = Double(frame.width) / window.width
        let yScale = Double(frame.height) / window.height
        return try [-95.0, 0, 95.0].map { offset in
            let x = (track.midX - window.minX + offset) * xScale
            let y = (track.midY - window.minY + 90) * yScale
            let pixel = try XCTUnwrap(frame.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
            var rgb = [UInt8](repeating: 0, count: 4)
            try rgb.withUnsafeMutableBytes { bytes in
                let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                                      bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
                context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            return (rgb[0] > 150 ? 4 : 0) + (rgb[1] > 150 ? 2 : 0) + (rgb[2] > 150 ? 1 : 0)
        }
    }

    @MainActor
    func testSiloStoryboardFullScreenUsesThePictureBoundsAndClearsOnReleaseAndEditionChange() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_STORYBOARD_FULL_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the chapter fixture with --storyboards --capture-device.")
        }
        continueAfterFailure = false
        let app = signIntoCredentialFixture(at: address)
        tap(app.descendants(matching: .any)["silo.accountMenu"].firstMatch)
        tap(app.buttons["silo.playback.settings"])
        let settings = app.buttons["settings.playback.videoTimeline"]
        for _ in 0..<5 where !settings.isHittable { app.swipeUp() }
        tap(settings)
        let enable = app.switches["settings.videoTimeline.enabled"]
        XCTAssertTrue(enable.waitForExistence(timeout: 8))
        if enable.value as? String != "1" {
            let control = enable.switches.firstMatch
            if control.exists && control.isHittable { control.tap() }
            else { enable.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap() }
        }
        let expectedEnabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: enable)
        let enabled = await XCTWaiter.fulfillment(of: [expectedEnabled], timeout: 5)
        XCTAssertEqual(enabled, .completed)
        tap(app.buttons["settings.videoTimeline.storyboard.mode"])
        let fullScreen = app.buttons["Full Screen"]
        XCTAssertTrue(fullScreen.waitForExistence(timeout: 6), "The Silo timeline needs the Full Screen storyboard mode.")
        tap(fullScreen)
        XCTAssertEqual(app.switches["settings.videoTimeline.pauseWhileScrubbing"].value as? String, "1")
        XCTAssertFalse(app.sliders["settings.videoTimeline.storyboard.size"].exists)
        XCTAssertFalse(app.switches["settings.videoTimeline.storyboard.follow"].exists)
        tap(app.navigationBars["Video Timeline"].buttons.firstMatch)
        tap(app.navigationBars["Playback Settings"].buttons["Done"])

        struct Receipt: Decodable {
            struct Progress: Decodable { let paused: Bool }
            let manifests: [String]
            let progress: [Progress]
        }
        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: address.appending(path: "fixture/storyboards"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func checkPicture(_ image: CGImage, color: SiloStoryboardPrimaryColor) throws {
            let window = app.frame
            // AVKit dims a paused picture under its native transport controls.
            let picture = try siloStoryboardBounds(image, window: window, color: color, minimumIntensity: 100,
                                                   requiresCenteredPicture: true)
            XCTAssertEqual(picture.minX, window.minX, accuracy: 5, "The preview should reach the left edge of the picture.")
            XCTAssertEqual(picture.maxX, window.maxX, accuracy: 5, "The preview should reach the right edge of the picture.")
            XCTAssertEqual(picture.height, window.width * 68 / 120, accuracy: 7, "Fit should preserve the actual sprite’s aspect ratio.")
            XCTAssertEqual(picture.midY, window.midY, accuracy: 6, "The preview should be centered on the full video surface.")
        }
        func checkReleased() throws {
            XCTAssertTrue(app.images["playback.videoTimeline.storyboard.full"].waitForNonExistence(timeout: 6))
            let screenshot = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
            let colors = try storyboardPreviewColors(screenshot, in: app.frame, window: app.frame, minimumIntensity: 100)
            XCTAssertLessThan(colors.green, 25, "Release must remove the full picture cover.")
            XCTAssertLessThan(colors.blue, 25, "Release must not leave an old edition cover.")
        }

        tap(app.buttons["silo.library.1"])
        tap(app.buttons["silo.title.movie-fixture"])
        tap(app.buttons["silo.play"])
        let slider = app.sliders["playback.videoTimeline.slider"]
        XCTAssertTrue(slider.waitForExistence(timeout: 12), app.debugDescription)
        let nativePause = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "Play/Pause", "Pause")).firstMatch
        if !nativePause.isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.6)).tap() }
        XCTAssertTrue(nativePause.waitForExistence(timeout: 6) && nativePause.isHittable)
        let before = try await receipt()
        let original = try await holdSiloInlineStoryboard(in: app, at: address, file: "fixture-file", startOfWindow: 81, target: 0.62)
        try checkPicture(original.early, color: .green)
        try checkPicture(original.late, color: .green)
        try checkReleased()
        let after = try await receipt()
        XCTAssertFalse(after.progress.dropFirst(before.progress.count).contains(where: \.paused))
        if !nativePause.exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.6)).tap() }
        XCTAssertTrue(nativePause.waitForExistence(timeout: 5) && nativePause.isHittable)
        nativePause.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()

        tap(app.buttons["silo.playback.quality"])
        tap(app.buttons["4 Mbps"])
        XCTAssertTrue(slider.wait(for: \.isEnabled, toEqual: true, timeout: 15))
        XCTAssertFalse(app.images["playback.videoTimeline.storyboard.full"].exists)
        let replacement = try await holdSiloInlineStoryboard(in: app, at: address, file: "chapter-alternate", startOfWindow: 85, target: 0.88)
        try checkPicture(replacement.early, color: .blue)
        try checkPicture(replacement.late, color: .blue)
        XCTAssertLessThan(try storyboardPreviewColors(replacement.late, in: app.frame, window: app.frame,
                                                      minimumIntensity: 100).green, 25)
        try checkReleased()
        let result = try await receipt()
        XCTAssertTrue(result.manifests.contains("fixture-file"))
        XCTAssertEqual(result.manifests.last, "chapter-alternate")
        let nativePlay = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "Play/Pause", "Play")).firstMatch
        if !nativePlay.exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.6)).tap() }
        XCTAssertTrue(nativePlay.waitForExistence(timeout: 5), "The native player should remain paused after releasing the alternate preview.")
    }

    @MainActor
    func testSiloTrickPlayDisabledKeepsPlaybackMovingAndCommitsTheSourceSeek() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_STORYBOARD_DISABLED_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the chapter fixture with --storyboards --capture-without-artwork --capture-device.")
        }
        continueAfterFailure = false
        let app = signIntoCredentialFixture(at: address)
        let accountMenu = app.descendants(matching: .any)["silo.accountMenu"].firstMatch
        let enable = app.switches["settings.videoTimeline.enabled"]
        let mode = app.buttons["settings.videoTimeline.storyboard.mode"]
        func openTimelineSettings() async {
            tap(accountMenu)
            tap(app.buttons["silo.playback.settings"])
            let settings = app.buttons["settings.playback.videoTimeline"]
            for _ in 0..<5 where !settings.isHittable { app.swipeUp() }
            tap(settings)
            XCTAssertTrue(enable.waitForExistence(timeout: 8))
            if enable.value as? String != "1" {
                let control = enable.switches.firstMatch
                if control.exists && control.isHittable { control.tap() }
                else { enable.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap() }
            }
            let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: enable)
            let enabled = await XCTWaiter.fulfillment(of: [expected], timeout: 5)
            XCTAssertEqual(enabled, .completed)
        }
        func leaveTimelineSettings() {
            tap(app.navigationBars["Video Timeline"].buttons.firstMatch)
            tap(app.navigationBars["Playback Settings"].buttons["Done"])
        }
        func checkCurrentMode(_ title: String) {
            XCTAssertTrue(mode.waitForExistence(timeout: 5))
            XCTAssertTrue(mode.value as? String == title || mode.label.contains(title) || app.staticTexts[title].exists,
                          app.debugDescription)
        }

        await openTimelineSettings()
        tap(mode)
        let disabled = app.buttons["Disabled"]
        XCTAssertTrue(disabled.waitForExistence(timeout: 6), "The Silo timeline needs a Disabled Trick Play choice.")
        tap(disabled)
        checkCurrentMode("Disabled")
        XCTAssertFalse(app.switches["settings.videoTimeline.pauseWhileScrubbing"].exists)
        leaveTimelineSettings()

        tap(accountMenu)
        tap(app.buttons["Switch Profile"])
        tap(app.buttons["silo.profile.fixture-open"])
        await openTimelineSettings()
        checkCurrentMode("Single Thumbnail")
        leaveTimelineSettings()
        tap(accountMenu)
        tap(app.buttons["Switch Profile"])
        tap(app.buttons["silo.profile.fixture-family"])
        let pin = app.secureTextFields["silo.pin"]
        if pin.waitForExistence(timeout: 3) {
            type("1234", into: pin)
            tap(app.buttons["silo.unlock"])
        }
        await openTimelineSettings()
        checkCurrentMode("Disabled")
        leaveTimelineSettings()

        struct Receipt: Decodable {
            struct Progress: Decodable { let position: Double; let paused: Bool; let responsePending: Bool }
            let manifests: [String]
            let sprites: [String]
            let manifestAttempts: Int
            let spriteAttempts: Int
            let progress: [Progress]
        }
        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: address.appending(path: "fixture/storyboards"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func sourceSeconds(_ slider: XCUIElement) throws -> Double {
            let label = try XCTUnwrap(slider.value as? String)
            let units = label.split(separator: ":").compactMap { Int($0) }
            XCTAssertGreaterThanOrEqual(units.count, 2, label)
            return Double(units.reduce(0) { $0 * 60 + $1 })
        }

        tap(app.buttons["silo.library.1"])
        tap(app.buttons["silo.title.movie-fixture"])
        tap(app.buttons["silo.play"])
        let slider = app.sliders["playback.videoTimeline.slider"]
        XCTAssertTrue(slider.waitForExistence(timeout: 12), app.debugDescription)
        let before = try await receipt()
        let frame = revealSiloInlineSlider(in: app).frame
        let start = CGFloat(min(1, max(0, (try sourceSeconds(slider) - 81) / 60)))
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let thumb = origin.withOffset(CGVector(dx: frame.minX + start * frame.width, dy: frame.midY))
        let target = origin.withOffset(CGVector(dx: frame.minX + 0.64 * frame.width, dy: frame.midY))
        var arm = URLRequest(url: address.appending(path: "fixture/storyboards/capture-held-drag"))
        arm.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: arm)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 202)
        thumb.press(forDuration: 0.1, thenDragTo: target, withVelocity: .fast, thenHoldForDuration: 12)
        let released = try sourceSeconds(revealSiloInlineSlider(in: app))
        var progress = try await receipt().progress.dropFirst(before.progress.count)
        func committedLanding() -> Receipt.Progress? {
            progress.first { $0.responsePending && (105..<135).contains($0.position) }
        }
        for _ in 0..<24 where committedLanding() == nil {
            try await Task.sleep(for: .milliseconds(250))
            progress = try await receipt().progress.dropFirst(before.progress.count)
        }
        XCTAssertTrue(progress.contains { (89..<104).contains($0.position) && !$0.paused },
                      "Ordinary viewing should still advance on the source clock during the held drag.")
        let landing = try XCTUnwrap(committedLanding(),
                                    "Release at \(released) s should commit a seek to the new source position.")
        XCTContext.runActivity(named: "Committed slider source \(Int(released)) s; Silo landing \(landing.position) s") { _ in
            XCTAssertEqual(floor(landing.position), released,
                           "The signed server landing must agree with the supplemental slider’s committed source clock.")
        }
        XCTAssertFalse(progress.contains(where: \.paused))

        let capture = address.appending(path: "fixture/storyboards/captures/0")
        let (earlyData, _) = try await URLSession.shared.data(from: capture)
        let (lateData, _) = try await URLSession.shared.data(from: capture.appending(path: "later"))
        let early = try XCTUnwrap(UIImage(data: earlyData)?.cgImage)
        let late = try XCTUnwrap(UIImage(data: lateData)?.cgImage)
        XCTAssertGreaterThan(abs(try videoFrameBrightness(early) - videoFrameBrightness(late)), 8,
                             "The real HLS picture must keep moving while the Disabled scrub is held.")
        for held in [early, late] {
            let colors = try storyboardPreviewColors(held, in: app.frame, window: app.frame)
            XCTAssertLessThan(colors.green, 25)
        }

        let chapters = app.buttons["silo.playback.chapters"]
        if !chapters.isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.6)).tap() }
        tap(chapters)
        tap(app.descendants(matching: .any)["silo.playback.timeline"].firstMatch)
        XCTAssertTrue(app.sliders["silo.playback.storyboard.position"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["silo.playback.storyboard.jump"].isEnabled)
        XCTAssertFalse(app.images["silo.playback.storyboard"].exists)
        let final = try await receipt()
        XCTAssertEqual(final.manifestAttempts, 0)
        XCTAssertEqual(final.spriteAttempts, 0)
        XCTAssertTrue(final.manifests.isEmpty)
        XCTAssertTrue(final.sprites.isEmpty)
    }

    private enum SiloStoryboardPrimaryColor: Int { case green = 1, blue = 2 }

    @MainActor
    private func siloStoryboardBounds(_ frame: CGImage, window: CGRect,
                                      color: SiloStoryboardPrimaryColor = .green, minimumIntensity: UInt8 = 150,
                                      requiresCenteredPicture: Bool = false) throws -> CGRect {
        let width = 160
        let height = max(1, Int(Double(width) * Double(frame.height) / Double(frame.width)))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
            else { return false }
            context.interpolationQuality = .none
            context.draw(frame, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        XCTAssertTrue(drawn)
        func matches(_ x: Int, _ y: Int) -> Bool {
            let offset = (y * width + x) * 4
            return pixels[offset + color.rawValue] > minimumIntensity && pixels[offset] < 80 &&
                pixels[offset + 3 - color.rawValue] < 80
        }
        var rows = 0..<height
        if requiresCenteredPicture {
            // A solid full-screen sprite spans both sides in a continuous run through the
            // center. Detached blue AVKit controls must not contribute to its bounds.
            let sideWidth = width / 4
            func spansPicture(_ y: Int) -> Bool {
                let left = (0..<sideWidth).count { matches($0, y) }
                let right = ((width - sideWidth)..<width).count { matches($0, y) }
                return left >= sideWidth / 2 && right >= sideWidth / 2
            }
            var first = height / 2
            var last = first
            XCTAssertTrue(spansPicture(first), "The expected sprite did not cover the center of the video surface.")
            while first > 0 && spansPicture(first - 1) { first -= 1 }
            while last + 1 < height && spansPicture(last + 1) { last += 1 }
            rows = first..<(last + 1)
        }
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in rows {
            for x in 0..<width where matches(x, y) {
                minX = min(minX, x)
                minY = min(minY, y)
                maxX = max(maxX, x)
                maxY = max(maxY, y)
            }
        }
        XCTAssertGreaterThan(maxX, minX, "The expected sprite was absent from the held-drag capture.")
        XCTAssertGreaterThan(maxY, minY, "The expected sprite was absent from the held-drag capture.")
        let xScale = window.width / CGFloat(width)
        let yScale = window.height / CGFloat(height)
        return CGRect(x: window.minX + CGFloat(minX) * xScale, y: window.minY + CGFloat(minY) * yScale,
                      width: CGFloat(maxX - minX + 1) * xScale, height: CGFloat(maxY - minY + 1) * yScale)
    }

    @MainActor
    private func revealSiloInlineSlider(in app: XCUIApplication) -> XCUIElement {
        let slider = app.sliders["playback.videoTimeline.slider"]
        if !slider.exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.6)).tap()
            XCTAssertTrue(slider.waitForExistence(timeout: 5), "The supplemental slider should reappear after tapping the video.")
        }
        return slider
    }

    @MainActor
    private func siloInlineStoryboardRegion(in app: XCUIApplication) -> CGRect {
        let slider = revealSiloInlineSlider(in: app)
        return CGRect(x: 0, y: slider.frame.minY, width: app.frame.width, height: 150)
    }

    @MainActor
    private func holdSiloInlineStoryboard(in app: XCUIApplication, at address: URL, file: String,
                                          startOfWindow: Double, target: CGFloat) async throws -> (early: CGImage, late: CGImage) {
        struct Capture: Decodable {
            let index: Int
            let fileID: String
        }
        let route = address.appending(path: "fixture/storyboards/captures")
        for offset in [0.0, -0.035, 0.035] {
            let slider = revealSiloInlineSlider(in: app)
            let frame = slider.frame
            let label = try XCTUnwrap(slider.value as? String)
            let parts = label.split(separator: ":").compactMap { Int($0) }
            XCTAssertGreaterThanOrEqual(parts.count, 2, label)
            let position = Double(parts.reduce(0) { $0 * 60 + $1 })
            XCTAssertTrue((startOfWindow...startOfWindow + 60).contains(position), label)
            let start = CGFloat(min(1, max(0, (position - startOfWindow) / 60 + offset)))
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let left = origin.withOffset(CGVector(dx: frame.minX + start * frame.width, dy: frame.midY))
            let right = origin.withOffset(CGVector(dx: frame.minX + target * frame.width, dy: frame.midY))
            left.press(forDuration: 0.1, thenDragTo: right, withVelocity: .fast, thenHoldForDuration: 12)
            for _ in 0..<8 {
                let (data, _) = try await URLSession.shared.data(from: route)
                if let captured = try JSONDecoder().decode([Capture].self, from: data).last(where: { $0.fileID == file }) {
                    let frame = route.appending(path: String(captured.index))
                    let (png, _) = try await URLSession.shared.data(from: frame)
                    let (laterPNG, _) = try await URLSession.shared.data(from: frame.appending(path: "later"))
                    return (try XCTUnwrap(UIImage(data: png)?.cgImage), try XCTUnwrap(UIImage(data: laterPNG)?.cgImage))
                }
                try await Task.sleep(for: .milliseconds(250))
            }
        }
        return try XCTUnwrap(nil as (CGImage, CGImage)?, "The fixture did not capture a frame pair during the held drag for \(file).")
    }

    @MainActor
    private func videoFrameBrightness(_ frame: CGImage, sampleX: Double = 0.36) throws -> Int {
        // Sample inside the picture below the transport and outside the storyboard tile.
        let point = CGPoint(x: Double(frame.width) * sampleX, y: Double(frame.height) * 0.56)
        let crop = try XCTUnwrap(frame.cropping(to: CGRect(x: point.x, y: point.y, width: 1, height: 1)))
        var pixel = [UInt8](repeating: 0, count: 4)
        let drawn = pixel.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                          bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
            else { return false }
            context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        XCTAssertTrue(drawn)
        return Int(pixel[1])
    }

    @MainActor
    private func storyboardPreviewColors(_ frame: CGImage, in region: CGRect, window: CGRect,
                                        minimumIntensity: UInt8 = 150) throws -> (green: Int, blue: Int) {
        let scaleX = Double(frame.width) / window.width
        let scaleY = Double(frame.height) / window.height
        let crop = try XCTUnwrap(frame.cropping(to: CGRect(
            x: region.minX * scaleX, y: region.minY * scaleY, width: region.width * scaleX, height: region.height * scaleY
        ).integral))
        let width = 128
        let height = 64
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
            else { return false }
            context.interpolationQuality = .none
            context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        XCTAssertTrue(drawn)
        var result = (green: 0, blue: 0)
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let red = pixels[index]
            let green = pixels[index + 1]
            let blue = pixels[index + 2]
            if green > minimumIntensity, red < 80, blue < 80 { result.green += 1 }
            if blue > minimumIntensity, red < 80, green < 80 { result.blue += 1 }
        }
        return result
    }

    @MainActor
    func testSiloStoryboardScrubsAndRenewsOnlyTheActiveFileBeforeAnExplicitJump() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_STORYBOARD_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the chapter fixture with --storyboards.")
        }
        continueAfterFailure = false
        struct Receipt: Decodable {
            struct Progress: Decodable { let revision: Int; let position: Double }
            let manifests: [String]
            let sprites: [String]
            let rejectedSprites: Int
            let progress: [Progress]
        }
        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/storyboards"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        let app = openCredentialFixtureTitle(at: address)
        tap(app.buttons["silo.play"])
        let chapters = app.buttons["silo.playback.chapters"]
        let chapterSheet = app.navigationBars["Chapters"]
        let timeline = app.descendants(matching: .any)["silo.playback.timeline"].firstMatch
        func openPreview() {
            for _ in 0..<3 where !chapterSheet.exists {
                XCTAssertTrue(chapters.wait(for: \.isEnabled, toEqual: true, timeout: 8), app.debugDescription)
                chapters.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                if chapterSheet.waitForExistence(timeout: 2) { break }
            }
            XCTAssertTrue(chapterSheet.exists, app.debugDescription)
            tap(timeline)
        }
        let preview = app.images["silo.playback.storyboard"]
        let slider = app.sliders["silo.playback.storyboard.position"]
        let jump = app.buttons["silo.playback.storyboard.jump"]
        let pause = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "Play/Pause", "Pause")).firstMatch
        XCTAssertTrue(chapters.waitForExistence(timeout: 12), app.debugDescription)
        if !pause.isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.6)).tap() }
        XCTAssertTrue(pause.waitForExistence(timeout: 5) && pause.isHittable)
        pause.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()

        openPreview()
        XCTAssertTrue(preview.waitForExistence(timeout: 12), app.debugDescription)
        let initial = try storyboardPixel(preview, in: app)
        XCTAssertGreaterThan(initial.red, 150)
        XCTAssertLessThan(initial.green, 80)
        XCTAssertLessThan(initial.blue, 80)
        XCTAssertTrue(slider.exists)
        slider.adjust(toNormalizedSliderPosition: 0.65)
        var checkedGreen = false
        for _ in 0..<20 {
            if preview.exists {
                let pixel = try storyboardPixel(preview, in: app)
                if pixel.green > 150, pixel.red < 80, pixel.blue < 80 {
                    checkedGreen = true
                    break
                }
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(checkedGreen, "The visible sheet tile should change when the previews are scrubbed.")
        let previewed = try await receipt()
        XCTAssertEqual(previewed.manifests, ["fixture-file", "fixture-file"])
        XCTAssertEqual(previewed.sprites, ["fixture-file/short", "fixture-file/fresh"])
        XCTAssertFalse(previewed.progress.contains { $0.revision == 0 && $0.position > 105 }, "Scrubbing must not seek.")

        tap(jump)
        var played = try await receipt()
        for _ in 0..<20 where !played.progress.contains(where: { $0.revision == 0 && $0.position > 105 }) {
            try await Task.sleep(for: .milliseconds(250))
            played = try await receipt()
        }
        XCTAssertTrue(played.progress.contains { $0.revision == 0 && $0.position > 105 })

        tap(app.buttons["silo.playback.quality"])
        tap(app.buttons["4 Mbps"])
        XCTAssertTrue(chapters.wait(for: \.isEnabled, toEqual: true, timeout: 15))
        openPreview()
        XCTAssertTrue(preview.waitForExistence(timeout: 12), app.debugDescription)
        let alternate = try storyboardPixel(preview, in: app)
        XCTAssertGreaterThan(alternate.blue, 150)
        XCTAssertLessThan(alternate.red, 80)
        XCTAssertLessThan(alternate.green, 80)
        let result = try await receipt()
        XCTAssertEqual(result.manifests, ["fixture-file", "fixture-file", "chapter-alternate"])
        XCTAssertEqual(result.sprites, ["fixture-file/short", "fixture-file/fresh", "chapter-alternate/fresh"])
        XCTAssertEqual(result.rejectedSprites, 0)
    }

    @MainActor
    private func storyboardPixel(_ preview: XCUIElement, in app: XCUIApplication) throws
        -> (red: UInt8, green: UInt8, blue: UInt8) {
        let screen = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
        let frame = preview.frame
        let window = app.frame
        let x = Double(screen.width) * frame.midX / window.width
        let y = Double(screen.height) * frame.midY / window.height
        let sample = try XCTUnwrap(screen.cropping(to: CGRect(x: x.rounded(), y: y.rounded(), width: 2, height: 2)))
        var pixels = [UInt8](repeating: 0, count: 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
            else { return false }
            context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        XCTAssertTrue(drawn)
        return (pixels[0], pixels[1], pixels[2])
    }

    @MainActor
    func testSiloChapterJumpsFollowTheEffectiveFileAndSourceClock() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_CHAPTERS_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the local Silo chapter fixture.")
        }
        continueAfterFailure = false
        struct Receipt: Decodable {
            struct Progress: Decodable { let revision: Int; let position: Double }
            let starts: [String]
            let catalogReads: [String]
            let mediaRevisions: [Int]
            let progress: [Progress]
        }
        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/chapters"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func awaitJump(_ expected: Double, revision: Int) async throws {
            for _ in 0..<20 {
                if try await receipt().progress.contains(where: {
                    $0.revision == revision && abs($0.position - expected) < 0.1
                }) { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTFail("Silo should report the chapter’s exact source position.")
        }

        let before = try await receipt()
        let app = openCredentialFixtureTitle(at: address)
        tap(app.buttons["silo.play"])
        let chapters = app.buttons["silo.playback.chapters"]
        tap(chapters)
        let beforeWindow = app.buttons["silo.playback.chapter.0"]
        XCTAssertTrue(beforeWindow.waitForExistence(timeout: 5))
        XCTAssertTrue(beforeWindow.label.contains("Before the stream window"))
        XCTAssertFalse(beforeWindow.isEnabled)
        let original = app.buttons["silo.playback.chapter.1"]
        XCTAssertTrue(original.label.contains("Original chapter"))
        tap(original)
        try await awaitJump(105, revision: 0)

        tap(app.buttons["silo.playback.quality"])
        tap(app.buttons["4 Mbps"])
        XCTAssertTrue(chapters.wait(for: \.isEnabled, toEqual: true, timeout: 15))
        tap(chapters)
        let replacement = app.buttons["silo.playback.chapter.0"]
        XCTAssertTrue(replacement.waitForExistence(timeout: 8))
        XCTAssertTrue(replacement.label.contains("Alternate chapter"), app.debugDescription)
        XCTAssertFalse(app.buttons["silo.playback.chapter.1"].exists)
        tap(replacement)
        try await awaitJump(126.5, revision: 1)
        let result = try await receipt()
        XCTAssertEqual(Array(result.starts.dropFirst(before.starts.count)), ["fixture-file"])
        XCTAssertEqual(result.catalogReads, ["chapter-alternate"])
        XCTAssertEqual(result.mediaRevisions, [0, 1])
    }

    @MainActor
    func testSiloVideoTimelineUsesTheProfileAndSignedSourceClock() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_VIDEO_TIMELINE_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the Silo fixture with a 180-second video and --timeline-offset 20.")
        }
        continueAfterFailure = false
        let app = signIntoCredentialFixture(at: address)

        func openTimelineSettings() {
            tap(app.descendants(matching: .any)["silo.accountMenu"].firstMatch)
            tap(app.buttons["silo.playback.settings"])
            let settings = app.buttons["settings.playback.videoTimeline"]
            for _ in 0..<5 where !settings.isHittable { app.swipeUp() }
            tap(settings)
        }

        openTimelineSettings()
        let enable = app.switches["settings.videoTimeline.enabled"]
        XCTAssertTrue(enable.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(enable.value as? String, "0")
        XCTAssertTrue(enable.isEnabled, app.debugDescription)
        let switchControl = enable.switches.firstMatch
        if switchControl.exists && switchControl.isHittable {
            switchControl.tap()
        } else {
            enable.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        }
        func enabled() -> XCTNSPredicateExpectation {
            XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: enable)
        }
        if XCTWaiter.wait(for: [enabled()], timeout: 2) != .completed {
            enable.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        }
        XCTAssertEqual(XCTWaiter.wait(for: [enabled()], timeout: 5), .completed, app.debugDescription)
        tap(app.navigationBars["Video Timeline"].buttons.firstMatch)
        tap(app.navigationBars["Playback Settings"].buttons["Done"])

        tap(app.buttons["silo.library.1"])
        tap(app.buttons["silo.title.movie-fixture"])
        tap(app.buttons["silo.play"])
        let slider = app.sliders["playback.videoTimeline.slider"]
        let elapsed = app.staticTexts["playback.videoTimeline.belowLeft"]
        let total = app.staticTexts["playback.videoTimeline.belowRight"]
        let end = app.staticTexts["playback.videoTimeline.aboveRight"]
        let speed = app.buttons["silo.playback.speed"]
        let close = app.buttons["silo.playback.close"]
        let pause = app.buttons["Pause"].firstMatch
        let play = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "Play/Pause", "Play")).firstMatch
        let stockSlider = app.sliders.matching(
            NSPredicate(format: "identifier != %@", "playback.videoTimeline.slider")
        ).firstMatch
        XCTAssertTrue(slider.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(total.label, "3:20")
        let picture = app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.55))
        picture.tap()
        tap(pause)
        XCTAssertTrue(play.waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertTrue(slider.isHittable && stockSlider.isHittable && close.isHittable)
        XCTAssertFalse(slider.frame.intersects(stockSlider.frame))

        let stockElapsed = app.staticTexts["Elapsed Time"]
        func seconds(_ value: String) -> Int? {
            guard let time = value.split(separator: " ").first else { return nil }
            let parts = time.split(separator: ":").compactMap { Int($0) }
            return parts.count == 2 ? parts[0] * 60 + parts[1] : nil
        }

        func sourceAndPlayerTime() -> (source: Int, player: Int)? {
            guard elapsed.exists, stockElapsed.exists,
                  let source = seconds(elapsed.label), let player = seconds(stockElapsed.label),
                  abs(source - player - 20) <= 1 else { return nil }
            return (source, player)
        }

        let initialTime = try XCTUnwrap(sourceAndPlayerTime(), app.debugDescription)
        slider.adjust(toNormalizedSliderPosition: 0.25)
        let sourceSeek = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            sourceAndPlayerTime().map { $0.player > initialTime.player + 20 } ?? false
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [sourceSeek], timeout: 6), .completed, app.debugDescription)
        let afterSourceSeek = try XCTUnwrap(sourceAndPlayerTime(), app.debugDescription)
        let initialEnd = end.label
        tap(speed)
        tap(app.buttons["2×"])
        XCTAssertEqual(speed.value as? String, "2×")
        let rateUpdated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            end.label != initialEnd
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [rateUpdated], timeout: 4), .completed, app.debugDescription)

        stockSlider.adjust(toNormalizedSliderPosition: 0.08)
        let stockSeek = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            sourceAndPlayerTime().map { $0.player < afterSourceSeek.player - 15 } ?? false
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [stockSeek], timeout: 6), .completed, app.debugDescription)
        tap(play)
        let hidden = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !slider.exists && !pause.exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 9), .completed, app.debugDescription)
        picture.tap()
        XCTAssertTrue(slider.waitForExistence(timeout: 4), app.debugDescription)
        tap(pause)
        XCTAssertTrue(close.isHittable)
        let finalSourceTime = try XCTUnwrap(seconds(elapsed.label))
        tap(close)
        XCTAssertTrue(app.buttons["silo.play"].waitForExistence(timeout: 8))

        let deadline = ContinuousClock.now + .seconds(8)
        var receipt: Receipt?
        repeat {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/playback"))
            receipt = try JSONDecoder().decode(Receipt.self, from: data)
            if receipt?.position != nil { break }
            try await Task.sleep(for: .milliseconds(120))
        } while ContinuousClock.now < deadline
        XCTAssertGreaterThan(receipt?.mediaRequests ?? 0, 0)
        XCTAssertEqual(try XCTUnwrap(receipt?.position), Double(finalSourceTime), accuracy: 2)
        XCTAssertNil(receipt?.replanPosition)

        tap(app.navigationBars.buttons["BackButton"].firstMatch)
        tap(app.navigationBars.buttons["BackButton"].firstMatch)
        tap(app.descendants(matching: .any)["silo.accountMenu"].firstMatch)
        tap(app.buttons["Switch Profile"])
        tap(app.buttons["silo.profile.fixture-open"])
        openTimelineSettings()
        XCTAssertTrue(enable.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(enable.value as? String, "0")
    }

    @MainActor
    func testSiloVideoChromeHidesWhilePlayingAndStaysAvailableWhenPaused() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_CHROME_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the local Silo playback fixture with a long video.")
        }
        continueAfterFailure = false
        let app = openCredentialFixtureTitle(at: address)
        let close = app.buttons["silo.playback.close"]
        let speed = app.buttons["silo.playback.speed"]
        let subtitles = app.buttons["silo.playback.subtitles"]
        tap(app.buttons["silo.play"])
        XCTAssertTrue(speed.waitForExistence(timeout: 12))
        XCTAssertTrue(close.isHittable)
        XCTAssertTrue(subtitles.isHittable)
        let closeFrame = close.frame
        let highlightedPixels = try brightPixels(in: closeFrame)
        XCTAssertGreaterThan(highlightedPixels, 0)
        let idle = try await waitsForDarkPlayerControl(in: closeFrame)
        XCTAssertTrue(idle, "Silo’s overlay should hide after playing without interaction.")
        XCTAssertTrue(app.descendants(matching: .any)["silo.playback"].firstMatch.exists)

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.55)).tap()
        let pause = app.buttons["Pause"].firstMatch
        XCTAssertTrue(pause.waitForExistence(timeout: 4))
        XCTAssertGreaterThan(try brightPixels(in: closeFrame), 0, "A blank video tap should restore the Moonfin actions.")
        pause.tap()
        let play = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "Play/Pause", "Play")).firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 4))
        try await Task.sleep(for: .seconds(6))
        XCTAssertGreaterThan(try brightPixels(in: closeFrame), 0, "The Moonfin actions should stay visible while paused.")
        let closePoint = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: closeFrame.midX - app.frame.minX, dy: closeFrame.midY - app.frame.minY))
        closePoint.tap()
        XCTAssertTrue(app.buttons["silo.play"].waitForExistence(timeout: 8))

        struct Receipt: Decodable { let mediaRequests: Int; let position: Double?; let replanPosition: Double? }
        let receiptURL = address.appendingPathComponent("fixture/playback")
        let deadline = ContinuousClock.now + .seconds(8)
        var receipt: Receipt?
        repeat {
            let (data, _) = try await URLSession.shared.data(from: receiptURL)
            receipt = try JSONDecoder().decode(Receipt.self, from: data)
            if receipt?.position != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        XCTAssertGreaterThan(receipt?.mediaRequests ?? 0, 0)
        XCTAssertGreaterThan(receipt?.position ?? 0, 4)
        XCTAssertNil(receipt?.replanPosition)
    }

    @MainActor
    private func brightPixels(in frame: CGRect) throws -> Int {
        let screenshot = XCUIScreen.main.screenshot().image
        let image = try XCTUnwrap(screenshot.cgImage)
        let scale = CGFloat(image.width) / screenshot.size.width
        let region = frame.applying(CGAffineTransform(scaleX: scale, y: scale)).integral
        let control = try XCTUnwrap(image.cropping(to: region))
        let size = 32
        let context = try XCTUnwrap(CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                               bytesPerRow: size, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        context.draw(control, in: CGRect(x: 0, y: 0, width: size, height: size))
        let pixels = try XCTUnwrap(context.data?.assumingMemoryBound(to: UInt8.self))
        return (0..<(size * size)).count { pixels[$0] > 135 }
    }

    @MainActor
    private func waitsForDarkPlayerControl(in frame: CGRect) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        repeat {
            if try brightPixels(in: frame) == 0 { return true }
            try await Task.sleep(for: .milliseconds(350))
        } while ContinuousClock.now < deadline
        return false
    }

    @MainActor
    func testStandaloneSiloVideoUsesTheSharedPlaybackSpeedPicker() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_SPEED_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the local Silo playback fixture.")
        }
        continueAfterFailure = false
        let app = openCredentialFixtureTitle(at: address)
        let play = app.buttons["silo.play"]
        let close = app.buttons["silo.playback.close"]
        let speed = app.buttons["silo.playback.speed"]
        tap(play)
        XCTAssertTrue(speed.waitForExistence(timeout: 12))
        app.typeKey(".", modifierFlags: [])
        XCTAssertEqual(speed.value as? String, "1.25×")
        tap(speed)
        tap(app.buttons["1.5×"])
        XCTAssertEqual(speed.value as? String, "1.5×")
        tap(close)

        struct Receipt: Decodable { let mediaRequests: Int; let replanPosition: Double?; let position: Double? }
        let receiptURL = address.appendingPathComponent("fixture/playback")
        let deadline = ContinuousClock.now + .seconds(8)
        var receipt: Receipt?
        repeat {
            let (data, _) = try await URLSession.shared.data(from: receiptURL)
            receipt = try JSONDecoder().decode(Receipt.self, from: data)
            if receipt?.position != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        XCTAssertGreaterThan(receipt?.mediaRequests ?? 0, 0)
        XCTAssertGreaterThan(receipt?.position ?? 0, 0)
        XCTAssertNil(receipt?.replanPosition)

        tap(play)
        XCTAssertTrue(speed.waitForExistence(timeout: 12))
        XCTAssertEqual(speed.value as? String, "1.5×")
        tap(close)
    }

    private struct SiloSeasonQueueReceipt: Decodable {
        struct Event: Decodable {
            let kind: String
            let session: String
            let file: String?
            let position: Double?
        }
        struct Lookup: Decodable, Equatable {
            let id: String
            let status: Int
        }
        let events: [Event]
        let media: [String: Int]
        let lookups: [Lookup]
        let seasons: [String]
        let unexpected: Int
        let seasonLists: [Int]?
        let pendingStop: Event?
        let pausedSamples: [Event]?

        enum CodingKeys: String, CodingKey {
            case events, media, lookups, seasons, unexpected
            case seasonLists = "season_lists"
            case pendingStop = "pending_stop"
            case pausedSamples = "paused_samples"
        }
    }

    private struct SiloCollectionsReceipt: Decodable {
        struct Page: Codable, Equatable {
            let source: String
            let id: String
            let library: String?
            let cursor: String?
        }

        let lists: [String]
        let pages: [Page]
        let opened: [String]
        let rejections: Int
    }

    private struct VersionReceipt: Decodable {
        let versionReads: Int
    }

    @MainActor
    private func openCredentialFixtureTitle(at address: URL) -> XCUIApplication {
        let app = signIntoCredentialFixture(at: address)
        tap(app.buttons["silo.library.1"])
        tap(app.buttons["silo.title.movie-fixture"])
        return app
    }

    @MainActor
    private func signIntoCredentialFixture(at address: URL, additionalArguments: [String] = [], castFixture: URL? = nil,
                                           username: String = "viewer", profileID: String = "fixture-family", pin: String = "1234") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"] + additionalArguments
        if let castFixture { app.launchEnvironment["MOONFIN_CHROMECAST_FIXTURE_URL"] = castFixture.absoluteString }
        app.launch()
        let connect = app.descendants(matching: .any)["login.silo"].firstMatch
        for _ in 0..<22 {
            if connect.exists && connect.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        tap(connect)
        type(address.absoluteString, into: app.textFields["silo.address"])
        type(username, into: app.textFields["silo.username"])
        type("fixture-password", into: app.secureTextFields["silo.password"])
        tap(app.buttons["silo.signIn"])
        let save = app.sheets["Save Password?"].buttons["Not Now"]
        if save.exists { save.tap() }
        tap(app.buttons["silo.profile.\(profileID)"])
        type(pin, into: app.secureTextFields["silo.pin"])
        tap(app.buttons["silo.unlock"])
        return app
    }

    @MainActor
    private func verifyCredentialPlayback(app: XCUIApplication, address: URL, fileID: String) async throws {
        let fixture = address.appendingPathComponent("fixture/credentials")
        func receipt() async throws -> CredentialRenewalReceipt {
            let (data, _) = try await URLSession.shared.data(from: fixture)
            return try JSONDecoder().decode(CredentialRenewalReceipt.self, from: data)
        }
        tap(app.buttons["silo.play"])
        XCTAssertTrue(app.buttons["silo.playback.close"].waitForExistence(timeout: 10))

        let started = try await waitsForBitmapPixels(burned: true)
        XCTAssertTrue(started)
        let first = try await receipt()
        XCTAssertEqual(first.starts, [fileID])
        XCTAssertEqual(first.mediaRevisions, [0])
        var expiryRequest = URLRequest(url: fixture.appendingPathComponent("expire"))
        expiryRequest.httpMethod = "POST"
        let (_, expiry) = try await URLSession.shared.data(for: expiryRequest)
        XCTAssertEqual((expiry as? HTTPURLResponse)?.statusCode, 204)
        let pause = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "Play/Pause", "Pause")).firstMatch
        if !pause.isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.6)).tap() }
        XCTAssertTrue(pause.waitForExistence(timeout: 6) && pause.isHittable)
        pause.tap()

        var latest = try await receipt()
        for _ in 0..<34 where latest.mediaRevisions != [0, 1] {
            try await Task.sleep(for: .milliseconds(300))
            latest = try await receipt()
        }
        XCTAssertEqual(latest.refreshes, 1, "Silo's authenticated reporting request should renew its credentials.")
        XCTAssertEqual(latest.mediaRevisions, [0, 1], "The signed player must fetch the new authenticated HLS media after renewal.")
        XCTAssertEqual(latest.starts, [fileID])
        XCTAssertEqual(latest.replans.map(\.audio), [1])
        XCTAssertEqual(latest.replans.map(\.subtitle), [7])
        let pausedAt = try XCTUnwrap(latest.progress.first(where: \.paused)?.position)
        let renewedAt = try XCTUnwrap(latest.replans.first?.position)
        XCTAssertEqual(pausedAt, renewedAt, accuracy: 0.75)
        let play = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", "Play", "silo.play")).firstMatch
        if !play.isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)).tap() }
        XCTAssertTrue(play.waitForExistence(timeout: 6) && play.isHittable,
                      "Credential renewal must keep the explicitly paused player paused.")
        let pausedCaption = try await waitsForBitmapPixels(burned: true, minimumYellow: 110)
        XCTAssertTrue(pausedCaption, "The renewed paused video must still show its dimmed PGS caption.")
        let probe = address.appendingPathComponent("fixture/audio/probe/1")
        let frequency = try await measureSiloAudio(probe)
        XCTAssertEqual(frequency, 660, accuracy: 25)

        tap(play)
        var reported = try await receipt()
        for _ in 0..<50 where !reported.progress.contains(where: { !$0.paused && $0.position > renewedAt + 0.5 }) {
            try await Task.sleep(for: .milliseconds(300))
            reported = try await receipt()
        }
        let playing = try XCTUnwrap(reported.progress.first { !$0.paused && $0.position > renewedAt + 0.5 },
                                     "Native Play should advance the renewed source clock.")
        let stillShowing = try await waitsForBitmapPixels(burned: true)
        XCTAssertTrue(stillShowing, "The renewed HLS stream must still show decoded PGS pixels when playing.")
        let close = app.buttons["silo.playback.close"]
        if !close.isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.6)).tap() }
        XCTAssertTrue(close.wait(for: \.isHittable, toEqual: true, timeout: 5))
        close.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        for _ in 0..<30 {
            let ended = try await receipt()
            if let stop = ended.stop {
                XCTAssertGreaterThanOrEqual(stop, playing.position)
                XCTAssertLessThan(stop, playing.position + 15)
                return
            }
            try await Task.sleep(for: .milliseconds(300))
        }
        XCTFail("The renewed playback session should close on its original source clock.")
    }

    private struct CredentialRenewalReceipt: Decodable {
        struct Progress: Decodable {
            let position: Double
            let paused: Bool
        }

        struct Replan: Decodable {
            let position: Double
            let audio: Int
            let subtitle: Int
        }

        let starts: [String]
        let refreshes: Int
        let progress: [Progress]
        let replans: [Replan]
        let mediaRevisions: [Int]
        let stop: Double?
    }

    private struct AudioSwitchReceipt: Decodable {
        struct Replan: Decodable {
            let audio: Int
            let embedded: Bool
            let position: Double
        }

        let openedFiles: [String]
        let replans: [Replan]
        let captions: [Int]
        let versionReads: Int
        let mediaRevisions: [Int]
        let position: Double?
    }

    private struct EmbeddedSubtitleReceipt: Decodable {
        struct Replan: Decodable {
            let index: Int?
            let position: Double
        }

        let openedFiles: [String]
        let replans: [Replan]
        let mediaRevisions: [Int]
        let subtitleRequests: [Int]
        let position: Double?
    }

    private struct RemoteSubtitleReceipt: Decodable {
        let remoteFixture: Bool
        let remoteSearches: Int
        let remoteDownloads: Int
        let remoteListings: Int
        let remoteReplans: Int
        let remoteReplanPosition: Double?
        let mediaRequests: Int
        let replannedMediaRequests: Int
        let startFiles: [String]
        let subtitleRequests: [String]
    }

    private struct SubtitleReceipt: Decodable {
        let subtitleFixture: Bool
        let mediaRequests: Int
        let replannedMediaRequests: Int
        let subtitleRequests: [String]
        let rejectedSubtitleRequests: Int
        let startFiles: [String]
    }

    private struct Receipt: Decodable {
        let mediaRequests: Int
        let replannedMediaRequests: Int
        let qualityCap: Int?
        let replanPosition: Double?
        let position: Double?
    }

    @MainActor
    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        element.tap()
    }

    @MainActor
    private func type(_ value: String, into field: XCUIElement) {
        tap(field)
        field.typeText(value)
    }
}
#elseif os(tvOS)
@MainActor
final class SiloPlaybackUITests: XCTestCase {
    func testAppleTVChaptersFocusCancelAndSeekOnTheEffectiveFileClock() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_TV_CHAPTER_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the local Silo chapter fixture with --apple-tv and seed the simulator profile.")
        }
        continueAfterFailure = false
        struct Receipt: Decodable {
            struct Progress: Decodable { let revision: Int; let position: Double; let paused: Bool }
            let starts: [String]
            let catalogReads: [String]
            let mediaRevisions: [Int]
            let progress: [Progress]
        }
        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: address.appending(path: "fixture/chapters"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        let originalStarts = try await receipt().starts
        let app = XCUIApplication()
        app.launch()
        let remote = XCUIRemote.shared
        openChapterFixtureTitle(in: app)
        let close = app.buttons["silo.playback.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        var playing = try await receipt()
        for _ in 0..<32 where !playing.progress.contains(where: { !$0.paused && (85..<100).contains($0.position) }) {
            try await Task.sleep(for: .milliseconds(250))
            playing = try await receipt()
        }
        XCTAssertEqual(Array(playing.starts.dropFirst(originalStarts.count)), ["fixture-file"])
        XCTAssertEqual(playing.mediaRevisions, [1], "Play the authorized alternate HLS rendition before browsing chapters.")
        XCTAssertTrue(playing.progress.contains { !$0.paused && (85..<100).contains($0.position) })
        remote.press(.playPause)

        let unavailable = app.descendants(matching: .any)["silo.playback.chapter.0"].firstMatch
        let current = app.descendants(matching: .any)["silo.playback.chapter.1"].firstMatch
        let next = app.descendants(matching: .any)["silo.playback.chapter.2"].firstMatch
        openChapters(in: app)
        XCTAssertTrue(current.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(hasRemoteFocus(current, in: app), app.debugDescription)
        XCTAssertTrue(current.label.contains("Alternate opening"), current.debugDescription)
        XCTAssertTrue(unavailable.exists)
        XCTAssertFalse(unavailable.isEnabled)
        XCTAssertFalse(app.staticTexts["Original chapter"].exists)
        remote.press(.menu)
        XCTAssertTrue(current.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(close.exists, "Back must close the chapter list while retaining the player.")
        let cancelled = try await receipt()
        XCTAssertFalse(cancelled.progress.contains { $0.position >= 120 }, "Back must leave the source position unchanged.")

        openChapters(in: app)
        XCTAssertTrue(current.waitForExistence(timeout: 8))
        XCTAssertTrue(hasRemoteFocus(current, in: app))
        select(next, in: app, along: .down, limit: 2)
        XCTAssertTrue(current.waitForNonExistence(timeout: 8))
        var jumped = try await receipt()
        for _ in 0..<32 where !jumped.progress.contains(where: { abs($0.position - 126.5) < 0.1 }) {
            try await Task.sleep(for: .milliseconds(250))
            jumped = try await receipt()
        }
        XCTAssertEqual(jumped.catalogReads, ["chapter-alternate"])
        XCTAssertEqual(jumped.starts, playing.starts)
        XCTAssertEqual(jumped.mediaRevisions, [1])
        let landing = try XCTUnwrap(jumped.progress.first { abs($0.position - 126.5) < 0.1 })
        XCTAssertEqual(landing.revision, 1)
        XCTAssertTrue(landing.paused, "Choosing a chapter must preserve the viewer’s pause.")
    }

    func testAppleTVChapterReanchorsAnAuthorizedHLSWindowAndKeepsItAfterRejection() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_TV_REANCHOR_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the local Silo chapter fixture with --tv-local-reanchor and seed the simulator profile.")
        }
        continueAfterFailure = false
        struct Receipt: Decodable {
            struct Progress: Decodable { let revision: Int; let position: Double; let paused: Bool }
            let starts: [String]
            let mediaRevisions: [Int]
            let reanchors: [Double]
            let subtitleRevisions: [Int]
            let progress: [Progress]
        }
        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: address.appending(path: "fixture/local-reanchor"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func waitForProgress(_ matches: (Receipt.Progress) -> Bool) async throws -> Receipt {
            for _ in 0..<60 {
                let result = try await receipt()
                if result.progress.contains(where: matches) { return result }
                try await Task.sleep(for: .milliseconds(250))
            }
            let result = try await receipt()
            XCTAssertTrue(result.progress.contains(where: matches), "The active HLS rendition must report the expected source clock and play intent.")
            return result
        }

        let previousStarts = try await receipt().starts.count
        let app = XCUIApplication()
        app.launch()
        openChapterFixtureTitle(in: app)
        let remote = XCUIRemote.shared
        let caption = app.staticTexts["Selected source caption"]
        XCTAssertTrue(caption.waitForExistence(timeout: 12), app.debugDescription)
        let playing = try await waitForProgress { $0.revision == 0 && (81..<100).contains($0.position) && !$0.paused }
        XCTAssertEqual(Array(playing.starts.dropFirst(previousStarts)), ["fixture-file"])
        XCTAssertEqual(playing.mediaRevisions, [0])
        var paused = try await receipt()
        for _ in 0..<3 where paused.progress.last?.paused != true {
            remote.press(.playPause)
            for _ in 0..<6 where paused.progress.last?.paused != true {
                try await Task.sleep(for: .milliseconds(250))
                paused = try await receipt()
            }
        }
        XCTAssertTrue(paused.progress.last?.paused == true, app.debugDescription)
        XCTAssertLessThan(try XCTUnwrap(paused.progress.last?.position), 105)

        let earlier = app.descendants(matching: .any)["silo.playback.chapter.0"].firstMatch
        let sameWindow = app.descendants(matching: .any)["silo.playback.chapter.1"].firstMatch
        let rejected = app.descendants(matching: .any)["silo.playback.chapter.2"].firstMatch
        openChapters(in: app)
        XCTAssertTrue(earlier.waitForExistence(timeout: 8))
        XCTAssertTrue(earlier.isEnabled, "The capable Silo plan can reach this chapter outside the current HLS window.")
        XCTAssertTrue(hasRemoteFocus(earlier, in: app))
        remote.press(.menu)
        XCTAssertTrue(earlier.waitForNonExistence(timeout: 8))
        let cancelled = try await receipt()
        XCTAssertTrue(cancelled.reanchors.isEmpty)
        XCTAssertEqual(cancelled.mediaRevisions, [0])
        XCTAssertTrue(caption.exists)

        openChapters(in: app)
        XCTAssertTrue(earlier.waitForExistence(timeout: 8) && hasRemoteFocus(earlier, in: app))
        remote.press(.select)
        let anchored = try await waitForProgress { $0.revision == 1 && abs($0.position - 70) < 0.2 && $0.paused }
        XCTAssertTrue(caption.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(anchored.mediaRevisions, [0, 1])
        XCTAssertEqual(anchored.reanchors, [70])
        XCTAssertEqual(Set(anchored.subtitleRevisions), Set([0, 1]))

        openChapters(in: app)
        select(rejected, in: app, along: .down, limit: 3)
        let error = app.alerts["Couldn’t Seek"].firstMatch
        XCTAssertTrue(error.waitForExistence(timeout: 10), app.debugDescription)
        let dismissAlert = error.buttons.matching(identifier: "OK")
        if !dismissAlert.allElementsBoundByIndex.contains(where: \.hasFocus) { remote.press(.down) }
        XCTAssertTrue(dismissAlert.allElementsBoundByIndex.contains(where: \.hasFocus), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(error.waitForNonExistence(timeout: 8))
        XCTAssertTrue(caption.waitForExistence(timeout: 8), app.debugDescription)

        openChapters(in: app)
        select(sameWindow, in: app, along: .down, limit: 2)
        let recovered = try await waitForProgress { $0.revision == 1 && abs($0.position - 105) < 0.2 && $0.paused }
        XCTAssertEqual(recovered.starts, playing.starts)
        XCTAssertEqual(recovered.mediaRevisions, [0, 1])
        XCTAssertEqual(recovered.reanchors, [70, 155])
    }

    private func openChapterFixtureTitle(in app: XCUIApplication) {
        select(app.cells["Movies"].firstMatch, in: app, along: .down)
        select(app.descendants(matching: .any)["silo.title.movie-fixture"].firstMatch, in: app, along: .down)
        select(app.buttons["silo.play"], in: app, along: .down)
    }

    private func hasRemoteFocus(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        if element.hasFocus { return true }
        let identifier = element.identifier
        guard !identifier.isEmpty else { return false }
        return app.cells.containing(.button, identifier: identifier).allElementsBoundByIndex.contains(where: \.hasFocus)
    }

    private func select(_ element: XCUIElement, in app: XCUIApplication, along direction: XCUIRemote.Button, limit: Int = 8) {
        XCTAssertTrue(element.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<limit where !hasRemoteFocus(element, in: app) { XCUIRemote.shared.press(direction) }
        XCTAssertTrue(hasRemoteFocus(element, in: app), app.debugDescription)
        XCUIRemote.shared.press(.select)
    }

    private func openChapters(in app: XCUIApplication) {
        focusChapterAction(in: app)
        XCUIRemote.shared.press(.select)
    }

    private func focusChapterAction(in app: XCUIApplication) {
        let chapterAction = app.cells["Chapters"].firstMatch
        let speed = app.cells["Playback Speed"].firstMatch
        let close = app.buttons["silo.playback.close"]
        let quality = app.buttons["silo.playback.quality"]
        for _ in 0..<8 {
            if chapterAction.exists, chapterAction.hasFocus { return }
            let direction: XCUIRemote.Button
            if speed.exists, speed.hasFocus {
                direction = .left
            } else if (close.exists && close.hasFocus) || (quality.exists && quality.hasFocus) {
                direction = .down
            } else {
                direction = .up
            }
            XCUIRemote.shared.press(direction)
        }
        XCTAssertTrue(chapterAction.exists && chapterAction.hasFocus, app.debugDescription)
    }
}
#endif
