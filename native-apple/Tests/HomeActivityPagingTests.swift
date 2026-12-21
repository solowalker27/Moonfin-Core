import Foundation
import XCTest
@testable import MoonfinNative

final class HomeActivityPagingTests: XCTestCase {
    func testIndependentCursorsAdvanceRawPagesAndRetryOnlyTheFailedSource() throws {
        let first = try item("first", "2026-07-01T00:00:00Z")
        let next = try item("next", "2026-06-01T00:00:00Z")
        let resumed = try item("resumed", "2026-09-01T00:00:00Z")
        let arriving = try item("arriving", "2026-10-01T00:00:00Z")
        let owner = scope()
        var pager = CombinedHomeActivityPaging(scope: owner, resume: page([first], total: 20, repeatCount: 18),
                                               nextUp: page([next], total: 20, repeatCount: 18))
        let firstRequest = try XCTUnwrap(pager.start())
        XCTAssertEqual(firstRequest.offsets, [.resume: 18, .nextUp: 18])
        XCTAssertNil(pager.start())
        pager.finish(firstRequest, pages: [.resume: page([first, resumed], total: 20)], currentScope: owner)
        XCTAssertEqual(pager.items.map(\.id), ["first", "next", "resumed"])
        XCTAssertEqual(pager.resumeIDs, ["first", "resumed"])
        XCTAssertTrue(pager.hasFailure)

        let retry = try XCTUnwrap(pager.start())
        XCTAssertEqual(retry.offsets, [.nextUp: 18])
        pager.finish(retry, pages: [.nextUp: page([next, arriving], total: 20)], currentScope: owner)
        XCTAssertEqual(pager.items.map(\.id), ["first", "next", "resumed", "arriving"])
        XCTAssertFalse(pager.canLoadMore)
        XCTAssertFalse(pager.hasFailure)
    }

    // Flutter home_merged_resume_paging_test.dart retains all existing positions while sorting each arriving batch.
    func testLateBatchSortsOnlyUnseenArrivalsAndNeverReplacesTheDisplayedCopy() throws {
        let displayed = try item("displayed", "2026-07-01T00:00:00Z")
        let duplicate = try item("displayed", "2026-10-01T00:00:00Z")
        let missingDate = try item("same")
        let datedCopy = try item("same", "2026-09-01T00:00:00Z")
        let undated = try item("undated")
        let result = CombinedHomeActivity.titles(resume: [duplicate, missingDate], nextUp: [undated, datedCopy],
                                                 appendingTo: [displayed])
        XCTAssertEqual(result, [displayed, datedCopy, undated])
    }

    func testASuccessfulDuplicateOnlyRawPageDoesNotSkipALaterPage() throws {
        let duplicate = try item("existing")
        let owner = scope()
        var pager = CombinedHomeActivityPaging(scope: owner, resume: page([duplicate], total: 37, repeatCount: 18),
                                               nextUp: page([], total: 0))
        let request = try XCTUnwrap(pager.start())
        pager.finish(request, pages: [.resume: page([duplicate], total: 37, repeatCount: 18)], currentScope: owner)
        XCTAssertEqual(pager.items, [duplicate])
        XCTAssertEqual(pager.start()?.offsets, [.resume: 36])
    }

    func testUnknownTotalsUseRawPagesAndStopWhenTheProviderRepeatsAPage() throws {
        let initial = try item("a")
        let owner = scope()
        var pager = CombinedHomeActivityPaging(scope: owner, resume: page([initial], repeatCount: 18), nextUp: nil)
        let request = try XCTUnwrap(pager.start())
        XCTAssertEqual(request.offsets, [.resume: 18, .nextUp: 0])
        pager.finish(request, pages: [.resume: page([initial], repeatCount: 18), .nextUp: page([], total: 0)],
                     currentScope: owner)
        XCTAssertEqual(pager.items, [initial])
        XCTAssertFalse(pager.canLoadMore)
    }

