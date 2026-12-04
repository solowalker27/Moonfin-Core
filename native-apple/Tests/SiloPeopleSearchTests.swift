import Foundation
import XCTest
@testable import MoonfinNative

final class SiloPeopleSearchTests: XCTestCase {
    func testSearchTrimsTextClampsLimitUsesAdvertisedScopeAndKeepsProviderOrder() async throws {
        let fixture = SiloPeopleSearchTransport(capabilities: #"{"allowed":true,"state":"available","people_media_scope":true,"video_with_episodes_scope":true}"#)
        let (client, profile) = try await signedIn(fixture)
        let people = try await client.searchPeople("  alex  ", limit: 500, forProfile: profile)
        XCTAssertEqual(people.map(\.id), ["3", "2"])
        XCTAssertEqual(people.map(\.name), ["Zoe Vale", "Alex Fern"])
        let queries = await fixture.peopleQueries
        XCTAssertEqual(queries, [["q": "alex", "limit": "100", "media_scope": "video_with_episodes"]])
    }

    func testBlankAndOlderProvidersUseOnlyTheirSupportedQueryFields() async throws {
        for (capabilities, expected) in [
            (#"{"allowed":true,"state":"available","people_media_scope":true}"#, ["media_scope": "video"]),
            (#"{"allowed":true,"state":"available","video_with_episodes_scope":true}"#, [:]),
            (nil, [:]),
        ] as [(String?, [String: String])] {
            let fixture = SiloPeopleSearchTransport(capabilities: capabilities)
            let (client, profile) = try await signedIn(fixture)
            _ = try await client.searchPeople("   ", forProfile: profile)
            let queries = await fixture.peopleQueries
            XCTAssertEqual(queries, [expected])
        }
    }

    func testDeniedOrDisabledCapabilitiesNeverRequestPeople() async throws {
        for denied in [#"{"allowed":false,"state":"available","people_media_scope":true}"#,
                       #"{"allowed":true,"state":"disabled","people_media_scope":true}"#] {
            let fixture = SiloPeopleSearchTransport(capabilities: denied)
            let (client, profile) = try await signedIn(fixture)
            do {
                _ = try await client.searchPeople("alex", forProfile: profile)
                XCTFail("An unavailable profile must not send a People search query.")
            } catch SiloClientError.searchUnavailable {}
            let requests = await fixture.peopleQueries
            XCTAssertTrue(requests.isEmpty)
        }
    }

    func testUnavailablePeopleRouteDoesNotDisableTheSameProfilesTitleSearch() async throws {
        let fixture = SiloPeopleSearchTransport(peopleStatus: 404)
        let (client, profile) = try await signedIn(fixture)
        do {
            _ = try await client.searchPeople("alex", forProfile: profile)
            XCTFail("The independent People route is unavailable in this fixture.")
        } catch SiloClientError.searchUnavailable {}
        let titles = try await client.catalog(search: "alex", forProfile: profile)
        XCTAssertEqual(titles.items.map(\.id), ["movie-alex"])
        let queries = await fixture.titleQueries
        XCTAssertEqual(queries, [["q": "alex", "type": "video", "image_size": "medium", "limit": "100"]])
    }

    func testCancelledSearchOrRetiredProfileDiscardsAnInflightResult() async throws {
        for changesProfile in [false, true] {
            let fixture = SiloPeopleSearchTransport()
            let (client, profile) = try await signedIn(fixture)
            let pending = Task { try await client.searchPeople("hold", forProfile: profile) }
            await fixture.waitForHeldRequest()
            if changesProfile {
                try await client.selectProfile(.init(id: "other", name: "Other", hasPIN: false,
                                                      isPrimary: false, isChild: false), pin: nil)
            } else {
                pending.cancel()
            }
            await fixture.releaseHeldRequest()
            do {
                _ = try await pending.value
                XCTFail("An out-of-date search must not return provider results.")
            } catch is CancellationError {}
        }
    }

    private func signedIn(_ fixture: SiloPeopleSearchTransport) async throws -> (SiloClient, SiloClient.ProfileIdentity) {
        let client = SiloClient(baseURL: try XCTUnwrap(URL(string: "https://silo.example/root")), deviceID: "fixture") {
            try await fixture.answer($0)
        }
        _ = try await client.signIn(username: "fixture", password: "fixture")
        try await client.selectProfile(.init(id: "family", name: "Family", hasPIN: true, isPrimary: true, isChild: false), pin: "1234")
        let active = await client.activeProfile
        return (client, try XCTUnwrap(active))
    }
}

private actor SiloPeopleSearchTransport {
    let capabilities: String?
    let peopleStatus: Int
    private(set) var peopleQueries: [[String: String]] = []
    private(set) var titleQueries: [[String: String]] = []
    private var release: CheckedContinuation<Void, Never>?
    private var arrival: CheckedContinuation<Void, Never>?

    init(capabilities: String? = #"{"allowed":true,"state":"available"}"#, peopleStatus: Int = 200) {
        self.capabilities = capabilities
        self.peopleStatus = peopleStatus
    }

    func waitForHeldRequest() async {
        if release != nil { return }
        await withCheckedContinuation { arrival = $0 }
    }

    func releaseHeldRequest() {
        release?.resume()
        release = nil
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
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let fields = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
        switch url.path {
        case "/root/api/v2/catalog/search/capabilities":
            return json(capabilities ?? "{}", status: capabilities == nil ? 404 : 200)
        case "/root/api/v2/catalog/people":
            peopleQueries.append(fields)
            if fields["q"] == "hold" {
                await withCheckedContinuation { continuation in
                    release = continuation
                    arrival?.resume()
                    arrival = nil
                }
            }
            return json(#"{"items":[{"id":3,"name":"Zoe Vale"},{"id":"2","name":"Alex Fern"},{"name":"Invalid"},{"id":"3","name":"Duplicate"},"broken"]}"#,
                        status: peopleStatus)
        case "/root/api/v2/catalog":
            titleQueries.append(fields)
            return json(#"{"items":[{"content_id":"movie-alex","type":"movie","title":"Alex Voyage"}],"page":{"has_more":false}}"#)
        default:
            XCTFail("Unexpected Silo search request \(url.path)")
            throw URLError(.unsupportedURL)
        }
    }

    private func json(_ value: String, status: Int = 200) -> (Data, Int) { (Data(value.utf8), status) }
}
