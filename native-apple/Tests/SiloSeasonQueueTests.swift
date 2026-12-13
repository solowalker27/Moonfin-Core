import Foundation
import XCTest
@testable import MoonfinNative

final class SiloSeasonQueueTests: XCTestCase {
    func testNextRequiresCurrentSeasonMembershipAndHydratesTheExactEpisode() async throws {
        let fixture = SeasonQueueTransport()
        let (client, profile) = try await signedIn(fixture)
        let result = try await client.nextPlaybackEpisode(after: episode(1), forProfile: profile)
        XCTAssertEqual(result?.title.id, "episode-imdb-tt901-1-2")
        XCTAssertEqual(result?.title.versions?.first?.id, "next-file")
        XCTAssertEqual(result?.title.positionSeconds, 5)
        let paths = await fixture.paths
        XCTAssertEqual(paths, ["/api/v2/catalog/items/season-imdb-tt901-1/episodes",
                               "/api/v2/catalog/items/episode-imdb-tt901-1-2"])
    }

    func testNoAdvancePastTheLastEpisodeOrWhenCurrentIsNotInTheSeason() async throws {
        let fixture = SeasonQueueTransport()
        let (client, profile) = try await signedIn(fixture)
        for number in [3, 7] {
            let result = try await client.nextPlaybackEpisode(after: episode(number), forProfile: profile)
            XCTAssertNil(result)
        }
        let paths = await fixture.paths
        XCTAssertEqual(paths, ["/api/v2/catalog/items/season-imdb-tt901-1/episodes",
                               "/api/v2/catalog/series/series-imdb-tt901/seasons",
                               "/api/v2/catalog/items/season-imdb-tt901-1/episodes"])
    }

    func testInlineSpecialCarriesTheRegularSeasonScopeAcrossTheBoundary() async throws {
        let fixture = SeasonQueueTransport(crossesThroughSpecial: true)
        let (client, profile) = try await signedIn(fixture)
        let special = try await client.nextPlaybackEpisode(after: episode(3), forProfile: profile)
        XCTAssertEqual(special?.title.id, "episode-imdb-tt901-0-8")
        XCTAssertEqual(special?.scope.id, "season-imdb-tt901-1")
        let current = try XCTUnwrap(special)
        let next = try await client.nextPlaybackEpisode(after: current.title, in: current.scope, forProfile: profile)
        XCTAssertEqual(next?.title.id, "episode-imdb-tt901-2-2")
        XCTAssertEqual(next?.scope.id, "season-imdb-tt901-2")
        let paths = await fixture.paths
        XCTAssertEqual(paths, [
            "/api/v2/catalog/items/season-imdb-tt901-1/episodes",
            "/api/v2/catalog/items/episode-imdb-tt901-0-8",
            "/api/v2/catalog/items/season-imdb-tt901-1/episodes",
            "/api/v2/catalog/series/series-imdb-tt901/seasons",
            "/api/v2/catalog/items/season-imdb-tt901-2/episodes",
            "/api/v2/catalog/items/episode-imdb-tt901-2-2"
        ])
    }

    func testStandaloneSpecialUsesItsOwnSeasonAndCannotUseForeignSeasonRows() async throws {
        let fixture = SeasonQueueTransport(crossesThroughSpecial: true)
        let (client, profile) = try await signedIn(fixture)
        let current = try JSONDecoder().decode(SiloTitle.self, from: Data(
            #"{"content_id":"episode-imdb-tt901-0-8","title":"Special"}"#.utf8
        ))
        let next = try await client.nextPlaybackEpisode(after: current, forProfile: profile)
        XCTAssertEqual(next?.title.id, "episode-imdb-tt901-1-1")
        let paths = await fixture.paths
        XCTAssertEqual(paths, [
            "/api/v2/catalog/items/season-imdb-tt901-0/episodes",
            "/api/v2/catalog/series/series-imdb-tt901/seasons",
            "/api/v2/catalog/items/season-imdb-tt901-1/episodes",
            "/api/v2/catalog/items/episode-imdb-tt901-1-1"
        ])
    }

