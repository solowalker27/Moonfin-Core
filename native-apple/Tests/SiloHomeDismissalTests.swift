import Foundation
import XCTest
@testable import MoonfinNative

final class SiloHomeDismissalTests: XCTestCase {
    func testContinueWatchingUsesTheExactTimestampAndLooksUpAnUnstampedCard() async throws {
        let fixture = SiloHomeDismissalTransport()
        let (client, profile) = try await signedIn(fixture)
        let exact = "2026-10-14T20:15:00.125+02:00"
        let movie = try title(#"{"content_id":"movie-a","type":"movie","title":"Film","progress_updated_at":"\#(exact)"}"#)
        try await client.dismissHomeTitle(movie, from: .continueWatching, forProfile: profile)
        let episode = try title(#"{"content_id":"episode-imdb-tt42-1-2","type":"episode","title":"Episode"}"#)
        try await client.dismissHomeTitle(episode, from: .continueWatching, forProfile: profile)
        let requests = await fixture.requests
        XCTAssertEqual(requests, [
            .init(method: "PUT", path: "/api/v2/home/dismissals/continue_watching/movie-a", values: ["progress_updated_at": exact]),
            .init(method: "GET", path: "/api/v2/home/layout"),
            .init(method: "GET", path: "/api/v2/home/sections/watch/items"),
            .init(method: "PUT", path: "/api/v2/home/dismissals/continue_watching/episode-imdb-tt42-1-2",
                  values: ["progress_updated_at": "2026-10-12T18:00:00.123456Z"]),
        ])
    }

    func testNextUpKeepsTheExactEpisodeAndSeriesAndCanDeriveAKnownEpisodeID() async throws {
        let fixture = SiloHomeDismissalTransport()
        let (client, profile) = try await signedIn(fixture)
        let explicit = try title(#"{"content_id":"episode-imdb-tt42-1-2","type":"episode","title":"Episode","series_id":"series-imdb-tt42"}"#)
        let legacy = try title(#"{"content_id":"episode-tmdb-321-0-7","type":"episode","title":"Special"}"#)
        try await client.dismissHomeTitle(explicit, from: .nextUp, forProfile: profile)
        try await client.dismissHomeTitle(legacy, from: .nextUp, forProfile: profile)
        let requests = await fixture.requests
        XCTAssertEqual(requests, [
            .init(method: "PUT", path: "/api/v2/home/dismissals/next_up/episode-imdb-tt42-1-2", values: ["series_id": "series-imdb-tt42"]),
            .init(method: "PUT", path: "/api/v2/home/dismissals/next_up/episode-tmdb-321-0-7", values: ["series_id": "series-tmdb-321"]),
        ])
    }

    func testMalformedDatesWrongSeriesAndIrrelevantHomeCardsDoNotWrite() async throws {
        let fixture = SiloHomeDismissalTransport()
        let (client, profile) = try await signedIn(fixture)
        for stamp in ["wrong date", "2026-02-30T08:09:00Z", "2026-11-19T08:09:00Z junk"] {
            let item = try title(#"{"content_id":"movie-a","type":"movie","title":"Film","progress_updated_at":"\#(stamp)"}"#)
            do {
                try await client.dismissHomeTitle(item, from: .continueWatching, forProfile: profile)
                XCTFail("A malformed timestamp must never be used for a dismissal.")
            } catch SiloClientError.homeDismissalUnavailable {}
        }
        let unknown = try title(#"{"content_id":"movie-unlisted","type":"movie","title":"Film"}"#)
        let wrongSeries = try title(#"{"content_id":"episode-imdb-tt42-1-2","type":"episode","title":"Episode","series_id":"series-imdb-tt99"}"#)
        for (item, lane) in [(unknown, SiloHomeDismissal.continueWatching), (wrongSeries, .nextUp), (unknown, .nextUp)] {
            do {
                try await client.dismissHomeTitle(item, from: lane, forProfile: profile)
                XCTFail("No dismissal is allowed without the corresponding Home card and series context.")
            } catch SiloClientError.homeDismissalUnavailable {}
        }
        let writes = await fixture.requests.filter { $0.method != "GET" }
        XCTAssertTrue(writes.isEmpty)
    }

    func testStaleProviderConflictIsNotRetriedWithNewProgress() async throws {
        let fixture = SiloHomeDismissalTransport(writeStatus: 409)
        let (client, profile) = try await signedIn(fixture)
        let movie = try title(#"{"content_id":"movie-a","type":"movie","title":"Film","progress_updated_at":"2026-10-14T20:15:00Z"}"#)
        do {
            try await client.dismissHomeTitle(movie, from: .continueWatching, forProfile: profile)
            XCTFail("Stale progress needs a fresh explicit user action.")
        } catch SiloClientError.http(409) {}
        let requests = await fixture.requests
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.values, ["progress_updated_at": "2026-10-14T20:15:00Z"])
    }

    func testAChangedProfileCannotDismissARetiredHomeCard() async throws {
        let fixture = SiloHomeDismissalTransport()
        let (client, oldProfile) = try await signedIn(fixture)
        try await client.selectProfile(.init(id: "other", name: "Other", hasPIN: false,
                                              isPrimary: false, isChild: false), pin: nil)
        let movie = try title(#"{"content_id":"movie-a","type":"movie","title":"Film","progress_updated_at":"2026-10-14T20:15:00Z"}"#)
        do {
            try await client.dismissHomeTitle(movie, from: .continueWatching, forProfile: oldProfile)
            XCTFail("A retired profile context must not dismiss the new profile's copy of a card.")
        } catch is CancellationError {}
        let requests = await fixture.requests
        XCTAssertTrue(requests.isEmpty)
    }

    private func title(_ json: String) throws -> SiloTitle {
        try JSONDecoder().decode(SiloTitle.self, from: Data(json.utf8))
    }

    private func signedIn(_ fixture: SiloHomeDismissalTransport) async throws -> (SiloClient, SiloClient.ProfileIdentity) {
        let client = SiloClient(baseURL: try XCTUnwrap(URL(string: "https://silo.example")), deviceID: "fixture") {
            try await fixture.answer($0)
        }
        _ = try await client.signIn(username: "viewer", password: "fixture")
        try await client.selectProfile(.init(id: "family", name: "Family", hasPIN: true, isPrimary: true, isChild: false), pin: "1234")
        let active = await client.activeProfile
        return (client, try XCTUnwrap(active))
    }
}

private actor SiloHomeDismissalTransport {
    struct Request: Equatable {
        let method: String
        let path: String
        var values: [String: String]? = nil
    }

    private(set) var requests: [Request] = []
    let writeStatus: Int

    init(writeStatus: Int = 204) { self.writeStatus = writeStatus }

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
        let values = try request.httpBody.map { try JSONDecoder().decode([String: String].self, from: $0) }
        requests.append(.init(method: try XCTUnwrap(request.httpMethod), path: url.path, values: values))
        switch url.path {
        case "/api/v2/home/layout":
            return json(#"{"sections":[{"id":"watch","section_type":"continue_watching"},{"id":"gems","section_type":"hidden_gems"}]}"#)
        case "/api/v2/home/sections/watch/items":
            return json("""
            {"items":[
              {"content_id":"movie-unlisted","type":"movie","title":"Other Shelf","item_source":"next_up","progress_updated_at":"2026-10-14T20:15:00Z"},
              {"content_id":"episode-imdb-tt42-1-2","type":"episode","title":"Episode","progress_updated_at":"2026-10-12T18:00:00.123456Z"}
            ]}
            """)
        default:
            XCTAssertTrue(url.path.hasPrefix("/api/v2/home/dismissals/"))
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertNil(url.query())
            return json("{}", status: writeStatus)
        }
    }

    private func json(_ text: String, status: Int = 200) -> (Data, Int) { (Data(text.utf8), status) }
}
