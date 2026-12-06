import Foundation
import XCTest
@testable import MoonfinNative

final class SiloSeasonQueueTests: XCTestCase {
    func testNextRequiresCurrentSeasonMembershipAndHydratesTheExactEpisode() async throws {
        let fixture = SeasonQueueTransport()
        let (client, profile) = try await signedIn(fixture)
        let result = try await client.nextSeasonEpisode(after: episode(1), forProfile: profile)
        XCTAssertEqual(result?.id, "episode-imdb-tt901-1-2")
        XCTAssertEqual(result?.versions?.first?.id, "next-file")
        XCTAssertEqual(result?.positionSeconds, 5)
        let paths = await fixture.paths
        XCTAssertEqual(paths, ["/api/v2/catalog/items/season-imdb-tt901-1/episodes",
                               "/api/v2/catalog/items/episode-imdb-tt901-1-2"])
    }

    func testNoAdvancePastTheLastEpisodeOrWhenCurrentIsNotInTheSeason() async throws {
        let fixture = SeasonQueueTransport()
        let (client, profile) = try await signedIn(fixture)
        for number in [3, 7] {
            let result = try await client.nextSeasonEpisode(after: episode(number), forProfile: profile)
            XCTAssertNil(result)
        }
        let paths = await fixture.paths
        XCTAssertEqual(paths, Array(repeating: "/api/v2/catalog/items/season-imdb-tt901-1/episodes", count: 2))
    }

    func testDeniedImmediateSuccessorNeverSkipsToALaterEpisode() async throws {
        let fixture = SeasonQueueTransport(deniesEpisode: true)
        let (client, profile) = try await signedIn(fixture)
        do {
            _ = try await client.nextSeasonEpisode(after: episode(1), forProfile: profile)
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
                let result = try await client.nextSeasonEpisode(after: episode(1), forProfile: profile)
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
            let pending = Task { try await client.nextSeasonEpisode(after: current, forProfile: profile) }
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

    init(deniesEpisode: Bool = false, returnedParent: String = "series-imdb-tt901",
         hasFile: Bool = true, holdsSeason: Bool = false) {
        self.deniesEpisode = deniesEpisode
        self.returnedParent = returnedParent
        self.hasFile = hasFile
        self.holdsSeason = holdsSeason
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
        case "/api/v2/catalog/items/season-imdb-tt901-1/episodes":
            XCTAssertEqual(query, [.init(name: "image_size", value: "medium")])
            if holdsSeason {
                await withCheckedContinuation { continuation in
                    held = continuation
                    arrived?.resume()
                    arrived = nil
                }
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
