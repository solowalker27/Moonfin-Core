import Foundation
import XCTest
@testable import MoonfinNative

final class SiloCreditCompletionTests: XCTestCase {
    func testAnAutomaticCreditMarkerEnteredBySeekingRequestsConfirmation() {
        let marker = SiloPlaybackMarker(kind: .credits, start: 38, end: 58)
        let preferences = PlaybackMarkerPreferences(raw: "outro:skip")
        var state = SiloMarkerPlaybackState()
        state.recordTimeJump()
        XCTAssertEqual(state.decision(at: 40, in: [marker], preferences: preferences), .prompt(marker))
        XCTAssertEqual(state.decision(at: 42, in: [marker], preferences: preferences), .prompt(marker))
        XCTAssertEqual(state.decision(at: 37, in: [marker], preferences: preferences), .none)
        XCTAssertEqual(state.decision(at: 38.1, in: [marker], preferences: preferences), .automatic(marker))
    }

    func testTerminalCreditClassificationUsesKnownSourceDurationAndFiveSecondMargin() {
        let partial = SiloPlaybackMarker(kind: .credits, start: 38, end: 151.9)
        let terminal = SiloPlaybackMarker(kind: .credits, start: 38, end: 153)
        XCTAssertFalse(SiloCreditSkip(marker: partial, offset: 32, playerDuration: 126).isTerminal)
        XCTAssertTrue(SiloCreditSkip(marker: terminal, offset: 32, playerDuration: 126).isTerminal)
        XCTAssertFalse(SiloCreditSkip(marker: terminal, offset: 32, playerDuration: .nan).isTerminal)
    }

    func testPartialCreditsRequireTheActiveMarkerAndAcceptedProgressBeforeOneWatchedWrite() async throws {
        let fixture = CreditCompletionTransport()
        let (_, session) = try await started(fixture)
        let plan = session.plan
        let response = try await session.loadMarkers(for: plan)
        let marker = try XCTUnwrap(response.markers(sourceDuration: 158).first)
        for wrongPosition in [8.0, 25.0, 50.0] {
            do {
                try await session.acknowledgeCreditSkip(marker, playerSeconds: wrongPosition, playerDuration: 126,
                                                        paused: false, for: plan)
                XCTFail("A normal timestamp or a failed seek must not mark the movie.")
            } catch is CancellationError {}
        }
        let before = await fixture.events
        XCTAssertTrue(before.isEmpty)
        try await session.acknowledgeCreditSkip(marker, playerSeconds: 26, playerDuration: 126, paused: false, for: plan)
        try await session.acknowledgeCreditSkip(marker, playerSeconds: 26, playerDuration: 126, paused: false, for: plan)
        let events = await fixture.events
        XCTAssertEqual(events, ["progress:58.0", "watched:movie-fixture", "progress:58.0"])
    }

    func testAProgressDenialOrRetiredProfileDoesNotAttemptWatched() async throws {
        for changesProfile in [false, true] {
            let fixture = CreditCompletionTransport(progressStatus: changesProfile ? 204 : 403, holdsProgress: changesProfile)
            let (client, session) = try await started(fixture)
            let plan = session.plan
            let response = try await session.loadMarkers(for: plan)
            let marker = try XCTUnwrap(response.markers(sourceDuration: 158).first)
            let pending = Task {
                try await session.acknowledgeCreditSkip(marker, playerSeconds: 26, playerDuration: 126,
                                                        paused: false, for: plan)
            }
            if changesProfile {
                await fixture.waitForProgress()
                try await client.selectProfile(.init(id: "other", name: "Other", hasPIN: false,
                                                      isPrimary: false, isChild: false), pin: nil)
                await fixture.releaseProgress()
            }
            do {
                try await pending.value
                XCTFail("The captured session needs both authorization and an accepted seek report.")
            } catch {
                if changesProfile { XCTAssertTrue(error is CancellationError) }
                else if case SiloClientError.http(403) = error {} else { XCTFail("Unexpected error: \(error)") }
            }
            let events = await fixture.events
            XCTAssertEqual(events, ["progress:58.0"])
        }
    }

