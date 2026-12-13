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
        let needsStatus = await client.pendingRequestStatus(movie, forProfile: profile)
        XCTAssertEqual(needsStatus, .movie)
    }

    func testUnresolvedDeliveryDoesNotUseASecondPostToCheckStatus() async throws {
        let transport = SiloMovieRequestTransport(mode: .lostWithoutStore)
        let (client, profile) = try await movieSession(transport)
        for _ in 0..<2 {
            do {
                _ = try await client.submitMovieRequest(movie, forProfile: profile)
                XCTFail("There is no verified receipt for this viewer.")
            } catch SiloRequestSubmissionError.unconfirmed(_) {}
        }
        let calls = await transport.calls
        XCTAssertEqual(calls.filter { $0 == "POST" }.count, 1)
        let needsStatus = await client.pendingRequestStatus(movie, forProfile: profile)
        XCTAssertEqual(needsStatus, .movie)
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
        let needsStatus = await client.pendingRequestStatus(movie, forProfile: profile)
        XCTAssertNil(needsStatus)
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
        } catch SiloRequestSubmissionError.inProgress {}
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

extension SiloRequestsTests {
    func testSeriesRequestUsesOnlyReportedEligibleSeasonNumbers() async throws {
        let transport = SiloSeriesRequestTransport(mode: .created)
        let (client, profile) = try await seriesSession(transport)
        let detail = try await client.requestTitle(series, forProfile: profile)
        XCTAssertEqual(detail.seasons.map(\.number), [1, 2, 3, 4, 5, 7, 8])
        XCTAssertEqual(detail.seasons.map(\.state), [.owned, .requestable, .requested, .partlyOwned, .requestable, .unavailable, .requestable])
        XCTAssertEqual(detail.eligibleSeasonNumbers, [2, 5, 8])
        XCTAssertTrue(detail.canRequestSeries)
        XCTAssertFalse(detail.canRequestMovie)

        let receipt = try await client.submitSeriesRequest(series, seasons: [5, 2], forProfile: profile)
        XCTAssertEqual(receipt.titleID, series)
        XCTAssertEqual(receipt.seasons, [2, 5])
        XCTAssertEqual(receipt.status, .pending)
        let second = try await client.submitSeriesRequest(series, seasons: [8], forProfile: profile)
        XCTAssertEqual(second.seasons, [8])
        let repeated = try await client.submitSeriesRequest(series, seasons: [2, 5], forProfile: profile)
        XCTAssertEqual(repeated, receipt)
        let payloads = await transport.selections
        XCTAssertEqual(payloads, [[2, 5], [8]])
    }

    func testSeriesRequestRejectsMixedIneligibleAndStaleSeasonSelectionsBeforeWriting() async throws {
        let transport = SiloSeriesRequestTransport(mode: .staleSeason)
        let (client, profile) = try await seriesSession(transport)
        let first = try await client.requestTitle(series, forProfile: profile)
        XCTAssertEqual(first.eligibleSeasonNumbers, [2, 5, 8])
        let invalid: [Set<Int>] = [[], [0], [2, 3], [2, 4], [2, 5], [2, 7], [6]]
        for selection in invalid {
            do {
                _ = try await client.submitSeriesRequest(series, seasons: selection, forProfile: profile)
                XCTFail("Selection \(selection) must be both exact and eligible on the fresh service response.")
            } catch {}
        }
        let payloads = await transport.selections
        XCTAssertTrue(payloads.isEmpty)
    }

    func testSeriesRequestReconcilesOnlyTheExactViewerOwnedSeasonsAfterLostResponse() async throws {
        let transport = SiloSeriesRequestTransport(mode: .lostComplete)
        let (client, profile) = try await seriesSession(transport)
        let first = try await client.submitSeriesRequest(series, seasons: [2, 5], forProfile: profile)
        XCTAssertEqual(first.seasons, [2, 5])
        let repeated = try await client.submitSeriesRequest(series, seasons: [2, 5], forProfile: profile)
        XCTAssertEqual(first, repeated)
        let payloads = await transport.selections
        XCTAssertEqual(payloads, [[2, 5]])
    }

    func testSeriesRequestDoesNotResubmitOrConfirmWhenOnlyASubsetIsVerified() async throws {
        let transport = SiloSeriesRequestTransport(mode: .lostSubset)
        let (client, profile) = try await seriesSession(transport)
        let attempts: [Set<Int>] = [[2, 5], [2, 5], [8]]
        for selection in attempts {
            do {
                _ = try await client.submitSeriesRequest(series, seasons: selection, forProfile: profile)
                XCTFail("An exact season set must be confirmed before another submission.")
            } catch SiloRequestSubmissionError.unconfirmed(_) {}
        }
        let payloads = await transport.selections
        XCTAssertEqual(payloads, [[2, 5]])
    }

    private var series: SiloRequestTitle.ID { .init(kind: .series, tmdbID: 949) }

    private func seriesSession(_ transport: SiloSeriesRequestTransport) async throws -> (SiloClient, SiloClient.ProfileIdentity) {
        let client = SiloClient(baseURL: try XCTUnwrap(URL(string: "https://silo.example/root")), deviceID: "fixture") {
            try await transport.answer($0)
        }
        _ = try await client.signIn(username: "fixture", password: "fixture")
        try await client.selectProfile(.init(id: "family", name: "Family", hasPIN: true, isPrimary: true, isChild: false), pin: "1234")
        let active = await client.activeProfile
        return (client, try XCTUnwrap(active))
    }
}