    func testLayoutProfileAndRevisionInvalidateLateResponses() throws {
        let owner = scope()
        let first = try item("first")
        let late = try item("retired")
        let changes: [CombinedHomeActivityPaging.Scope?] = [nil, scope(host: "other"), scope(revision: 2)]
        for changed in changes {
            var pager = CombinedHomeActivityPaging(scope: owner, resume: page([first], total: 2), nextUp: page([], total: 0))
            let retired = try XCTUnwrap(pager.start())
            pager.finish(retired, pages: [.resume: page([late], total: 2)], currentScope: changed)
            XCTAssertEqual(pager.items, [first])
            pager.cancel()
            let replacement = try XCTUnwrap(pager.start())
            pager.finish(retired, pages: [.resume: page([late], total: 2)], currentScope: owner)
            XCTAssertEqual(pager.items, [first])
            XCTAssertEqual(pager.request, replacement)
        }
    }

    func testBothProvidersReuseTheAuthenticatedOffsetsWithTheirExistingRoutes() throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let server = MediaServer(session: session(kind: kind))
            let resume = try server.request(for: CombinedHomeActivityPaging.Source.resume.endpoint(offset: 18))
            let next = try server.request(for: CombinedHomeActivityPaging.Source.nextUp.endpoint(offset: 18))
            XCTAssertEqual(resume.httpMethod, "GET")
            XCTAssertEqual(next.httpMethod, "GET")
            XCTAssertEqual(try XCTUnwrap(resume.url).path,
                           kind == .jellyfin ? "/media/UserItems/Resume" : "/media/Users/fixture/Items/Resume")
            XCTAssertEqual(try XCTUnwrap(next.url).path, "/media/Shows/NextUp")
            let resumeQuery = try query(resume)
            let nextQuery = try query(next)
            XCTAssertEqual(resumeQuery["StartIndex"], "18")
            XCTAssertEqual(resumeQuery["Limit"], "18")
            XCTAssertEqual(resumeQuery["MediaTypes"], "Video")
            XCTAssertEqual(nextQuery["StartIndex"], "18")
            XCTAssertEqual(nextQuery["Limit"], "18")
            XCTAssertEqual(nextQuery["UserId"], "fixture")
            XCTAssertEqual(nextQuery["LegacyNextUp"], kind == .emby ? "true" : nil)
            XCTAssertNil(nextQuery["EnableResumable"])
            XCTAssertNil(nextQuery["NextUpDateCutoff"])
            XCTAssertTrue(resume.allHTTPHeaderFields?.values.contains(where: { $0.contains("fixture-token") }) == true)
            XCTAssertTrue(next.allHTTPHeaderFields?.values.contains(where: { $0.contains("fixture-token") }) == true)
        }
    }

    func testPlexReadsItsOwnSharedHubAndMaintainsIndependentResumeAndNextUpCursors() throws {
        XCTAssertTrue(CombinedHomeActivityPaging.supports(.plex))
        let profile = session(kind: .plex)
        let owner = CombinedHomeActivityPaging.Scope(session: profile, homeRevision: 1)
        let server = MediaServer(session: profile)
        let resumed: [[String: Any]] = (1...20).map { [
            "ratingKey": "\($0)", "title": "Resumed \($0)", "type": "movie", "viewOffset": $0 == 1 ? 0 : 3_000
        ] }
        let upcoming: [[String: Any]] = (18...37).map { [
            "ratingKey": "\($0)", "title": "Upcoming \($0)", "type": "episode"
        ] }
        let hub = try JSONSerialization.data(withJSONObject: ["MediaContainer": ["Metadata": upcoming + resumed, "totalSize": 999]])
        let firstResume = try PlexCatalog.decodePage(hub, endpoint: .resume(startIndex: nil))
        XCTAssertEqual(firstResume.items.first?.userData?.positionTicks, 0)
        XCTAssertEqual(firstResume.total, 20)
        var pager = CombinedHomeActivityPaging(scope: owner, resume: firstResume, nextUp: nil)
        let first = try XCTUnwrap(pager.start())
        XCTAssertEqual(first.offsets, [.resume: 18, .nextUp: 0])
        let firstPages = try Dictionary(uniqueKeysWithValues: first.offsets.map { source, offset in
            let endpoint = source.endpoint(offset: offset)
            let request = try server.request(for: endpoint)
            XCTAssertEqual(request.url?.path, "/media/hubs/continueWatching/items")
            XCTAssertNil(request.url?.query)
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), profile.token)
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Client-Identifier"), profile.deviceID)
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            return (source, try PlexCatalog.decodePage(hub, endpoint: endpoint))
        })
        pager.finish(first, pages: firstPages, currentScope: owner)
        XCTAssertEqual(pager.items.count, 35)
        XCTAssertEqual(pager.items.first { $0.id == "18" }?.name, "Resumed 18")
        XCTAssertEqual(pager.resumeIDs, Set((1...20).map(String.init)))

        let last = try XCTUnwrap(pager.start())
        XCTAssertEqual(last.offsets, [.nextUp: 18])
        let lastPage = try PlexCatalog.decodePage(hub, endpoint: .nextUp(startIndex: 18))
        let changedToken = session(kind: .plex, token: "replacement-token")
        let replacement = CombinedHomeActivityPaging.Scope(session: changedToken, homeRevision: 1)
        pager.finish(last, pages: [.nextUp: lastPage], currentScope: replacement)
        XCTAssertEqual(pager.items.count, 35)
        pager.finish(last, pages: [.nextUp: lastPage], currentScope: owner)
        XCTAssertEqual(pager.items.map(\.id).suffix(2), ["36", "37"])
        XCTAssertFalse(pager.canLoadMore)
    }

    private func page(_ items: [MediaItem], total: Int? = nil, repeatCount: Int = 1) -> MediaPage {
        MediaPage(items: Array(repeating: items, count: repeatCount).flatMap { $0 }, total: total)
    }

    private func item(_ id: String, _ played: String? = nil) throws -> MediaItem {
        var payload: [String: Any] = ["Id": id, "Name": id, "Type": "Episode"]
        if let played { payload["UserData"] = ["LastPlayedDate": played] }
        return try JSONDecoder().decode(MediaItem.self, from: JSONSerialization.data(withJSONObject: payload))
    }

    private func scope(host: String = "owner", revision: Int = 1) -> CombinedHomeActivityPaging.Scope {
        .init(session: session(host: host), homeRevision: revision)
    }

    private func session(host: String = "owner", kind: ServerKind = .jellyfin, token: String = "fixture-token") -> ServerSession {
        ServerSession(baseURL: URL(string: "https://\(host).example.test/media")!, serverName: host, kind: kind,
                      userID: "fixture", userName: "Fixture Viewer", token: token, deviceID: "fixture-device")
    }

    private func query(_ request: URLRequest) throws -> [String: String] {
        let url = try XCTUnwrap(request.url)
        return Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .compactMap { item in item.value.map { (item.name, $0) } })
    }

    func testContinuationRetainsTheLoadedBoundaryAndOnlyJellyfinUsesIt() throws {
        let cutoff = try Date.ISO8601FormatStyle().parse("2026-02-07T06:30:00Z")
        let owner = CombinedHomeActivityPaging.Scope(session: session(), homeRevision: 1, nextUpCutoff: cutoff)
        let item = try item("first")
        var pager = CombinedHomeActivityPaging(scope: owner, resume: page([item], total: 21, repeatCount: 18),
                                               nextUp: page([item], total: 21, repeatCount: 18))
        let request = try XCTUnwrap(pager.start())
        XCTAssertEqual(request.scope.nextUpCutoff, cutoff)
        for kind in [ServerKind.jellyfin, .emby] {
            let server = MediaServer(session: session(kind: kind))
            let next = try server.request(for: CombinedHomeActivityPaging.Source.nextUp.endpoint(
                offset: try XCTUnwrap(request.offsets[.nextUp]), nextUpCutoff: request.scope.nextUpCutoff))
            let resume = try server.request(for: CombinedHomeActivityPaging.Source.resume.endpoint(
                offset: try XCTUnwrap(request.offsets[.resume]), nextUpCutoff: request.scope.nextUpCutoff))
            let fields = try query(next)
            XCTAssertEqual(fields["NextUpDateCutoff"], kind == .jellyfin ? "2026-02-07T06:30:00Z" : nil)
            XCTAssertEqual(fields["LegacyNextUp"], kind == .emby ? "true" : nil)
            XCTAssertEqual(fields["UserId"], "fixture")
            XCTAssertEqual(fields["StartIndex"], "18")
            XCTAssertNil(try query(resume)["NextUpDateCutoff"])
            XCTAssertTrue(next.allHTTPHeaderFields?.values.contains { $0.contains("fixture-token") } == true)
        }
        let newWindow = CombinedHomeActivityPaging.Scope(session: session(), homeRevision: 1)
        pager.finish(request, pages: [.nextUp: page([try self.item("retired")], total: 21)], currentScope: newWindow)
        XCTAssertEqual(pager.items.map(\.id), ["first"])
    }

}

