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

extension SiloRequestsTests {
    func testConfirmedMovieRequestUsesExactFreshDetailAndPreventsDuplicatePost() async throws {
        let transport = SiloMovieRequestTransport(mode: .created)
        let (client, profile) = try await movieSession(transport)
        let first = try await client.submitMovieRequest(movie, forProfile: profile)
        XCTAssertEqual(first.titleID, movie)
        XCTAssertEqual(first.requestID, "7390012345678901234")
        XCTAssertEqual(first.status, .pending)
        let repeated = try await client.submitMovieRequest(movie, forProfile: profile)
        XCTAssertEqual(repeated, first)
        let calls = await transport.calls
        XCTAssertEqual(calls, ["status", "detail", "POST", "status", "detail"])
    }

    func testConfirmsViewerOwnedRequestAfterLostResponseWithoutPostingAgain() async throws {
        let transport = SiloMovieRequestTransport(mode: .lostAfterStore)
        let (client, profile) = try await movieSession(transport)
        let result = try await client.submitMovieRequest(movie, forProfile: profile)
        XCTAssertEqual(result.titleID, movie)
        XCTAssertEqual(result.requestID, "7390012345678901234")
        XCTAssertEqual(result.status, .pending)
        let repeated = try await client.submitMovieRequest(movie, forProfile: profile)
        XCTAssertEqual(repeated, result)
        let calls = await transport.calls
        XCTAssertEqual(calls, ["status", "detail", "POST", "status", "detail", "status", "detail"])
    }

    func testConflictRemainsAnErrorAndCannotCauseAnotherPost() async throws {
        let transport = SiloMovieRequestTransport(mode: .conflict)
        let (client, profile) = try await movieSession(transport)
        for _ in 0..<2 {
            do {
                _ = try await client.submitMovieRequest(movie, forProfile: profile)
                XCTFail("Someone else's conflicting request should not be confirmed as this viewer's request.")
            } catch SiloClientError.http(409) {}
        }
        let calls = await transport.calls
        XCTAssertEqual(calls.filter { $0 == "POST" }.count, 1)
        let needsStatus = await client.needsMovieRequestStatusCheck(movie, forProfile: profile)
        XCTAssertTrue(needsStatus)
    }

    func testUnresolvedDeliveryDoesNotUseASecondPostToCheckStatus() async throws {
        let transport = SiloMovieRequestTransport(mode: .lostWithoutStore)
        let (client, profile) = try await movieSession(transport)
        for _ in 0..<2 {
            do {
                _ = try await client.submitMovieRequest(movie, forProfile: profile)
                XCTFail("There is no verified receipt for this viewer.")
            } catch SiloMovieRequestError.unconfirmed(_) {}
        }
        let calls = await transport.calls
        XCTAssertEqual(calls.filter { $0 == "POST" }.count, 1)
        let needsStatus = await client.needsMovieRequestStatusCheck(movie, forProfile: profile)
        XCTAssertTrue(needsStatus)
    }

    func testDefinitiveErrorPreservesTheHTTPStatusWithoutRetryOrSuccess() async throws {
        let transport = SiloMovieRequestTransport(mode: .badRequest)
        let (client, profile) = try await movieSession(transport)
        do {
            _ = try await client.submitMovieRequest(movie, forProfile: profile)
            XCTFail("A definitive provider rejection cannot become a successful request.")
        } catch SiloClientError.http(422) {}
        let calls = await transport.calls
        XCTAssertEqual(calls, ["status", "detail", "POST"])
        let needsStatus = await client.needsMovieRequestStatusCheck(movie, forProfile: profile)
        XCTAssertFalse(needsStatus)
    }

    func testMovieRequestRequiresCurrentCapabilityExactKindAndExplicitRequestability() async throws {
        for mode in [SiloMovieRequestTransport.Mode.denied, .differentKind, .unrequestable, .owned] {
            let transport = SiloMovieRequestTransport(mode: mode)
            let (client, profile) = try await movieSession(transport)
            do {
                _ = try await client.submitMovieRequest(movie, forProfile: profile)
                XCTFail("Invalid or unauthorized Requests mode should stop before submission.")
            } catch {}
            let calls = await transport.calls
            XCTAssertFalse(calls.contains("POST"))
        }
        let transport = SiloMovieRequestTransport(mode: .created)
        let (client, profile) = try await movieSession(transport)
        do {
            _ = try await client.submitMovieRequest(.init(kind: .series, tmdbID: 949), forProfile: profile)
            XCTFail("A movie request must not submit a series with the same provider ID.")
        } catch SiloClientError.invalidItem {}
        let calls = await transport.calls
        XCTAssertEqual(calls, [])
    }