private actor SiloSeriesRequestTransport {
    enum Mode: Equatable { case created, staleSeason, lostComplete, lostSubset }

    private let mode: Mode
    private var detailReads = 0
    private var latestRequest: [Int] = []
    private var covered = Set<Int>()
    private(set) var selections: [[Int]] = []

    init(mode: Mode) { self.mode = mode }

    func answer(_ request: URLRequest) async throws -> (Data, Int) {
        let url = try XCTUnwrap(request.url)
        switch url.path {
        case "/root/api/v2/auth/login":
            return try json(["access_token": "access", "refresh_token": "refresh", "expires_in": 3600,
                             "user": ["id": "viewer", "username": "fixture"]])
        case "/root/api/v2/profiles/family/verify-pin":
            return try json(["valid": true, "profile_token": "fixture-proof"])
        default:
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Token"), "fixture-proof")
            XCTAssertNil(url.query())
        }
        switch url.path {
        case "/root/api/v2/requests/status":
            XCTAssertEqual(request.httpMethod, "GET")
            return try json(["requests_enabled": true, "allowed": true])
        case "/root/api/v2/requests/detail/series/949":
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-cache")
            detailReads += 1
            let fifth = mode == .staleSeason && detailReads > 1 ? "available" : "missing"
            let seasons = [season(0, "missing"), season(1, "available"), season(2, "missing"),
                           season(3, "missing", requested: true), season(4, "partial"), season(5, fifth),
                           season(7, "future_state"), season(8, "missing")]
            var info: [String: Any] = ["requestable": true]
            if !latestRequest.isEmpty {
                info.merge(["request_id": requestID, "requested_by_viewer": true, "state": "pending",
                            "seasons": latestRequest]) { _, new in new }
            }
            return try json(["media_type": "series", "tmdb_id": 949, "title": "Verified Series", "tvdb_id": 371980,
                             "year": 2022, "seasons": seasons, "request": info, "library_content_id": "series-owned-in-part"])
        case "/root/api/v2/requests":
            XCTAssertEqual(request.httpMethod, "POST")
            let data = try XCTUnwrap(request.httpBody)
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let requested = try XCTUnwrap(payload["seasons"] as? [Int])
            XCTAssertEqual(payload as NSDictionary, ["media_type": "series", "tmdb_id": 949, "title": "Verified Series",
                "tvdb_id": 371980, "year": 2022, "seasons": requested] as NSDictionary)
            selections.append(requested)
            latestRequest = mode == .lostSubset ? Array(requested.prefix(1)) : requested
            covered.formUnion(latestRequest)
            if mode == .lostComplete || mode == .lostSubset { throw URLError(.networkConnectionLost) }
            return try json(["id": requestID, "media_type": "series", "tmdb_id": 949,
                             "state": "pending", "seasons": latestRequest], status: 201)
        default:
            XCTFail("Unexpected Silo series request path \(url.path)")
            throw URLError(.unsupportedURL)
        }
    }

    private var requestID: String { "73900123456789012\(34 + selections.count)" }

    private func season(_ number: Int, _ availability: String, requested: Bool = false) -> [String: Any] {
        ["season_number": number, "availability": availability, "requested": requested || covered.contains(number)]
    }

    private func json(_ value: [String: Any], status: Int = 200) throws -> (Data, Int) {
        (try JSONSerialization.data(withJSONObject: value), status)
    }
}

extension SiloRequestsTests {
    func testMyRequestsKeepsOpaqueCursorOrderAndUpdatesOnlyMatchingHistory() async throws {
        let transport = SiloRequestHistoryTransport()
        let (client, profile) = try await historySession(transport)
        var history = SiloRequestHistory()
        let first = try await client.myRequests(cursor: nil, forProfile: profile)
        history.apply(first, requestedCursor: nil)
        XCTAssertEqual(history.entries.map(\.id), ["request-movie", "request-series"])
        XCTAssertEqual(history.entries.map(\.titleID.kind), [.movie, .series])
        XCTAssertEqual(history.entries.map(\.titleID.tmdbID), [949, 949])
        XCTAssertEqual(history.entries.map(\.status), [.pending, .approved])
        XCTAssertEqual(history.entries.last?.seasons, [2, 5])
        let cursor = try XCTUnwrap(history.nextCursor)
        XCTAssertEqual(cursor, "next/+== ?cursor&")
        let next = try await client.myRequests(cursor: cursor, forProfile: profile)
        history.apply(next, requestedCursor: cursor)
        XCTAssertEqual(history.entries.map(\.id), ["request-movie", "request-series", "earlier-series"])
        XCTAssertEqual(history.entries.first?.title, "History Movie")
        XCTAssertEqual(history.entries.first?.titleID.kind, .movie)
        XCTAssertEqual(history.entries.first?.status, .processing)
        XCTAssertNil(history.nextCursor, "A cursor echoed by its own page must not make another page.")
        let calls = await transport.calls
        XCTAssertEqual(calls, ["status", "mine", "status", "mine:next/+== ?cursor&"])
    }

    func testMyRequestsReopenReadsPersistedUpdatesAndStopsWhenAccessIsRevoked() async throws {
        let transport = SiloRequestHistoryTransport()
        let (client, profile) = try await historySession(transport)
        let initial = try await client.myRequests(cursor: nil, forProfile: profile)
        XCTAssertEqual(initial.entries.first?.status, .pending)
        await transport.markCompleted()
        let reopened = try await client.myRequests(cursor: nil, forProfile: profile)
        XCTAssertEqual(reopened.entries.first?.status, .available)
        await transport.denyRequests()
        do {
            _ = try await client.myRequests(cursor: nil, forProfile: profile)
            XCTFail("Revoked Requests access must stop before reading history.")
        } catch SiloClientError.http(403) {}
        let calls = await transport.calls
        XCTAssertEqual(calls, ["status", "mine", "status", "mine", "status"])
    }

    func testMyRequestsDiscardsLateHistoryFromARetiredProfile() async throws {
        let transport = SiloRequestHistoryTransport(holdsHistory: true)
        let (client, profile) = try await historySession(transport)
        let task = Task { try await client.myRequests(cursor: nil, forProfile: profile) }
        await transport.waitForHistory()
        try await client.selectProfile(.init(id: "other", name: "Other", hasPIN: false, isPrimary: false, isChild: false), pin: nil)
        await transport.releaseHistory()
        do {
            _ = try await task.value
            XCTFail("A late history page may not cross a profile switch.")
        } catch is CancellationError {}
        let calls = await transport.calls
        XCTAssertEqual(calls, ["status", "mine"])
    }

    private func historySession(_ transport: SiloRequestHistoryTransport) async throws -> (SiloClient, SiloClient.ProfileIdentity) {
        let client = SiloClient(baseURL: try XCTUnwrap(URL(string: "https://silo.example/root")), deviceID: "fixture") {
            try await transport.answer($0)
        }
        _ = try await client.signIn(username: "fixture", password: "fixture")
        try await client.selectProfile(.init(id: "family", name: "Family", hasPIN: true, isPrimary: true, isChild: false), pin: "1234")
        let active = await client.activeProfile
        return (client, try XCTUnwrap(active))
    }
}