    func testTerminalCreditsRequireConfirmedStopBeforeWatchedAndNeverRetryDeniedWatched() async throws {
        for stopStatus in [204, 410] {
            let fixture = CreditCompletionTransport(terminal: true, stopStatus: stopStatus, watchedStatus: 403)
            let (_, session) = try await started(fixture)
            let plan = session.plan
            let response = try await session.loadMarkers(for: plan)
            let marker = try XCTUnwrap(response.markers(sourceDuration: 158).first)
            try await session.acknowledgeCreditSkip(marker, playerSeconds: 125, playerDuration: 126, paused: false, for: plan)
            await session.markStoppedCreditSkip(for: plan)
            let beforeStop = await fixture.events
            XCTAssertEqual(beforeStop, ["progress:157.0"])
            do {
                try await session.stop(playerSeconds: 125, requireConfirmedStop: true)
                XCTAssertEqual(stopStatus, 204)
            } catch SiloClientError.http(410) {
                XCTAssertEqual(stopStatus, 410)
            }
            await session.markStoppedCreditSkip(for: plan)
            await session.markStoppedCreditSkip(for: plan)
            let events = await fixture.events
            let expected = ["progress:157.0", "stop:157.0"] + (stopStatus == 204 ? ["watched:movie-fixture"] : [])
            XCTAssertEqual(events, expected)
        }
    }

    private func started(_ fixture: CreditCompletionTransport) async throws -> (SiloClient, SiloPlaybackSession) {
        let client = SiloClient(baseURL: try XCTUnwrap(URL(string: "https://silo.example")), deviceID: "fixture") {
            try await fixture.reply($0)
        }
        _ = try await client.signIn(username: "viewer", password: "fixture")
        try await client.selectProfile(.init(id: "family", name: "Family", hasPIN: true, isPrimary: true, isChild: false), pin: "1234")
        let movie = try JSONDecoder().decode(SiloTitle.self, from: Data(
            #"{"content_id":"movie-fixture","title":"Movie","versions":[{"file_id":"requested"}]}"#.utf8
        ))
        return (client, try await client.startPlayback(movie, startSeconds: 34))
    }
}

private actor CreditCompletionTransport {
    private(set) var events: [String] = []
    private var held: CheckedContinuation<Void, Never>?
    private var arrived: CheckedContinuation<Void, Never>?
    let terminal: Bool
    let progressStatus: Int
    let holdsProgress: Bool
    let stopStatus: Int
    let watchedStatus: Int

    init(terminal: Bool = false, progressStatus: Int = 204, holdsProgress: Bool = false,
         stopStatus: Int = 204, watchedStatus: Int = 204) {
        self.terminal = terminal
        self.progressStatus = progressStatus
        self.holdsProgress = holdsProgress
        self.stopStatus = stopStatus
        self.watchedStatus = watchedStatus
    }

    func waitForProgress() async {
        if held != nil { return }
        await withCheckedContinuation { arrived = $0 }
    }

    func releaseProgress() {
        held?.resume()
        held = nil
    }

    func reply(_ request: URLRequest) async throws -> (Data, Int) {
        let url = try XCTUnwrap(request.url)
        switch url.path {
        case "/api/v2/auth/login":
            return response(#"{"access_token":"access","refresh_token":"refresh","expires_in":3600,"user":{"id":"viewer","username":"fixture"}}"#)
        case "/api/v2/profiles/family/verify-pin":
            return response(#"{"valid":true,"profile_token":"profile-proof"}"#)
        default:
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Token"), "profile-proof")
        }
        switch url.path {
        case "/api/v2/playback/capabilities":
            return response(#"{"allowed":true,"protocol_versions":[3],"installation_id":"fixture-install"}"#)
        case "/api/v2/playback/start":
            return response("""
            {"outcome":"playable","session_id":"fixture-session","playback_plan":{"delivery":"original_http",
              "effective_media_file_id":"effective","stream":{"url":"/api/v2/stream/fixture-session","container":"mp4"},
              "timeline":{"player_start_seconds":2,"timeline_offset_seconds":32}}}
            """)
        case "/api/v2/markers/files/effective":
            return response("""
            {"file_id":"effective","marker_segments":[{"kind":"credits","start_seconds":38,"end_seconds":\(terminal ? 158 : 58)}]}
            """)
        case "/api/v2/playback/fixture-session/progress":
            events.append("progress:\(try position(request))")
            if holdsProgress {
                await withCheckedContinuation { continuation in
                    held = continuation
                    arrived?.resume()
                    arrived = nil
                }
            }
            return response("{}", status: progressStatus)
        case "/api/v2/playback/fixture-session":
            XCTAssertEqual(request.httpMethod, "DELETE")
            events.append("stop:\(try position(request))")
            return response("{}", status: stopStatus)
        case "/api/v2/watched/movie-fixture":
            XCTAssertEqual(request.httpMethod, "POST")
            events.append("watched:movie-fixture")
            return response("{}", status: watchedStatus)
        default:
            XCTFail("Unexpected credit completion route \(url.path)")
            throw URLError(.unsupportedURL)
        }
    }

    private func position(_ request: URLRequest) throws -> Double {
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        return try XCTUnwrap(body["position"] as? Double)
    }

    private func response(_ value: String, status: Int = 200) -> (Data, Int) { (Data(value.utf8), status) }
}