    func testConcurrentMovieRequestCannotSubmitAgainWhileTheFirstPostIsHeld() async throws {
        let transport = SiloMovieRequestTransport(mode: .held)
        let (client, profile) = try await movieSession(transport)
        let first = Task { try await client.submitMovieRequest(movie, forProfile: profile) }
        await transport.waitForPost()
        do {
            _ = try await client.submitMovieRequest(movie, forProfile: profile)
            XCTFail("A second call cannot post while the original submission is in progress.")
        } catch SiloMovieRequestError.inProgress {}
        await transport.releasePost()
        let result = try await first.value
        XCTAssertEqual(result.requestID, "7390012345678901234")
        let calls = await transport.calls
        XCTAssertEqual(calls.filter { $0 == "POST" }.count, 1)
    }

    private var movie: SiloRequestTitle.ID { .init(kind: .movie, tmdbID: 949) }

    private func movieSession(_ transport: SiloMovieRequestTransport) async throws -> (SiloClient, SiloClient.ProfileIdentity) {
        let client = SiloClient(baseURL: try XCTUnwrap(URL(string: "https://silo.example/root")), deviceID: "fixture") {
            try await transport.answer($0)
        }
        _ = try await client.signIn(username: "fixture", password: "fixture")
        try await client.selectProfile(.init(id: "family", name: "Family", hasPIN: true, isPrimary: true, isChild: false), pin: "1234")
        let active = await client.activeProfile
        return (client, try XCTUnwrap(active))
    }
}

private actor SiloMovieRequestTransport {
    enum Mode: Equatable {
        case created, lostAfterStore, lostWithoutStore, conflict, badRequest, denied, differentKind, unrequestable, owned, held
    }

    private let mode: Mode
    private var stored = false
    private var posted: CheckedContinuation<Void, Never>?
    private var arrival: CheckedContinuation<Void, Never>?
    private(set) var calls: [String] = []

    init(mode: Mode) { self.mode = mode }

    func waitForPost() async {
        if posted != nil { return }
        await withCheckedContinuation { arrival = $0 }
    }

    func releasePost() {
        posted?.resume()
        posted = nil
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
            XCTAssertNil(url.query())
        }
        switch url.path {
        case "/root/api/v2/requests/status":
            calls.append("status")
            let allowed = mode != .denied
            XCTAssertEqual(request.httpMethod, "GET")
            return json("{\"requests_enabled\":true,\"allowed\":\(allowed)}")
        case "/root/api/v2/requests/detail/movie/949":
            calls.append("detail")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-cache")
            let kind = mode == .differentKind ? "series" : "movie"
            let own = stored ? #", "request_id":"7390012345678901234", "state":"pending", "requested_by_viewer":true"# : ""
            let conflict = mode == .conflict && calls.contains("POST")
                ? #", "request_id":"7390012345678901234", "state":"pending", "requested_by_viewer":false"# : ""
            let library = mode == .owned ? #", "library_content_id":"movie-in-library""# : ""
            return json("""
            {"media_type":"\(kind)","tmdb_id":949,"title":"Fresh Heat","year":1995,"imdb_id":"tt0113277", "tvdb_id":819,
             "overview":"Verified synopsis.","poster_path":"/heat.jpg","backdrop_path":"/heat-backdrop.jpg"\(library),
             "request":{"requestable":\(mode != .unrequestable && !stored)\(own)\(conflict)}}
            """)
        case "/root/api/v2/requests":
            calls.append("POST")
            XCTAssertEqual(request.httpMethod, "POST")
            let data = try XCTUnwrap(request.httpBody)
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? NSDictionary)
            XCTAssertEqual(payload, ["media_type": "movie", "tmdb_id": 949, "title": "Fresh Heat", "year": 1995,
                                    "imdb_id": "tt0113277", "tvdb_id": 819, "overview": "Verified synopsis.",
                                    "poster_path": "/heat.jpg", "backdrop_path": "/heat-backdrop.jpg"] as NSDictionary)
            if mode == .conflict { return json(#"{"code":"conflict"}"#, status: 409) }
            if mode == .badRequest { return json(#"{"code":"validation_error"}"#, status: 422) }
            if mode == .lostWithoutStore { throw URLError(.networkConnectionLost) }
            if mode == .held {
                await withCheckedContinuation { continuation in
                    posted = continuation
                    arrival?.resume()
                    arrival = nil
                }
            }
            stored = true
            if mode == .lostAfterStore { throw URLError(.networkConnectionLost) }
            return json(#"{"id":"7390012345678901234","media_type":"movie","tmdb_id":949,"title":"Fresh Heat","state":"pending"}"#,
                        status: 201)
        default:
            XCTFail("Unexpected Silo movie request path \(url.path)")
            throw URLError(.unsupportedURL)
        }
    }

    private func json(_ value: String, status: Int = 200) -> (Data, Int) { (Data(value.utf8), status) }
}