private actor SiloRequestHistoryTransport {
    let holdsHistory: Bool
    private var completed = false
    private var allowed = true
    private var arriving: CheckedContinuation<Void, Never>?
    private var holding: CheckedContinuation<Void, Never>?
    private(set) var calls: [String] = []

    init(holdsHistory: Bool = false) { self.holdsHistory = holdsHistory }

    func markCompleted() { completed = true }
    func denyRequests() { allowed = false }

    func waitForHistory() async {
        if holding != nil { return }
        await withCheckedContinuation { arriving = $0 }
    }

    func releaseHistory() {
        holding?.resume()
        holding = nil
    }

    func answer(_ request: URLRequest) async throws -> (Data, Int) {
        let url = try XCTUnwrap(request.url)
        switch url.path {
        case "/root/api/v2/auth/login":
            return try json(["access_token": "access", "refresh_token": "refresh", "expires_in": 3600,
                             "user": ["id": "viewer", "username": "fixture"]])
        case "/root/api/v2/profiles/family/verify-pin":
            return try json(["valid": true, "profile_token": "fixture-proof"])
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
            return try json(["requests_enabled": true, "allowed": allowed])
        case "/root/api/v2/requests/mine":
            let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            var queryValues = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
            let cursor = queryValues.removeValue(forKey: "cursor")
            XCTAssertEqual(queryValues, ["limit": "50"])
            if holdsHistory {
                await withCheckedContinuation { continuation in
                    holding = continuation
                    arriving?.resume()
                    arriving = nil
                }
            }
            let nextCursor = "next/+== ?cursor&"
            if let cursor {
                XCTAssertEqual(cursor, nextCursor)
                calls.append("mine:" + cursor)
                return try json([
                    "items": [movie(state: "processing", date: "2026-01-04T03:04:05Z"),
                              movie(state: "failed", date: "2026-01-01T03:04:05Z"),
                              series(id: "request-movie", title: "Conflicting Identity", tmdbID: 949),
                              series(id: "earlier-series", title: "Earlier Series", tmdbID: 71)],
                    "page": ["next_cursor": nextCursor],
                ])
            }
            calls.append("mine")
            return try json([
                "items": [movie(state: completed ? "available" : "pending", date: "2026-01-03T03:04:05.000Z"),
                          series(id: "request-series", title: "History Series", tmdbID: 949),
                          ["id": "malformed", "media_type": "person", "tmdb_id": 949, "title": "Wrong Type"]],
                "page": ["next_cursor": nextCursor],
            ])
        default:
            XCTFail("Unexpected Silo Requests history path \(url.path)")
            throw URLError(.unsupportedURL)
        }
    }

    private func movie(state: String, date: String) -> [String: Any] {
        ["id": "request-movie", "media_type": "movie", "tmdb_id": 949, "title": "History Movie", "state": state, "updated_at": date]
    }

    private func series(id: String, title: String, tmdbID: Int) -> [String: Any] {
        ["id": id, "media_type": "series", "tmdb_id": tmdbID, "title": title, "state": "approved",
         "seasons": [5, 2, 5], "updated_at": "2026-01-05T03:04:05Z"]
    }

    private func json(_ data: [String: Any]) throws -> (Data, Int) {
        (try JSONSerialization.data(withJSONObject: data), 200)
    }
}

extension SiloRequestsTests {
    func testOwnedPendingCancellationReconcilesItsLostResponseWithoutPostingAgain() async throws {
        let transport = SiloCancellationTransport(mode: .lostAfterCancel)
        let (client, profile) = try await cancellationSession(transport)
        let pending = try cancellationCandidate()
        XCTAssertTrue(pending.canCancel)
        let cancelled = try await client.cancelOwnedRequest(pending, forProfile: profile)
        XCTAssertEqual(cancelled.id, pending.id)
        XCTAssertEqual(cancelled.titleID, pending.titleID)
        XCTAssertEqual(cancelled.status, .cancelled)
        XCTAssertFalse(cancelled.canCancel)
        let repeated = try await client.cancelOwnedRequest(pending, forProfile: profile)
        XCTAssertEqual(repeated.status, .cancelled)
        let calls = await transport.calls
        XCTAssertEqual(calls, ["status", "viewer", "record", "cancel", "status", "viewer", "record", "status", "viewer", "record"])
    }

    func testCancellationRejectsStaleScopeForeignIdentityAndNonpendingStatus() async throws {
        for mode in [SiloCancellationTransport.Mode.denied, .foreignOwner, .wrongTitle, .wrongRequest, .approved] {
            let transport = SiloCancellationTransport(mode: mode)
            let (client, profile) = try await cancellationSession(transport)
            let pending = try cancellationCandidate()
            do {
                _ = try await client.cancelOwnedRequest(pending, forProfile: profile)
                XCTFail("Only the exact owned, pending record may be canceled.")
            } catch {}
            let calls = await transport.calls
            XCTAssertFalse(calls.contains("cancel"))
        }
        let transport = SiloCancellationTransport(mode: .lostAfterCancel)
        let (client, profile) = try await cancellationSession(transport)
        let opaque = try cancellationCandidate(id: "history-only")
        XCTAssertFalse(opaque.canCancel)
        do {
            _ = try await client.cancelOwnedRequest(opaque, forProfile: profile)
            XCTFail("An opaque history ID must not become a cancellation path.")
        } catch SiloClientError.invalidItem {}
        let calls = await transport.calls
        XCTAssertEqual(calls, [])
    }

    func testUnknownCancellationCanOnlyBeRecheckedWithReads() async throws {
        let transport = SiloCancellationTransport(mode: .lostWithoutCancel)
        let (client, profile) = try await cancellationSession(transport)
        let pending = try cancellationCandidate()
        for _ in 0..<2 {
            do {
                _ = try await client.cancelOwnedRequest(pending, forProfile: profile)
                XCTFail("Pending after interrupted cancellation is not a successful cancellation.")
            } catch SiloRequestCancellationError.unconfirmed(_) {}
        }
        let needsReadback = await client.pendingCancellationIDs(forProfile: profile)
        XCTAssertEqual(needsReadback, [pending.id])
        let checked = try await client.checkRequestCancellation(pending, forProfile: profile)
        XCTAssertNil(checked)
        let calls = await transport.calls
        XCTAssertEqual(calls.filter { $0 == "cancel" }.count, 1)
        XCTAssertEqual(Array(calls.suffix(3)), ["status", "viewer", "record"])
    }

    func testCancellationConflictPreservesServerErrorAndDoesNotRepeatPost() async throws {
        let transport = SiloCancellationTransport(mode: .conflict)
        let (client, profile) = try await cancellationSession(transport)
        let pending = try cancellationCandidate()
        for _ in 0..<2 {
            do {
                _ = try await client.cancelOwnedRequest(pending, forProfile: profile)
                XCTFail("A conflicting provider response has not confirmed cancellation.")
            } catch SiloClientError.http(409) {}
        }
        let calls = await transport.calls
        XCTAssertEqual(calls.filter { $0 == "cancel" }.count, 1)
    }

