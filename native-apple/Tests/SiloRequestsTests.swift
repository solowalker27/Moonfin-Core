import XCTest
@testable import MoonfinNative

final class SiloRequestsTests: XCTestCase {
    func testSearchUsesAuthorizedProfileAndTypedTitleIdentity() async throws {
        let transport = SiloRequestsTransport()
        let (client, profile) = try await signedIn(transport)
        let available = try await client.requestsAvailable(forProfile: profile)
        XCTAssertTrue(available)

        let first = try await client.searchRequests("Heat & Smoke", page: 1, forProfile: profile)
        XCTAssertEqual(first.items.map(\.title), ["Heat", "Heat: The Series"])
        XCTAssertEqual(first.items.map(\.id.kind), [.movie, .series])
        XCTAssertEqual(first.items.map(\.id.tmdbID), [949, 949])
        XCTAssertEqual(first.nextPage, 2)
        XCTAssertEqual(first.items[1].requestStatus, .pending)
        let second = try await client.searchRequests("Heat & Smoke", page: 2, forProfile: profile)
        XCTAssertEqual(second.items.map(\.title), ["Other Heat"])
        XCTAssertNil(second.nextPage)
        let series = try await client.requestTitle(first.items[1].id, forProfile: profile)
        XCTAssertEqual(series.id, first.items[1].id)
        XCTAssertEqual(series.overview, "Details of the exact series.")
        let calls = await transport.calls
        XCTAssertEqual(calls, ["status", "status", "search:1", "status", "search:2", "status", "detail:series:949"])
    }

    func testDisabledOrDeniedRequestsStopBeforeReadingTitles() async throws {
        for response in [
            #"{"requests_enabled":false,"allowed":true}"#,
            #"{"requests_enabled":true,"allowed":false}"#,
        ] {
            let transport = SiloRequestsTransport(status: response)
            let (client, profile) = try await signedIn(transport)
            let available = try await client.requestsAvailable(forProfile: profile)
            XCTAssertFalse(available)
            do {
                _ = try await client.searchRequests("Heat & Smoke", page: 1, forProfile: profile)
                XCTFail("An unavailable profile must remain outside Requests.")
            } catch SiloClientError.http(403) {}
            let calls = await transport.calls
            XCTAssertEqual(calls, ["status", "status"])
        }
    }

    func testDetailRejectsAnotherMediaKindAndChecksRevocationBeforeReading() async throws {
        let transport = SiloRequestsTransport(wrongDetail: true)
        let (client, profile) = try await signedIn(transport)
        let series = try await client.searchRequests("Heat & Smoke", page: 1, forProfile: profile).items[1]
        do {
            _ = try await client.requestTitle(series.id, forProfile: profile)
            XCTFail("A movie with the same TMDB number is a different title.")
        } catch SiloClientError.invalidResponse {}
        await transport.denyRequests()
        do {
            _ = try await client.requestTitle(series.id, forProfile: profile)
            XCTFail("The detail must recheck permission even after loading a result.")
        } catch SiloClientError.http(403) {}
        let calls = await transport.calls
        XCTAssertEqual(calls, ["status", "search:1", "status", "detail:series:949", "status"])
    }

    func testRetiredProfileCannotReceiveAnInflightRequestsPage() async throws {
        let transport = SiloRequestsTransport(holdSearch: true)
        let (client, profile) = try await signedIn(transport)
        let work = Task { try await client.searchRequests("Heat & Smoke", page: 1, forProfile: profile) }
        await transport.waitForSearch()
        try await client.selectProfile(.init(id: "other", name: "Other", hasPIN: false, isPrimary: false, isChild: false), pin: nil)
        await transport.releaseSearch()
        do {
            _ = try await work.value
            XCTFail("The previous profile's result must be discarded after switching.")
        } catch is CancellationError {}
        do {
            _ = try await client.requestsAvailable(forProfile: profile)
            XCTFail("The retired profile must not even send a status request.")
        } catch is CancellationError {}
        let calls = await transport.calls
        XCTAssertEqual(calls, ["status", "search:1"])
    }