    func testDeniedImmediateSuccessorNeverSkipsToALaterEpisode() async throws {
        let fixture = SeasonQueueTransport(deniesEpisode: true)
        let (client, profile) = try await signedIn(fixture)
        do {
            _ = try await client.nextPlaybackEpisode(after: episode(1), forProfile: profile)
            XCTFail("A denied successor must stop the sequence.")
        } catch SiloClientError.http(403) {}
        let paths = await fixture.paths
        XCTAssertEqual(paths, ["/api/v2/catalog/items/season-imdb-tt901-1/episodes",
                               "/api/v2/catalog/items/episode-imdb-tt901-1-2"])
    }

    func testUnplayableOrWrongReturnedEpisodeCannotAdvance() async throws {
        for makesForeign in [true, false] {
            let fixture = SeasonQueueTransport(returnedParent: makesForeign ? "series-imdb-tt999" : "series-imdb-tt901",
                                               hasFile: makesForeign)
            let (client, profile) = try await signedIn(fixture)
            do {
                let result = try await client.nextPlaybackEpisode(after: episode(1), forProfile: profile)
                XCTAssertFalse(makesForeign, "The returned episode is from a different show.")
                XCTAssertNil(result)
            } catch SiloClientError.invalidResponse {
                XCTAssertTrue(makesForeign)
            }
            let paths = await fixture.paths
            XCTAssertFalse(paths.contains("/api/v2/catalog/items/episode-imdb-tt901-1-3"))
        }
    }

    func testLateSeasonReadCannotAdvanceAfterCloseOrProfileChange() async throws {
        for changesProfile in [false, true] {
            let fixture = SeasonQueueTransport(holdsSeason: true)
            let (client, profile) = try await signedIn(fixture)
            let current = try episode(1)
            let pending = Task { try await client.nextPlaybackEpisode(after: current, forProfile: profile) }
            await fixture.waitForSeason()
            if changesProfile {
                try await client.selectProfile(.init(id: "other", name: "Other", hasPIN: false,
                                                      isPrimary: false, isChild: false), pin: nil)
            } else {
                pending.cancel()
            }
            await fixture.releaseSeason()
            do {
                _ = try await pending.value
                XCTFail("Late results must not replace a closed or retired playback.")
            } catch is CancellationError {}
            let paths = await fixture.paths
            XCTAssertEqual(paths, ["/api/v2/catalog/items/season-imdb-tt901-1/episodes"])
        }
    }

    func testEpisodeBrowserFiltersForeignSubjectsAndOnlyRequestsAnAuthorizedPick() async throws {
        let fixture = SeasonQueueTransport()
        let (client, profile) = try await signedIn(fixture)
        let request = try XCTUnwrap(SiloEpisodeBrowserRequest(current: episode(1), seasonContext: nil, profile: profile))
        let choices = try await client.episodeBrowserEpisodes(in: request.scope, for: request)
        XCTAssertEqual(choices.map(\.id), ["episode-imdb-tt901-1-1", "episode-imdb-tt901-1-2", "episode-imdb-tt901-1-3"])

        for id in [request.currentID, "episode-imdb-tt999-1-2", "episode-imdb-tt901-1-7"] {
            let result = try await client.episodeBrowserSelection(id, in: request.scope, for: request)
            XCTAssertNil(result)
        }
        let next = try await client.episodeBrowserSelection("episode-imdb-tt901-1-2", in: request.scope, for: request)
        XCTAssertEqual(next?.title.positionSeconds, 5)
        XCTAssertEqual(next?.title.versions?.first?.id, "next-file")
        let paths = await fixture.paths
        XCTAssertEqual(paths, [
            "/api/v2/catalog/items/season-imdb-tt901-1/episodes",
            "/api/v2/catalog/items/season-imdb-tt901-1/episodes",
            "/api/v2/catalog/items/season-imdb-tt901-1/episodes",
            "/api/v2/catalog/items/episode-imdb-tt901-1-2"
        ])
    }