    func testAcceptedCancellationStillRequiresVerifiedReadback() async throws {
        let transport = SiloCancellationTransport(mode: .acceptedButPending)
        let (client, profile) = try await cancellationSession(transport)
        let pending = try cancellationCandidate()
        do {
            _ = try await client.cancelOwnedRequest(pending, forProfile: profile)
            XCTFail("An accepted HTTP response does not verify that the request is canceled.")
        } catch SiloRequestCancellationError.unconfirmed(_) {}
        let calls = await transport.calls
        XCTAssertEqual(calls, ["status", "viewer", "record", "cancel", "status", "viewer", "record"])
    }

    func testCancellationWaitsForItsOwnProfileAndRejectsConcurrentConfirmation() async throws {
        let transport = SiloCancellationTransport(mode: .delayedRecord)
        let (client, profile) = try await cancellationSession(transport)
        let pending = try cancellationCandidate()
        let first = Task { try await client.cancelOwnedRequest(pending, forProfile: profile) }
        await transport.waitForRecordRead()
        let second: (any Error)?
        do {
            _ = try await client.cancelOwnedRequest(pending, forProfile: profile)
            second = nil
        } catch {
            second = error
        }
        try await client.selectProfile(.init(id: "other", name: "Other", hasPIN: false, isPrimary: false, isChild: false), pin: nil)
        await transport.releaseRecordRead()

        guard case .inProgress? = second as? SiloRequestCancellationError else {
            return XCTFail("Concurrent confirmation must fail before an additional read or write.")
        }
        do {
            _ = try await first.value
            XCTFail("A record returned to the former profile may never authorize a write.")
        } catch is CancellationError {}
        let calls = await transport.calls
        XCTAssertEqual(calls, ["status", "viewer", "record"])
    }

    private func cancellationCandidate(id: String = "7390012345678901234") throws -> SiloRequestHistoryEntry {
        let data = try JSONSerialization.data(withJSONObject: [
            "id": id, "media_type": "movie", "tmdb_id": 949, "title": "Owned Pending Movie", "state": "pending",
        ])
        return try JSONDecoder().decode(SiloRequestHistoryEntry.self, from: data)
    }

    private func cancellationSession(_ transport: SiloCancellationTransport) async throws -> (SiloClient, SiloClient.ProfileIdentity) {
        let client = SiloClient(baseURL: try XCTUnwrap(URL(string: "https://silo.example/root")), deviceID: "fixture") {
            try await transport.answer($0)
        }
        _ = try await client.signIn(username: "fixture", password: "fixture")
        try await client.selectProfile(.init(id: "family", name: "Family", hasPIN: true, isPrimary: true, isChild: false), pin: "1234")
        let active = await client.activeProfile
        return (client, try XCTUnwrap(active))
    }
}

private actor SiloCancellationTransport {
    enum Mode: Equatable {
        case lostAfterCancel, lostWithoutCancel, conflict, denied, foreignOwner, wrongTitle, wrongRequest, approved
        case acceptedButPending, delayedRecord
    }

    private let mode: Mode
    private var cancelled = false
    private var recordStarted: CheckedContinuation<Void, Never>?
    private var recordRelease: CheckedContinuation<Void, Never>?
    private(set) var calls: [String] = []

    init(mode: Mode) { self.mode = mode }

    func waitForRecordRead() async {
        guard recordRelease == nil else { return }
        await withCheckedContinuation { recordStarted = $0 }
    }

    func releaseRecordRead() {
        recordRelease?.resume()
        recordRelease = nil
    }

    func answer(_ request: URLRequest) async throws -> (Data, Int) {
        let url = try XCTUnwrap(request.url)
        switch url.path {
        case "/root/api/v2/auth/login":
            return try json(["access_token": "access", "refresh_token": "refresh", "expires_in": 3600,
                             "user": ["id": "7", "username": "fixture"]])
        case "/root/api/v2/profiles/family/verify-pin":
            return try json(["valid": true, "profile_token": "fixture-proof"])
        default:
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Token"), "fixture-proof")
            XCTAssertNil(url.query())
        }
        switch url.path {
        case "/root/api/v2/requests/status":
            calls.append("status")
            XCTAssertEqual(request.httpMethod, "GET")
            return try json(["requests_enabled": true, "allowed": mode != .denied])
        case "/root/api/v2/account/me":
            calls.append("viewer")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-cache")
            return try json(["id": 7, "username": "fixture"])
        case "/root/api/v2/requests/7390012345678901234":
            calls.append("record")
            if mode == .delayedRecord {
                await withCheckedContinuation { release in
                    recordRelease = release
                    recordStarted?.resume()
                    recordStarted = nil
                }
            }
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-cache")
            let state = if cancelled { "cancelled" } else if mode == .approved { "approved" } else { "pending" }
            return try json(["id": mode == .wrongRequest ? "7390012345678901235" : "7390012345678901234",
                             "media_type": mode == .wrongTitle ? "series" : "movie", "tmdb_id": 949,
                             "title": "Owned Pending Movie", "requested_by_user_id": mode == .foreignOwner ? "8" : "7",
                             "state": state, "updated_at": "2026-01-04T03:04:05Z"])
        case "/root/api/v2/requests/7390012345678901234/cancel":
            calls.append("cancel")
            XCTAssertEqual(request.httpMethod, "POST")
            let body = try XCTUnwrap(request.httpBody)
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertTrue(payload.isEmpty)
            if mode == .conflict { return try json(["code": "conflict"], status: 409) }
            if mode == .acceptedButPending { return (Data(), 204) }
            if mode == .lostAfterCancel { cancelled = true }
            throw URLError(.networkConnectionLost)
        default:
            XCTFail("Unexpected Silo cancellation endpoint \(url.path)")
            throw URLError(.unsupportedURL)
        }
    }

    private func json(_ payload: [String: Any], status: Int = 200) throws -> (Data, Int) {
        (try JSONSerialization.data(withJSONObject: payload), status)
    }
}