    private func signedIn(_ transport: SiloRequestsTransport) async throws -> (SiloClient, SiloClient.ProfileIdentity) {
        let client = SiloClient(baseURL: try XCTUnwrap(URL(string: "https://silo.example/root")), deviceID: "fixture") {
            try await transport.answer($0)
        }
        _ = try await client.signIn(username: "fixture", password: "fixture")
        try await client.selectProfile(.init(id: "family", name: "Family", hasPIN: true, isPrimary: true, isChild: false), pin: "1234")
        let active = await client.activeProfile
        return (client, try XCTUnwrap(active))
    }
}

private actor SiloRequestsTransport {
    private var status: String
    private let wrongDetail: Bool
    private let holdSearch: Bool
    private var arriving: CheckedContinuation<Void, Never>?
    private var holding: CheckedContinuation<Void, Never>?
    private(set) var calls: [String] = []

    init(status: String = #"{"requests_enabled":true,"allowed":true}"#,
         wrongDetail: Bool = false, holdSearch: Bool = false) {
        self.status = status
        self.wrongDetail = wrongDetail
        self.holdSearch = holdSearch
    }

    func denyRequests() { status = #"{"requests_enabled":true,"allowed":false}"# }

    func waitForSearch() async {
        if holding != nil { return }
        await withCheckedContinuation { arriving = $0 }
    }

    func releaseSearch() {
        holding?.resume()
        holding = nil
    }

    func answer(_ request: URLRequest) async throws -> (Data, Int) {
        let url = try XCTUnwrap(request.url)
        switch url.path {
        case "/root/api/v2/auth/login":
            return json(#"{"access_token":"access","refresh_token":"refresh","expires_in":3600,"user":{"id":"viewer","username":"fixture"}}"#)
        case "/root/api/v2/profiles/family/verify-pin":
            return json(#"{"valid":true,"profile_token":"fixture-proof"}"#)
        default:
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Token"), "fixture-proof")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-cache")
        }
        switch url.path {
        case "/root/api/v2/requests/status":
            XCTAssertNil(url.query())
            calls.append("status")
            return json(status)
        case "/root/api/v2/requests/search":
            let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            var params = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
            let page = try XCTUnwrap(params.removeValue(forKey: "page"))
            XCTAssertEqual(params, ["q": "Heat & Smoke", "media_type": "all"])
            calls.append("search:" + page)
            if holdSearch {
                await withCheckedContinuation { continuation in
                    holding = continuation
                    arriving?.resume()
                    arriving = nil
                }
            }
            if page == "2" {
                return json(#"{"page":2,"total_pages":2,"results":[{"media_type":"movie","tmdb_id":71,"title":"Other Heat"}]}"#)
            }
            return json("""
            {"page":1,"total_pages":2,"results":[
                {"media_type":"movie","tmdb_id":949,"title":"Heat","year":1995},
                {"media_type":"series","tmdb_id":949,"title":"Heat: The Series","request":{"state":"pending"}},
                {"media_type":"movie","tmdb_id":312,"title":"Owned Heat","library_content_id":"movie-owned"},
                {"media_type":"person","tmdb_id":949,"title":"Wrong Kind"},
                {"media_type":"series","tmdb_id":0,"title":"Invalid Number"},
                {"media_type":"movie","tmdb_id":949,"title":"Duplicate Heat"},
                "bad row"
            ]}
            """)
        case "/root/api/v2/requests/detail/series/949":
            XCTAssertNil(url.query())
            calls.append("detail:series:949")
            let kind = wrongDetail ? "movie" : "series"
            return json("""
            {"media_type":"\(kind)","tmdb_id":949,"title":"Heat: The Series","overview":"Details of the exact series."}
            """)
        default:
            XCTFail("Unexpected Requests fixture path \(url.path)")
            throw URLError(.unsupportedURL)
        }
    }

    private func json(_ value: String) -> (Data, Int) { (Data(value.utf8), 200) }
}