@MainActor
final class HomeResumeShelfLiveTests: XCTestCase {
    // test/ui/screens/home/home_row_failure_test.dart
    func testStockJellyfinDistinguishesATransientShelfFailureFromAnEmptyOrDeniedRead() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_HOME_RECOVERY_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1",
              let username = environment["MOONFIN_HOME_RECOVERY_USER"],
              let password = environment["MOONFIN_HOME_RECOVERY_PASSWORD"],
              let key = environment["MOONFIN_HOME_RECOVERY_KEY"],
              let oldTitle = environment["MOONFIN_HOME_RECOVERY_OLD_ITEM"],
              let newTitle = environment["MOONFIN_HOME_RECOVERY_NEW_ITEM"],
              let healthyTitle = environment["MOONFIN_HOME_RECOVERY_HEALTHY_ITEM"] else {
            throw XCTSkip("Run the stock Jellyfin Home recovery model integration.")
        }

        func change(_ phase: String, method: String = "POST") async throws -> [String: Int] {
            var request = URLRequest(url: url.appending(path: "fixture/" + phase))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode([String: Int].self, from: data)
        }

        let session = try await MediaServer.signIn(baseURL: url, kind: .jellyfin, username: username,
                                                    password: password, deviceID: UUID().uuidString)
        let catalog = CatalogModel(session: session)
        func hasHealthyTile() -> Bool {
            catalog.shelves.first { $0.id == HomeLayout.latest }?.items.contains { $0.id == healthyTitle } == true
        }
        await catalog.loadHome()
        let order = catalog.shelves.map(\.id)
        XCTAssertEqual(catalog.homeResumePage?.items.map(\.id), [oldTitle])
        XCTAssertTrue(hasHealthyTile())
        let initial = try await change("fail")
        await catalog.loadHome(force: true)
        let failed = try await change("state", method: "GET")
        XCTAssertEqual(failed["resumeFailures"], (initial["resumeFailures"] ?? 0) + 1)
        XCTAssertEqual(failed["wrongViewer"], 0)
        XCTAssertTrue(hasHealthyTile())
        XCTAssertEqual(catalog.homeResumePage?.items.map(\.id), [oldTitle], "A temporary stock failure must preserve the visible row.")
        XCTAssertEqual(catalog.shelves.map(\.id), order)

