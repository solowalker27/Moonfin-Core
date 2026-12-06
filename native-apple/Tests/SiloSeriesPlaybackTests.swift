import Foundation
import XCTest
@testable import MoonfinNative

final class SiloSeriesPlaybackTests: XCTestCase {
    func testAdvertisedEpisodeKeepsExactIdentityAndResumePositionWithoutScanningSeasons() async throws {
        let fixture = SiloSeriesPlaybackTransport()
        let (client, profile) = try await signedIn(fixture)
        let series = try makeSeries(play: "episode-imdb-tt800-1-3")
        let selected = try await client.seriesNextEpisode(series, forProfile: profile)
        let episode = try XCTUnwrap(selected)
        XCTAssertEqual(episode.id, "episode-imdb-tt800-1-3")
        XCTAssertEqual(episode.positionSeconds, 4.25)
        let calls = await fixture.paths
        XCTAssertEqual(calls, ["/api/v2/catalog/items/episode-imdb-tt800-1-3"])
    }

    func testFirstEpisodeUsesTheEarliestOwnedRegularSeasonAndEpisode() async throws {
        let fixture = SiloSeriesPlaybackTransport()
        let (client, profile) = try await signedIn(fixture)
        let series = try makeSeries(play: "episode-imdb-tt800-1-3")
        let selected = try await client.seriesBeginningEpisode(series, forProfile: profile)
        XCTAssertEqual(selected?.id, "episode-imdb-tt800-1-1")
        XCTAssertEqual(selected?.positionSeconds, 9)
        let calls = await fixture.paths
        XCTAssertEqual(calls, [
            "/api/v2/catalog/series/series-imdb-tt800/seasons",
            "/api/v2/catalog/items/season-imdb-tt800-1/episodes",
            "/api/v2/catalog/items/episode-imdb-tt800-1-1",
        ])
    }

    func testAlreadyWatchedAndAbsentCandidatesDoNotBecomeNextEpisodes() async throws {
        let fixture = SiloSeriesPlaybackTransport(watched: true)
        let (client, profile) = try await signedIn(fixture)
        let watched = try await client.seriesNextEpisode(makeSeries(play: "episode-imdb-tt800-1-3"), forProfile: profile)
        XCTAssertNil(watched)
        let absent = try await client.seriesNextEpisode(makeSeries(), forProfile: profile)
        XCTAssertNil(absent)
        let calls = await fixture.paths
        XCTAssertEqual(calls, ["/api/v2/catalog/items/episode-imdb-tt800-1-3"])
    }

    func testForeignCandidatesAndDeniedDetailCannotStartAnotherEpisode() async throws {
        let fixture = SiloSeriesPlaybackTransport(denied: true)
        let (client, profile) = try await signedIn(fixture)
        do {
            _ = try await client.seriesNextEpisode(makeSeries(play: "episode-imdb-tt999-1-3"), forProfile: profile)
            XCTFail("A candidate from a different series is never opened.")
        } catch SiloClientError.invalidResponse {}
        do {
            _ = try await client.seriesNextEpisode(makeSeries(play: "episode-imdb-tt800-1-3"), forProfile: profile)
            XCTFail("Provider denial must not silently substitute another episode.")
        } catch SiloClientError.http(403) {}
        let calls = await fixture.paths
        XCTAssertEqual(calls, ["/api/v2/catalog/items/episode-imdb-tt800-1-3"])
    }

    func testWrongReturnedParentOrEpisodeIdentityIsRejected() async throws {
        for mismatch in ["series", "episode"] {
            let fixture = SiloSeriesPlaybackTransport(mismatch: mismatch)
            let (client, profile) = try await signedIn(fixture)
            do {
                _ = try await client.seriesNextEpisode(makeSeries(play: "episode-imdb-tt800-1-3"), forProfile: profile)
                XCTFail("The returned episode identity and series must match the authorized selection.")
            } catch SiloClientError.invalidResponse {}
        }
    }

    func testAChangedProfileCannotUseAHeldEpisodeOrStartAnAlreadyResolvedOne() async throws {
        let fixture = SiloSeriesPlaybackTransport(heldResponse: true)
        let (client, profile) = try await signedIn(fixture)
        let series = try makeSeries(play: "episode-imdb-tt800-1-3")
        let lookup = Task { try await client.seriesNextEpisode(series, forProfile: profile) }
        await fixture.waitForEpisode()
        try await client.selectProfile(.init(id: "other", name: "Other", hasPIN: false,
                                              isPrimary: false, isChild: false), pin: nil)
        await fixture.releaseEpisode()
        do {
            _ = try await lookup.value
            XCTFail("The retired profile must not publish an episode.")
        } catch is CancellationError {}
        let episode = try JSONDecoder().decode(SiloTitle.self, from: Data(
            #"{"content_id":"episode-imdb-tt800-1-3","type":"episode","title":"Episode","versions":[{"file_id":"fixture-file"}]}"#.utf8
        ))
        do {
            _ = try await client.startPlayback(episode, startSeconds: 4.25, forProfile: profile)
            XCTFail("A selected episode still belongs to the profile that authorized it.")
        } catch is CancellationError {}
        let calls = await fixture.paths
        XCTAssertEqual(calls, ["/api/v2/catalog/items/episode-imdb-tt800-1-3"])
    }