    func testEpisodeBrowserSelectionCancelledWhileRefreshingScopeCannotHydrateThePick() async throws {
        for changesProfile in [false, true] {
            let fixture = SeasonQueueTransport(holdsSeason: true)
            let (client, profile) = try await signedIn(fixture)
            let request = try XCTUnwrap(SiloEpisodeBrowserRequest(current: episode(1), seasonContext: nil, profile: profile))
            let pending = Task {
                try await client.episodeBrowserSelection("episode-imdb-tt901-1-2", in: request.scope, for: request)
            }
            await fixture.waitForSeason()
            if changesProfile {
                try await client.selectProfile(.init(id: "other", name: "Other", hasPIN: false,
                                                      isPrimary: false, isChild: false), pin: nil)
            } else {
                pending.cancel()
            }
            await fixture.releaseSeason()
            do {
                _ = try await pending.value
                XCTFail("A dismissed browser or retired profile cannot open another episode.")
            } catch is CancellationError {}
            let paths = await fixture.paths
            XCTAssertEqual(paths, ["/api/v2/catalog/items/season-imdb-tt901-1/episodes"])
        }
    }

    func testAuthorizedSuccessorCannotRequestPlaybackAfterTheViewerReturnsToTheSameProfile() async throws {
        let fixture = SeasonQueueTransport()
        let (client, previous) = try await signedIn(fixture)
        let next = try await client.nextPlaybackEpisode(after: episode(1), forProfile: previous)
        let successor = try XCTUnwrap(next)
        try await client.selectProfile(.init(id: "other", name: "Other", hasPIN: false,
                                              isPrimary: false, isChild: false), pin: nil)
        try await client.selectProfile(.init(id: "family", name: "Family", hasPIN: true,
                                              isPrimary: true, isChild: false), pin: "1234")
        let active = await client.activeProfile
        XCTAssertEqual(active?.id, previous.id)
        XCTAssertNotEqual(active, previous)
        do {
            _ = try await client.startPlayback(successor.title, startSeconds: 0, forProfile: previous)
            XCTFail("A frozen offer must never start in a new profile selection.")
        } catch is CancellationError {}
        let paths = await fixture.paths
        XCTAssertEqual(paths, [
            "/api/v2/catalog/items/season-imdb-tt901-1/episodes",
            "/api/v2/catalog/items/episode-imdb-tt901-1-2",
        ])
    }

    func testAutomaticHandoffRequiresAConfirmedStopWhenTheServerEndsASession() async throws {
        let fixture = SeasonQueueTransport()
        let (client, profile) = try await signedIn(fixture)
        let title = try JSONDecoder().decode(SiloTitle.self, from: Data(
            #"{"content_id":"episode-imdb-tt901-1-1","type":"episode","title":"Current","versions":[{"file_id":"current-file"}]}"#.utf8
        ))
        let playback = try await client.startPlayback(title, startSeconds: 0, forProfile: profile)
        do {
            try await playback.stop(playerSeconds: 18, requireConfirmedStop: true)
            XCTFail("An ended server session cannot authorize automatic playback of another episode.")
        } catch SiloClientError.http(410) {}
        let paths = await fixture.paths
        XCTAssertEqual(paths, ["/api/v2/playback/capabilities", "/api/v2/playback/start", "/api/v2/playback/current-session"])
    }

    private func episode(_ ordinal: Int) throws -> SiloTitle {
        try JSONDecoder().decode(SiloTitle.self, from: Data("""
        {"content_id":"episode-imdb-tt901-1-\(ordinal)","type":"episode","title":"Episode","series_id":"series-imdb-tt901",
         "season_number":1,"episode_number":\(ordinal)}
        """.utf8))
    }

