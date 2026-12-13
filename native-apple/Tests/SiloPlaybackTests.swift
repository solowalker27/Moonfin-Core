import AVFoundation
import Foundation
import XCTest
@testable import MoonfinNative

final class SiloPlaybackTests: XCTestCase {
    func testIdentifyAnEpisodeAppliesOnlyToItsCanonicalSeriesAndKeepsTheEpisodeOpen() async throws {
        actor ApplyCount {
            private(set) var count = 0
            func record() { count += 1 }
        }
        let writes = ApplyCount()
        let episode = Data(#"{"content_id":"episode-1","type":"episode","title":"The Episode","series_id":"original-series"}"#.utf8)
        let client = makeClient { request in
            switch request.url?.path {
            case "/moon/api/v2/auth/login":
                return Self.authentication
            case "/moon/api/v2/profiles/family/verify-pin":
                XCTAssertEqual(try Self.body(request)["pin"] as? String, "1234")
                return (Data(#"{"valid":true,"profile_token":"series-proof"}"#.utf8), 200)
            case "/moon/api/v2/account/me":
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test+token")
                return (Data(#"{"id":"9","role":"admin","password_change_required":false}"#.utf8), 200)
            case "/moon/api/v2/profiles":
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Token"), "series-proof")
                return (Data(#"{"items":[{"id":"family","name":"Family","has_pin":true,"is_primary":true}]}"#.utf8), 200)
            case "/moon/api/v2/catalog/items/episode-1":
                return (episode, 200)
            case "/moon/api/v2/catalog/items/original-series":
                return (Data(#"{"content_id":"original-series","type":"series","title":"The Series","year":2024}"#.utf8), 200)
            case "/moon/api/v2/admin/items/original-series/match/search":
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Token"), "series-proof")
                let query = try Self.body(request)
                XCTAssertEqual(Set(query.keys), ["title", "year", "imdb_id"])
                XCTAssertEqual(query["title"] as? String, "The Series")
                XCTAssertEqual(query["year"] as? Int, 2024)
                XCTAssertEqual(query["imdb_id"] as? String, "tt42")
                return (Data(#"{"candidates":[{"title":"Matched Series","year":2024,"content_type":"series","provider_ids":{"tvdb":"102","imdb":"tt42"},"sources":["tvdb"]}],"truncated":false}"#.utf8), 200)
            case "/moon/api/v2/admin/items/original-series/match/apply":
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Token"), "series-proof")
                let body = try Self.body(request)
                XCTAssertEqual(Set(body.keys), ["provider_ids"])
                XCTAssertEqual(body["provider_ids"] as? [String: String], ["tvdb": "102", "imdb": "tt42"])
                await writes.record()
                return (Data(#"{"content_id":"new-series","updated":true}"#.utf8), 200)
            case "/moon/api/v2/catalog/items/new-series":
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Token"), "series-proof")
                return (Data(#"{"content_id":"new-series","type":"series","title":"New Canonical Series"}"#.utf8), 200)
            default:
                return try Self.unexpected(request)
            }
        }
        _ = try await client.signIn(username: "alice", password: "secret")
        let family = SiloProfile(id: "family", name: "Family", hasPIN: true, isPrimary: true, isChild: false)
        try await client.selectProfile(family, pin: "1234")
        let current = await client.activeProfile
        let profile = try XCTUnwrap(current)
        let title = try JSONDecoder().decode(SiloTitle.self, from: episode)
        let identify = SiloIdentifyMatchClient(server: client, openedTitle: title, profile: profile)
        let target = try await identify.target(isCurrent: { true })
        XCTAssertEqual(target.id, "original-series")
        let query = SiloIdentifyQuery(title: "  The Series  ", year: "2024", imdbID: " tt42 ")
        let candidates = try await identify.search(query, target: target, isCurrent: { true })
        let selected = try XCTUnwrap(candidates.candidates.first)
        let result = try await identify.apply(selected, from: query, target: target, isCurrent: { true })
        guard case .updatedSeries = result else { return XCTFail("An episode route must keep its own identity.") }
        let applied = await writes.count
        XCTAssertEqual(applied, 1)
    }

    func testRoomPlaybackReleasesAnIssuedLeaseUnderItsOriginalProfileWhenRetired() async throws {
        actor Lease {
            var dispatched = false
            var proceed: CheckedContinuation<Void, Never>?
            var retiredProfiles: [String] = []

            func awaitReleaseOfResponse() async {
                dispatched = true
                await withCheckedContinuation { proceed = $0 }
            }

            func finishResponse() {
                proceed?.resume()
                proceed = nil
            }

            func recordStop(_ profile: String) { retiredProfiles.append(profile) }
        }
        let lease = Lease()
        let client = makeClient { request in
            switch request.url?.path {
            case "/moon/api/v2/auth/login":
                return Self.authentication
            case "/moon/api/v2/playback/capabilities":
                return Self.json("""
                {"allowed":true,"protocol_versions":[3],"installation_id":"install-1",
                 "features":["fixed_media_file_v1","watch_party_coordinator_v1"]}
                """)
            case "/moon/api/v2/playback/start":
                let body = try Self.body(request)
                XCTAssertEqual(body["profile_id"] as? String, "family")
                XCTAssertEqual(body["allow_alternate_versions"] as? Bool, false)
                await lease.awaitReleaseOfResponse()
                return Self.plan(url: "/api/v2/playback/transcode/session-1/master.m3u8", effectiveFile: "4598")
            case "/moon/api/v2/playback/session-1":
                XCTAssertEqual(request.httpMethod, "DELETE")
                await lease.recordStop(request.value(forHTTPHeaderField: "X-Profile-Id") ?? "")
                return (Data(), 204)
            default:
                return try Self.unexpected(request)
            }
        }
        try await open(client)
        let expected = await client.activeProfile
        let profile = try XCTUnwrap(expected)
        let item = try item()
        let opened = Task {
            try await client.startPlayback(item, startSeconds: 600, selectedFileID: "4598", forProfile: profile,
                                           watchTogether: true)
        }
        for _ in 0..<45 {
            if await lease.dispatched { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard await lease.dispatched else { return XCTFail("The scoped playback request was never issued.") }
        try await client.selectProfile(SiloProfile(id: "other", name: "Other", hasPIN: false, isPrimary: false, isChild: false))
        opened.cancel()
        await lease.finishResponse()
        do {
            _ = try await opened.value
            XCTFail("A retired candidate must never be exposed for attachment.")
        } catch is CancellationError {}
        let retired = await lease.retiredProfiles
        XCTAssertEqual(retired, ["family"])
    }

    @MainActor
    func testStockSiloHostAndGuestAdvanceAndPauseOnTheSameSourceClock() async throws {
        try await verifyStockSiloHostAndGuest(promotesSuggestion: false)
    }

    @MainActor
    func testStockSiloHostStagesSuggestionAndBothParticipantsReplayItsEdition() async throws {
        try await verifyStockSiloHostAndGuest(promotesSuggestion: true)
    }

    @MainActor
    private func verifyStockSiloHostAndGuest(promotesSuggestion: Bool) async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_ROOM_PAIR_FIXTURE_URL"],
              let address = URL(string: input), address.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the local two-participant Silo HLS fixture.")
        }
        struct Receipt: Decodable {
            struct Session: Decodable, Equatable {
                let session: String
                let fileID: String
                let profileID: String
            }
            struct Report: Decodable {
                let session: String
                let clock: Double
                let command: String
                enum CodingKeys: String, CodingKey {
                    case session = "session_id", clock = "position_seconds", command = "command_id"
                }
            }
            struct Request: Decodable, Equatable {
                let role: String
                let action: String
                let position: Double
                let paused: Bool
                enum CodingKeys: String, CodingKey {
                    case role, action, position = "position_seconds", paused = "is_paused"
                }
            }
            let roomStarts: [String]
            let opened: [String: Session]
            let attached: [String: String]
            let readiness: [String: Report]
            let progress: [String: Report]
            let paused: [String: Report]
            let released: [String: String]
            let media: [String: [String]]
            let rejected: [String]
            let foreign: [String]
            let requests: [Request]
            let acknowledged: [String: [String]]
            let roomStops: [String]
            let openedEpochs: [String: Int]
            let releaseAttempts: [String: String]
            let staleCommands: [String]
            let staleReports: [String]
            let policyRequests: [[String]]
            let modeWrites: [String]
        }

        func receipt() async throws -> Receipt {
            let route = address.appendingPathComponent("fixture/watch-together-pair")
            let (data, _) = try await URLSession.shared.data(from: route)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        if promotesSuggestion {
            let setup = address.appendingPathComponent("fixture/watch-together-enable-vote-suggestion")
            let (_, reply) = try await URLSession.shared.data(from: setup)
            XCTAssertEqual((reply as? HTTPURLResponse)?.statusCode, 204)
        }
        let host = try await connectSiloRoomParticipant(at: address, role: "host", profileID: "fixture-family", pin: "1234")
        let guest = try await connectSiloRoomParticipant(at: address, role: "guest", profileID: "fixture-viewer", pin: "2468")
        defer { guest.retire(); host.retire() }

        host.create(mode: promotesSuggestion ? .vote : .hostPick)
        try await waitForSiloRoom("The host never connected to the room.") { host.connection == .connected }
        guest.join(try XCTUnwrap(host.room?.code))
        try await waitForSiloRoom("The guest never connected to the same room.") {
            guest.connection == .connected && (host.room?.members?.count ?? 0) == 2
        }
        XCTAssertEqual(host.room?.id, guest.room?.id)
        XCTAssertFalse(guest.mayStartPlayback)
        XCTAssertNil(guest.stagingContext)
        XCTAssertNil(guest.playback)

        let canonical = try await host.client.silo.detail(id: "movie-fixture", forProfile: host.client.profile)
        if promotesSuggestion {
            try await waitForSiloRoom("Both members must see the same authoritative proposal.") {
                host.suggestions?.first != nil && guest.suggestions?.first != nil
            }
            let suggestion = try XCTUnwrap(host.suggestions?.first)
            let choice = try XCTUnwrap(host.pickContext(for: suggestion))
            XCTAssertEqual(guest.suggestions?.first?.id, suggestion.id)
            XCTAssertEqual(guest.suggestions?.first?.votedByMe, true)
            XCTAssertNil(guest.pickContext(for: suggestion))
            try await host.pickSuggestion(choice, title: canonical, fileID: "301")
        } else {
            let stage = try XCTUnwrap(host.stagingContext)
            try await host.stage(title: canonical, fileID: "301", context: stage, isCurrent: { true })
        }
        try await waitForSiloRoom("The guest never received the staged source.") { guest.room?.selection?.fileID == "301" }
        guest.startPlayback()
        let beforeStart = try await receipt()
        XCTAssertTrue(beforeStart.roomStarts.isEmpty)
        XCTAssertTrue(beforeStart.opened.isEmpty)
        XCTAssertEqual(beforeStart.modeWrites, promotesSuggestion ? ["host_pick"] : [])
        XCTAssertTrue(host.mayStartPlayback)

        host.startPlayback()
        try await waitForSiloRoom("Both participants must open a native fixed-file player.") {
            host.playback != nil && guest.playback != nil
        }
        let hostPlayback = try XCTUnwrap(host.playback)
        let guestPlayback = try XCTUnwrap(guest.playback)
        hostPlayback.player.isMuted = true
        guestPlayback.player.isMuted = true
        XCTAssertEqual(hostPlayback.epoch, guestPlayback.epoch)
        try await waitForSiloRoom("Both real HLS source clocks must advance after the shared play command.") {
            hostPlayback.player.timeControlStatus == .playing && guestPlayback.player.timeControlStatus == .playing
                && hostPlayback.player.currentTime().seconds + 40 > 45.6
                && guestPlayback.player.currentTime().seconds + 38 > 45.6
        }
        let hostClock = hostPlayback.player.currentTime().seconds + 40
        let guestClock = guestPlayback.player.currentTime().seconds + 38
        XCTAssertEqual(hostClock, guestClock, accuracy: 0.8)

        var playing = try await receipt()
        for _ in 0..<30 where playing.progress.count != 2 {
            try await Task.sleep(for: .milliseconds(150))
            playing = try await receipt()
        }
        let roles: Set<String> = ["host", "guest"]
        XCTAssertEqual(playing.roomStarts, ["host"])
        XCTAssertEqual(playing.opened, [
            "host": .init(session: "host-playback", fileID: "301", profileID: "fixture-family"),
            "guest": .init(session: "guest-playback", fileID: "301", profileID: "fixture-viewer"),
        ])
        XCTAssertEqual(playing.attached, ["host": "host-playback", "guest": "guest-playback"])
        XCTAssertEqual(Set(playing.foreign), roles)
        XCTAssertEqual(Set(playing.media.keys), roles)
        XCTAssertTrue(playing.media.values.allSatisfy { !$0.isEmpty })
        XCTAssertEqual(Set(playing.readiness.keys), roles)
        XCTAssertEqual(Set(playing.progress.keys), roles)
        for role in roles {
            let ready = try XCTUnwrap(playing.readiness[role])
            XCTAssertEqual(ready.session, role + "-playback")
            XCTAssertEqual(ready.command, "shared-initial-seek")
            XCTAssertEqual(ready.clock, 45, accuracy: 0.4)
            XCTAssertEqual(playing.progress[role]?.command, "shared-play")
        }

        func fixtureStep(_ endpoint: String) async throws {
            let url = address.appendingPathComponent("fixture/watch-together-" + endpoint)
            let (_, answer) = try await URLSession.shared.data(from: url)
            XCTAssertEqual((answer as? HTTPURLResponse)?.statusCode, 204)
        }

        func waitForReceipt(_ description: String, until done: (Receipt) -> Bool) async throws -> Receipt {
            for _ in 0..<45 {
                let current = try await receipt()
                if done(current) { return current }
                try await Task.sleep(for: .milliseconds(150))
            }
            throw NSError(domain: "SiloRoomPair", code: 2, userInfo: [NSLocalizedDescriptionKey: description])
        }

        func bothPaused(at source: Double) -> Bool {
            hostPlayback.player.timeControlStatus == .paused && guestPlayback.player.timeControlStatus == .paused
                && abs(hostPlayback.player.currentTime().seconds + 40 - source) < 0.4
                && abs(guestPlayback.player.currentTime().seconds + 38 - source) < 0.4
        }

        XCTAssertFalse(guestPlayback.allowsTransport(.pause))
        guestPlayback.requestTransport(.pause)
        hostPlayback.requestTransport(.seek, to: 2)
        hostPlayback.requestTransport(.pause)
        hostPlayback.requestTransport(.pause)
        let pauseRequested = try await waitForReceipt("The authorized host must send one pause request.") { $0.requests.count == 1 }
        XCTAssertEqual(pauseRequested.requests.map(\.role), ["host"])
        XCTAssertEqual(pauseRequested.requests.map(\.action), ["pause"])
        XCTAssertEqual(hostPlayback.player.timeControlStatus, .playing, "A request must wait for the server's command.")
        XCTAssertEqual(guestPlayback.player.timeControlStatus, .playing)
        try await fixtureStep("transport")
        try await waitForSiloRoom("Both players must apply the authoritative pause at source 47.") { bothPaused(at: 47) }
        let paused = try await waitForReceipt("Both viewers must acknowledge the pause.") { $0.paused.count == 2 }
        XCTAssertTrue(paused.paused.values.allSatisfy { $0.command == "host-pause" })

        hostPlayback.requestTransport(.seek, to: 51)
        let seek = try await waitForReceipt("The host must send a seek on the source clock.") { $0.requests.count == 2 }
        XCTAssertEqual(seek.requests.last, .init(role: "host", action: "seek", position: 51, paused: true))
        XCTAssertTrue(bothPaused(at: 47), "Seeking must also wait for the room command.")
        try await fixtureStep("transport")
        try await waitForSiloRoom("Both players must seek to 51 and stay paused.") { bothPaused(at: 51) }
        _ = try await waitForReceipt("Both viewers must acknowledge the seek.") { $0.acknowledged["host-seek"]?.count == 2 }

        hostPlayback.requestTransport(.play)
        let resume = try await waitForReceipt("Resume must use the last authoritative paused anchor.") { $0.requests.count == 3 }
        XCTAssertEqual(resume.requests.last, .init(role: "host", action: "play", position: 51, paused: true))
        XCTAssertTrue(bothPaused(at: 51))
        try await fixtureStep("transport")
        _ = try await waitForReceipt("Both players must advance from the same resumed anchor.") { $0.acknowledged["host-play"]?.count == 2 }

        XCTAssertTrue(host.maySetGuestPolicy)
        XCTAssertFalse(guest.maySetGuestPolicy)
        XCTAssertEqual(host.guestsMayPlayPause, false)
        guest.setGuestsMayPlayPause(true)
        let beforePolicy = try await receipt()
        XCTAssertTrue(beforePolicy.policyRequests.isEmpty)
        let priorGeneration = try XCTUnwrap(host.room?.generation)
        host.setGuestsMayPlayPause(true)
        host.setGuestsMayPlayPause(true)
        XCTAssertEqual(host.guestsMayPlayPause, false, "The host toggle waits for Silo's authoritative update.")
        try await waitForSiloRoom("The older matching response must not replace the newer host-only snapshot.") {
            !host.busy && (host.room?.generation ?? 0) == priorGeneration + 2
        }
        let contested = try await receipt()
        XCTAssertEqual(contested.policyRequests, [["host", "guest_play_pause"]])
        XCTAssertEqual(host.guestsMayPlayPause, false)
        XCTAssertEqual(guest.guestsMayPlayPause, false)
        XCTAssertFalse(guestPlayback.allowsTransport(.pause))

        host.setGuestsMayPlayPause(true)
        try await waitForSiloRoom("Silo must grant the guest play and pause on the same playback epoch.") {
            !host.busy && host.guestsMayPlayPause == true && guest.guestsMayPlayPause == true
                && guestPlayback.allowsTransport(.pause)
        }
        XCTAssertEqual(host.playback?.id, hostPlayback.id)
        XCTAssertEqual(guest.playback?.id, guestPlayback.id)
        XCTAssertFalse(guestPlayback.allowsTransport(.seek))
        guestPlayback.requestTransport(.seek, to: 54)
        guestPlayback.requestTransport(.pause)
        let guestRequest = try await waitForReceipt("A permitted guest must be able to pause but never seek.") { $0.requests.count == 4 }
        XCTAssertEqual(guestRequest.requests.last?.role, "guest")
        XCTAssertEqual(guestRequest.requests.last?.action, "pause")
        XCTAssertEqual(guestPlayback.player.timeControlStatus, .playing)
        XCTAssertEqual(hostPlayback.player.timeControlStatus, .playing)
        try await fixtureStep("transport")
        try await waitForSiloRoom("Both players must apply the command from the guest’s permitted pause.") { bothPaused(at: 53) }
        _ = try await waitForReceipt("Both viewers must acknowledge the guest pause.") { $0.acknowledged["guest-pause"]?.count == 2 }
        host.setGuestsMayPlayPause(false)
        try await waitForSiloRoom("Silo must revoke guest playback control without replacing the session.") {
            !host.busy && host.guestsMayPlayPause == false && guest.guestsMayPlayPause == false
        }
        XCTAssertFalse(guestPlayback.allowsTransport(.play))
        guestPlayback.requestTransport(.play)
        let revoked = try await receipt()
        XCTAssertEqual(revoked.policyRequests, [["host", "guest_play_pause"], ["host", "guest_play_pause"], ["host", "host_only"]])
        XCTAssertEqual(revoked.requests.count, 4)
        XCTAssertEqual(revoked.openedEpochs, ["host-playback": 12, "guest-playback": 12])

        let roomID = try XCTUnwrap(host.room?.id)
        let selection = try XCTUnwrap(host.room?.selection)
        XCTAssertEqual(hostPlayback.epoch.revision, 12)
        XCTAssertFalse(guest.mayStopPlayback, "Guest pause permission does not confer room Stop authority.")
        guest.stopRoomPlayback()
        let beforeStop = try await receipt()
        XCTAssertTrue(beforeStop.roomStops.isEmpty)
        XCTAssertTrue(host.mayStopPlayback)
        try await fixtureStep("hold-releases")
        host.stopRoomPlayback()
        host.stopRoomPlayback()
        try await waitForSiloRoom("Both viewers must return to the same lobby when Silo confirms Stop.") {
            host.room?.phase == .lobby && guest.room?.phase == .lobby && host.playback == nil && guest.playback == nil
        }
        for participant in [host, guest] {
            XCTAssertEqual(participant.room?.id, roomID)
            XCTAssertEqual(participant.room?.selection, selection)
            XCTAssertEqual(participant.room?.selectionRevision, 13)
            XCTAssertNil(participant.room?.attachedSessionID)
            XCTAssertFalse(participant.room?.members?.contains(where: \.isPlaybackReady) ?? true)
        }
        let stopping = try await waitForReceipt("Both viewers must try to release their original leases.") {
            $0.releaseAttempts.count == 2
        }
        XCTAssertEqual(stopping.roomStops, ["host"])
        XCTAssertEqual(stopping.releaseAttempts, ["host-playback": "host", "guest-playback": "guest"])
        XCTAssertTrue(stopping.released.isEmpty)
        XCTAssertFalse(host.mayStartPlayback)
        host.startPlayback()
        let blockedStart = try await receipt()
        XCTAssertEqual(blockedStart.roomStarts, ["host"])

        try await fixtureStep("release-host")
        try await waitForSiloRoom("The host can replay after its own lease is released.") { host.mayStartPlayback }
        host.startPlayback()
        host.startPlayback()
        let firstReplay = try await waitForReceipt("The guest must wait for its own old lease despite the host’s restart.") {
            $0.openedEpochs["host-playback-replay"] == 14
        }
        XCTAssertEqual(firstReplay.roomStarts, ["host", "host"])
        XCTAssertEqual(firstReplay.released, ["host-playback": "host"])
        XCTAssertNil(firstReplay.openedEpochs["guest-playback-replay"])
        XCTAssertNil(guest.playback)
        try await fixtureStep("release-guest")
        try await waitForSiloRoom("Both viewers must attach a fresh native player for revision 14.") {
            host.playback?.epoch.revision == 14 && guest.playback?.epoch.revision == 14
        }
        let replayingHost = try XCTUnwrap(host.playback)
        let replayingGuest = try XCTUnwrap(guest.playback)
        XCTAssertEqual(replayingHost.epoch, replayingGuest.epoch)
        XCTAssertEqual(replayingHost.epoch.roomID, roomID)
        XCTAssertEqual(replayingHost.epoch.fileID, selection.fileID)
        XCTAssertNotEqual(replayingHost.id, hostPlayback.id)
        XCTAssertNotEqual(replayingGuest.id, guestPlayback.id)
        replayingHost.player.isMuted = true
        replayingGuest.player.isMuted = true
        try await waitForSiloRoom("The replay must really advance both HLS players.") {
            replayingHost.player.timeControlStatus == .playing && replayingGuest.player.timeControlStatus == .playing
                && replayingHost.player.currentTime().seconds + 40 > 45.6
                && replayingGuest.player.currentTime().seconds + 38 > 45.6
        }
        let replay = try await waitForReceipt("The current epoch must report both fresh leases.") { $0.progress.count == 2 }
        XCTAssertEqual(replay.openedEpochs, ["host-playback": 12, "guest-playback": 12,
                                            "host-playback-replay": 14, "guest-playback-replay": 14])
        XCTAssertEqual(replay.attached, ["host": "host-playback-replay", "guest": "guest-playback-replay"])
        XCTAssertEqual(replay.opened, [
            "host": .init(session: "host-playback-replay", fileID: "301", profileID: "fixture-family"),
            "guest": .init(session: "guest-playback-replay", fileID: "301", profileID: "fixture-viewer"),
        ])
        XCTAssertTrue(replay.media.values.allSatisfy { !$0.isEmpty })
        let hostBeforeStale = replayingHost.player.currentTime().seconds
        let guestBeforeStale = replayingGuest.player.currentTime().seconds
        try await fixtureStep("stale-command")
        try await Task.sleep(for: .milliseconds(850))
        XCTAssertEqual(replayingHost.player.timeControlStatus, .playing)
        XCTAssertEqual(replayingGuest.player.timeControlStatus, .playing)
        XCTAssertGreaterThan(replayingHost.player.currentTime().seconds, hostBeforeStale + 0.4)
        XCTAssertGreaterThan(replayingGuest.player.currentTime().seconds, guestBeforeStale + 0.4)

        guest.leave()
        host.dismissPlayback(replayingHost.id)
        let final = try await waitForReceipt("Each profile must release both of its exact leases once.") { $0.released.count == 4 }
        XCTAssertEqual(final.released, ["host-playback": "host", "guest-playback": "guest",
                                        "host-playback-replay": "host", "guest-playback-replay": "guest"])
        XCTAssertEqual(final.releaseAttempts, final.released)
        XCTAssertEqual(Set(final.staleCommands), roles)
        XCTAssertTrue(final.staleReports.isEmpty)
        XCTAssertTrue(final.rejected.isEmpty)
        host.end()
        try await waitForSiloRoom("The host can still end the room.") { host.room == nil }
    }

    @MainActor
    func testStockSiloHostsResumeExactFreshMemberPositionBeforeEitherViewerAdvances() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_ROOM_RESUME_PAIR_FIXTURE_URL"],
              let address = URL(string: input), address.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated two-member Silo resume fixture.")
        }

        struct Receipt: Decodable {
            struct Request: Decodable, Equatable {
                let role: String
                let action: String
                let session: String
                let revision: Int
                let position: Double
                let paused: Bool
                let hostReady: Bool
            }
            struct Report: Decodable {
                let command: String
                let position: Double
                enum CodingKeys: String, CodingKey { case command = "command_id", position = "position_seconds" }
            }
            let roomStarts: [String]
            let resumeReads: [Double]
            let resumeRequests: [Request]
            let attached: [String: String]
            let readiness: [String: Report]
            let progress: [String: Report]
            let rejected: [String]
        }

        func step(_ action: String) async throws {
            let url = address.appendingPathComponent("fixture/watch-together-" + action)
            let (_, answer) = try await URLSession.shared.data(from: url)
            XCTAssertEqual((answer as? HTTPURLResponse)?.statusCode, 204)
        }

        func receipt() async throws -> Receipt {
            let (body, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/watch-together-pair"))
            return try JSONDecoder().decode(Receipt.self, from: body)
        }

        try await step("enable-resume")
        let host = try await connectSiloRoomParticipant(at: address, role: "host", profileID: "fixture-family", pin: "1234")
        let guest = try await connectSiloRoomParticipant(at: address, role: "guest", profileID: "fixture-viewer", pin: "2468")
        defer { guest.retire(); host.retire() }

        host.create()
        try await waitForSiloRoom("Host did not connect.") { host.connection == .connected }
        guest.join(try XCTUnwrap(host.room?.code))
        try await waitForSiloRoom("Guest did not connect to the host’s room.") {
            guest.connection == .connected && host.room?.members?.count == 2
        }
        let title = try await host.client.silo.detail(id: "movie-fixture", forProfile: host.client.profile)
        let context = try XCTUnwrap(host.stagingContext)
        try await host.stage(title: title, fileID: "301", context: context, isCurrent: { true })
        let scope = try XCTUnwrap(host.resumeContext)
        XCTAssertNil(guest.resumeContext)
        await host.refreshResume(scope)
        let original = try XCTUnwrap(host.roomResume)
        XCTAssertEqual(original.seconds, 45)

        try await step("change-resume-history")
        host.startPlayback(resume: original)
        try await waitForSiloRoom("The original point changed before Start.") { !host.busy && host.notice != nil }
        let stale = try await receipt()
        XCTAssertTrue(stale.roomStarts.isEmpty)
        XCTAssertTrue(stale.resumeRequests.isEmpty)

        let fresh = try XCTUnwrap(host.roomResume)
        XCTAssertEqual(fresh.seconds, 46)
        host.notice = nil
        host.startPlayback(resume: fresh)
        try await waitForSiloRoom("The explicit Resume must open both independent playback sessions.") {
            host.playback != nil && guest.playback != nil
        }
        let hostPlayback = try XCTUnwrap(host.playback)
        let guestPlayback = try XCTUnwrap(guest.playback)
        hostPlayback.player.isMuted = true
        guestPlayback.player.isMuted = true
        XCTAssertEqual(hostPlayback.epoch, guestPlayback.epoch)
        XCTAssertEqual(hostPlayback.epoch.fileID, "301")

        var waiting = try await receipt()
        for _ in 0..<45 where waiting.resumeRequests.isEmpty || waiting.attached.count != 2 {
            try await Task.sleep(for: .milliseconds(150))
            waiting = try await receipt()
        }
        XCTAssertEqual(waiting.roomStarts, ["host"])
        XCTAssertEqual(waiting.resumeRequests, [
            .init(role: "host", action: "seek", session: "host-playback", revision: hostPlayback.epoch.revision,
                  position: 46, paused: false, hostReady: false),
        ])
        XCTAssertNil(waiting.readiness["host"])
        XCTAssertEqual(hostPlayback.player.rate, 0)
        XCTAssertEqual(guestPlayback.player.rate, 0)
        try await step("confirm-resume")

        try await waitForSiloRoom("Both players must advance from the server’s shared resume position.") {
            hostPlayback.player.timeControlStatus == .playing && guestPlayback.player.timeControlStatus == .playing
                && (hostPlayback.sourcePosition ?? 0) > 46.6 && (guestPlayback.sourcePosition ?? 0) > 46.6
        }
        let hostClock = try XCTUnwrap(hostPlayback.sourcePosition)
        let guestClock = try XCTUnwrap(guestPlayback.sourcePosition)
        XCTAssertEqual(hostClock, guestClock, accuracy: 0.8)
        let resumed = try await receipt()
        XCTAssertEqual(resumed.resumeReads, [45.7, 46.7, 46.7])
        XCTAssertEqual(resumed.resumeRequests.count, 1)
        XCTAssertEqual(resumed.attached, ["host": "host-playback", "guest": "guest-playback"])
        for role in ["host", "guest"] {
            let ready = try XCTUnwrap(resumed.readiness[role])
            XCTAssertEqual(ready.command, "shared-resume-seek")
            XCTAssertEqual(ready.position, 46, accuracy: 0.4)
        }
        XCTAssertTrue(resumed.rejected.isEmpty)
    }

    @MainActor
    func testStockSiloDoesNotSendResumeOutsideTheConfirmedEdition() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_ROOM_RESUME_PAIR_FIXTURE_URL"],
              let address = URL(string: input), address.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated two-member Silo resume fixture.")
        }
        let mode = address.appendingPathComponent("fixture/watch-together-enable-resume-outside")
        let (_, reply) = try await URLSession.shared.data(from: mode)
        XCTAssertEqual((reply as? HTTPURLResponse)?.statusCode, 204)

        let host = try await connectSiloRoomParticipant(at: address, role: "host", profileID: "fixture-family", pin: "1234")
        let guest = try await connectSiloRoomParticipant(at: address, role: "guest", profileID: "fixture-viewer", pin: "2468")
        defer { guest.retire(); host.retire() }
        host.create()
        try await waitForSiloRoom("Host did not connect.") { host.connection == .connected }
        guest.join(try XCTUnwrap(host.room?.code))
        try await waitForSiloRoom("Guest did not connect to the host’s room.") {
            guest.connection == .connected && host.room?.members?.count == 2
        }
        let title = try await host.client.silo.detail(id: "movie-fixture", forProfile: host.client.profile)
        let context = try XCTUnwrap(host.stagingContext)
        try await host.stage(title: title, fileID: "301", context: context, isCurrent: { true })
        await host.refreshResume(try XCTUnwrap(host.resumeContext))
        let proposed = try XCTUnwrap(host.roomResume)
        XCTAssertEqual(proposed.seconds, 74)
        host.startPlayback(resume: proposed)

        try await waitForSiloRoom("The selected media must reject an out-of-range initial resume.") {
            host.playback?.transportFailure != nil && guest.playback != nil
        }
        XCTAssertTrue(host.mayStopPlayback)
        XCTAssertEqual(host.playback?.player.rate, 0)
        XCTAssertEqual(guest.playback?.player.rate, 0)
        let url = address.appendingPathComponent("fixture/watch-together-pair")
        let (data, _) = try await URLSession.shared.data(from: url)
        struct Receipt: Decodable {
            let roomStarts: [String]
            struct Request: Decodable { let role: String }
            struct Report: Decodable {
                let command: String
                enum CodingKeys: String, CodingKey { case command = "command_id" }
            }
            let resumeRequests: [Request]
            let readiness: [String: Report]
            let rejected: [String]
        }
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        XCTAssertEqual(receipt.roomStarts, ["host"])
        XCTAssertTrue(receipt.resumeRequests.isEmpty)
        XCTAssertNil(receipt.readiness["host"])
        XCTAssertTrue(receipt.rejected.isEmpty)
    }

    @MainActor
    func testStockSiloStagesTheNextOrdinaryEpisodeOnlyAfterNaturalRoomEnd() async throws {
        try await verifyStockRoomEnd(mode: "natural")
    }

    @MainActor
    func testStockSiloLeavesTheEpisodeStagedAfterManualRoomStop() async throws {
        try await verifyStockRoomEnd(mode: "manual")
    }

    @MainActor
    func testStockSiloLeavesTheEpisodeStagedAfterAnAmbiguousNearEndSnapshot() async throws {
        try await verifyStockRoomEnd(mode: "ambiguous")
    }

    @MainActor
    func testStockSiloDoesNotStageASuccessorWhenARoomMovieEnds() async throws {
        try await verifyStockRoomEnd(mode: "movie")
    }

    @MainActor
    private func verifyStockRoomEnd(mode: String) async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_ROOM_NATURAL_END_FIXTURE_URL"],
              let address = URL(string: input), address.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated stock Silo real-media room finish fixture.")
        }
        var enable = try XCTUnwrap(URLComponents(url: address.appendingPathComponent("fixture/watch-together-enable-end"),
                                                resolvingAgainstBaseURL: false))
        enable.queryItems = [.init(name: "mode", value: mode)]
        let (_, enabled) = try await URLSession.shared.data(from: try XCTUnwrap(enable.url))
        XCTAssertEqual((enabled as? HTTPURLResponse)?.statusCode, 204)

        let host = try await connectSiloRoomParticipant(at: address, role: "host", profileID: "fixture-family", pin: "1234")
        let guest = try await connectSiloRoomParticipant(at: address, role: "guest", profileID: "fixture-viewer", pin: "2468")
        defer { guest.retire(); host.retire() }
        host.create()
        try await waitForSiloRoom("The host never entered the room.") { host.connection == .connected }
        guest.join(try XCTUnwrap(host.room?.code))
        try await waitForSiloRoom("The guest never entered the same room.") { guest.connection == .connected }
        let titleID = mode == "movie" ? "movie-fixture" : "episode-shared-1-1"
        let title = try await host.client.silo.detail(id: titleID, forProfile: host.client.profile)
        let stage = try XCTUnwrap(host.stagingContext)
        try await host.stage(title: title, fileID: "301", context: stage, isCurrent: { true })
        try await waitForSiloRoom("The guest never received the selected edition.") { guest.room?.selection?.fileID == "301" }
        host.startPlayback()
        try await waitForSiloRoom("The synthetic HLS should play for both members.") {
            host.playback?.player.timeControlStatus == .playing && guest.playback?.player.timeControlStatus == .playing
        }
        let hostPlayer = try XCTUnwrap(host.playback)
        let guestPlayer = try XCTUnwrap(guest.playback)
        hostPlayer.player.isMuted = true
        guestPlayer.player.isMuted = true
        if mode == "ambiguous" {
            try await waitForSiloRoom("The ambiguous lobby snapshot must interrupt video close to the end.") {
                (hostPlayer.sourcePosition ?? 0) > 4.2 && hostPlayer.player.timeControlStatus == .playing
            }
            XCTAssertLessThan(hostPlayer.sourcePosition ?? 0, 5.7)
        } else {
            try await waitForSiloRoom("Both actual AVPlayers must finish the finite source before the server returns the lobby.") {
                (hostPlayer.sourcePosition ?? 0) > 5.85 && (guestPlayer.sourcePosition ?? 0) > 5.85
                    && hostPlayer.player.rate == 0 && guestPlayer.player.rate == 0
            }
        }

        if mode == "manual" {
            host.stopRoomPlayback()
        } else {
            let route = address.appendingPathComponent("fixture/watch-together-return-to-lobby")
            let (_, reply) = try await URLSession.shared.data(from: route)
            XCTAssertEqual((reply as? HTTPURLResponse)?.statusCode, 204)
        }
        try await waitForSiloRoom("Both participants must return to the original lobby.") {
            host.room?.phase == .lobby && guest.room?.phase == .lobby && host.playback == nil && guest.playback == nil
        }
        let expectsSuccessor = mode == "natural"
        if expectsSuccessor {
            try await waitForSiloRoom("The same room should stage the authorized regular successor after genuine EOF.") {
                host.room?.selection?.fileID == "304" && guest.room?.selection?.fileID == "304"
            }
        } else {
            try await Task.sleep(for: .milliseconds(850))
            XCTAssertEqual(host.room?.selection?.contentID, titleID)
            XCTAssertEqual(guest.room?.selection?.contentID, titleID)
        }

        struct Receipt: Decodable {
            struct Write: Decodable, Equatable { let room: UUID; let body: [String: String]; let revision: Int }
            let starts: [String]
            let stops: [String]
            let ends: [Int]
            let stages: [Write]
            let catalogReads: [String]
            let rejected: [String]
        }
        let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/watch-together-end"))
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        let epoch = hostPlayer.epoch
        XCTAssertEqual(receipt.starts, ["host"])
        XCTAssertEqual(receipt.stops, mode == "manual" ? ["host"] : [])
        XCTAssertEqual(receipt.ends, mode == "manual" ? [] : [epoch.revision])
        let original = Receipt.Write(room: epoch.roomID, body: ["content_id": titleID, "file_id": "301"], revision: epoch.revision - 1)
        let next = Receipt.Write(room: epoch.roomID, body: ["content_id": "episode-shared-1-2", "file_id": "304"], revision: epoch.revision + 1)
        XCTAssertEqual(receipt.stages, expectsSuccessor ? [original, next] : [original])
        if expectsSuccessor {
            XCTAssertTrue(receipt.catalogReads.contains("season"))
            XCTAssertFalse(receipt.catalogReads.contains("episode-shared-0-1"))
        } else {
            XCTAssertTrue(receipt.catalogReads.isEmpty)
        }
        XCTAssertNil(host.playback)
        XCTAssertNil(guest.playback)
        XCTAssertTrue(receipt.rejected.isEmpty)
    }

    @MainActor
    func testStockSiloHostRecoversItsExactActiveLeaseAfterSocketExpiry() async throws {
        try await verifySiloRoomReconnect(mode: "recover")
    }

    @MainActor
    func testStockSiloHostDoesNotReattachAfterTheSelectionChangesDuringRecovery() async throws {
        try await verifySiloRoomReconnect(mode: "changed")
    }

    @MainActor
    func testStockSiloHostDoesNotReattachAfterMembershipIsDeniedDuringRecovery() async throws {
        try await verifySiloRoomReconnect(mode: "revoked")
    }

    @MainActor
    func testStockSiloGuestRecoversItsRetainedPlaybackLease() async throws {
        try await verifySiloRoomReconnect(mode: "recover", role: "guest")
    }

    @MainActor
    func testStockSiloGuestRebindsItsExactLeaseAfterTheRoomAttachmentIsCleared() async throws {
        try await verifySiloRoomReconnect(mode: "recover", role: "guest", clearsAttachment: true)
    }

    @MainActor
    func testStockSiloGuestDoesNotRetargetAfterTheEpisodeOrEditionChanges() async throws {
        try await verifySiloRoomReconnect(mode: "changed", role: "guest")
    }

    @MainActor
    func testStockSiloGuestDoesNotAcceptAChangedRoomRole() async throws {
        try await verifySiloRoomReconnect(mode: "changed-role", role: "guest")
    }

    @MainActor
    func testStockSiloGuestDoesNotReplaceAnotherAuthorizedSession() async throws {
        try await verifySiloRoomReconnect(mode: "other-session", role: "guest")
    }

    @MainActor
    func testStockSiloGuestDoesNotReconnectAfterItLeaves() async throws {
        try await verifySiloRoomReconnect(mode: "leave", role: "guest")
    }

    @MainActor
    private func verifySiloRoomReconnect(mode: String, role: String = "host", clearsAttachment: Bool = false) async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_ROOM_RECONNECT_FIXTURE_URL"],
              let address = URL(string: input), address.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated stock Silo same-lease reconnect fixture.")
        }
        continueAfterFailure = false
        let host = try await connectSiloRoomParticipant(at: address, role: "host", profileID: "fixture-family", pin: "1234")
        let guest = try await connectSiloRoomParticipant(at: address, role: "guest", profileID: "fixture-viewer", pin: "2468")
        defer { guest.retire(); host.retire() }
        host.create()
        try await waitForSiloRoom("The host never entered the room.") { host.connection == .connected }
        guest.join(try XCTUnwrap(host.room?.code))
        try await waitForSiloRoom("The guest never entered the same room.") { guest.connection == .connected }
        let title = try await host.client.silo.detail(id: "movie-fixture", forProfile: host.client.profile)
        try await host.stage(title: title, fileID: "301", context: try XCTUnwrap(host.stagingContext), isCurrent: { true })
        host.startPlayback()
        try await waitForSiloRoom("The initial room must be playing on both devices.") {
            host.playback?.player.timeControlStatus == .playing && guest.playback?.player.timeControlStatus == .playing
        }
        let hostPlayback = try XCTUnwrap(host.playback)
        let guestPlayback = try XCTUnwrap(guest.playback)
        hostPlayback.player.isMuted = true
        guestPlayback.player.isMuted = true
        let recovering = role == "host" ? host : guest
        let unaffected = role == "host" ? guest : host
        let recoverablePlayer = role == "host" ? hostPlayback : guestPlayback
        let unaffectedPlayer = role == "host" ? guestPlayback : hostPlayback
        let expectedSession = role + "-playback"
        let expectedProfile = role == "host" ? "fixture-family" : "fixture-viewer"
        let original = recoverablePlayer.epoch

        struct Receipt: Decodable {
            struct Attachment: Decodable, Equatable { let room: UUID; let session: String; let revision: Int }
            struct Session: Decodable { let session: String; let fileID: String; let profileID: String }
            let room: UUID
            let revision: Int
            let checks: [Int]
            let tickets: [UUID]
            let attachments: [Attachment]
            let opened: [String: Session]
            let released: [String: String]
            let starts: [String]
            let resynced: [Double]
            let reportsBeforeCommand: [String]
            let clearedAttachment: Bool
            let historyRequests: [String]
            let rejected: [String]
        }
        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("fixture/watch-together-reconnect"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func waitForReceipt(_ condition: (Receipt) -> Bool) async throws -> Receipt {
            var current = try await receipt()
            for _ in 0..<55 where !condition(current) {
                try await Task.sleep(for: .milliseconds(150))
                current = try await receipt()
            }
            XCTAssertTrue(condition(current), "The fixture did not observe the expected same-room recovery step.")
            return current
        }

        var drop = try XCTUnwrap(URLComponents(url: address.appendingPathComponent("fixture/watch-together-drop-member"),
                                              resolvingAgainstBaseURL: false))
        drop.queryItems = [.init(name: "mode", value: mode), .init(name: "role", value: role)]
        if clearsAttachment { drop.queryItems?.append(.init(name: "attachment", value: "clear")) }
        let (_, closed) = try await URLSession.shared.data(from: try XCTUnwrap(drop.url))
        XCTAssertEqual((closed as? HTTPURLResponse)?.statusCode, 204)

        try await waitForSiloRoom("The recovering member must observe expiry of its original socket.") {
            recovering.connection != .connected
        }
        if mode == "recover" {
            XCTAssertTrue(recovering.playback === recoverablePlayer, "A socket-only interruption must preserve the authorized media lease.")
            XCTAssertEqual(recoverablePlayer.player.rate, 0)
            let attached = try await waitForReceipt { $0.attachments.count == 1 }
            XCTAssertEqual(attached.checks, [503, 200])
            XCTAssertEqual(attached.tickets, [original.roomID])
            XCTAssertEqual(attached.attachments, [.init(room: original.roomID, session: expectedSession, revision: original.revision)])
            XCTAssertEqual(attached.clearedAttachment, clearsAttachment)
            XCTAssertTrue(attached.reportsBeforeCommand.isEmpty)
            XCTAssertEqual(recoverablePlayer.player.rate, 0)
            XCTAssertTrue(unaffected.playback === unaffectedPlayer)
            XCTAssertEqual(unaffectedPlayer.player.timeControlStatus, .playing)
            let authorize = address.appendingPathComponent("fixture/watch-together-authorize-recovered-playback")
            let (_, accepted) = try await URLSession.shared.data(from: authorize)
            XCTAssertEqual((accepted as? HTTPURLResponse)?.statusCode, 204)
            try await waitForSiloRoom("The recovered member must apply fresh authoritative transport.") {
                recovering.connection == .connected && recovering.playback === recoverablePlayer
                    && recoverablePlayer.player.timeControlStatus == .playing && unaffectedPlayer.player.timeControlStatus == .playing
            }
            let after = try await waitForReceipt { !$0.resynced.isEmpty }
            XCTAssertEqual(try XCTUnwrap(recoverablePlayer.sourcePosition), try XCTUnwrap(unaffectedPlayer.sourcePosition), accuracy: 0.8)
            XCTAssertTrue(after.released.isEmpty)
            XCTAssertTrue(after.reportsBeforeCommand.isEmpty)
            XCTAssertEqual(after.opened[role]?.session, expectedSession)
            XCTAssertEqual(after.opened[role]?.fileID, "301")
            XCTAssertEqual(after.opened[role]?.profileID, expectedProfile)
            XCTAssertEqual(after.starts, ["host"])
            XCTAssertTrue(after.historyRequests.isEmpty)
            XCTAssertTrue(after.rejected.isEmpty)
        } else {
            if mode == "leave" { recovering.leave() }
            let retired = try await waitForReceipt { $0.released[expectedSession] == role }
            let checks = mode == "leave" ? [] : [mode == "revoked" ? 403 : 200]
            XCTAssertEqual(retired.checks, checks)
            XCTAssertTrue(retired.tickets.isEmpty)
            XCTAssertTrue(retired.attachments.isEmpty)
            XCTAssertTrue(retired.reportsBeforeCommand.isEmpty)
            XCTAssertEqual(retired.starts, ["host"])
            XCTAssertTrue(retired.historyRequests.isEmpty)
            XCTAssertTrue(retired.rejected.isEmpty)
            XCTAssertNil(recovering.playback)
            XCTAssertTrue(unaffected.playback === unaffectedPlayer)
        }
    }

    @MainActor
    func testStockSiloRoomCaptionsArePersonalAndLateTextFromARetiredLeaseIsNeverShown() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_ROOM_CAPTION_PAIR_FIXTURE_URL"],
              let address = URL(string: input), address.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated two-player Silo caption fixture.")
        }
        continueAfterFailure = false
        func step(_ action: String) async throws {
            let url = address.appendingPathComponent("fixture/watch-together-" + action)
            let (_, answer) = try await URLSession.shared.data(from: url)
            XCTAssertEqual((answer as? HTTPURLResponse)?.statusCode, 204)
        }
        struct Receipt: Decodable {
            struct Fetch: Decodable, Equatable { let role: String; let session: String; let index: Int; let file: String }
            struct TransportRequest: Decodable { let action: String }
            let captionReads: [Fetch]
            let requests: [TransportRequest]
            let policyRequests: [[String]]
            let released: [String: String]
            let rejected: [String]
        }
        func receipt() async throws -> Receipt {
            let url = address.appendingPathComponent("fixture/watch-together-pair")
            let (body, _) = try await URLSession.shared.data(from: url)
            return try JSONDecoder().decode(Receipt.self, from: body)
        }

        try await step("enable-personal-captions")
        let host = try await connectSiloRoomParticipant(at: address, role: "host", profileID: "fixture-family", pin: "1234")
        let guest = try await connectSiloRoomParticipant(at: address, role: "guest", profileID: "fixture-viewer", pin: "2468")
        defer { guest.retire(); host.retire() }
        host.create()
        try await waitForSiloRoom("The host never entered the room.") { host.connection == .connected }
        guest.join(try XCTUnwrap(host.room?.code))
        try await waitForSiloRoom("The guest never entered the same room.") { guest.connection == .connected }
        let title = try await host.client.silo.detail(id: "movie-fixture", forProfile: host.client.profile)
        try await host.stage(title: title, fileID: "301", context: try XCTUnwrap(host.stagingContext), isCurrent: { true })
        host.startPlayback()
        try await waitForSiloRoom("Both actual HLS players must be playing the same room.") {
            host.playback?.player.timeControlStatus == .playing && guest.playback?.player.timeControlStatus == .playing
        }
        let hostPlayer = try XCTUnwrap(host.playback)
        let guestPlayer = try XCTUnwrap(guest.playback)
        hostPlayer.player.isMuted = true
        guestPlayer.player.isMuted = true
        let english = try XCTUnwrap(hostPlayer.subtitleTracks.first { $0.title == "English" })
        let delayed = try XCTUnwrap(hostPlayer.subtitleTracks.first { $0.title == "Delayed English" })
        let french = try XCTUnwrap(guestPlayer.subtitleTracks.first { $0.title == "French" })
        XCTAssertEqual(hostPlayer.subtitleTracks.count, 2)
        XCTAssertEqual(guestPlayer.subtitleTracks.count, 1)
        XCTAssertNil(hostPlayer.captionText)
        XCTAssertNil(guestPlayer.captionText)

        hostPlayer.chooseSubtitle(french)
        XCTAssertNil(hostPlayer.selectedSubtitle)
        let initial = try await receipt()
        XCTAssertTrue(initial.captionReads.isEmpty)
        hostPlayer.chooseSubtitle(english)
        try await waitForSiloRoom("Host text must render on the source clock despite the HLS offset.") {
            hostPlayer.captionText == "Host English captions"
        }
        XCTAssertNil(guestPlayer.captionText)
        guestPlayer.chooseSubtitle(french)
        try await waitForSiloRoom("The guest must be able to render its own independently authorized text.") {
            guestPlayer.captionText == "Guest French captions"
        }
        XCTAssertEqual(hostPlayer.captionText, "Host English captions")
        XCTAssertEqual(try XCTUnwrap(hostPlayer.sourcePosition), try XCTUnwrap(guestPlayer.sourcePosition), accuracy: 0.8)
        guestPlayer.chooseSubtitle(nil)
        XCTAssertNil(guestPlayer.captionText)
        XCTAssertEqual(hostPlayer.captionText, "Host English captions")

        hostPlayer.chooseSubtitle(delayed)
        var pending = try await receipt()
        for _ in 0..<35 where pending.captionReads.count < 3 {
            try await Task.sleep(for: .milliseconds(120))
            pending = try await receipt()
        }
        XCTAssertEqual(pending.captionReads, [
            .init(role: "host", session: "host-playback", index: 2, file: "301"),
            .init(role: "guest", session: "guest-playback", index: 4, file: "301"),
            .init(role: "host", session: "host-playback", index: 3, file: "301"),
        ])
        host.dismissPlayback(hostPlayer.id)
        hostPlayer.chooseSubtitle(english)
        try await step("release-personal-caption")
        var retired = try await receipt()
        for _ in 0..<30 where retired.released["host-playback"] == nil {
            try await Task.sleep(for: .milliseconds(120))
            retired = try await receipt()
        }
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(retired.released, ["host-playback": "host"])
        XCTAssertNil(hostPlayer.selectedSubtitle)
        XCTAssertNil(hostPlayer.captionText)
        XCTAssertTrue(guest.playback === guestPlayer)
        XCTAssertEqual(guestPlayer.player.timeControlStatus, .playing)
        XCTAssertEqual(retired.captionReads, pending.captionReads)
        XCTAssertTrue(retired.requests.isEmpty)
        XCTAssertTrue(retired.policyRequests.isEmpty)
        XCTAssertTrue(retired.rejected.isEmpty)
    }

    @MainActor
    func testStockSiloKeepsLateJoinAndCrossWindowSeekOnTheSameProfileSessions() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_ROOM_REANCHOR_FIXTURE_URL"],
              let address = URL(string: input), address.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Silo source seek fixture.")
        }
        continueAfterFailure = false
        struct Receipt: Decodable {
            struct Replan: Decodable, Equatable {
                let role: String
                let session: String
                let position: Double
                let accepted: Bool
            }
            struct Request: Decodable {
                let role: String
                let action: String
                let position_seconds: Double
            }
            let requests: [Request]
            let startPositions: [String: Double]
            let openedEpochs: [String: Int]
            let attached: [String: String]
            let replans: [Replan]
            let acknowledged: [String: [String]]
            let released: [String: String]
            let staleCommands: [String]
            let staleReports: [String]
            let rejected: [String]
        }
        func fixture(_ suffix: String) async throws {
            let route = address.appendingPathComponent("fixture/watch-together-" + suffix)
            let (_, response) = try await URLSession.shared.data(from: route)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        }
        func waitForReceipt(_ description: String, _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let route = address.appendingPathComponent("fixture/watch-together-pair")
            for _ in 0..<75 {
                let (data, _) = try await URLSession.shared.data(from: route)
                let receipt = try JSONDecoder().decode(Receipt.self, from: data)
                if predicate(receipt) { return receipt }
                try await Task.sleep(for: .milliseconds(150))
            }
            throw NSError(domain: "SiloRoomSourceSeek", code: 2, userInfo: [NSLocalizedDescriptionKey: description])
        }
        try await fixture("enable-source-seek")
        let host = try await connectSiloRoomParticipant(at: address, role: "host", profileID: "fixture-family", pin: "1234")
        let guest = try await connectSiloRoomParticipant(at: address, role: "guest", profileID: "fixture-viewer", pin: "2468")
        defer { guest.retire(); host.retire() }
        host.create()
        try await waitForSiloRoom("The host must connect before staging.") { host.connection == .connected }
        let title = try await host.client.silo.detail(id: "movie-fixture", forProfile: host.client.profile)
        try await host.stage(title: title, fileID: "301", context: try XCTUnwrap(host.stagingContext), isCurrent: { true })
        host.startPlayback()
        try await waitForSiloRoom("The host player must be advancing before the late join.") {
            host.playback?.player.timeControlStatus == .playing && (host.playback?.sourcePosition ?? 0) > 5.5
        }
        let hostPlayback = try XCTUnwrap(host.playback)
        hostPlayback.player.isMuted = true
        guest.join(try XCTUnwrap(host.room?.code))
        try await waitForSiloRoom("The guest must join and play on the room’s running source clock.") {
            guest.playback?.player.timeControlStatus == .playing && (guest.playback?.sourcePosition ?? 0) > 5.5
        }
        let guestPlayback = try XCTUnwrap(guest.playback)
        guestPlayback.player.isMuted = true
        let ready = try await waitForReceipt("The late guest must open its own lease from the nonzero room anchor.") {
            $0.startPositions.count == 2 && $0.attached.count == 2
        }
        XCTAssertEqual(ready.startPositions, ["host": 0, "guest": 5])
        XCTAssertEqual(ready.openedEpochs, ["host-playback": 12, "guest-playback": 12])
        XCTAssertEqual(hostPlayback.epoch, guestPlayback.epoch)
        XCTAssertEqual(try XCTUnwrap(hostPlayback.sourcePosition), try XCTUnwrap(guestPlayback.sourcePosition), accuracy: 1.1)
        let hostOriginal = try XCTUnwrap(hostPlayback.player.currentItem)
        let guestOriginal = try XCTUnwrap(guestPlayback.player.currentItem)
        XCTAssertLessThan(hostOriginal.duration.seconds, 25)
        XCTAssertLessThan(guestOriginal.duration.seconds, 25)
        XCTAssertTrue(hostPlayback.sourceSeekRange?.contains(45) == true,
                      "A server-reanchorable plan must expose the known source runtime beyond the loaded HLS window.")
        XCTAssertFalse(guestPlayback.allowsTransport(.seek))

        hostPlayback.requestTransport(.seek, to: 40)
        let requestedRefusal = try await waitForReceipt("The source seek must go to Silo before either player moves.") { $0.requests.count == 1 }
        XCTAssertEqual(requestedRefusal.requests.first?.position_seconds, 40)
        XCTAssertTrue(hostPlayback.player.currentItem === hostOriginal)
        XCTAssertTrue(guestPlayback.player.currentItem === guestOriginal)
        try await fixture("transport")
        let refused = try await waitForReceipt("Each attached viewer must ask Silo once at the refused source position.") {
            $0.replans.count == 2
        }
        XCTAssertEqual(Set(refused.replans.map(\.role)), ["host", "guest"])
        XCTAssertTrue(refused.replans.allSatisfy { $0.position == 40 && !$0.accepted })
        XCTAssertTrue(refused.released.isEmpty)
        try await waitForSiloRoom("A refused replacement must leave both original streams advancing and allow another seek.") {
            hostPlayback.transportFailure != nil && guestPlayback.transportFailure != nil && hostPlayback.allowsTransport(.seek)
                && hostPlayback.player.timeControlStatus == .playing && guestPlayback.player.timeControlStatus == .playing
        }
        XCTAssertTrue(hostPlayback.player.currentItem === hostOriginal)
        XCTAssertTrue(guestPlayback.player.currentItem === guestOriginal)
        let hostBefore = hostPlayback.player.currentTime().seconds
        let guestBefore = guestPlayback.player.currentTime().seconds
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertGreaterThan(hostPlayback.player.currentTime().seconds, hostBefore + 0.2)
        XCTAssertGreaterThan(guestPlayback.player.currentTime().seconds, guestBefore + 0.2)

        hostPlayback.requestTransport(.seek, to: 45)
        let requestedSeek = try await waitForReceipt("The host must submit the next authoritative seek.") { $0.requests.count == 2 }
        XCTAssertEqual(requestedSeek.requests.map(\.role), ["host", "host"])
        XCTAssertEqual(requestedSeek.requests.map(\.action), ["seek", "seek"])
        XCTAssertEqual(requestedSeek.requests.last?.position_seconds, 45)
        try await fixture("transport")
        try await waitForSiloRoom("Both new HLS windows must play past source 45 on their original sessions.") {
            hostPlayback.player.currentItem !== hostOriginal && guestPlayback.player.currentItem !== guestOriginal
                && hostPlayback.player.timeControlStatus == .playing && guestPlayback.player.timeControlStatus == .playing
                && (hostPlayback.sourcePosition ?? 0) > 45.4 && (guestPlayback.sourcePosition ?? 0) > 45.4
        }
        let both = try await waitForReceipt("Silo must receive both native acknowledgements on the new source windows.") {
            $0.acknowledged["seek-reanchored"]?.count == 2
        }
        XCTAssertEqual(Set(both.replans.filter(\.accepted).map(\.session)), ["host-playback", "guest-playback"])
        XCTAssertEqual(both.replans.count, 4)
        XCTAssertEqual(both.openedEpochs, ready.openedEpochs)
        XCTAssertEqual(both.attached, ready.attached)
        XCTAssertTrue(both.released.isEmpty)
        XCTAssertEqual(try XCTUnwrap(hostPlayback.sourcePosition), try XCTUnwrap(guestPlayback.sourcePosition), accuracy: 1.0)

        try await fixture("stale-command")
        let previousPosition = try XCTUnwrap(hostPlayback.sourcePosition)
        try await Task.sleep(for: .milliseconds(850))
        XCTAssertGreaterThan(try XCTUnwrap(hostPlayback.sourcePosition), previousPosition + 0.4)
        XCTAssertEqual(hostPlayback.player.timeControlStatus, .playing)
        XCTAssertEqual(guestPlayback.player.timeControlStatus, .playing)
        guest.leave()
        host.dismissPlayback(hostPlayback.id)
        let final = try await waitForReceipt("Each same-session replan must release only its original lease.") { $0.released.count == 2 }
        XCTAssertEqual(final.released, ["host-playback": "host", "guest-playback": "guest"])
        XCTAssertEqual(Set(final.staleCommands), ["host", "guest"])
        XCTAssertTrue(final.staleReports.isEmpty)
        XCTAssertTrue(final.rejected.isEmpty)
    }

    @MainActor
    private func connectSiloRoomParticipant(at address: URL, role: String, profileID: String, pin: String) async throws -> SiloWatchTogetherLobby {
        let client = SiloClient(baseURL: address, deviceID: "pair-" + role)
        _ = try await client.signIn(username: role, password: "fixture-password")
        let profile = SiloProfile(id: profileID, name: role, hasPIN: true, isPrimary: true, isChild: false)
        try await client.selectProfile(profile, pin: pin)
        let active = await client.activeProfile
        let source = SiloWatchTogetherClient(silo: client, profile: try XCTUnwrap(active))
        let capabilities = try await source.features()
        return SiloWatchTogetherLobby(client: source, features: try XCTUnwrap(capabilities))
    }

    @MainActor
    private func waitForSiloRoom(_ description: String, _ predicate: () -> Bool) async throws {
        for _ in 0..<100 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(150))
        }
        throw NSError(domain: "SiloRoomPair", code: 1, userInfo: [NSLocalizedDescriptionKey: description])
    }

    // Translates the Silo v3 start, stream-auth, progress and stop tests for AVPlayer.
    func testNativePlanPreservesSignedHLSQueryAndReportsSourceTimeline() async throws {
        let requests = PlaybackRequests()
        let client = makeClient { request in
            let path = request.url?.path
            switch path {
            case "/moon/api/v2/auth/login":
                return Self.authentication
            case "/moon/api/v2/playback/capabilities":
                return Self.capabilities
            case "/moon/api/v2/playback/start":
                let body = try Self.body(request)
                XCTAssertEqual(body["installation_id"] as? String, "install-1")
                XCTAssertEqual(body["protocol_version"] as? Int, 3)
                XCTAssertEqual(body["profile_id"] as? String, "family")
                XCTAssertEqual(body["file_id"] as? String, "4598")
                XCTAssertEqual(body["start_position"] as? Double, 600)
                XCTAssertNotNil((body["playback_attempt_id"] as? String).flatMap(UUID.init(uuidString:)))
                let context = try XCTUnwrap(body["client_playback_context"] as? [String: Any])
                let deliveries = try XCTUnwrap(context["deliveries"] as? [String: [String: Any]])
                XCTAssertEqual(deliveries["hls"]?["supported_on_device"] as? Bool, true)
                XCTAssertFalse((deliveries["original_http"]?["containers"] as? [String])?.contains("mkv") == true)
                return Self.plan(url: "/api/v2/playback/transcode/session-1/master.m3u8?st=signed%2Bquery")
            case "/moon/api/v2/playback/session-1/progress":
                let body = try Self.body(request)
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test+token")
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
                XCTAssertEqual(body["installation_id"] as? String, "install-1")
                XCTAssertEqual(body["sequence"] as? Int, 1)
                XCTAssertEqual(body["position"] as? Double, 640)
                XCTAssertEqual(body["is_paused"] as? Bool, true)
                await requests.progress()
                return (Data(), 204)
            case "/moon/api/v2/playback/session-1":
                let body = try Self.body(request)
                XCTAssertEqual(request.httpMethod, "DELETE")
                XCTAssertEqual(body["installation_id"] as? String, "install-1")
                XCTAssertEqual(body["sequence"] as? Int, 2)
                XCTAssertEqual(body["position"] as? Double, 650)
                XCTAssertEqual(body["is_paused"] as? Bool, false)
                XCTAssertNotNil((body["stop_id"] as? String).flatMap(UUID.init(uuidString:)))
                await requests.stop()
                return (Data(), 204)
            default:
                return try Self.unexpected(request)
            }
        }
        try await open(client)
        let playback = try await client.startPlayback(item(), startSeconds: 600)
        let plan = playback.plan
        XCTAssertEqual(plan.url.absoluteString,
            "https://silo.example/moon/api/v2/playback/transcode/session-1/master.m3u8?st=signed%2Bquery&token=test%2Btoken")
        XCTAssertEqual(plan.startSeconds, 6.5)
        try await playback.progress(playerSeconds: 50, paused: true)
        try await playback.stop(playerSeconds: 60)
        try await playback.stop(playerSeconds: 70)
        let counts = await requests.counts
        XCTAssertEqual(counts.progress, 1)
        XCTAssertEqual(counts.stop, 1)
    }

    // Flutter's Silo start tests translate a file-local audio ordinal and sidecar-first subtitle order.
    func testPreplayPinsTheAuthorizedEditionAndConfirmsBothTracksOnTheSourceClock() async throws {
        let title = try preplayTitle()
        let edition = try XCTUnwrap(title.versions?.last)
        XCTAssertEqual(edition.indexedSubtitleTracks.map(\.index), [0, 1, 2])
        XCTAssertEqual(edition.indexedSubtitleTracks.map(\.title), ["Sidecar One", "Sidecar Two", "Embedded Choice"])
        let counts = PlaybackRequests()
        let client = makeClient { request in
            switch request.url?.path {
            case "/moon/api/v2/auth/login": return Self.authentication
            case "/moon/api/v2/playback/capabilities": return Self.preplayCapabilities
            case "/moon/api/v2/playback/start":
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test+token")
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
                let body = try Self.body(request)
                XCTAssertEqual(body["file_id"] as? String, "alternate")
                XCTAssertEqual(body["allow_alternate_versions"] as? Bool, false)
                XCTAssertEqual(body["audio_track_index"] as? Int, 1)
                XCTAssertEqual(body["subtitle_track_index"] as? Int, 2)
                XCTAssertEqual(body["start_position"] as? Double, 600)
                let context = try XCTUnwrap(body["client_playback_context"] as? [String: Any])
                let deliveries = try XCTUnwrap(context["deliveries"] as? [String: [String: Any]])
                XCTAssertEqual(deliveries["original_http"]?["enabled"] as? Bool, false)
                XCTAssertEqual(deliveries["hls"]?["enabled"] as? Bool, true)
                return Self.preplayPlan()
            case "/moon/api/v2/playback/session-1/progress":
                let body = try Self.body(request)
                XCTAssertEqual(body["position"] as? Double, 605)
                await counts.progress()
                return (Data(), 204)
            case "/moon/api/v2/playback/session-1":
                XCTAssertEqual(request.httpMethod, "DELETE")
                await counts.stop()
                return (Data(), 204)
            default: return try Self.unexpected(request)
            }
        }
        try await open(client)
        let profile = await client.activeProfile
        let canPick = try await client.canPickPlaybackTracks(forProfile: XCTUnwrap(profile))
        XCTAssertTrue(canPick)
        let playback = try await client.startPlayback(title, startSeconds: 600, selectedFileID: "alternate",
                                                       forProfile: profile, trackSelection: preplaySelection())
        XCTAssertEqual(playback.plan.fileID, "alternate")
        XCTAssertEqual(playback.plan.selectedAudioID, "file:alternate:audio:1")
        XCTAssertEqual(playback.plan.embeddedSubtitles.selected?.id, "file:alternate:subtitle:2")
        XCTAssertNotNil(playback.plan.embeddedSubtitles.sidecar)
        try await playback.progress(playerSeconds: 15, paused: true)
        try await playback.stop(playerSeconds: 16)
        let writes = await counts.counts
        XCTAssertEqual(writes.progress, 1)
        XCTAssertEqual(writes.stop, 1)
    }

    func testPreplayRejectsARefusedTrackOrSubstitutedFileBeforeReportingAndReleasesThePlan() async throws {
        let invalid: [@Sendable () -> (Data, Int)] = [
            { Self.preplayPlan(file: "different") },
            { Self.preplayPlan(audio: 0) },
            { Self.preplayPlan(subtitle: 1) },
            { Self.preplayPlan(captionSource: "external") },
            { Self.preplayPlan(captionDelivery: "unavailable") },
            { Self.preplayPlan(embeddedIndex: 71) },
            { Self.preplayPlan(delivery: "original_http") },
        ]
        for decision in invalid {
            let counts = PlaybackRequests()
            let client = makeClient { request in
                switch request.url?.path {
                case "/moon/api/v2/auth/login": return Self.authentication
                case "/moon/api/v2/playback/capabilities": return Self.preplayCapabilities
                case "/moon/api/v2/playback/start": return decision()
                case "/moon/api/v2/playback/session-1":
                    let body = try Self.body(request)
                    XCTAssertEqual(request.httpMethod, "DELETE")
                    XCTAssertEqual(Set(body.keys), ["installation_id", "stop_id"])
                    await counts.stop()
                    return (Data(), 204)
                default: return try Self.unexpected(request)
                }
            }
            try await open(client)
            do {
                _ = try await client.startPlayback(preplayTitle(), startSeconds: 600, selectedFileID: "alternate",
                                                   trackSelection: preplaySelection())
                XCTFail("An unconfirmed choice must not install a player or report viewing progress.")
            } catch is SiloClientError { }
            let writes = await counts.counts
            XCTAssertEqual(writes.progress, 0)
            XCTAssertEqual(writes.stop, 1)
        }
    }

    func testPreplayOffOmitsTheSubtitleIndexAndRequiresAnOffPlan() async throws {
        for acceptsOff in [true, false] {
            let counts = PlaybackRequests()
            let client = makeClient { request in
                switch request.url?.path {
                case "/moon/api/v2/auth/login": return Self.authentication
                case "/moon/api/v2/playback/capabilities": return Self.preplayCapabilities
                case "/moon/api/v2/playback/start":
                    let body = try Self.body(request)
                    XCTAssertNil(body["subtitle_track_index"])
                    XCTAssertNil(body["audio_track_index"])
                    XCTAssertEqual(body["allow_alternate_versions"] as? Bool, false)
                    return Self.preplayPlan(subtitle: acceptsOff ? nil : 2)
                case "/moon/api/v2/playback/session-1":
                    await counts.stop()
                    return (Data(), 204)
                default: return try Self.unexpected(request)
                }
            }
            try await open(client)
            var selection = PlaybackTrackSelection()
            selection.changeSource(to: "alternate")
            selection.subtitles = .off
            do {
                let playback = try await client.startPlayback(preplayTitle(), startSeconds: 0, selectedFileID: "alternate",
                                                              trackSelection: selection)
                XCTAssertTrue(acceptsOff)
                XCTAssertNil(playback.plan.embeddedSubtitles.selected)
                try await playback.stop(playerSeconds: nil)
            } catch is SiloClientError {
                XCTAssertFalse(acceptsOff)
            }
            let writes = await counts.counts
            XCTAssertEqual(writes.stop, 1)
        }
    }

    func testPreplayRejectsACrossEditionSelectionAndAnUnpinnableServerBeforeStarting() async throws {
        let client = makeClient { request in
            switch request.url?.path {
            case "/moon/api/v2/auth/login": return Self.authentication
            case "/moon/api/v2/playback/capabilities": return Self.capabilities
            default: return try Self.unexpected(request)
            }
        }
        try await open(client)
        let active = await client.activeProfile
        let canPick = try await client.canPickPlaybackTracks(forProfile: XCTUnwrap(active))
        XCTAssertFalse(canPick)
        for requestedFile in ["standard", "alternate"] {
            do {
                _ = try await client.startPlayback(preplayTitle(), startSeconds: 0, selectedFileID: requestedFile,
                                                   trackSelection: preplaySelection())
                XCTFail("The server and scoped edition must support track choices before starting.")
            } catch is SiloClientError { }
        }
    }

    func testPreplayDoesNotOpenAnOldProfileSelectionAfterReturningToTheSameProfile() async throws {
        let client = makeClient { request in
            if request.url?.path == "/moon/api/v2/auth/login" { return Self.authentication }
            return try Self.unexpected(request)
        }
        try await open(client)
        let previous = await client.activeProfile
        try await client.selectProfile(SiloProfile(id: "other", name: "Other", hasPIN: false, isPrimary: false, isChild: false))
        try await client.selectProfile(SiloProfile(id: "family", name: "Family", hasPIN: false, isPrimary: true, isChild: false))
        let current = await client.activeProfile
        XCTAssertEqual(previous?.id, current?.id)
        XCTAssertNotEqual(previous, current)
        do {
            _ = try await client.startPlayback(preplayTitle(), startSeconds: 0, selectedFileID: "alternate",
                                               forProfile: XCTUnwrap(previous), trackSelection: preplaySelection())
            XCTFail("A previous profile activation cannot open its playback choices.")
        } catch is CancellationError { }
    }

    private func preplaySelection() -> PlaybackTrackSelection {
        var selection = PlaybackTrackSelection()
        selection.changeSource(to: "alternate")
        selection.audioIndex = 1
        selection.subtitles = .track(2)
        return selection
    }

    private func preplayTitle() throws -> SiloTitle {
        try JSONDecoder().decode(SiloTitle.self, from: Data("""
        {"content_id":"movie-test","title":"Fixture","type":"movie","versions":[
          {"file_id":"standard","audio_tracks":[{"title":"Main File"}]},
          {"file_id":"alternate","audio_tracks":[{"title":"English"},{"title":"French"}],"subtitle_tracks":[
            {"index":7,"embedded_title":"Embedded Choice","codec":"subrip","external":false},
            {"index":11,"embedded_title":"Sidecar One","codec":"srt","external":true},
            {"index":12,"embedded_title":"Sidecar Two","codec":"srt","external":true}
          ]}
        ]}
        """.utf8))
    }

    private static let preplayCapabilities = json("""
    {"allowed":true,"protocol_versions":[3],"installation_id":"install-1","features":["fixed_media_file_v1"]}
    """)

    private static func preplayPlan(file: String = "alternate", audio: Int = 1, subtitle: Int? = 2,
                                    captionSource: String = "embedded", captionDelivery: String = "sidecar",
                                    embeddedIndex: Int = 7, delivery: String = "server_remux_hls") -> (Data, Int) {
        let track = subtitle.map { index in
            ",\"subtitle\":{\"id\":\"file:alternate:subtitle:\(index)\",\"index\":\(index)}"
        } ?? ""
        let inventory = subtitle.map { index in
            """
            "mode":"render","track_id":"file:alternate:subtitle:\(index)","inventory":[{
              "track_id":"file:alternate:subtitle:\(index)","combined_index":\(index),"source":"\(captionSource)",
              "codec":"subrip","delivery":"\(captionDelivery)","label":"Embedded Choice",
              "url":"/api/v2/stream/session-1/subtitles/\(index).vtt?file_id=alternate&embedded_stream_index=\(embeddedIndex)"
            }]
            """
        } ?? "\"mode\":\"off\""
        return json("""
        {"outcome":"playable","session_id":"session-1","playback_plan":{
          "effective_media_file_id":"\(file)","delivery":"\(delivery)","plan_id":"plan-1","plan_attempt_key":"key-1",
          "stream":{"url":"/api/v2/playback/transcode/session-1/master.m3u8?st=signed","container":"mp4"},
          "timeline":{"timeline_offset_seconds":590,"player_start_seconds":10},
          "selected_tracks":{"audio":{"id":"file:alternate:audio:\(audio)","index":\(audio)}\(track)},
          "subtitle":{\(inventory)}
        }}
        """, status: 201)
    }

    func testVideoTimelineUsesTheAuthorizedSourceClockAndSeekWindow() throws {
        let progressive = timelinePlan(offset: 20, hls: false)
        let clock = try XCTUnwrap(progressive.videoTimeline(playerSeconds: 35, playerDuration: 180,
                                                            seekableRanges: [], rate: 2))
        XCTAssertEqual(clock.position, 55)
        XCTAssertEqual(clock.duration, 200)
        XCTAssertEqual(clock.seekRange, 20...200)
        XCTAssertEqual(clock.rate, 2)
        XCTAssertEqual(progressive.videoTimelineSeek(100, in: clock), 80)
        XCTAssertNil(progressive.videoTimelineSeek(15, in: clock))
        XCTAssertNil(progressive.videoTimelineSeek(201, in: clock))
        XCTAssertNil(progressive.videoTimelineSeek(.nan, in: clock))

        let hls = timelinePlan(offset: 20, hls: true)
        let window = try XCTUnwrap(hls.videoTimeline(playerSeconds: 35, playerDuration: 180,
                                                      seekableRanges: [10...15, 25...80, 100...200], rate: 1))
        XCTAssertEqual(window.seekRange, 45...100)
        XCTAssertEqual(window.duration, 200)
        XCTAssertEqual(hls.videoTimelineSeek(65, in: window), 45)
        XCTAssertNil(hls.videoTimelineSeek(115, in: window))
        XCTAssertNil(hls.videoTimeline(playerSeconds: 90, playerDuration: 180, seekableRanges: [25...80], rate: 1))
        XCTAssertNil(hls.videoTimeline(playerSeconds: 35, playerDuration: 180, seekableRanges: [], rate: 1))
        XCTAssertNil(progressive.videoTimeline(playerSeconds: 35, playerDuration: .infinity, seekableRanges: [], rate: 1))
        XCTAssertNil(progressive.videoTimeline(playerSeconds: .nan, playerDuration: 180, seekableRanges: [], rate: 1))

        let clipped = timelinePlan(offset: -5, hls: false)
        let clippedClock = try XCTUnwrap(clipped.videoTimeline(playerSeconds: 3, playerDuration: 45, seekableRanges: [], rate: 1))
        XCTAssertEqual(clippedClock.position, 0)
        XCTAssertEqual(clippedClock.seekRange, 0...40)
        XCTAssertEqual(clipped.videoTimelineSeek(0, in: clippedClock), 5)
    }

    func testChromecastRejectsForeignOriginsAndOtherSiloSessionsWithoutReporting() async throws {
        let foreignOffers = [
            "https://outside.example/api/v2/playback/transcode/session-1/master.m3u8?st=signed",
            "/api/v2/playback/transcode/another-session/master.m3u8?st=signed",
        ]
        for offer in foreignOffers {
            let requests = PlaybackRequests()
            let client = makeClient { request in
                switch request.url?.path {
                case "/moon/api/v2/auth/login": return Self.authentication
                case "/moon/api/v2/playback/capabilities": return Self.capabilities
                case "/moon/api/v2/playback/start":
                    let body = try Self.body(request)
                    let context = try XCTUnwrap(body["client_playback_context"] as? [String: Any])
                    XCTAssertEqual(context["device"] as? [String: String], ["platform": "chromecast", "manufacturer": "Google"])
                    return Self.plan(url: offer, effectiveFile: "4598")
                case "/moon/api/v2/playback/session-1":
                    XCTAssertEqual(request.httpMethod, "DELETE")
                    let body = try Self.body(request)
                    XCTAssertEqual(Set(body.keys), ["installation_id", "stop_id"])
                    await requests.stop()
                    return (Data(), 204)
                default: return try Self.unexpected(request)
                }
            }
            try await open(client)
            let active = await client.activeProfile
            let profile = try XCTUnwrap(active)
            do {
                _ = try await client.startPlayback(item(), startSeconds: 600, selectedFileID: "4598",
                                                   forProfile: profile, chromecast: true)
                XCTFail("An unauthorized stream URL must not be made available to the selected receiver.")
            } catch SiloClientError.incompatibleStream {}
            let counts = await requests.counts
            XCTAssertEqual(counts.progress, 0)
            XCTAssertEqual(counts.stop, 1)
        }
    }

    private func timelinePlan(offset: Double, hls: Bool) -> SiloPlaybackPlan {
        SiloPlaybackPlan(url: URL(string: "https://silo.example/video")!, fileID: "file-1", startSeconds: 0,
                         timelineOffset: offset, canChangeQuality: hls, isHLS: hls, supportsServerAudioSelection: false,
                         selectedAudioID: nil, subtitles: [], selectedSubtitleID: nil, embeddedSubtitles: .empty,
                         sourceDuration: nil, roomReanchorDuration: nil)
    }

    func testProxyURLNeverReceivesTheAccountTokenAndUnplayedSessionStopsWithoutProgress() async throws {
        let client = makeClient { request in
            switch request.url?.path {
            case "/moon/api/v2/auth/login":
                return Self.authentication
            case "/moon/api/v2/playback/capabilities":
                return Self.capabilities
            case "/moon/api/v2/playback/start":
                return Self.plan(url: "https://edge.example/hls/master.m3u8?st=proxy-signed")
            case "/moon/api/v2/playback/session-1":
                let body = try Self.body(request)
                XCTAssertNil(body["sequence"])
                XCTAssertNil(body["position"])
                return (Data(), 204)
            default:
                return try Self.unexpected(request)
            }
        }
        try await open(client)
        let playback = try await client.startPlayback(item(), startSeconds: 0)
        XCTAssertEqual(playback.plan.url.absoluteString, "https://edge.example/hls/master.m3u8?st=proxy-signed")
        try await playback.stop(playerSeconds: nil)
    }

    func testIncompatiblePlanReleasesServerSessionAndPreservesResume() async throws {
        let requests = PlaybackRequests()
        let client = makeClient { request in
            switch request.url?.path {
            case "/moon/api/v2/auth/login":
                return Self.authentication
            case "/moon/api/v2/playback/capabilities":
                return Self.capabilities
            case "/moon/api/v2/playback/start":
                return Self.plan(url: "/api/v2/stream/session-1?st=signed",
                                 delivery: "original_http", container: "mkv")
            case "/moon/api/v2/playback/session-1":
                let body = try Self.body(request)
                XCTAssertNil(body["position"])
                await requests.stop()
                return (Data(), 204)
            default:
                return try Self.unexpected(request)
            }
        }
        try await open(client)
        do {
            _ = try await client.startPlayback(item(), startSeconds: 600)
            XCTFail("AVPlayer must only be given advertised containers")
        } catch SiloClientError.incompatibleStream {}
        let counts = await requests.counts
        XCTAssertEqual(counts.stop, 1)
    }

    func testSiloChaptersKeepPerFileStartsAndStableProviderOrder() throws {
        let title = try JSONDecoder().decode(SiloTitle.self, from: Data("""
        {"content_id":"chapter-movie","title":"Movie","type":"movie","versions":[
          {"file_id":"default","chapters":[]},
          {"file_id":"alternate","chapters":[
            {"title":"Third","start_seconds":20}, "junk", {"title":"No clock"},
            {"title":"First","start_seconds":-1}, {"title":"Second A","start_seconds":9},
            {"title":"Second B","start_seconds":9}, {"title":" ", "start_seconds":26.125}
          ]}
        ]}
        """.utf8))
        let versions = try XCTUnwrap(title.versions)
        XCTAssertEqual(versions[0].playbackChapters, [])
        let chapters = try XCTUnwrap(versions[1].playbackChapters)
        XCTAssertEqual(chapters.map(\.start), [0, 9, 9, 20, 26.125])
        XCTAssertEqual(chapters.map(\.title), ["First", "Second A", "Second B", "Third", "Chapter 5"])
    }

    func testSiloPlaybackChaptersFollowEffectiveFileAndRejectRetiredScope() async throws {
        let title = try JSONDecoder().decode(SiloTitle.self, from: Data("""
        {"content_id":"chapter-movie","title":"Movie","type":"movie",
         "versions":[{"file_id":"default","chapters":[{"title":"Original","start_seconds":610}]}]}
        """.utf8))
        @Sendable func plan(fileID: String, revision: Int, status: Int) -> (Data, Int) {
            Self.json("""
            {"outcome":"playable","session_id":"session-1","playback_plan":{
              "delivery":"server_remux_hls","plan_id":"chapter-\(revision)","plan_attempt_key":"chapter-key-\(revision)",
              "effective_media_file_id":"\(fileID)",
              "stream":{"url":"/api/v2/stream/session-1/chapter-\(revision).m3u8","container":"hls"},
              "timeline":{"timeline_offset_seconds":590,"player_start_seconds":6.5}
            }}
            """, status: status)
        }
        let client = makeClient { request in
            switch request.url?.path {
            case "/moon/api/v2/auth/login":
                return Self.authentication
            case "/moon/api/v2/playback/capabilities":
                return Self.capabilities
            case "/moon/api/v2/playback/start":
                XCTAssertEqual(try Self.body(request)["file_id"] as? String, "default")
                return plan(fileID: "default", revision: 0, status: 201)
            case "/moon/api/v2/playback/session-1/replan":
                let body = try Self.body(request)
                XCTAssertEqual(body["operation"] as? String, "quality_change")
                XCTAssertEqual(body["position_seconds"] as? Double, 596.5)
                return plan(fileID: "alternate", revision: 1, status: 200)
            case "/moon/api/v2/catalog/items/chapter-movie":
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
                let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
                XCTAssertEqual(query?.first { $0.name == "file_id" }?.value, "alternate")
                return Self.json("""
                {"content_id":"chapter-movie","title":"Movie","type":"movie","versions":[
                  {"file_id":"default","chapters":[{"title":"Wrong","start_seconds":610}]},
                  {"file_id":"alternate","chapters":[{"title":"Exact Edition","start_seconds":620}]}]}
                """)
            default:
                return try Self.unexpected(request)
            }
        }
        try await open(client)
        let session = try await client.startPlayback(title, startSeconds: 596.5)
        let initial = try await session.chapters(for: session.plan)
        XCTAssertEqual(initial, [PlaybackChapter(title: "Original", start: 610)])

        let replacement = try await session.changeQuality(.mbps4, playerSeconds: 6.5)
        XCTAssertEqual(replacement.fileID, "alternate")
        let chapters = try await session.chapters(for: replacement)
        XCTAssertEqual(chapters, [PlaybackChapter(title: "Exact Edition", start: 620)])
        do {
            _ = try await session.chapters(for: session.plan)
            XCTFail("The previous plan must not supply chapters after replacement.")
        } catch is CancellationError {}
        await client.clearProfile()
        do {
            _ = try await session.chapters(for: replacement)
            XCTFail("Retired profiles must not reuse cached playback chapters.")
        } catch is CancellationError {}
    }

    func testSiloStoryboardUsesTheAuthorizedFileSpriteCoordinatesAndExpiry() throws {
        let server = try XCTUnwrap(URL(string: "https://silo.example/moon"))
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let signedUntil = now.addingTimeInterval(180)
        let until = now.addingTimeInterval(240)
        let first = "/api/v2/artwork/trickplay/89618/hash/0.hash.jpg?exp=2000000180&sig=first"
        let second = "https://silo.example/moon/api/v2/artwork/trickplay/89618/hash/1.hash.jpg?exp=2000000180&sig=second"
        let data = try Self.storyboardData(file: "89618", expiry: until, urls: [first, second])
        let manifest = try SiloStoryboard(data: data, fileID: "89618", server: server, now: now)

        let firstThumbnail = try XCTUnwrap(manifest.tile(at: 12, now: now))
        XCTAssertEqual(firstThumbnail.rect, CGRect(x: 160, y: 0, width: 160, height: 90))
        XCTAssertEqual(firstThumbnail.sheetURL.absoluteString, "https://silo.example/moon" + first)
        XCTAssertEqual(try XCTUnwrap(manifest.tile(at: 25, now: now)).rect, CGRect(x: 0, y: 90, width: 160, height: 90))
        let secondThumbnail = try XCTUnwrap(manifest.tile(at: 40, now: now))
        XCTAssertEqual(secondThumbnail.rect, CGRect(x: 0, y: 0, width: 160, height: 90))
        XCTAssertEqual(secondThumbnail.sheetURL.absoluteString, second)
        XCTAssertEqual(manifest.tile(at: 90, now: now), secondThumbnail, "The final actual tile covers the rest of the source.")
        XCTAssertNil(manifest.tile(at: -1, now: now))
        XCTAssertNil(manifest.tile(at: .infinity, now: now))
        XCTAssertFalse(manifest.needsRefresh(at: now))
        XCTAssertTrue(manifest.needsRefresh(at: signedUntil.addingTimeInterval(-119)))
        XCTAssertNil(manifest.tile(at: 40, now: signedUntil), "The independent sheet signature expires first.")
        XCTAssertThrowsError(try SiloStoryboard(data: data, fileID: "other", server: server, now: now))
        XCTAssertThrowsError(try SiloStoryboard(data: data, fileID: "89618", server: server, now: until))
    }

    func testSiloStoryboardRejectsForeignOriginsAmbiguousPathsAndUnsignedRequests() throws {
        let server = try XCTUnwrap(URL(string: "https://silo.example/moon"))
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let until = now.addingTimeInterval(240)
        let base = "/api/v2/artwork/trickplay/89618/hash/0.hash.jpg"
        let query = "?exp=2000000180&sig=first"
        let second = "/api/v2/artwork/trickplay/89618/hash/1.hash.jpg?exp=2000000180&sig=second"
        let rejected = [
            "https://foreign.example/moon" + base + query,
            "https://silo.example:8443/moon" + base + query,
            "http://silo.example/moon" + base + query,
            "https://silo.example" + base + query,
            "//silo.example/moon" + base + query,
            base.replacingOccurrences(of: "89618", with: "different-file") + query,
            base.replacingOccurrences(of: "/hash/", with: "/%2e%2e/") + query,
            base.replacingOccurrences(of: "/hash/", with: "/x%2fy/") + query,
            base + "?sig=missing-exp",
            base + "?exp=1999999999&sig=expired",
            base + query + "&token=forbidden",
            base + query + "&sig=another",
            base + query + "#invalid",
        ]
        for url in rejected {
            let data = try Self.storyboardData(file: "89618", expiry: until, urls: [url, second])
            XCTAssertThrowsError(try SiloStoryboard(data: data, fileID: "89618", server: server, now: now), url)
        }
        let repeated = try Self.storyboardData(file: "89618", expiry: until, urls: [base + query, second], indexes: [0, 0])
        XCTAssertThrowsError(try SiloStoryboard(data: repeated, fileID: "89618", server: server, now: now))
    }

    private static func storyboardData(file: String, expiry: Date, urls: [String], indexes: [Int] = [0, 1]) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "file_id": file, "interval_ms": 10_000, "thumbnail_width": 160, "thumbnail_height": 90,
            "tile_columns": 2, "tile_rows": 2, "thumbnail_count": 5,
            "sheets": zip(indexes, urls).map { ["index": $0, "url": $1] },
            "expires_at": expiry.ISO8601Format(),
        ])
    }

    #if os(iOS)
    func testOrdinarySiloReanchorAdoptsOnlyAValidatedSameFileAndTrackReplacement() async throws {
        actor Requests {
            private(set) var targets: [Double] = []
            func push(_ position: Double) -> Int {
                targets.append(position)
                return targets.count
            }
        }
        let requests = Requests()
        let title = try JSONDecoder().decode(SiloTitle.self, from: Data("""
        {"content_id":"chapter-movie","title":"Movie","type":"movie","versions":[
          {"file_id":"4598","chapters":[{"title":"Earlier","start_seconds":70}]}
        ]}
        """.utf8))
        @Sendable func playbackPlan(file: String, revision: Int, start: Double, offset: Double, status: Int) -> (Data, Int) {
            Self.json("""
            {"outcome":"playable","session_id":"session-1","playback_plan":{
              "delivery":"server_remux_hls","plan_id":"seek-\(revision)","plan_attempt_key":"key-\(revision)",
              "effective_media_file_id":"\(file)",
              "selected_tracks":{"audio":{"id":"file:4598:audio:1","index":1},"subtitle":{"id":"file:4598:subtitle:3","index":3}},
              "stream":{"url":"/api/v2/stream/session-1/chapter.m3u8?silo_transport=seek-\(revision)","container":"hls"},
              "source":{"duration_seconds":180},
              "timeline":{"timeline_offset_seconds":\(offset),"player_start_seconds":\(start),"can_seek_anywhere":false}
            }}
            """, status: status)
        }
        let client = makeClient { request in
            switch request.url?.path {
            case "/moon/api/v2/auth/login":
                return Self.authentication
            case "/moon/api/v2/playback/capabilities":
                return Self.json("""
                {"allowed":true,"protocol_versions":[3],"installation_id":"install-1","features":["seek_reanchor_v1"]}
                """)
            case "/moon/api/v2/playback/start":
                let body = try Self.body(request)
                let context = try XCTUnwrap(body["client_playback_context"] as? [String: Any])
                let deliveries = try XCTUnwrap(context["deliveries"] as? [String: [String: Any]])
                XCTAssertEqual(deliveries["hls"]?["features"] as? [String], ["hls_transport_marker_v1"])
                return playbackPlan(file: "4598", revision: 0, start: 4, offset: 81, status: 201)
            case "/moon/api/v2/playback/session-1/replan":
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
                let body = try Self.body(request)
                XCTAssertEqual(body["operation"] as? String, "seek_reanchor")
                XCTAssertEqual(body["failed_plan_id"] as? String, "seek-0")
                XCTAssertEqual(body["plan_attempt_key"] as? String, "key-0")
                let tracks = try XCTUnwrap(body["selected_tracks"] as? [String: [String: Any]])
                XCTAssertEqual(tracks["audio"]?["id"] as? String, "file:4598:audio:1")
                XCTAssertEqual(tracks["subtitle"]?["index"] as? Int, 3)
                let position = try XCTUnwrap(body["position_seconds"] as? Double)
                let attempt = await requests.push(position)
                return playbackPlan(file: attempt == 2 ? "wrong-file" : "4598", revision: attempt,
                                    start: 2, offset: position - 2, status: 200)
            default:
                return try Self.unexpected(request)
            }
        }
        try await open(client)
        let session = try await client.startPlayback(title, startSeconds: 85)
        let original = session.plan
        XCTAssertEqual(original.ordinaryReanchorDuration, 180)
        XCTAssertNil(original.roomReanchorDuration)

        do {
            _ = try await session.reanchorLocalPlayback(to: 70, for: original) { candidate in
                XCTAssertEqual(candidate.sourcePosition(candidate.startSeconds), 70)
                throw SiloClientError.playbackUnavailable
            }
            XCTFail("A replacement with no playable first frame must preserve the original plan.")
        } catch SiloClientError.playbackUnavailable {}
        let originalChapters = try await session.chapters(for: original)
        XCTAssertEqual(originalChapters.map(\.start), [70])

        do {
            _ = try await session.reanchorLocalPlayback(to: 70, for: original) { _ in
                XCTFail("An unexpected file must never reach the player preparation stage.")
            }
            XCTFail("A reanchor may only keep the exact playing edition.")
        } catch SiloClientError.invalidResponse {}
        let replacement = try await session.reanchorLocalPlayback(to: 70, for: original) { candidate in
            XCTAssertEqual(candidate.fileID, original.fileID)
            XCTAssertEqual(candidate.selectedAudioID, original.selectedAudioID)
            XCTAssertEqual(candidate.sourcePosition(candidate.startSeconds), 70)
        }
        XCTAssertEqual(replacement.timelineOffset, 68)
        XCTAssertEqual(replacement.ordinaryReanchorDuration, 180)
        XCTAssertNil(replacement.roomReanchorDuration)
        let targets = await requests.targets
        XCTAssertEqual(targets, [70, 70, 70])

        await client.clearProfile()
        do {
            _ = try await session.reanchorLocalPlayback(to: 40, for: replacement) { _ in
                XCTFail("A retired profile cannot prepare replacement media.")
            }
            XCTFail("The old authorized session must be fenced.")
        } catch is CancellationError {}
    }
    #endif

    #if os(iOS)
    func testInlineVideoTimelineStoryboardsAreScopedToAnActiveSourceDrag() throws {
        let original = UUID()
        let replacement = UUID()
        let range = 81.0...141.0
        func request(_ scope: UUID?, active: Bool = true, target: Double? = 120) -> VideoTimelineStoryboardRequest? {
            VideoTimelineStoryboardRequest(scope: scope, isEditing: active, position: target, range: range)
        }

        let visible = try XCTUnwrap(request(original))
        XCTAssertEqual(visible.position, 120)
        XCTAssertTrue(visible.canKeepVisible(during: request(original, target: 121)))
        XCTAssertFalse(visible.canKeepVisible(during: request(replacement)))
        XCTAssertFalse(visible.canKeepVisible(during: request(original, active: false)))
        XCTAssertNil(request(nil))
        XCTAssertNil(request(original, target: nil))
        XCTAssertNil(request(original, target: .nan))
        XCTAssertNil(request(original, target: 79))
        XCTAssertNil(VideoTimelineStoryboardRequest(scope: original, isEditing: true, position: 120, range: 120...120))
    }
    #endif

    #if os(iOS)
    func testSiloTimelineScrubHoldRestoresOnlyItsOriginalPlayingIntent() throws {
        let original = UUID()
        let unrelated = UUID()
        XCTAssertNil(SiloTimelineScrubHold(planID: original, wasPlaying: false))

        var hold = try XCTUnwrap(SiloTimelineScrubHold(planID: original, wasPlaying: true))
        let owner = hold.id
        XCTAssertTrue(hold.canResume(id: owner, displayedPlanID: original))
        XCTAssertFalse(hold.canResume(id: UUID(), displayedPlanID: original))
        XCTAssertFalse(hold.canResume(id: owner, displayedPlanID: unrelated))
        XCTAssertFalse(hold.adopt(unrelated, replacing: original, id: UUID()))
        XCTAssertFalse(hold.adopt(unrelated, replacing: unrelated, id: owner))
        XCTAssertTrue(hold.adopt(unrelated, replacing: original, id: owner))
        XCTAssertFalse(hold.canResume(id: owner, displayedPlanID: original))
        XCTAssertTrue(hold.canResume(id: owner, displayedPlanID: unrelated))
    }
    #endif

    private func makeClient(transport: @escaping SiloClient.Transport) -> SiloClient {
        SiloClient(baseURL: URL(string: "https://silo.example/moon")!, deviceID: "fixture-1", transport: transport)
    }

    private func open(_ client: SiloClient) async throws {
        _ = try await client.signIn(username: "alice", password: "secret")
        try await client.selectProfile(SiloProfile(id: "family", name: "Family", hasPIN: false, isPrimary: true, isChild: false))
    }

    private func item() throws -> SiloTitle {
        try JSONDecoder().decode(SiloTitle.self, from: Data("""
        {"content_id":"movie-imdb-tt0295701","title":"Movie","type":"movie","versions":[{"file_id":"4598","resolution":"1080p"}]}
        """.utf8))
    }

    private static let authentication = json("""
    {"access_token":"test+token","refresh_token":"refresh","expires_in":3600,"user":{"id":"9","username":"alice"}}
    """)

    private static let capabilities = json("""
    {"allowed":true,"state":"available","protocol_versions":[3],"installation_id":"install-1",
     "deliveries":["original_http","server_remux_hls","server_transcode_hls"]}
    """)

    private static func plan(url: String, delivery: String = "server_transcode_hls", container: String = "hls",
                             effectiveFile: String? = nil) -> (Data, Int) {
        let file = effectiveFile.map { "\"effective_media_file_id\":\"\($0)\"," } ?? ""
        return json("""
        {"outcome":"playable","session_id":"session-1","playback_plan":{
          \(file) "delivery":"\(delivery)","stream":{"url":"\(url)","container":"\(container)","headers":{}},
          "timeline":{"timeline_offset_seconds":590,"player_start_seconds":6.5}
        }}
        """, status: 201)
    }

    private static func json(_ value: String, status: Int = 200) -> (Data, Int) {
        (Data(value.utf8), status)
    }

    private static func body(_ request: URLRequest) throws -> [String: Any] {
        let body = try XCTUnwrap(request.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
    }

    private static func unexpected(_ request: URLRequest) throws -> (Data, Int) {
        XCTFail("Unexpected request \(request.httpMethod ?? "") \(request.url?.path ?? "")")
        throw URLError(.unsupportedURL)
    }
}

private actor PlaybackRequests {
    private(set) var counts = (progress: 0, stop: 0)

    func progress() { counts.progress += 1 }
    func stop() { counts.stop += 1 }
}