        _ = try await change("recover")
        let held = try await change("hold-resume")
        var isCurrentProfile = true
        let staleLoad = Task { await catalog.loadHome(force: true, whileCurrent: { isCurrentProfile }) }
        let deadline = ContinuousClock.now + .seconds(8)
        var inFlight = try await change("state", method: "GET")
        while inFlight["heldResumeReads"] == held["heldResumeReads"], ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
            inFlight = try await change("state", method: "GET")
        }
        XCTAssertEqual(inFlight["heldResumeReads"], (held["heldResumeReads"] ?? 0) + 1)
        isCurrentProfile = false
        _ = try await change("release-resume")
        await staleLoad.value
        XCTAssertEqual(catalog.homeResumePage?.items.map(\.id), [oldTitle],
                       "A real late response must not publish after its profile has gone away.")
        XCTAssertEqual(catalog.shelves.map(\.id), order)

        await catalog.loadHome(force: true)
        XCTAssertEqual(catalog.homeResumePage?.items.map(\.id), [newTitle])
        XCTAssertEqual(catalog.shelves.map(\.id), order)

        _ = try await change("deny")
        await catalog.loadHome(force: true)
        XCTAssertNil(catalog.homeResumePage)
        XCTAssertFalse(catalog.shelves.contains { $0.id == HomeLayout.resume })
        XCTAssertTrue(hasHealthyTile())

        _ = try await change("restore")
        await catalog.loadHome(force: true)
        XCTAssertEqual(catalog.homeResumePage?.items.map(\.id), [newTitle])

        _ = try await change("empty")
        await catalog.loadHome(force: true)
        XCTAssertEqual(catalog.homeResumePage?.items, [])
        XCTAssertFalse(catalog.shelves.contains { $0.id == HomeLayout.resume })
        XCTAssertTrue(hasHealthyTile())
    }
}

