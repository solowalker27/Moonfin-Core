import Foundation
import XCTest
@testable import MoonfinNative

final class SiloSimilarTests: XCTestCase {
    func testUsesExactEncodedSourceLimitAndAuthorizedPlayableCardsInProviderOrder() async throws {
        let fixture = SiloSimilarTransport()
        let (client, profile) = try await signedIn(fixture)
        let matches = try await client.similarTitles(to: "movie:source/v1", forProfile: profile)
        XCTAssertEqual(matches.map(\.id), ["movie-recommended", "series-credited", "episode-recurring", "season-credited"])
        XCTAssertEqual(matches.map(\.title), ["Related Feature", "Related Series", "Related Episode", "Related Season"])
        let requests = await fixture.requests
        XCTAssertEqual(requests, [.init(path: "/root/api/v2/recommendations/similar/movie%3Asource%2Fv1", limit: "20")])
    }

    func testAbsentOrExhaustedRecommendationsReturnAnEmptySection() async throws {
        for (id, limit, expectedLimit) in [("unavailable", 60, "50"), ("empty", 0, "1")] {
            let fixture = SiloSimilarTransport()
            let (client, profile) = try await signedIn(fixture)
            let matches = try await client.similarTitles(to: id, limit: limit, forProfile: profile)
            XCTAssertTrue(matches.isEmpty)
            let requests = await fixture.requests
            XCTAssertEqual(requests, [.init(path: "/root/api/v2/recommendations/similar/\(id)", limit: expectedLimit)])
        }
    }

    func testRetiredProfileOrNavigationCancelsHeldRecommendationResult() async throws {
        for changesProfile in [false, true] {
            let fixture = SiloSimilarTransport()
            let (client, profile) = try await signedIn(fixture)
            let task = Task { try await client.similarTitles(to: "held-source", forProfile: profile) }
            await fixture.waitForHeldRequest()
            if changesProfile {
                try await client.selectProfile(.init(id: "other", name: "Other", hasPIN: false,
                                                      isPrimary: false, isChild: false), pin: nil)
            } else {
                task.cancel()
            }
            await fixture.releaseHeldRequest()
            do {
                _ = try await task.value
                XCTFail("A canceled title or profile must not receive recommendations.")
            } catch is CancellationError {}
        }
    }

    private func signedIn(_ fixture: SiloSimilarTransport) async throws -> (SiloClient, SiloClient.ProfileIdentity) {
        let client = SiloClient(baseURL: try XCTUnwrap(URL(string: "https://silo.example/root")), deviceID: "fixture") {
            try await fixture.answer($0)
        }
        _ = try await client.signIn(username: "fixture", password: "fixture")
        try await client.selectProfile(.init(id: "family", name: "Family", hasPIN: true, isPrimary: true, isChild: false), pin: "1234")
        let active = await client.activeProfile
        return (client, try XCTUnwrap(active))
    }
}

private actor SiloSimilarTransport {
    struct Query: Equatable {
        let path: String
        let limit: String?
    }

    private(set) var requests: [Query] = []
    private var hold: CheckedContinuation<Void, Never>?
    private var arrival: CheckedContinuation<Void, Never>?

    func waitForHeldRequest() async {
        if hold != nil { return }
        await withCheckedContinuation { arrival = $0 }
    }

    func releaseHeldRequest() {
        hold?.resume()
        hold = nil
    }

    func answer(_ request: URLRequest) async throws -> (Data, Int) {
        let url = try XCTUnwrap(request.url)
        switch url.path {
        case "/root/api/v2/auth/login":
            return json(#"{"access_token":"access","refresh_token":"refresh","expires_in":3600,"user":{"id":"viewer","username":"fixture"}}"#)
        case "/root/api/v2/profiles/family/verify-pin":
            return json(#"{"valid":true,"profile_token":"fixture-proof"}"#)
        default:
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Token"), "fixture-proof")
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.percentEncodedPath.hasPrefix("/root/api/v2/recommendations/similar/") else {
            XCTFail("Unexpected Silo route \(url.path)")
            throw URLError(.unsupportedURL)
        }
        XCTAssertEqual(components.queryItems?.map(\.name), ["limit"])
        requests.append(Query(path: components.percentEncodedPath, limit: components.queryItems?.first?.value))
        switch components.percentEncodedPath.split(separator: "/").last {
        case "unavailable":
            return json("{}", status: 404)
        case "empty":
            return json(#"{"items":[]}"#)
        case "held-source":
            await withCheckedContinuation { continuation in
                hold = continuation
                arrival?.resume()
                arrival = nil
            }
            return json(Self.cards)
        default:
            return json(Self.cards)
        }
    }

    private static let cards = """
    {"items":[
      {"content_id":"movie:source/v1","type":"movie","title":"Same Film"},
      {"content_id":"audiobook-fixture","type":"audiobook","title":"Unsupported Book"},
      {"content_id":"movie-recommended","type":"movie","title":"Related Feature"},
      {"content_id":"movie-recommended","type":"movie","title":"Duplicate Feature"},
      {"content_id":"series-credited","type":"series","title":"Related Series"},
      "bad row",
      {"content_id":"episode-recurring","type":"episode","title":"Related Episode"},
      {"content_id":"season-credited","type":"season","title":"Related Season"}
    ]}
    """

    private func json(_ value: String, status: Int = 200) -> (Data, Int) { (Data(value.utf8), status) }
}