extension SiloRequestsTests {
    func testDiscoverUsesIndependentTypedFeedsAndFollowsTheExactAdvertisedPage() async throws {
        let transport = SiloDiscoverTransport()
        let (client, profile) = try await discoverSession(transport)
        var movies = SiloRequestDiscoverWindow(feed: .trendingMovies)
        var series = SiloRequestDiscoverWindow(feed: .trendingSeries)
        let movieFirst = try await client.discoverRequests(.trendingMovies, page: 1, forProfile: profile)
        let seriesFirst = try await client.discoverRequests(.trendingSeries, page: 1, forProfile: profile)
        movies.apply(movieFirst)
        series.apply(seriesFirst)
        XCTAssertEqual(movies.items.map(\.id.kind), [.movie])
        XCTAssertEqual(series.items.map(\.id.kind), [.series])
        XCTAssertEqual(movies.items.map(\.id.tmdbID), [949])
        XCTAssertEqual(series.items.map(\.id.tmdbID), [949])
        XCTAssertEqual(movies.nextPage, 3)
        XCTAssertEqual(series.nextPage, 2)

        let skipped = try await client.discoverRequests(.trendingMovies, page: try XCTUnwrap(movies.nextPage), forProfile: profile)
        movies.apply(skipped)
        XCTAssertEqual(movies.items.map(\.id.tmdbID), [949, 71])
        XCTAssertNil(movies.nextPage, "A repeated or backward server marker must end this feed.")
        XCTAssertEqual(series.nextPage, 2)
        movies.apply(movieFirst)
        XCTAssertEqual(movies.items.map(\.id.tmdbID), [949, 71])
        XCTAssertNil(movies.nextPage, "An already consumed response cannot reopen a feed.")

        var popular = SiloRequestDiscoverWindow(feed: .popularSeries)
        let firstPopular = try await client.discoverRequests(.popularSeries, page: 1, forProfile: profile)
        popular.apply(firstPopular)
        XCTAssertEqual(popular.items.map(\.id.tmdbID), [100])
        XCTAssertTrue(popular.items[0].isInLibrary)
        XCTAssertNil(popular.nextPage, "An explicit null server marker ends a feed.")
        let calls = await transport.calls
        XCTAssertEqual(calls, ["status", "trending_movies:1", "status", "trending_series:1", "status",
                               "trending_movies:3", "status", "popular_series:1"])
    }

    func testDiscoverStopsWhenAccessIsRevokedAndRejectsAnUnexpectedReturnedPage() async throws {
        let transport = SiloDiscoverTransport()
        let (client, profile) = try await discoverSession(transport)
        do {
            _ = try await client.discoverRequests(.popularMovies, page: 2, forProfile: profile)
            XCTFail("The provider may only return the exact requested page.")
        } catch SiloClientError.invalidResponse {}
        await transport.revoke()
        do {
            _ = try await client.discoverRequests(.popularMovies, page: 1, forProfile: profile)
            XCTFail("Revoked scope must stop before fetching a Discover page.")
        } catch SiloClientError.http(403) {}
        let calls = await transport.calls
        XCTAssertEqual(calls, ["status", "popular_movies:2", "status"])
    }

    private func discoverSession(_ transport: SiloDiscoverTransport) async throws -> (SiloClient, SiloClient.ProfileIdentity) {
        let client = SiloClient(baseURL: try XCTUnwrap(URL(string: "https://silo.example/root")), deviceID: "fixture") {
            try await transport.answer($0)
        }
        _ = try await client.signIn(username: "fixture", password: "fixture")
        try await client.selectProfile(.init(id: "family", name: "Family", hasPIN: true, isPrimary: true, isChild: false), pin: "1234")
        let active = await client.activeProfile
        return (client, try XCTUnwrap(active))
    }
}

