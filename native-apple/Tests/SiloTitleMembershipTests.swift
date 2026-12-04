import Foundation
import XCTest
@testable import MoonfinNative

final class SiloTitleMembershipTests: XCTestCase {
    func testExactContainsQueryUsesOnlyConfirmedPersonalRows() async throws {
        let fixture = SiloTitleMembershipTransport()
        let (client, profile) = try await signedIn(fixture)
        let titleID = "movie-a+b/c&d"
        let results = try await client.collectionsContainingTitle(titleID, forProfile: profile)
        XCTAssertEqual(results.map(\.name), ["Movie Club", "Legacy Collection"])
        XCTAssertEqual(results.map(\.id), [
            .init(scope: .personal, providerID: "owned"),
            .init(scope: .personal, providerID: "legacy"),
        ])
        let requests = await fixture.lookups
        XCTAssertEqual(requests, ["contains_item=movie-a%2Bb/c%26d"])
    }

    func testForeignLibraryEnvelopeCannotProducePersonalMemberships() async throws {
        let fixture = SiloTitleMembershipTransport(foreignEnvelope: true)
        let (client, profile) = try await signedIn(fixture)
        do {
            _ = try await client.collectionsContainingTitle("movie-a", forProfile: profile)
            XCTFail("Library responses cannot be relabeled as personal memberships.")
        } catch SiloClientError.invalidResponse {}
    }

    func testHeldLookupCannotPublishAfterProfileChangeOrLeavingTheTitle() async throws {
        for changesProfile in [true, false] {
            let fixture = SiloTitleMembershipTransport(holdsResponse: true)
            let (client, profile) = try await signedIn(fixture)
            let lookup = Task { try await client.collectionsContainingTitle("movie-a", forProfile: profile) }
            await fixture.waitForLookup()
            if changesProfile {
                try await client.selectProfile(.init(id: "other", name: "Other", hasPIN: false,
                                                      isPrimary: false, isChild: false), pin: nil)
            } else {
                lookup.cancel()
            }
            await fixture.completeLookup()
            do {
                _ = try await lookup.value
                XCTFail("Leaving the title or profile must discard a held lookup.")
            } catch is CancellationError {}
        }
    }

    func testAnUnavailableMembershipQueryDoesNotInterruptTheTitleRequest() async throws {
        let fixture = SiloTitleMembershipTransport(collectionsAvailable: false)
        let (client, profile) = try await signedIn(fixture)
        let summary = try JSONDecoder().decode(SiloTitle.self, from: Data(#"{"content_id":"movie-a","type":"movie","title":"Film"}"#.utf8))
        async let detail = client.detail(summary, forProfile: profile)
        do {
            _ = try await client.collectionsContainingTitle(summary.id, forProfile: profile)
            XCTFail("The view needs to know when to hide this optional shelf.")
        } catch SiloClientError.http(503) {}
        let loaded = try await detail
        XCTAssertEqual(loaded.id, summary.id)
        XCTAssertEqual(loaded.overview, "Authorized details.")
    }

    private func signedIn(_ fixture: SiloTitleMembershipTransport) async throws -> (SiloClient, SiloClient.ProfileIdentity) {
        let client = SiloClient(baseURL: try XCTUnwrap(URL(string: "https://silo.example")), deviceID: "fixture") {
            try await fixture.answer($0)
        }
        _ = try await client.signIn(username: "viewer", password: "fixture")
        try await client.selectProfile(.init(id: "family", name: "Family", hasPIN: true, isPrimary: true, isChild: false), pin: "1234")
        let active = await client.activeProfile
        return (client, try XCTUnwrap(active))
    }
}

private actor SiloTitleMembershipTransport {
    private(set) var lookups: [String] = []
    private var held: CheckedContinuation<Void, Never>?
    private var arrived: CheckedContinuation<Void, Never>?
    private let foreignEnvelope: Bool
    private let holdsResponse: Bool
    private let collectionsAvailable: Bool

    init(foreignEnvelope: Bool = false, holdsResponse: Bool = false, collectionsAvailable: Bool = true) {
        self.foreignEnvelope = foreignEnvelope
        self.holdsResponse = holdsResponse
        self.collectionsAvailable = collectionsAvailable
    }

    func waitForLookup() async {
        if held != nil { return }
        await withCheckedContinuation { arrived = $0 }
    }

    func completeLookup() {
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
            XCTAssertEqual(request.httpMethod, "GET")
        }
        switch url.path {
        case "/api/v2/collections":
            let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
            XCTAssertEqual(query.queryItems?.map(\.name), ["contains_item"])
            lookups.append(try XCTUnwrap(query.percentEncodedQuery))
            if holdsResponse {
                await withCheckedContinuation { continuation in
                    held = continuation
                    arrived?.resume()
                    arrived = nil
                }
            }
            if !collectionsAvailable { return json("{}", status: 503) }
            return json("""
            {\(foreignEnvelope ? #""library_id":1,"# : "")"items":[
              {"id":"owned","name":"Foreign Duplicate","contains":true,"creator_profile_id":"other"},
              {"id":"owned","name":"Movie Club","contains":true,"creator_profile_id":"family"},
              {"id":"owned","name":"Duplicate","contains":true,"creator_profile_id":"family"},
              {"id":"legacy","name":"Legacy Collection","contains":true},
              {"id":"malformed-owner","name":"Malformed Owner","contains":true,"creator_profile_id":[]},
              {"id":"shared","name":"Shared","contains":true,"creator_profile_id":"other"},
              {"id":"curated","name":"Curated","contains":true,"library_id":1},
              {"id":"false","name":"False","contains":false},
              {"id":"text","name":"Inexact Flag","contains":"true"},
              {"id":"missing","name":"Missing Flag"},
              {"name":"Missing Identity","contains":true}
            ]}
            """)
        case "/api/v2/catalog/items/movie-a":
            return json(#"{"content_id":"movie-a","type":"movie","title":"Film","overview":"Authorized details."}"#)
        default:
            XCTFail("Unexpected Silo membership request \(url.path).")
            throw URLError(.unsupportedURL)
        }
    }

    private func json(_ text: String, status: Int = 200) -> (Data, Int) { (Data(text.utf8), status) }
}