    private func signedIn(_ fixture: SeasonQueueTransport) async throws -> (SiloClient, SiloClient.ProfileIdentity) {
        let client = SiloClient(baseURL: try XCTUnwrap(URL(string: "https://silo.example")), deviceID: "fixture") {
            try await fixture.answer($0)
        }
        _ = try await client.signIn(username: "viewer", password: "fixture")
        try await client.selectProfile(.init(id: "family", name: "Family", hasPIN: true, isPrimary: true, isChild: false), pin: "1234")
        let active = await client.activeProfile
        return (client, try XCTUnwrap(active))
    }
}

private actor SeasonQueueTransport {
    private(set) var paths: [String] = []
    private var held: CheckedContinuation<Void, Never>?
    private var arrived: CheckedContinuation<Void, Never>?
    let deniesEpisode: Bool
    let returnedParent: String
    let hasFile: Bool
    let holdsSeason: Bool
    let crossesThroughSpecial: Bool

    init(deniesEpisode: Bool = false, returnedParent: String = "series-imdb-tt901",
         hasFile: Bool = true, holdsSeason: Bool = false, crossesThroughSpecial: Bool = false) {
        self.deniesEpisode = deniesEpisode
        self.returnedParent = returnedParent
        self.hasFile = hasFile
        self.holdsSeason = holdsSeason
        self.crossesThroughSpecial = crossesThroughSpecial
    }

    func waitForSeason() async {
        if held != nil { return }
        await withCheckedContinuation { arrived = $0 }
    }

    func releaseSeason() {
        held?.resume()
        held = nil
    }

    func answer(_ request: URLRequest) async throws -> (Data, Int) {
        let url = try XCTUnwrap(request.url)
        switch url.path {
        case "/api/v2/auth/login":
            return json(#"{"access_token":"access","refresh_token":"refresh","expires_in":3600,"user":{"id":"viewer","username":"fixture"}}"#)
        case "/api/v2/profiles/family/verify-pin":
            return json(#"{"valid":true,"profile_token":"profile-proof"}"#)
        default:
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Token"), "profile-proof")
        }
        paths.append(url.path)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        switch url.path {
        case "/api/v2/playback/capabilities":
            return json(#"{"allowed":true,"protocol_versions":[3],"installation_id":"test-install"}"#)
        case "/api/v2/playback/start":
            return json(#"{"outcome":"playable","session_id":"current-session","playback_plan":{"delivery":"original_http","stream":{"url":"/api/v2/stream/current-session","container":"mp4"}}}"#)
        case "/api/v2/playback/current-session":
            XCTAssertEqual(request.httpMethod, "DELETE")
            return json(#"{"code":"playback_session_ended"}"#, status: 410)
        case "/api/v2/catalog/series/series-imdb-tt901/seasons":
            XCTAssertEqual(query, [.init(name: "image_size", value: "medium"), .init(name: "include_artwork", value: "true")])
            guard crossesThroughSpecial else { return json(#"{"items":[]}"#) }
            return json("""
            {"items":[{"content_id":"season-imdb-tt901-4","title":"Fourth"},
                      {"content_id":"season-imdb-tt999-1","title":"Foreign"},
                      {"content_id":"season-imdb-tt901-1","title":"First"},
                      {"content_id":"season-imdb-tt901-2","title":"Second"}]}
            """)
        case "/api/v2/catalog/items/season-imdb-tt901-0/episodes":
            return json(#"{"items":[{"content_id":"episode-imdb-tt901-0-8","title":"Standalone Special"}]}"#)
        case "/api/v2/catalog/items/season-imdb-tt901-2/episodes":
            return json("""
            {"items":[{"content_id":"episode-imdb-tt901-2-2","title":"Season Two Premiere","air_date":"2020-01-01"},
                      {"content_id":"episode-imdb-tt901-2-1","title":"Future Placeholder","air_date":"2099-01-01"}]}
            """)
        case "/api/v2/catalog/items/episode-imdb-tt901-0-8",
             "/api/v2/catalog/items/episode-imdb-tt901-1-1",
             "/api/v2/catalog/items/episode-imdb-tt901-2-2":
            XCTAssertEqual(query, [.init(name: "image_size", value: "large")])
            return json("""
            {"content_id":"\(url.lastPathComponent)","title":"Successor","versions":[{"file_id":"playable"}]}
            """)
        case "/api/v2/catalog/items/season-imdb-tt901-1/episodes":
            XCTAssertEqual(query, [.init(name: "image_size", value: "medium")])
            if holdsSeason {
                await withCheckedContinuation { continuation in
                    held = continuation
                    arrived?.resume()
                    arrived = nil
                }
            }
            if crossesThroughSpecial {
                return json("""
                {"items":[{"content_id":"episode-imdb-tt901-1-1","title":"Premiere"},
                          {"content_id":"episode-imdb-tt901-1-3","title":"Finale"},
                          {"content_id":"episode-imdb-tt901-0-8","title":"Inline Special"}]}
                """)
            }
            return json("""
            {"items":[{"content_id":"episode-imdb-tt901-1-1","title":"Current"},
                      {"content_id":"episode-imdb-tt901-1-1","title":"Duplicate"},
                      {"content_id":"episode-imdb-tt999-1-2","title":"Foreign"},
                      {"content_id":"episode-imdb-tt901-2-1","title":"Different Season"},
                      {"content_id":"episode-imdb-tt901-1-2","title":"Next"},
                      {"content_id":"episode-imdb-tt901-1-3","title":"Later"}]}
            """)
        case "/api/v2/catalog/items/episode-imdb-tt901-1-2":
            XCTAssertEqual(query, [.init(name: "image_size", value: "large")])
            if deniesEpisode { return json(#"{"code":"forbidden"}"#, status: 403) }
            let versions = hasFile ? #"{"file_id":"next-file"}"# : ""
            return json("""
            {"content_id":"episode-imdb-tt901-1-2","type":"episode","title":"Next","series_id":"\(returnedParent)",
             "season_number":1,"episode_number":2,"position_seconds":5,"versions":[\(versions)]}
            """)
        case "/api/v2/catalog/items/episode-imdb-tt901-1-2/versions":
            XCTAssertEqual(query, [.init(name: "image_size", value: "large")])
            return json(#"{"items":[]}"#)
        default:
            XCTFail("Unexpected season playback endpoint \(url.path).")
            throw URLError(.unsupportedURL)
        }
    }

    private func json(_ text: String, status: Int = 200) -> (Data, Int) { (Data(text.utf8), status) }
}

extension SiloSeasonQueueTests {
    func testSeasonPrimaryPlaybackResumesFirstUnwatchedAndReplaysFromZeroWhenComplete() async throws {
        for (fixtureMode, expectedMode, episodeNumber, start) in [
            (SeasonPrimaryTransport.Mode.unwatched, SiloSeasonPlaybackMode.play, 1, 0.0),
            (.mixed, .resume, 3, 4.25),
            (.completed, .replay, 1, 0.0),
        ] {
            let transport = SeasonPrimaryTransport(mode: fixtureMode)
            let (client, profile) = try await seasonPrimarySession(transport)
            let scope = SiloSeasonScope(seriesKey: "imdb-tt800", season: 1)
            let result = try await client.seasonPrimaryPlayback(in: scope, forProfile: profile)
            let selection = try XCTUnwrap(result)
            XCTAssertEqual(selection.mode, expectedMode)
            XCTAssertEqual(selection.episode.title.id, "episode-imdb-tt800-1-\(episodeNumber)")
            XCTAssertEqual(selection.episode.scope, scope)
            XCTAssertEqual(selection.startSeconds, start)
            let calls = await transport.calls
            XCTAssertEqual(calls, ["seasons", "episodes", "episode:\(episodeNumber)"])
        }
    }

    func testSeasonPrimaryPlaybackStopsAtMissingCanonicalSeasonOrDeniedExactEpisode() async throws {
        for (mode, expectedCalls) in [
            (SeasonPrimaryTransport.Mode.foreignSeason, ["seasons"]),
            (.denied, ["seasons", "episodes", "episode:3"]),
        ] {
            let transport = SeasonPrimaryTransport(mode: mode)
            let (client, profile) = try await seasonPrimarySession(transport)
            let scope = SiloSeasonScope(seriesKey: "imdb-tt800", season: 1)
            do {
                let result = try await client.seasonPrimaryPlayback(in: scope, forProfile: profile)
                XCTAssertNil(result)
            } catch SiloClientError.http(403) {
                XCTAssertEqual(mode, .denied)
            }
            let calls = await transport.calls
            XCTAssertEqual(calls, expectedCalls)
        }
    }

    private func seasonPrimarySession(_ transport: SeasonPrimaryTransport) async throws -> (SiloClient, SiloClient.ProfileIdentity) {
        let client = SiloClient(baseURL: try XCTUnwrap(URL(string: "https://silo.example")), deviceID: "fixture") {
            try await transport.answer($0)
        }
        _ = try await client.signIn(username: "fixture", password: "fixture")
        try await client.selectProfile(.init(id: "family", name: "Family", hasPIN: true, isPrimary: true, isChild: false), pin: "1234")
        let active = await client.activeProfile
        return (client, try XCTUnwrap(active))
    }
}

private actor SeasonPrimaryTransport {
    enum Mode: Equatable { case unwatched, mixed, completed, foreignSeason, denied }

    private let mode: Mode
    private(set) var calls: [String] = []

    init(mode: Mode) { self.mode = mode }

    func answer(_ request: URLRequest) throws -> (Data, Int) {
        let url = try XCTUnwrap(request.url)
        switch url.path {
        case "/api/v2/auth/login":
            return (Data(#"{"access_token":"access","refresh_token":"refresh","expires_in":3600,"user":{"id":"7","username":"fixture"}}"#.utf8), 200)
        case "/api/v2/profiles/family/verify-pin":
            return (Data(#"{"valid":true,"profile_token":"fixture-proof"}"#.utf8), 200)
        default:
            break
        }
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Token"), "fixture-proof")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-cache")

        let payload: [String: Any]
        switch url.path {
        case "/api/v2/catalog/series/series-imdb-tt800/seasons":
            calls.append("seasons")
            let parent = mode == .foreignSeason ? "tt999" : "tt800"
            payload = ["items": [["content_id": "season-imdb-\(parent)-1", "title": "Season 1", "season_number": 1]]]
        case "/api/v2/catalog/items/season-imdb-tt800-1/episodes":
            calls.append("episodes")
            payload = ["items": [episode(3), episode(1), episode(2, parent: "tt999")]]
        case "/api/v2/catalog/items/episode-imdb-tt800-1-3":
            calls.append("episode:3")
            if mode == .denied { return (Data(), 403) }
            payload = episode(3)
        case "/api/v2/catalog/items/episode-imdb-tt800-1-1":
            calls.append("episode:1")
            payload = episode(1)
        default:
            XCTFail("Unexpected season primary action endpoint \(url.path)")
            throw URLError(.unsupportedURL)
        }
        return (try JSONSerialization.data(withJSONObject: payload), 200)
    }

    private func episode(_ number: Int, parent: String = "tt800") -> [String: Any] {
        let played = mode == .completed || (number == 1 && mode != .unwatched)
        let position = number == 3 && mode != .unwatched ? 4.25 : 0
        return ["content_id": "episode-imdb-\(parent)-1-\(number)", "title": "Episode \(number)",
                "series_id": "series-imdb-\(parent)", "season_number": 1, "episode_number": number,
                "user_state": ["played": played, "position_seconds": position],
                "versions": [["file_id": "episode-\(number)-file"]]]
    }
}