final class HomeAvailabilityRecoveryTests: XCTestCase {
    // test/ui/screens/home/home_reachability_reload_test.dart
    func testOnlyConfirmedTransportLossFollowedByReachabilityReloads() {
        var recovery = HomeAvailabilityRecovery()
        let observation = recovery.begin(scope("viewer"))
        XCTAssertEqual(recovery.interval, .seconds(30))
        XCTAssertFalse(recovery.receive(.reachable, from: observation, resumeRevision: 1))
        XCTAssertFalse(recovery.receive(.inconclusive, from: observation, resumeRevision: 1))
        XCTAssertFalse(recovery.receive(.reachable, from: observation, resumeRevision: 1))

        XCTAssertFalse(recovery.receive(.unreachable, from: observation, resumeRevision: 1))
        XCTAssertEqual(recovery.interval, .seconds(5))
        XCTAssertFalse(recovery.receive(.unreachable, from: observation, resumeRevision: 1))
        XCTAssertEqual(recovery.interval, .seconds(10))
        XCTAssertFalse(recovery.receive(.inconclusive, from: observation, resumeRevision: 1))
        XCTAssertEqual(recovery.interval, .seconds(20))
        XCTAssertFalse(recovery.receive(.unreachable, from: observation, resumeRevision: 1))
        XCTAssertEqual(recovery.interval, .seconds(30))
        XCTAssertTrue(recovery.receive(.reachable, from: observation, resumeRevision: 1))
        XCTAssertFalse(recovery.receive(.reachable, from: observation, resumeRevision: 1))
        recovery.complete(observation, committed: true)
        XCTAssertFalse(recovery.receive(.reachable, from: observation, resumeRevision: 1))
    }

    func testLateResultsCannotArmOrRecoverAnotherProfileOrObservation() {
        var recovery = HomeAvailabilityRecovery()
        let old = recovery.begin(scope("old"))
        XCTAssertFalse(recovery.receive(.unreachable, from: old, resumeRevision: 1))

        let current = recovery.begin(scope("current"))
        XCTAssertFalse(recovery.receive(.reachable, from: old, resumeRevision: 1))
        XCTAssertFalse(recovery.receive(.unreachable, from: old, resumeRevision: 1))
        XCTAssertFalse(recovery.receive(.reachable, from: current, resumeRevision: 1))
        XCTAssertFalse(recovery.receive(.unreachable, from: current, resumeRevision: 1))

        let next = recovery.begin(current.scope)
        XCTAssertFalse(recovery.receive(.reachable, from: current, resumeRevision: 1))
        XCTAssertTrue(recovery.receive(.reachable, from: next, resumeRevision: 1))
        recovery.complete(current, committed: true)
        recovery.complete(next, committed: false)
        XCTAssertTrue(recovery.receive(.reachable, from: next, resumeRevision: 1),
                      "A canceled load still needs to recover for the same profile.")

        let reselected = recovery.begin(.init(session: next.scope.session, profileRevision: UUID()))
        XCTAssertFalse(recovery.receive(.unreachable, from: next, resumeRevision: 1))
        XCTAssertFalse(recovery.receive(.reachable, from: reselected, resumeRevision: 1))
    }