private actor SiloDiscoverTransport {
    private var allowed = true
    private(set) var calls: [String] = []

    func revoke() { allowed = false }

    func answer(_ request: URLRequest) throws -> (Data, Int) {
        let url = try XCTUnwrap(request.url)
        let path = url.path
        switch path {
        case "/root/api/v2/auth/login":
            return (Data(#"{"access_token":"access","refresh_token":"refresh","expires_in":3600,"user":{"id":"7","username":"fixture"}}"#.utf8), 200)
        case "/root/api/v2/profiles/family/verify-pin":
            return (Data(#"{"valid":true,"profile_token":"fixture-proof"}"#.utf8), 200)
        default:
            break
        }
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Token"), "fixture-proof")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-cache")
        if path == "/root/api/v2/requests/status" {
            calls.append("status")
            return (try JSONSerialization.data(withJSONObject: ["requests_enabled": true, "allowed": allowed]), 200)
        }
        let feed = try XCTUnwrap(url.pathComponents.last)
        XCTAssertEqual(path, "/root/api/v2/requests/discover/" + feed)
        let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let page = try XCTUnwrap(query.first?.value)
        XCTAssertEqual(query, [URLQueryItem(name: "page", value: page)])
        calls.append(feed + ":" + page)
        let body: String
        switch (feed, page) {
        case ("trending_movies", "1"):
            body = #"{"page":1,"total_pages":4,"next_page":3,"results":[{"media_type":"movie","tmdb_id":949,"title":"Expedition"},{"media_type":"series","tmdb_id":949,"title":"Wrong feed"},{"media_type":"movie","tmdb_id":949,"title":"Duplicate"}]}"#
        case ("trending_series", "1"):
            body = #"{"page":1,"total_pages":2,"results":[{"media_type":"series","tmdb_id":949,"title":"Expedition"}]}"#
        case ("trending_movies", "3"):
            body = #"{"page":3,"total_pages":4,"next_page":1,"results":[{"media_type":"movie","tmdb_id":949,"title":"Duplicate spanning pages"},{"media_type":"movie","tmdb_id":71,"title":"Next exact movie"}]}"#
        case ("popular_series", "1"):
            body = #"{"page":1,"total_pages":5,"next_page":null,"results":[{"media_type":"series","tmdb_id":100,"title":"Owned Series","library_content_id":"silo-exact"}]}"#
        case ("popular_movies", "2"):
            body = #"{"page":1,"total_pages":4,"results":[]}"#
        default:
            XCTFail("Unexpected Discover endpoint \(path) page \(page)")
            throw URLError(.unsupportedURL)
        }
        return (Data(body.utf8), 200)
    }
}

extension SiloRequestsTests {
    func testWatchlistPreservesMixedTypedIdentityProviderOrderAndLinkedTitles() async throws {
        let transport = SiloWatchlistTransport()
        let (client, profile) = try await watchlistSession(transport)
        let watchlist = try await client.requestWatchlist(forProfile: profile)
        XCTAssertEqual(watchlist.items.map(\.id.kind), [.movie, .series, .movie])
        XCTAssertEqual(watchlist.items.map(\.id.tmdbID), [949, 949, 71])
        XCTAssertEqual(watchlist.items.map(\.title), ["Expedition", "Expedition", "Owned Library Movie"])
        XCTAssertTrue(watchlist.items[2].isInLibrary)
        XCTAssertEqual(watchlist.items[1].displayYear, 2022)
        XCTAssertEqual(watchlist.items[1].contentRating, "TV-MA")
        let calls = await transport.calls
        XCTAssertEqual(calls, ["status", "watchlist"])
    }

    func testWatchlistRevocationStopsBeforeReadingTitlesAndOldProfileCannotReceiveResults() async throws {
        let transport = SiloWatchlistTransport()
        let (client, profile) = try await watchlistSession(transport)
        await transport.revoke()
        do {
            _ = try await client.requestWatchlist(forProfile: profile)
            XCTFail("Revoking Requests must stop a Watchlist read.")
        } catch SiloClientError.http(403) {}
        let calls = await transport.calls
        XCTAssertEqual(calls, ["status"])

        let delayed = SiloWatchlistTransport(delaysWatchlist: true)
        let (oldClient, oldProfile) = try await watchlistSession(delayed)
        let work = Task { try await oldClient.requestWatchlist(forProfile: oldProfile) }
        await delayed.waitForWatchlist()
        try await oldClient.selectProfile(.init(id: "other", name: "Other", hasPIN: false, isPrimary: false, isChild: false), pin: nil)
        await delayed.releaseWatchlist()
        do {
            _ = try await work.value
            XCTFail("A new profile must never receive the old profile’s Watchlist.")
        } catch is CancellationError {}
        let delayedCalls = await delayed.calls
        XCTAssertEqual(delayedCalls, ["status", "watchlist"])
    }

    private func watchlistSession(_ transport: SiloWatchlistTransport) async throws -> (SiloClient, SiloClient.ProfileIdentity) {
        let client = SiloClient(baseURL: try XCTUnwrap(URL(string: "https://silo.example/root")), deviceID: "fixture") {
            try await transport.answer($0)
        }
        _ = try await client.signIn(username: "fixture", password: "fixture")
        try await client.selectProfile(.init(id: "family", name: "Family", hasPIN: true, isPrimary: true, isChild: false), pin: "1234")
        let active = await client.activeProfile
        return (client, try XCTUnwrap(active))
    }
}

private actor SiloWatchlistTransport {
    private let delaysWatchlist: Bool
    private var allowed = true
    private var watchlistStarted: CheckedContinuation<Void, Never>?
    private var watchlistRelease: CheckedContinuation<Void, Never>?
    private(set) var calls: [String] = []

    init(delaysWatchlist: Bool = false) { self.delaysWatchlist = delaysWatchlist }

    func revoke() { allowed = false }

    func waitForWatchlist() async {
        guard watchlistRelease == nil else { return }
        await withCheckedContinuation { watchlistStarted = $0 }
    }

    func releaseWatchlist() {
        watchlistRelease?.resume()
        watchlistRelease = nil
    }

    func answer(_ request: URLRequest) async throws -> (Data, Int) {
        let url = try XCTUnwrap(request.url)
        switch url.path {
        case "/root/api/v2/auth/login":
            return (Data(#"{"access_token":"access","refresh_token":"refresh","expires_in":3600,"user":{"id":"7","username":"fixture"}}"#.utf8), 200)
        case "/root/api/v2/profiles/family/verify-pin":
            return (Data(#"{"valid":true,"profile_token":"fixture-proof"}"#.utf8), 200)
        default:
            break
        }
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Token"), "fixture-proof")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-cache")
        switch url.path {
        case "/root/api/v2/requests/status":
            calls.append("status")
            XCTAssertNil(url.query())
            return (try JSONSerialization.data(withJSONObject: ["requests_enabled": true, "allowed": allowed]), 200)
        case "/root/api/v2/watchlist/titles":
            calls.append("watchlist")
            XCTAssertEqual(url.query(), "limit=100")
            if delaysWatchlist {
                await withCheckedContinuation { release in
                    watchlistRelease = release
                    watchlistStarted?.resume()
                    watchlistStarted = nil
                }
            }
            return (Data(#"""
                {"items":[
                  {"media_type":"movie","tmdb_id":949,"title":"Expedition"},
                  {"media_type":"series","tmdb_id":949,"title":"Expedition","release_date":"2022-02-18","content_rating":"TV-MA"},
                  {"media_type":"movie","tmdb_id":71,"title":"Owned Library Movie","library_content_id":"silo-local"},
                  {"media_type":"movie","tmdb_id":949,"title":"Duplicate"},
                  {"media_type":"music","tmdb_id":949,"title":"Invalid media kind"},
                  {"media_type":"movie","title":"Malformed"}
                ]}
                """#.utf8), 200)
        default:
            XCTFail("Unexpected Watchlist endpoint \(url.path)")
            throw URLError(.unsupportedURL)
        }
    }
}

extension SiloRequestsTests {
    func testTypedWatchlistChangesReconcileBothLostResponsesWithoutRepeatingWrites() async throws {
        let transport = SiloWatchlistEditTransport(mode: .appliedThenLost)
        let (client, profile) = try await watchlistEditSession(transport)
        let series = SiloRequestTitle.ID(kind: .series, tmdbID: 949)
        let added = try await client.setRequestWatchlist(series, included: true, forProfile: profile)
        XCTAssertTrue(added)
        let repeatedAdd = try await client.setRequestWatchlist(series, included: true, forProfile: profile)
        XCTAssertTrue(repeatedAdd)
        let removed = try await client.setRequestWatchlist(series, included: false, forProfile: profile)
        XCTAssertFalse(removed)
        let repeatedRemove = try await client.setRequestWatchlist(series, included: false, forProfile: profile)
        XCTAssertFalse(repeatedRemove)
        let calls = await transport.calls
        XCTAssertEqual(calls.filter { $0.hasPrefix("write:") }, ["write:PUT:series:949", "write:DELETE:series:949"])
        XCTAssertEqual(Array(calls.prefix(5)), ["status", "detail", "write:PUT:series:949", "status", "detail"])
    }

    func testUnknownWatchlistOutcomeFencesBothDirectionsUntilVerified() async throws {
        let transport = SiloWatchlistEditTransport(mode: .notAppliedThenLost)
        let (client, profile) = try await watchlistEditSession(transport)
        let series = SiloRequestTitle.ID(kind: .series, tmdbID: 949)
        for target in [true, true, false] {
            do {
                _ = try await client.setRequestWatchlist(series, included: target, forProfile: profile)
                XCTFail("Neither direction may write while the previous change remains uncertain.")
            } catch SiloWatchlistChangeError.unconfirmed(_) {}
        }
        let pending = await client.pendingWatchlistChange(series, forProfile: profile)
        XCTAssertEqual(pending, true)
        let unresolved = try await client.checkWatchlistChange(series, forProfile: profile)
        XCTAssertNil(unresolved)
        await transport.finishOldWrite()
        let resolved = try await client.checkWatchlistChange(series, forProfile: profile)
        XCTAssertEqual(resolved, true)
        let calls = await transport.calls
        XCTAssertEqual(calls.filter { $0.hasPrefix("write:") }, ["write:PUT:series:949"])
    }

    func testWatchlistEditsNeverWriteForRevokedUnknownOrMismatchedTitleScope() async throws {
        for mode in [SiloWatchlistEditTransport.Mode.revoked, .missingMembership, .wrongKind] {
            let transport = SiloWatchlistEditTransport(mode: mode)
            let (client, profile) = try await watchlistEditSession(transport)
            let series = SiloRequestTitle.ID(kind: .series, tmdbID: 949)
            do {
                _ = try await client.setRequestWatchlist(series, included: true, forProfile: profile)
                XCTFail("Only a verified typed title and explicit membership can authorize a write.")
            } catch {}
            let calls = await transport.calls
            XCTAssertFalse(calls.contains { $0.hasPrefix("write:") })
        }
    }

    func testWatchlistUnknownStateStaysWithTheOriginalProfileAcrossSelection() async throws {
        let transport = SiloWatchlistEditTransport(mode: .notAppliedThenLost)
        let (client, profile) = try await watchlistEditSession(transport)
        let series = SiloRequestTitle.ID(kind: .series, tmdbID: 949)
        do {
            _ = try await client.setRequestWatchlist(series, included: true, forProfile: profile)
            XCTFail("An interrupted write must be held for reconciliation.")
        } catch SiloWatchlistChangeError.unconfirmed(_) {}
        try await client.selectProfile(.init(id: "other", name: "Other", hasPIN: false, isPrimary: false, isChild: false), pin: nil)
        let activeOther = await client.activeProfile
        let other = try XCTUnwrap(activeOther)
        let otherPending = await client.pendingWatchlistChange(series, forProfile: other)
        XCTAssertNil(otherPending)
        let oldPending = await client.pendingWatchlistChange(series, forProfile: profile)
        XCTAssertNil(oldPending)
        try await client.selectProfile(.init(id: "family", name: "Family", hasPIN: true, isPrimary: true, isChild: false), pin: "1234")
        let activeAgain = await client.activeProfile
        let familyAgain = try XCTUnwrap(activeAgain)
        let familyPending = await client.pendingWatchlistChange(series, forProfile: familyAgain)
        XCTAssertEqual(familyPending, true)
    }

    private func watchlistEditSession(_ transport: SiloWatchlistEditTransport) async throws -> (SiloClient, SiloClient.ProfileIdentity) {
        let client = SiloClient(baseURL: try XCTUnwrap(URL(string: "https://silo.example/root")), deviceID: "fixture") {
            try await transport.answer($0)
        }
        _ = try await client.signIn(username: "fixture", password: "fixture")
        try await client.selectProfile(.init(id: "family", name: "Family", hasPIN: true, isPrimary: true, isChild: false), pin: "1234")
        let active = await client.activeProfile
        return (client, try XCTUnwrap(active))
    }
}

private actor SiloWatchlistEditTransport {
    enum Mode: Equatable { case appliedThenLost, notAppliedThenLost, revoked, missingMembership, wrongKind }

    private let mode: Mode
    private var included = false
    private(set) var calls: [String] = []

    init(mode: Mode) { self.mode = mode }

    func finishOldWrite() { included = true }

    func answer(_ request: URLRequest) throws -> (Data, Int) {
        let url = try XCTUnwrap(request.url)
        switch url.path {
        case "/root/api/v2/auth/login":
            return (Data(#"{"access_token":"access","refresh_token":"refresh","expires_in":3600,"user":{"id":"7","username":"fixture"}}"#.utf8), 200)
        case "/root/api/v2/profiles/family/verify-pin":
            return (Data(#"{"valid":true,"profile_token":"fixture-proof"}"#.utf8), 200)
        default:
            break
        }
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Token"), "fixture-proof")
        XCTAssertNil(url.query())
        switch url.path {
        case "/root/api/v2/requests/status":
            XCTAssertEqual(request.httpMethod, "GET")
            calls.append("status")
            return (try JSONSerialization.data(withJSONObject: ["requests_enabled": true, "allowed": mode != .revoked]), 200)
        case "/root/api/v2/requests/detail/series/949":
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-cache")
            calls.append("detail")
            var payload: [String: Any] = ["media_type": mode == .wrongKind ? "movie" : "series", "tmdb_id": 949,
                                          "title": "The Exact Series", "request": ["state": "pending"]]
            if mode != .missingMembership { payload["in_watchlist"] = included }
            return (try JSONSerialization.data(withJSONObject: payload), 200)
        case "/root/api/v2/watchlist/titles/series/949":
            let method = try XCTUnwrap(request.httpMethod)
            XCTAssertTrue(["PUT", "DELETE"].contains(method))
            XCTAssertNil(request.httpBody)
            calls.append("write:" + method + ":series:949")
            if mode == .appliedThenLost { included = method == "PUT" }
            throw URLError(.networkConnectionLost)
        default:
            XCTFail("Unexpected Watchlist edit endpoint \(url.path)")
            throw URLError(.unsupportedURL)
        }
    }
}

extension SiloRequestsTests {
    func testRequestLibraryOpeningUsesExactTypedIdentityAndSelectedProfile() async throws {
        for kind in [SiloRequestTitle.Kind.movie, .series] {
            let transport = SiloRequestLibraryTransport(kind: kind)
            let (client, profile) = try await requestLibrarySession(transport)
            let id = SiloRequestTitle.ID(kind: kind, tmdbID: 949)
            let opening = try await client.openRequestLibraryTitle(id, contentID: kind.rawValue + "-linked", forProfile: profile)
            XCTAssertEqual(opening.title.id, kind.rawValue + "-linked")
            XCTAssertEqual(opening.title.kind.rawValue, kind.rawValue)
            XCTAssertTrue(opening.matches(opening.title, forProfile: profile))
            try await client.selectProfile(.init(id: "other", name: "Other", hasPIN: false, isPrimary: false, isChild: false), pin: nil)
            let active = await client.activeProfile
            XCTAssertFalse(opening.matches(opening.title, forProfile: try XCTUnwrap(active)))
            let calls = await transport.calls
            XCTAssertEqual(calls, ["status", "request:" + kind.rawValue, "library:" + kind.rawValue + "-linked"])
        }
    }

    func testRequestLibraryOpeningRefusesRevokedChangedOrMismatchedLinksWithoutPlayback() async throws {
        for (mode, authorizedCatalogRead) in [
            (SiloRequestLibraryTransport.Mode.revoked, false), (.wrongRequestKind, false), (.missingLink, false),
            (.changedLink, false), (.wrongCatalogID, true), (.wrongCatalogKind, true),
        ] {
            let transport = SiloRequestLibraryTransport(kind: .movie, mode: mode)
            let (client, profile) = try await requestLibrarySession(transport)
            do {
                _ = try await client.openRequestLibraryTitle(.init(kind: .movie, tmdbID: 949), contentID: "movie-linked", forProfile: profile)
                XCTFail("A revoked, changed or mismatched link must never authorize a title opening.")
            } catch {}
            let calls = await transport.calls
            XCTAssertEqual(calls.contains("library:movie-linked"), authorizedCatalogRead)
            XCTAssertFalse(calls.contains { $0.hasPrefix("playback:") })
        }
    }

    func testLinkedTitlePlaybackRequiresVerifiedCatalogDetailAndRetainsItsOriginalProfile() async throws {
        let transport = SiloRequestLibraryTransport(kind: .movie)
        let (client, profile) = try await requestLibrarySession(transport)
        let id = SiloRequestTitle.ID(kind: .movie, tmdbID: 949)
        let opening = try await client.openRequestLibraryTitle(id, contentID: "movie-linked", forProfile: profile)

        XCTAssertFalse(opening.title.permitsScopedPlayback(verified: nil, loadedProfile: profile, requiredProfile: opening.profile))
        XCTAssertFalse(opening.title.permitsScopedPlayback(verified: opening.title, loadedProfile: nil, requiredProfile: opening.profile))
        let wrongKind = try JSONDecoder().decode(SiloTitle.self, from: Data(#"{"content_id":"movie-linked","type":"series","title":"Misidentified"}"#.utf8))
        XCTAssertFalse(opening.title.permitsScopedPlayback(verified: wrongKind, loadedProfile: profile, requiredProfile: opening.profile))
        XCTAssertTrue(opening.title.permitsScopedPlayback(verified: opening.title, loadedProfile: profile, requiredProfile: opening.profile))

        try await client.selectProfile(.init(id: "other", name: "Other", hasPIN: false, isPrimary: false, isChild: false), pin: nil)
        let other = await client.activeProfile
        XCTAssertFalse(opening.title.permitsScopedPlayback(verified: opening.title, loadedProfile: other, requiredProfile: opening.profile))
        do {
            _ = try await client.startPlayback(opening.title, startSeconds: 0, forProfile: opening.profile)
            XCTFail("The title’s original profile must be passed through and rejected after it retires.")
        } catch is CancellationError {}
        let calls = await transport.calls
        XCTAssertEqual(calls, ["status", "request:movie", "library:movie-linked"])
    }

    private func requestLibrarySession(_ transport: SiloRequestLibraryTransport) async throws -> (SiloClient, SiloClient.ProfileIdentity) {
        let client = SiloClient(baseURL: try XCTUnwrap(URL(string: "https://silo.example/root")), deviceID: "fixture") {
            try await transport.answer($0)
        }
        _ = try await client.signIn(username: "fixture", password: "fixture")
        try await client.selectProfile(.init(id: "family", name: "Family", hasPIN: true, isPrimary: true, isChild: false), pin: "1234")
        let active = await client.activeProfile
        return (client, try XCTUnwrap(active))
    }
}

private actor SiloRequestLibraryTransport {
    enum Mode: Equatable { case linked, revoked, wrongRequestKind, missingLink, changedLink, wrongCatalogID, wrongCatalogKind }

    private let kind: SiloRequestTitle.Kind
    private let mode: Mode
    private(set) var calls: [String] = []

    init(kind: SiloRequestTitle.Kind, mode: Mode = .linked) {
        self.kind = kind
        self.mode = mode
    }

    func answer(_ request: URLRequest) throws -> (Data, Int) {
        let url = try XCTUnwrap(request.url)
        switch url.path {
        case "/root/api/v2/auth/login":
            return (Data(#"{"access_token":"access","refresh_token":"refresh","expires_in":3600,"user":{"id":"7","username":"fixture"}}"#.utf8), 200)
        case "/root/api/v2/profiles/family/verify-pin":
            return (Data(#"{"valid":true,"profile_token":"fixture-proof"}"#.utf8), 200)
        default:
            break
        }
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Token"), "fixture-proof")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-cache")
        let linkedID = kind.rawValue + "-linked"
        let oppositeKind = kind == .movie ? "series" : "movie"
        let payload: [String: Any]
        switch url.path {
        case "/root/api/v2/requests/status":
            calls.append("status")
            payload = ["requests_enabled": true, "allowed": mode != .revoked]
        case "/root/api/v2/requests/detail/" + kind.rawValue + "/949":
            calls.append("request:" + kind.rawValue)
            var details: [String: Any] = ["tmdb_id": 949, "media_type": mode == .wrongRequestKind ? oppositeKind : kind.rawValue,
                                          "title": "Linked Request", "availability": "available"]
            if mode != .missingLink { details["library_content_id"] = mode == .changedLink ? "changed-library-id" : linkedID }
            payload = details
        case "/root/api/v2/catalog/items/" + linkedID:
            calls.append("library:" + linkedID)
            XCTAssertEqual(url.query(), "image_size=large")
            payload = ["content_id": mode == .wrongCatalogID ? "different-library-id" : linkedID,
                       "title": "Linked Catalog Title", "type": mode == .wrongCatalogKind ? oppositeKind : kind.rawValue]
        default:
            calls.append("playback:" + url.path)
            XCTFail("Unexpected request-library handoff endpoint \(url.path)")
            throw URLError(.unsupportedURL)
        }
        return (try JSONSerialization.data(withJSONObject: payload), 200)
    }
}