    private func makeSeries(play: String? = nil) throws -> SiloTitle {
        var object = ["content_id": "series-imdb-tt800", "type": "series", "title": "An authorized series"]
        object["play_content_id"] = play
        return try JSONDecoder().decode(SiloTitle.self, from: JSONEncoder().encode(object))
    }

    private func signedIn(_ fixture: SiloSeriesPlaybackTransport) async throws -> (SiloClient, SiloClient.ProfileIdentity) {
        let client = SiloClient(baseURL: try XCTUnwrap(URL(string: "https://silo.example")), deviceID: "fixture") {
            try await fixture.answer($0)
        }
        _ = try await client.signIn(username: "viewer", password: "fixture")
        try await client.selectProfile(.init(id: "family", name: "Family", hasPIN: true, isPrimary: true, isChild: false), pin: "1234")
        let active = await client.activeProfile
        return (client, try XCTUnwrap(active))
    }
}

private actor SiloSeriesPlaybackTransport {
    private(set) var paths: [String] = []
    private var held: CheckedContinuation<Void, Never>?
    private var arrived: CheckedContinuation<Void, Never>?
    let watched: Bool
    let denied: Bool
    let mismatch: String?
    let heldResponse: Bool

    init(watched: Bool = false, denied: Bool = false, mismatch: String? = nil, heldResponse: Bool = false) {
        self.watched = watched
        self.denied = denied
        self.mismatch = mismatch
        self.heldResponse = heldResponse
    }

    func waitForEpisode() async {
        if held != nil { return }
        await withCheckedContinuation { arrived = $0 }
    }

    func releaseEpisode() {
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
        case "/api/v2/catalog/series/series-imdb-tt800/seasons":
            XCTAssertEqual(Set(query ?? []), [.init(name: "image_size", value: "medium"), .init(name: "include_artwork", value: "true")])
            return json("""
            {"items":[{"content_id":"season-imdb-tt999-1","title":"Foreign","season_number":1},
                      {"content_id":"season-imdb-tt800-0","title":"Specials","season_number":0},
                      {"content_id":"season-imdb-tt800-2","title":"Season 2","season_number":2},
                      {"content_id":"season-imdb-tt800-1","title":"Season 1","season_number":1}]}
            """)
        case "/api/v2/catalog/items/season-imdb-tt800-1/episodes":
            XCTAssertEqual(query, [.init(name: "image_size", value: "medium")])
            return json("""
            {"items":[{"content_id":"episode-imdb-tt999-1-1","title":"Foreign","season_number":1,"episode_number":1},
                      {"content_id":"episode-imdb-tt800-1-3","title":"Third","season_number":1,"episode_number":3},
                      {"content_id":"episode-imdb-tt800-1-1","title":"First","season_number":1,"episode_number":1}]}
            """)
        case "/api/v2/catalog/items/episode-imdb-tt800-1-1":
            XCTAssertEqual(query, [.init(name: "image_size", value: "large")])
            return json(#"{"content_id":"episode-imdb-tt800-1-1","type":"episode","title":"First","series_id":"series-imdb-tt800","position_seconds":9,"versions":[{"file_id":"first-file"}]}"#)
        case "/api/v2/catalog/items/episode-imdb-tt800-1-3":
            XCTAssertEqual(query, [.init(name: "image_size", value: "large")])
            if heldResponse {
                await withCheckedContinuation { continuation in
                    held = continuation
                    arrived?.resume()
                    arrived = nil
                }
            }
            if denied { return json(#"{"code":"forbidden"}"#, status: 403) }
            let identifier = mismatch == "episode" ? "episode-imdb-tt800-1-2" : "episode-imdb-tt800-1-3"
            let parent = mismatch == "series" ? "series-imdb-tt999" : "series-imdb-tt800"
            return json("""
            {"content_id":"\(identifier)","type":"episode","title":"Episode","series_id":"\(parent)",
             "user_state":{"played":\(watched),"position_seconds":4.25},"versions":[{"file_id":"resume-file"}]}
            """)
        default:
            XCTFail("Unexpected series playback endpoint \(url.path).")
            throw URLError(.unsupportedURL)
        }
    }

    private func json(_ text: String, status: Int = 200) -> (Data, Int) { (Data(text.utf8), status) }
}