    func testExplicitRefreshCoalescesIfItLandedOrDefersWhileStillRunning() {
        var recovery = HomeAvailabilityRecovery()
        let observation = recovery.begin(scope("viewer"))
        XCTAssertFalse(recovery.receive(.unreachable, from: observation, resumeRevision: 1))
        XCTAssertFalse(recovery.receive(.reachable, from: observation, resumeRevision: 1, isRefreshing: true))
        XCTAssertFalse(recovery.receive(.reachable, from: observation, resumeRevision: 2))
        XCTAssertFalse(recovery.receive(.reachable, from: observation, resumeRevision: 2))

        XCTAssertFalse(recovery.receive(.unreachable, from: observation, resumeRevision: 2))
        XCTAssertFalse(recovery.receive(.reachable, from: observation, resumeRevision: 2, isRefreshing: true))
        XCTAssertTrue(recovery.receive(.reachable, from: observation, resumeRevision: 2))
        XCTAssertFalse(recovery.receive(.reachable, from: observation, resumeRevision: 2))
    }

    private func scope(_ viewer: String) -> HomeAvailabilityRecovery.Scope {
        .init(session: ServerSession(baseURL: URL(string: "https://jellyfin.invalid")!, serverName: "Fixture",
                                     kind: .jellyfin, userID: viewer, userName: viewer, token: "fixture",
                                     deviceID: "signed-test"), profileRevision: UUID())
    }
}

@MainActor
final class HomeNextUpShelfLiveTests: XCTestCase {
    // test/ui/screens/home/home_row_failure_test.dart
    func testStockJellyfinRetainedNextUpKeepsItsCutoffAndDoesNotCrossWindowChanges() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_HOME_RECOVERY_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1",
              let username = environment["MOONFIN_HOME_RECOVERY_USER"],
              let password = environment["MOONFIN_HOME_RECOVERY_PASSWORD"],
              let key = environment["MOONFIN_HOME_RECOVERY_KEY"],
              let bookmark = environment["MOONFIN_HOME_RECOVERY_OLD_ITEM"],
              let second = environment["MOONFIN_HOME_NEXT_UP_SECOND"],
              let third = environment["MOONFIN_HOME_NEXT_UP_THIRD"] else {
            throw XCTSkip("Run the stock Jellyfin episodic Next Up integration.")
        }

        func fixture(_ action: String) async throws -> [String: Int] {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode([String: Int].self, from: data)
        }

        let session = try await MediaServer.signIn(baseURL: url, kind: .jellyfin, username: username,
                                                    password: password, deviceID: UUID().uuidString)
        let catalog = CatalogModel(session: session)
        await catalog.updateHomeNextUpWindow(.days365)
        if catalog.homeNextUpPage == nil { await catalog.loadHome() }
        let originalCutoff = try XCTUnwrap(catalog.homeNextUpCutoff)
        XCTAssertEqual(catalog.homeNextUpPage?.items.map(\.id), [second])
        XCTAssertEqual(catalog.homeResumePage?.items.map(\.id), [bookmark])

        let before = try await fixture("next-fail")
        await catalog.loadHome(force: true)
        let failed = try await fixture("state")
        XCTAssertEqual(failed["nextUpFailures"], (before["nextUpFailures"] ?? 0) + 1)
        XCTAssertEqual(catalog.homeNextUpPage?.items.map(\.id), [second])
        XCTAssertEqual(catalog.homeNextUpCutoff, originalCutoff, "Paging a retained row must use its own original cutoff.")
        XCTAssertEqual(catalog.homeResumePage?.items.map(\.id), [bookmark])

        await catalog.updateHomeNextUpWindow(.days30)
        XCTAssertNil(catalog.homeNextUpPage, "A window change cannot reuse Next Up contents loaded under the older cutoff.")
        XCTAssertFalse(catalog.shelves.contains { $0.id == HomeLayout.nextUp })
        XCTAssertEqual(catalog.homeResumePage?.items.map(\.id), [bookmark])

        _ = try await fixture("next-recover")
        await catalog.loadHome(force: true)
        XCTAssertEqual(catalog.homeNextUpPage?.items.map(\.id), [third])
        XCTAssertGreaterThan(try XCTUnwrap(catalog.homeNextUpCutoff), originalCutoff)
        let finished = try await fixture("state")
        XCTAssertEqual(finished["wrongViewer"], 0)
    }
}
