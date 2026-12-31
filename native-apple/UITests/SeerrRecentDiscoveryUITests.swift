import XCTest

#if os(iOS)
final class SeerrRecentDiscoveryUITests: XCTestCase {
    // test/data/viewmodels/seerr_issue_filter_test.dart and the issue row actions in seerr_requests_screen.dart.
    @MainActor
    func testViewerResolvesAndReopensOnlyTheirExactIssueFromTheFilteredList() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_SEERR_OWNED_ISSUE_STATUS_FIXTURE"] == "1",
              let address = ProcessInfo.processInfo.environment["MOONFIN_SEERR_RECENT_DISCOVER_FIXTURE_URL"],
              let fixture = URL(string: address), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the opt-in owned issue status fixture.")
        }

        struct Receipt: Decodable {
            struct Read: Decodable { let user: String; let path: String; let query: [String: String] }
            struct Event: Decodable {
                let method: String
                let id: Int
                let viewer: Bool
                let status: Int?
                let change: String?
            }

            let reads: [Read]
            let events: [Event]
            let statuses: [String: Int]
            let unexpectedMutations: [String]
        }

        func receipt() async throws -> Receipt {
            var request = URLRequest(url: fixture.appending(path: "fixture/owned-issue-state"))
            request.setValue("MediaBrowser Token=\"fixture-viewer\"", forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        let app = try openDiscover(username: "viewer")
        let issues = app.buttons["seerr.issues"]
        XCTAssertTrue(issues.waitForExistence(timeout: 8), app.debugDescription)
        issues.tap()
        let own = app.buttons["seerr.issue.81"]
        let another = app.buttons["seerr.issue.82"]
        let resolved = app.buttons["seerr.issue.83"]
        let stale = app.buttons["seerr.issue.84"]
        let ownAction = app.buttons["seerr.issue.row-status.81"]
        let staleAction = app.buttons["seerr.issue.row-status.84"]
        let filter = app.segmentedControls["seerr.issues.filter"]

        func chooseFilter(_ title: String) {
            let choice = filter.buttons[title]
            XCTAssertTrue(choice.waitForExistence(timeout: 8), app.debugDescription)
            choice.tap()
        }

        func waitForAction(_ control: XCUIElement, title: String) {
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", title), object: control)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 8), .completed, app.debugDescription)
        }

        XCTAssertTrue(own.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(another.exists)
        XCTAssertFalse(resolved.exists)
        chooseFilter("All")
        XCTAssertTrue(resolved.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(own.exists)
        own.tap()
        XCTAssertTrue(app.staticTexts["Originally reported picture judder."].waitForExistence(timeout: 8))
        app.buttons["Done"].tap()
        XCTAssertTrue(resolved.waitForExistence(timeout: 8), "Returning from the exact thread keeps the All filter.")
        let browsed = try await receipt()
        XCTAssertTrue(browsed.events.filter { $0.method != "GET" }.isEmpty)

        chooseFilter("Open")
        XCTAssertTrue(resolved.waitForNonExistence(timeout: 8))
        XCTAssertTrue(ownAction.waitForExistence(timeout: 6), "The owned Open row offers Resolve Issue without opening the thread.")
        XCTAssertEqual(ownAction.label, "Resolve")
        XCTAssertFalse(app.buttons["seerr.issue.row-status.82"].exists)
        let beforeResolve = try await receipt()
        ownAction.tap()
        waitForAction(ownAction, title: "Reopen")
        XCTAssertTrue(own.exists, "The updated row stays in place in the active filter.")
        XCTAssertTrue(another.exists)
        XCTAssertFalse(app.navigationBars["Issue"].exists)
        let afterResolve = try await receipt()
        XCTAssertEqual(afterResolve.statuses["81"], 2)
        XCTAssertEqual(afterResolve.statuses["82"], 1)
        XCTAssertEqual(afterResolve.reads.filter { $0.path == "/issue" }.count,
                       beforeResolve.reads.filter { $0.path == "/issue" }.count)

        chooseFilter("Resolved")
        XCTAssertTrue(resolved.waitForExistence(timeout: 8))
        XCTAssertTrue(own.waitForExistence(timeout: 8))
        XCTAssertFalse(another.exists)
        XCTAssertEqual(ownAction.label, "Reopen")
        ownAction.tap()
        waitForAction(ownAction, title: "Resolve")
        XCTAssertTrue(own.exists)
        XCTAssertTrue(resolved.exists)

        chooseFilter("Open")
        XCTAssertTrue(another.waitForExistence(timeout: 8))
        XCTAssertTrue(own.waitForExistence(timeout: 8))
        XCTAssertTrue(stale.waitForExistence(timeout: 8))
        XCTAssertTrue(staleAction.isHittable, app.debugDescription)
        staleAction.tap()
        waitForAction(staleAction, title: "Reopen")
        XCTAssertTrue(own.exists)
        XCTAssertTrue(another.exists)

        let final = try await receipt()
        let filters = final.reads.filter { $0.path == "/issue" }
        XCTAssertEqual(Set(filters.compactMap { $0.query["filter"] }), ["open", "all", "resolved"])
        XCTAssertTrue(filters.allSatisfy { $0.user == "viewer" && $0.query["skip"] == "0" && $0.query["take"] == "20" })
        let writes = final.events.enumerated().filter { $0.element.method != "GET" }
        XCTAssertEqual(writes.map { $0.element.id }, [81, 81])
        XCTAssertEqual(writes.compactMap { $0.element.change }, ["resolved", "open"])
        XCTAssertTrue(writes.allSatisfy { $0.element.viewer })
        let preflight = writes.compactMap { index, _ in index > 0 ? final.events[index - 1] : nil }
        XCTAssertEqual(preflight.map(\.method), ["GET", "GET"])
        XCTAssertEqual(preflight.map(\.id), [81, 81])
        XCTAssertEqual(preflight.compactMap(\.status), [1, 2])
        XCTAssertTrue(final.events.contains { $0.method == "GET" && $0.id == 84 && $0.status == 2 })
        XCTAssertEqual(final.statuses, ["81": 1, "82": 1, "83": 2, "84": 2])
        XCTAssertTrue(final.unexpectedMutations.isEmpty)
    }

    @MainActor
    func testDiscoverShortcutsOpenTheFourAuthorizedDestinations() async throws {
        let fixture = try shortcutsFixture()
        let app = try openDiscover(username: "reviewer")
        let initial = try await shelfReceipt(fixture)
        choose("Shelves", in: app)
        let heading = app.staticTexts["seerr.discovery.shelf.shortcuts.heading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 8), "Discover Shelves should start with its inline Shortcuts.")
        let movie = app.buttons["seerr.discovery.shortcut.movies"]
        let series = app.buttons["seerr.discovery.shortcut.series"]
        let requests = app.buttons["seerr.discovery.shortcut.requests"]
        let issues = app.buttons["seerr.discovery.shortcut.issues"]
        _ = try await shelfReceipt(fixture) {
            $0.calls("/discover/trending", user: "reviewer") > initial.calls("/discover/trending", user: "reviewer")
        }
        func select(_ tile: XCUIElement) {
            if !tile.isHittable { movie.swipeLeft() }
            XCTAssertTrue(tile.isHittable, app.debugDescription)
            tile.tap()
        }

        XCTAssertFalse(app.buttons["seerr.discovery.shortcut.discover"].exists)
        select(movie)
        XCTAssertTrue(app.navigationBars["Movies"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["seerr.related.item.movie:201"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["seerr.related.item.tv:202"].exists)
        tapVisible(app.buttons["seerr.discovery.shortcut.more"], in: app)
        XCTAssertTrue(app.buttons["seerr.related.item.movie:203"].waitForExistence(timeout: 8))
        tapVisible(app.buttons["seerr.discovery.shortcut.filters"], in: app)
        tapVisible(app.buttons["Genres"].firstMatch, in: app)
        let drama = app.descendants(matching: .any)["seerr.genre.18"].firstMatch
        XCTAssertTrue(drama.waitForExistence(timeout: 8), app.debugDescription)
        drama.switches.firstMatch.tap()
        tapVisible(app.buttons["seerr.discovery.filters.apply"], in: app)
        XCTAssertTrue(app.buttons["seerr.related.item.movie:204"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["seerr.related.item.movie:203"].exists)
        back(in: app)

        select(series)
        XCTAssertTrue(app.navigationBars["Series"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["seerr.related.item.tv:202"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["seerr.related.item.movie:201"].exists)
        back(in: app)

        select(requests)
        XCTAssertTrue(app.navigationBars["Requests"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["seerr.requests.row.54"].waitForExistence(timeout: 8))
        back(in: app)

        select(issues)
        XCTAssertTrue(app.navigationBars["Issues"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["seerr.issue.81"].waitForExistence(timeout: 8))
        let receipt = try await shelfReceipt(fixture)
        for path in ["/discover/movies", "/discover/tv", "/request", "/issue"] {
            XCTAssertGreaterThan(receipt.calls(path, user: "reviewer"), 0)
            XCTAssertEqual(receipt.calls(path, user: "viewer"), 0)
        }
        XCTAssertEqual(receipt.calls("/discover/trending", user: "reviewer"),
                       initial.calls("/discover/trending", user: "reviewer") + 1)
        XCTAssertTrue(receipt.mutations.isEmpty)
    }

    @MainActor
    func testDiscoverTypedBrowseFiltersContinueAcrossMaskedPagesAndRetainExactDetails() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_SEERR_BROWSE_RESULT_FILTERS_FIXTURE"] == "1" else {
            throw XCTSkip("Run with the authenticated Discover Browse result filters fixture.")
        }
        let fixture = try shortcutsFixture()
        let app = try openDiscover(username: "viewer")
        choose("Shelves", in: app)
        let movieShelf = app.buttons["seerr.discovery.shortcut.movies"]
        let seriesShelf = app.buttons["seerr.discovery.shortcut.series"]
        XCTAssertTrue(movieShelf.waitForExistence(timeout: 8))
        tapVisible(movieShelf, in: app)

        func item(_ kind: String, _ id: Int) -> XCUIElement {
            app.buttons["seerr.related.item.\(kind):\(id)"]
        }
        let availability = app.segmentedControls["seerr.discovery.shortcut.availability"]
        let initial = app.descendants(matching: .any)["seerr.discovery.shortcut.initial"].firstMatch
        let more = app.buttons["seerr.discovery.shortcut.more"]
        func selectStatus(_ rule: String) {
            XCTAssertTrue(availability.waitForExistence(timeout: 8), app.debugDescription)
            availability.buttons[rule].tap()
        }
        func selectInitial(_ letter: String) {
            tapVisible(initial, in: app)
            tapVisible(app.buttons[letter].firstMatch, in: app)
        }
        func browseReads(_ receipt: ShelfReceipt, kind: String) -> [ShelfReceipt.Read] {
            receipt.reads.filter { $0.user == "viewer" && $0.path == "/discover/\(kind)" && $0.query?["sortBy"] != nil }
        }

        XCTAssertTrue(item("movie", 910).waitForExistence(timeout: 8), app.debugDescription)
        tapVisible(app.buttons["seerr.discovery.shortcut.filters"], in: app)
        tapVisible(app.buttons["Genres"].firstMatch, in: app)
        let drama = app.descendants(matching: .any)["seerr.genre.18"].firstMatch
        XCTAssertTrue(drama.waitForExistence(timeout: 8), app.debugDescription)
        drama.switches.firstMatch.tap()
        tapVisible(app.buttons["seerr.discovery.filters.apply"], in: app)
        XCTAssertTrue(item("movie", 910).waitForExistence(timeout: 8), app.debugDescription)
        let start = try await shelfReceipt(fixture)

        selectStatus("Available")
        XCTAssertTrue(item("movie", 910).waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(more.waitForExistence(timeout: 8), app.debugDescription)
        let masked = try await shelfReceipt(fixture)
        let initialScan = Array(browseReads(masked, kind: "movies").dropFirst(browseReads(start, kind: "movies").count))
        XCTAssertEqual(initialScan.compactMap { $0.query?["page"] }, (1...6).map(String.init))
        XCTAssertTrue(initialScan.allSatisfy { ($0.query?.keys.sorted() ?? []) == ["genre", "page", "sortBy"]
            && $0.query?["genre"] == "18" && $0.query?["sortBy"] == "popularity.desc" })
        tapVisible(more, in: app)
        XCTAssertTrue(item("movie", 914).waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(item("movie", 915).exists)
        XCTAssertTrue(item("movie", 916).exists)
        XCTAssertFalse(item("movie", 913).exists)
        XCTAssertFalse(item("tv", 914).exists)
        let continued = try await shelfReceipt(fixture)
        XCTAssertEqual(browseReads(continued, kind: "movies").dropFirst(browseReads(masked, kind: "movies").count)
            .compactMap { $0.query?["page"] }, ["7", "8"])

        tapVisible(item("movie", 914), in: app)
        XCTAssertTrue(app.navigationBars["Exact Filtered Movie Details"].waitForExistence(timeout: 8), app.debugDescription)
        back(in: app)
        XCTAssertTrue(item("movie", 914).waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(availability.buttons["Available"].isSelected)
        let returned = try await shelfReceipt(fixture)
        XCTAssertEqual(browseReads(returned, kind: "movies").count, browseReads(continued, kind: "movies").count)

        selectStatus("Requested")
        XCTAssertTrue(item("movie", 910).waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(item("movie", 911).exists)
        selectInitial("A")
        XCTAssertTrue(item("movie", 911).waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(item("movie", 910).exists)
        XCTAssertFalse(item("movie", 914).exists)
        tapVisible(app.buttons["seerr.discovery.shortcut.resetResults"], in: app)
        XCTAssertTrue(item("movie", 910).waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(availability.buttons["All"].isSelected)
        let cleared = try await shelfReceipt(fixture)
        XCTAssertEqual(browseReads(cleared, kind: "movies").last?.query?["genre"], "18")
        back(in: app)

        tapVisible(seriesShelf, in: app)
        XCTAssertTrue(item("tv", 920).waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(availability.buttons["All"].isSelected)
        selectStatus("Available")
        selectInitial("#")
        XCTAssertTrue(item("tv", 914).waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(item("tv", 920).exists)
        XCTAssertFalse(item("movie", 914).exists)
        tapVisible(item("tv", 914), in: app)
        XCTAssertTrue(app.navigationBars["Exact Filtered Series Details"].waitForExistence(timeout: 8), app.debugDescription)
        back(in: app)
        XCTAssertTrue(item("tv", 914).waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(availability.buttons["Available"].isSelected)
        let final = try await shelfReceipt(fixture)
        XCTAssertTrue(browseReads(final, kind: "tv").allSatisfy { ($0.query?.keys.sorted() ?? []) == ["page", "sortBy"] })
        XCTAssertEqual(final.calls("/movie/914", user: "viewer"), 1)
        XCTAssertEqual(final.calls("/tv/914", user: "viewer"), 1)
        XCTAssertFalse(final.reads.contains { $0.user != "viewer" && $0.path.hasPrefix("/discover/") })
        XCTAssertTrue(final.mutations.isEmpty)
    }

    @MainActor
    func testDiscoverShortcutsRespectIssueAccessAndCanBeHidden() async throws {
        let fixture = try shortcutsFixture()
        let app = try openDiscover(username: "viewer")
        choose("Shelves", in: app)
        let heading = app.staticTexts["seerr.discovery.shelf.shortcuts.heading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["seerr.discovery.shortcut.issues"].exists)
        openShelfEditor(in: app)
        setShelf("shortcuts", enabled: false, in: app)
        closeShelfEditor(in: app)
        XCTAssertTrue(heading.waitForNonExistence(timeout: 8))
        choose("Trending", in: app)
        choose("Shelves", in: app)
        XCTAssertFalse(heading.exists)
        let receipt = try await shelfReceipt(fixture)
        XCTAssertEqual(receipt.calls("/issue", user: "viewer"), 0)
        XCTAssertTrue(receipt.mutations.isEmpty)
    }

    private func shortcutsFixture() throws -> URL {
        guard ProcessInfo.processInfo.environment["MOONFIN_SEERR_SHORTCUTS_FIXTURE"] == "1" else {
            throw XCTSkip("Run with the opt-in Discover Shortcuts fixture.")
        }
        return try discoverShelvesFixture()
    }

    @MainActor
    func testReviewerCanBrowseRecentlyAddedAndOtherViewersRecentRequests() throws {
        let app = try openDiscover(username: "reviewer")
        choose("Recently Added", in: app)
        let movie = app.buttons["seerr.discovery.item.movie:74"]
        XCTAssertTrue(movie.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(movie.staticTexts["New Library Film"].exists)
        XCTAssertTrue(app.buttons["seerr.discovery.item.tv:81"].staticTexts["Fallback Library Series"].exists)

        choose("Recent Requests", in: app)
        let other = app.buttons["seerr.discovery.item.movie:87"]
        XCTAssertTrue(other.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["seerr.discovery.item.movie:85"].exists)
        other.tap()
        XCTAssertTrue(app.navigationBars["Another Viewer's Request"].waitForExistence(timeout: 8), app.debugDescription)
    }

    @MainActor
    func testRegularViewerCannotBrowseRecentlyAddedAndOnlySeesOwnRequests() throws {
        let app = try openDiscover(username: "viewer")
        let menu = app.descendants(matching: .any)["seerr.discovery.feed"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 8), app.debugDescription)
        menu.tap()
        let recent = app.buttons["Recent Requests"]
        XCTAssertTrue(recent.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["Recently Added"].exists)
        recent.tap()

        XCTAssertTrue(app.buttons["seerr.discovery.item.movie:85"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["seerr.discovery.item.movie:87"].exists)
    }

    @MainActor
    func testDiscoverShelvesAllowLocalOrderVisibilityResetAndAnExactDetail() async throws {
        let fixture = try discoverShelvesFixture()
        let app = try openDiscover(username: "reviewer")
        choose("Shelves", in: app)
        let requests = app.staticTexts["seerr.discovery.shelf.recentRequests.heading"]
        let watchlist = app.staticTexts["seerr.discovery.shelf.watchlist.heading"]
        XCTAssertTrue(requests.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(watchlist.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertLessThan(requests.frame.minY, watchlist.frame.minY)
        let exact = app.buttons["seerr.discovery.shelf.watchlist.movie:90"]
        XCTAssertTrue(exact.waitForExistence(timeout: 10), app.debugDescription)
        tapVisible(exact, in: app)
        XCTAssertTrue(app.navigationBars["Exact Watchlist Movie Details"].waitForExistence(timeout: 10), app.debugDescription)
        tapVisible(app.navigationBars.firstMatch.buttons["BackButton"].firstMatch, in: app)
        XCTAssertTrue(requests.waitForExistence(timeout: 10), app.debugDescription)
        let retry = app.buttons["seerr.discovery.shelf.recentlyAdded.retry"]
        tapVisible(retry, in: app)
        let added = app.buttons["seerr.discovery.shelf.recentlyAdded.movie:74"]
        XCTAssertTrue(added.waitForExistence(timeout: 10), app.debugDescription)
        let receipt = try await shelfReceipt(fixture)
        XCTAssertEqual(receipt.calls("/media", user: "reviewer"), 2)
        XCTAssertEqual(receipt.calls("/movie/90", user: "reviewer"), 1)
        XCTAssertTrue(receipt.mutations.isEmpty)

        openShelfEditor(in: app)
        let moveTrending = app.buttons["seerr.discovery.shelves.move-up.trending"]
        for _ in 0..<3 { tapVisible(moveTrending, in: app) }
        setShelf("recentlyAdded", enabled: false, in: app)
        closeShelfEditor(in: app)
        let trending = app.staticTexts["seerr.discovery.shelf.trending.heading"]
        XCTAssertTrue(trending.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertLessThan(trending.frame.minY, requests.frame.minY)
        XCTAssertFalse(added.exists)
        XCTAssertFalse(app.buttons["seerr.discovery.shelf.trending.movie:64"].exists)
        XCTAssertFalse(app.buttons["seerr.discovery.shelf.trending.movie:65"].exists)
        choose("Trending", in: app)
        choose("Shelves", in: app)
        XCTAssertTrue(trending.waitForExistence(timeout: 10), app.debugDescription)
        let disabled = try await shelfReceipt(fixture)
        XCTAssertEqual(disabled.calls("/media", user: "reviewer"), 2)

        openShelfEditor(in: app)
        tapVisible(app.buttons["seerr.discovery.shelves.reset"], in: app)
        let recentlyAddedSwitch = app.switches["seerr.discovery.shelves.toggle.recentlyAdded"]
        XCTAssertEqual(recentlyAddedSwitch.value as? String, "1", app.debugDescription)
        closeShelfEditor(in: app)
        XCTAssertTrue(added.waitForExistence(timeout: 10), app.debugDescription)
        let reset = try await shelfReceipt(fixture)
        XCTAssertTrue(reset.mutations.isEmpty)
    }

    @MainActor
    func testDiscoverShelvesRespectOwnersAndDiscardAHeldPreviousProfile() async throws {
        let fixture = try discoverShelvesFixture()
        let app = try openDiscover(username: "reviewer")
        openShelfEditor(in: app)
        tapVisible(app.buttons["seerr.discovery.shelves.move-down.recentRequests"], in: app)
        closeShelfEditor(in: app)
        _ = try await URLSession.shared.data(from: fixture.appendingPathComponent("shelf-fixture/hold"))
        choose("Shelves", in: app)
        _ = try await shelfReceipt(fixture) { $0.held }
        XCTAssertTrue(app.buttons["seerr.discovery.shelf.recentRequests.movie:87"].waitForExistence(timeout: 10), app.debugDescription)
        let requests = app.staticTexts["seerr.discovery.shelf.recentRequests.heading"]
        let watchlist = app.staticTexts["seerr.discovery.shelf.watchlist.heading"]
        XCTAssertLessThan(watchlist.frame.minY, requests.frame.minY)

        let settings = app.tabBars.buttons["Settings"].firstMatch
        for _ in 0..<4 where !settings.isHittable { app.swipeDown() }
        tapVisible(settings, in: app)
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10), app.debugDescription)
        tapVisible(app.buttons["Switch or Add Account"], in: app)
        connect(username: "viewer", address: fixture.absoluteString, in: app)
        enterDiscover(in: app)
        _ = try await URLSession.shared.data(from: fixture.appendingPathComponent("shelf-fixture/release"))
        choose("Shelves", in: app)
        XCTAssertTrue(app.buttons["seerr.discovery.shelf.recentRequests.movie:85"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["seerr.discovery.shelf.watchlist.movie:91"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertLessThan(requests.frame.minY, watchlist.frame.minY)
        XCTAssertFalse(app.buttons["seerr.discovery.shelf.recentRequests.movie:87"].exists)
        XCTAssertFalse(app.buttons["seerr.discovery.shelf.watchlist.movie:90"].exists)
        XCTAssertFalse(app.staticTexts["seerr.discovery.shelf.recentlyAdded.heading"].exists)
        openShelfEditor(in: app)
        XCTAssertFalse(app.switches["seerr.discovery.shelves.toggle.recentlyAdded"].exists)
        let receipt = try await shelfReceipt(fixture)
        XCTAssertEqual(receipt.calls("/media", user: "viewer"), 0)
        let viewerRequests = receipt.reads.filter { $0.user == "viewer" && $0.path == "/request" }
        XCTAssertFalse(viewerRequests.isEmpty)
        XCTAssertTrue(viewerRequests.allSatisfy { $0.requestedBy == "31" })
        XCTAssertTrue(receipt.mutations.isEmpty)
    }

    @MainActor
    func testInlineManagedShelvesKeepServerOrderAndPageWithinTheAuthenticatedViewer() async throws {
        let fixture = try managedShelvesFixture()
        let app = try openDiscover(username: "viewer")
        let initial = try await shelfReceipt(fixture)
        XCTAssertTrue(initial.managedPages.isEmpty)
        _ = try await URLSession.shared.data(from: fixture.appendingPathComponent("shelf-fixture/fail-managed-settings"))
        choose("Shelves", in: app)
        reveal(app.buttons["seerr.discovery.shelf.trending.movie:4"], in: app)
        let settingsRetry = app.buttons["seerr.discovery.managed.retry"]
        for _ in 0..<8 where !settingsRetry.exists { app.swipeUp() }
        XCTAssertTrue(settingsRetry.waitForExistence(timeout: 8), "Shelves needs the inline server discovery list and independent retry.")
        tapVisible(settingsRetry, in: app)

        let filmHeading = app.staticTexts["seerr.discovery.managed.82:13.heading"]
        let seriesHeading = app.staticTexts["seerr.discovery.managed.21:21.heading"]
        let film = app.buttons["seerr.discovery.managed.82:13.movie:961"]
        reveal(film, in: app)
        tapVisible(app.buttons["seerr.discovery.managed.21:21.retry"], in: app)
        reveal(app.buttons["seerr.discovery.managed.21:21.tv:961"], in: app)
        XCTAssertLessThan(filmHeading.frame.minY, seriesHeading.frame.minY)
        XCTAssertEqual(app.buttons.matching(identifier: "seerr.discovery.managed.82:13.movie:961").count, 1)
        for filtered in 962...964 {
            XCTAssertFalse(app.buttons["seerr.discovery.managed.82:13.movie:\(filtered)"].exists)
        }
        XCTAssertFalse(app.staticTexts["Disabled Inline Shelf"].exists)
        XCTAssertFalse(app.staticTexts["Duplicate Built-In Shelf"].exists)
        XCTAssertFalse(app.staticTexts["Duplicate Inline Shelf"].exists)

        let previews = try await shelfReceipt(fixture)
        tapVisible(app.buttons["seerr.discovery.managed.82:13.all"], in: app)
        let inlineShelf = app.navigationBars["Inline Film Shelf"]
        XCTAssertTrue(inlineShelf.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["seerr.related.item.movie:961"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["seerr.related.item.movie:962"].exists,
                       "Discover See All keeps the slider’s available-title filter on its initial page.")
        let more = app.buttons["seerr.shelf.more"]
        tapVisible(more, in: app)
        _ = try await shelfReceipt(fixture) { receipt in
            receipt.managedPages.contains { $0.user == "viewer" && $0.path == "/discover/movies" && $0.query?["page"] == "2" }
        }
        XCTAssertTrue(more.waitForExistence(timeout: 8), "A fully filtered page still allows the next page.")
        let exactFilm = app.buttons["seerr.related.item.movie:965"]
        XCTAssertFalse(exactFilm.exists, "A partially available title is still hidden on a later page.")
        XCTAssertFalse(app.buttons["seerr.related.item.movie:967"].exists)
        tapVisible(more, in: app)
        tapVisible(exactFilm, in: app)
        XCTAssertTrue(app.navigationBars["Exact Inline Managed Film Details"].waitForExistence(timeout: 10), app.debugDescription)
        back(in: app)
        XCTAssertTrue(inlineShelf.waitForExistence(timeout: 8))
        XCTAssertTrue(exactFilm.exists)
        XCTAssertFalse(app.buttons["seerr.related.item.movie:967"].exists)
        back(in: app)
        reveal(film, in: app)
        let receipt = try await shelfReceipt(fixture)
        XCTAssertGreaterThanOrEqual(receipt.calls("/settings/discover", user: "viewer"), initial.calls("/settings/discover", user: "viewer") + 2)
        XCTAssertEqual(receipt.calls("/settings/discover", user: "viewer"), previews.calls("/settings/discover", user: "viewer"))
        XCTAssertTrue(receipt.managedPages.allSatisfy { $0.user == "viewer" })
        let moviePages = receipt.managedPages.filter { $0.path == "/discover/movies" }
        XCTAssertEqual(moviePages.map(\.query), [
            ["keywords": "2301", "page": "1"], ["keywords": "2301", "page": "2"], ["keywords": "2301", "page": "3"],
        ])
        let seriesPages = receipt.managedPages.filter { $0.path == "/discover/tv" }
        XCTAssertEqual(seriesPages.map(\.query), Array(repeating: ["watchRegion": "GB", "watchProviders": "10", "page": "1"], count: 2))
        XCTAssertEqual(receipt.calls("/movie/965", user: "viewer"), 1)
        XCTAssertEqual(receipt.unauthorized, [])
        XCTAssertTrue(receipt.mutations.isEmpty)
    }

    // Flutter's Discover ScrollNotification appends authorized slider pages on the current rail.
    @MainActor
    func testJellyfinManagedRailContinuesInPlaceAndRestoresTheExactCard() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_SEERR_MANAGED_RAIL_FIXTURE"] == "1" else {
            throw XCTSkip("Run with the opt-in managed Discover rail continuation fixture.")
        }
        let fixture = try discoverShelvesFixture()
        let app = try openDiscover(username: "viewer")
        choose("Shelves", in: app)

        let row = "seerr.discovery.managed.82:13"
        let heading = app.staticTexts[row + ".heading"]
        let first = app.buttons[row + ".movie:961"]
        let rail = app.scrollViews[row + ".rail"].firstMatch
        let more = app.buttons[row + ".more"]
        let later = app.buttons[row + ".movie:965"]
        func moviePages(_ receipt: ShelfReceipt) -> [ShelfReceipt.Read] {
            receipt.managedPages.filter { $0.path == "/discover/movies" }
        }

        reveal(first, in: app)
        XCTAssertTrue(heading.exists)
        XCTAssertTrue(rail.exists, "The authorized server shelf needs a distinct native horizontal rail.")
        let preview = try await shelfReceipt(fixture)
        XCTAssertEqual(moviePages(preview).compactMap { $0.query?["page"] }, ["1"])
        XCTAssertFalse(later.exists)

        for _ in 0..<12 {
            if moviePages(try await shelfReceipt(fixture)).count > 1 { break }
            rail.swipeLeft()
        }
        let filtered = try await shelfReceipt(fixture) { moviePages($0).count > 1 }
        XCTAssertEqual(moviePages(filtered).compactMap { $0.query?["page"] }, ["1", "2"])
        XCTAssertFalse(later.exists)
        XCTAssertFalse(app.buttons[row + ".movie:967"].exists)
        for _ in 0..<3 where !more.isHittable { rail.swipeLeft() }
        XCTAssertTrue(more.isHittable, "A fully filtered remote page must leave a deliberate continuation.")
        more.tap()

        let complete = try await shelfReceipt(fixture) { moviePages($0).count > 2 }
        XCTAssertEqual(moviePages(complete).map(\.query), [
            ["keywords": "2301", "page": "1"], ["keywords": "2301", "page": "2"], ["keywords": "2301", "page": "3"],
        ])
        XCTAssertTrue(later.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<4 where !later.isHittable { rail.swipeLeft() }
        XCTAssertTrue(later.isHittable, app.debugDescription)
        XCTAssertFalse(more.exists, "A completed provider cursor must not expose another request.")
        let latePosition = later.frame.midX
        later.tap()
        XCTAssertTrue(app.navigationBars["Exact Inline Managed Film Details"].waitForExistence(timeout: 10), app.debugDescription)
        back(in: app)
        XCTAssertTrue(rail.waitForExistence(timeout: 8))
        XCTAssertTrue(later.isHittable, "Back must restore the loaded occurrence, without a second horizontal search.")
        XCTAssertEqual(later.frame.midX, latePosition, accuracy: 32)

        let drillIn = app.buttons[row + ".all"]
        tapVisible(drillIn, in: app)
        XCTAssertTrue(app.navigationBars["Inline Film Shelf"].waitForExistence(timeout: 8))
        reveal(app.buttons["seerr.related.item.movie:965"], in: app)
        XCTAssertFalse(app.buttons["seerr.related.item.movie:967"].exists)
        XCTAssertFalse(app.buttons["seerr.shelf.more"].exists)
        back(in: app)
        XCTAssertTrue(rail.waitForExistence(timeout: 8))
        XCTAssertTrue(later.isHittable)

        let final = try await shelfReceipt(fixture)
        XCTAssertEqual(moviePages(final).map(\.query), moviePages(complete).map(\.query))
        XCTAssertTrue(moviePages(final).allSatisfy { $0.user == "viewer" })
        XCTAssertEqual(final.calls("/settings/discover", user: "viewer"), preview.calls("/settings/discover", user: "viewer"))
        XCTAssertEqual(final.calls("/movie/965", user: "viewer"), 1)
        XCTAssertEqual(final.unauthorized, [])
        XCTAssertTrue(final.mutations.isEmpty)
    }

    @MainActor
    func testInlineManagedShelvesDiscardAHeldPageAcrossProfileSwitch() async throws {
        let fixture = try managedShelvesFixture()
        let app = try openDiscover(username: "reviewer")
        _ = try await URLSession.shared.data(from: fixture.appendingPathComponent("shelf-fixture/hold-managed-page"))
        choose("Shelves", in: app)
        let reviewerHeading = app.staticTexts["Reviewer Managed Shelf"]
        reveal(reviewerHeading, in: app)
        _ = try await shelfReceipt(fixture) { $0.managedHeld == true }
        let settings = app.tabBars.buttons["Settings"].firstMatch
        for _ in 0..<7 where !settings.isHittable { app.swipeDown() }
        tapVisible(settings, in: app)
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10), app.debugDescription)
        tapVisible(app.buttons["Switch or Add Account"], in: app)
        connect(username: "viewer", address: fixture.absoluteString, in: app)
        enterDiscover(in: app)
        choose("Shelves", in: app)
        let viewerFilm = app.buttons["seerr.discovery.managed.82:13.movie:961"]
        reveal(viewerFilm, in: app)
        _ = try await URLSession.shared.data(from: fixture.appendingPathComponent("shelf-fixture/release-managed-page"))
        let receipt = try await shelfReceipt(fixture) { $0.managedFinished == true }
        XCTAssertTrue(viewerFilm.exists)
        XCTAssertFalse(reviewerHeading.exists)
        XCTAssertFalse(app.buttons["seerr.discovery.managed.82:13.movie:969"].exists)
        let reviewer = receipt.managedPages.filter { $0.user == "reviewer" }
        XCTAssertEqual(reviewer.map(\.query), [["keywords": "2311", "page": "1"]])
        let viewer = receipt.managedPages.filter { $0.user == "viewer" && $0.path == "/discover/movies" }
        XCTAssertTrue(viewer.contains { $0.query == ["keywords": "2301", "page": "1"] })
        XCTAssertTrue(viewer.allSatisfy { $0.query?["keywords"] == "2301" })
        XCTAssertEqual(receipt.unauthorized, [])
        XCTAssertTrue(receipt.mutations.isEmpty)
    }

    private func managedShelvesFixture() throws -> URL {
        guard ProcessInfo.processInfo.environment["MOONFIN_SEERR_INLINE_MANAGED_SHELVES_FIXTURE"] == "1" else {
            throw XCTSkip("Run with the opt-in inline managed Discover Shelves fixture.")
        }
        return try discoverShelvesFixture()
    }

    @MainActor
    func testDiscoverGenreFiltersRetainTheExactProviderAnchorAcrossTypesResetAndBack() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_SEERR_GENRE_BROWSE_FIXTURE"] == "1" else {
            throw XCTSkip("Run with the authenticated typed Seerr Genre Browse fixture.")
        }
        let fixture = try discoverShelvesFixture()
        let app = try openDiscover(username: "viewer")
        choose("Shelves", in: app)
        let filters = app.buttons["seerr.discovery.genre.filters"]
        let apply = app.buttons["seerr.discovery.filters.apply"]
        let more = app.buttons["seerr.category.more"]
        let types = app.segmentedControls["seerr.discovery.genre.mediaType"]
        let unavailable = app.staticTexts["seerr.discovery.genre.unavailable"]
        func item(_ kind: String, _ id: Int) -> XCUIElement {
            app.buttons["seerr.related.item.\(kind):\(id)"]
        }
        func browseReads(_ receipt: ShelfReceipt) -> [ShelfReceipt.Read] {
            receipt.reads.filter { ["/discover/movies", "/discover/tv"].contains($0.path) && $0.query?["sortBy"] != nil }
        }
        func openGenre(_ id: Int) {
            tapVisible(app.buttons["seerr.discovery.shelf.movieGenres.\(id)"], in: app)
        }

        openGenre(18)
        XCTAssertTrue(item("movie", 9800).waitForExistence(timeout: 8), app.debugDescription)
        tapVisible(filters, in: app)
        let sort = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Sort By")).firstMatch
        XCTAssertTrue(sort.waitForExistence(timeout: 8), app.debugDescription)
        sort.tap()
        tapVisible(app.buttons["Rating"].firstMatch, in: app)
        tapVisible(app.buttons["Genres"].firstMatch, in: app)
        let addition = app.descendants(matching: .any)["seerr.genre.28"].firstMatch
        XCTAssertTrue(addition.waitForExistence(timeout: 8), app.debugDescription)
        addition.switches.firstMatch.tap()
        tapVisible(apply, in: app)
        XCTAssertTrue(item("movie", 9802).waitForExistence(timeout: 8), app.debugDescription)
        tapVisible(more, in: app)
        _ = try await shelfReceipt(fixture) { $0.genreHeld == true }

        tapVisible(filters, in: app)
        tapVisible(types.buttons["TV Shows"], in: app)
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: apply)
        await fulfillment(of: [ready], timeout: 8)
        tapVisible(apply, in: app)
        XCTAssertTrue(item("tv", 9810).waitForExistence(timeout: 8), app.debugDescription)
        let (_, release) = try await URLSession.shared.data(from: fixture.appendingPathComponent("shelf-fixture/release-genre"))
        XCTAssertEqual((release as? HTTPURLResponse)?.statusCode, 200)
        _ = try await shelfReceipt(fixture) { $0.genreFinished == true }
        XCTAssertFalse(item("movie", 9801).exists)
        XCTAssertFalse(item("movie", 9802).exists)

        tapVisible(more, in: app)
        XCTAssertFalse(item("tv", 9813).exists)
        XCTAssertFalse(item("movie", 9814).exists)
        tapVisible(item("tv", 9811), in: app)
        XCTAssertTrue(app.navigationBars["Exact Anchored Series Details"].waitForExistence(timeout: 8), app.debugDescription)
        let details = try await shelfReceipt(fixture)
        back(in: app)
        XCTAssertTrue(item("tv", 9811).waitForExistence(timeout: 8), app.debugDescription)
        let returned = try await shelfReceipt(fixture)
        XCTAssertEqual(browseReads(returned).count, browseReads(details).count)

        tapVisible(filters, in: app)
        XCTAssertTrue(types.buttons["TV Shows"].isSelected)
        tapVisible(app.buttons["Genres"].firstMatch, in: app)
        let seriesAddition = app.descendants(matching: .any)["seerr.genre.10759"].firstMatch
        XCTAssertTrue(seriesAddition.waitForExistence(timeout: 8), app.debugDescription)
        seriesAddition.switches.firstMatch.tap()
        tapVisible(apply, in: app)
        XCTAssertTrue(item("tv", 9812).waitForExistence(timeout: 8), app.debugDescription)

        tapVisible(filters, in: app)
        tapVisible(app.buttons["Reset Filters"].firstMatch, in: app)
        XCTAssertTrue(types.buttons["TV Shows"].isSelected)
        tapVisible(apply, in: app)
        XCTAssertTrue(item("tv", 9810).waitForExistence(timeout: 8), app.debugDescription)
        back(in: app)

        openGenre(28)
        XCTAssertTrue(item("movie", 9820).waitForExistence(timeout: 8), app.debugDescription)
        tapVisible(filters, in: app)
        tapVisible(types.buttons["TV Shows"], in: app)
        XCTAssertTrue(unavailable.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(apply.isEnabled)
        tapVisible(app.buttons["Cancel"].firstMatch, in: app)
        XCTAssertTrue(item("movie", 9820).exists)

        let final = try await shelfReceipt(fixture)
        let reads = browseReads(final)
        XCTAssertEqual(reads.map(\.path), [
            "/discover/movies", "/discover/movies", "/discover/movies",
            "/discover/tv", "/discover/tv", "/discover/tv", "/discover/tv", "/discover/movies",
        ])
        XCTAssertEqual(reads.map { $0.query }, [
            ["page": "1", "sortBy": "popularity.desc", "genre": "18"],
            ["page": "1", "sortBy": "vote_average.desc", "genre": "18,28"],
            ["page": "2", "sortBy": "vote_average.desc", "genre": "18,28"],
            ["page": "1", "sortBy": "vote_average.desc", "genre": "18"],
            ["page": "2", "sortBy": "vote_average.desc", "genre": "18"],
            ["page": "1", "sortBy": "vote_average.desc", "genre": "18,10759"],
            ["page": "1", "sortBy": "vote_average.desc", "genre": "18"],
            ["page": "1", "sortBy": "popularity.desc", "genre": "28"],
        ])
        XCTAssertTrue(reads.allSatisfy { $0.user == "viewer" })
        XCTAssertEqual(final.calls("/tv/9811", user: "viewer"), 1)
        XCTAssertEqual(final.calls("/movie/9811", user: "viewer"), 0)
        XCTAssertEqual(final.unauthorized, [])
        XCTAssertTrue(final.mutations.isEmpty)
    }

    @MainActor
    func testCategoryShelvesOpenExactPagedResultsAndRecoverOneGenreIndependently() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_SEERR_CATEGORY_SHELVES_FIXTURE"] == "1" else {
            throw XCTSkip("Run with the opt-in Discover Category Shelves fixture.")
        }
        let fixture = try discoverShelvesFixture()
        let app = try openDiscover(username: "viewer")
        choose("Shelves", in: app)
        let movieGenre = app.buttons["seerr.discovery.shelf.movieGenres.28"]
        for _ in 0..<6 where !movieGenre.exists { app.swipeUp() }
        XCTAssertTrue(movieGenre.waitForExistence(timeout: 8), "Discover Shelves needs its Movie and Series Genre rows.")
        XCTAssertEqual(app.buttons.matching(identifier: "seerr.discovery.shelf.movieGenres.28").count, 1)
        XCTAssertFalse(app.buttons["seerr.discovery.shelf.movieGenres.0"].exists)
        reveal(app.buttons["seerr.discovery.shelf.studios.2"], in: app)
        tapVisible(app.buttons["seerr.discovery.shelf.seriesGenres.retry"], in: app)
        reveal(app.buttons["seerr.discovery.shelf.seriesGenres.28"], in: app)
        reveal(app.buttons["seerr.discovery.shelf.networks.213"], in: app)

        let ready = try await shelfReceipt(fixture)
        XCTAssertEqual(ready.calls("/discover/genreslider/movie", user: "viewer"), 1)
        XCTAssertEqual(ready.calls("/discover/genreslider/tv", user: "viewer"), 2)
        XCTAssertTrue(ready.categoryPages.isEmpty, "Shelves should request filtered browse only after navigation.")
        XCTAssertTrue(ready.mutations.isEmpty)

        tapVisible(movieGenre, in: app)
        XCTAssertTrue(app.navigationBars["Fixture Movie Action"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["seerr.related.item.movie:951"].waitForExistence(timeout: 10), app.debugDescription)
        for key in ["tv:956", "movie:957", "movie:958"] {
            XCTAssertFalse(app.buttons["seerr.related.item.\(key)"].exists)
        }
        tapVisible(app.buttons["seerr.category.more"], in: app)
        XCTAssertEqual(app.buttons.matching(identifier: "seerr.related.item.movie:951").count, 1)
        tapVisible(app.buttons["seerr.related.item.movie:955"], in: app)
        XCTAssertTrue(app.navigationBars["Exact Category Movie Details"].waitForExistence(timeout: 10), app.debugDescription)
        back(in: app)
        back(in: app)

        tapVisible(app.buttons["seerr.discovery.shelf.seriesGenres.28"], in: app)
        XCTAssertTrue(app.navigationBars["Fixture Series Action"].waitForExistence(timeout: 10), app.debugDescription)
        tapVisible(app.buttons["seerr.related.item.tv:951"], in: app)
        XCTAssertTrue(app.navigationBars["Exact Category Series Details"].waitForExistence(timeout: 10), app.debugDescription)
        back(in: app)
        back(in: app)

        tapVisible(app.buttons["seerr.discovery.shelf.studios.2"], in: app)
        XCTAssertTrue(app.navigationBars["Disney"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["seerr.related.item.movie:953"].waitForExistence(timeout: 10), app.debugDescription)
        back(in: app)
        tapVisible(app.buttons["seerr.discovery.shelf.networks.213"], in: app)
        XCTAssertTrue(app.navigationBars["Netflix"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["seerr.related.item.tv:954"].waitForExistence(timeout: 10), app.debugDescription)
        back(in: app)

        openShelfEditor(in: app)
        reveal(app.switches["seerr.discovery.shelves.toggle.seriesGenres"], in: app)
        setShelf("seriesGenres", enabled: false, in: app)
        closeShelfEditor(in: app)
        let picker = app.descendants(matching: .any)["seerr.discovery.feed"].firstMatch
        for _ in 0..<6 where !picker.exists || !picker.isHittable { app.swipeDown() }
        choose("Trending", in: app)
        choose("Shelves", in: app)
        reveal(app.buttons["seerr.discovery.shelf.networks.213"], in: app)
        XCTAssertFalse(app.buttons["seerr.discovery.shelf.seriesGenres.28"].exists)
        let receipt = try await shelfReceipt(fixture)
        XCTAssertEqual(receipt.calls("/discover/genreslider/tv", user: "viewer"), 2)
        XCTAssertEqual(receipt.calls("/movie/955", user: "viewer"), 1)
        XCTAssertEqual(receipt.calls("/tv/951", user: "viewer"), 1)
        XCTAssertEqual(receipt.categoryPages.map(\.path), [
            "/discover/movies", "/discover/movies", "/discover/tv", "/discover/movies", "/discover/tv",
        ])
        XCTAssertEqual(receipt.categoryPages.map(\.query), [
            ["page": "1", "sortBy": "popularity.desc", "genre": "28"],
            ["page": "2", "sortBy": "popularity.desc", "genre": "28"],
            ["page": "1", "sortBy": "popularity.desc", "genre": "28"],
            ["page": "1", "sortBy": "popularity.desc", "studio": "2"],
            ["page": "1", "sortBy": "popularity.desc", "network": "213"],
        ])
        XCTAssertTrue(receipt.categoryPages.allSatisfy { $0.user == "viewer" })
        XCTAssertEqual(receipt.calls("/media", user: "viewer"), 0)
        XCTAssertTrue(receipt.mutations.isEmpty)
        XCTAssertEqual(receipt.unauthorized, [])
    }

    @MainActor
    private func back(in app: XCUIApplication) {
        tapVisible(app.navigationBars.firstMatch.buttons["BackButton"].firstMatch, in: app)
    }

    @MainActor
    func testPopularAndUpcomingShelvesKeepExactKindsAndStopReadingAHiddenShelf() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_SEERR_POPULAR_UPCOMING_SHELVES_FIXTURE"] == "1" else {
            throw XCTSkip("Run with the opt-in Popular and Upcoming Discover fixture.")
        }
        let fixture = try discoverShelvesFixture()
        let app = try openDiscover(username: "viewer")
        choose("Shelves", in: app)
        let popular = app.staticTexts["seerr.discovery.shelf.popularMovies.heading"]
        for _ in 0..<6 where !popular.exists { app.swipeUp() }
        XCTAssertTrue(popular.waitForExistence(timeout: 8), "Discover Shelves needs its four additional Popular and Upcoming rows.")
        let movie = app.buttons["seerr.discovery.shelf.popularMovies.movie:934"]
        reveal(movie, in: app)
        XCTAssertEqual(app.buttons.matching(identifier: "seerr.discovery.shelf.popularMovies.movie:934").count, 1)
        XCTAssertFalse(app.buttons["seerr.discovery.shelf.popularMovies.tv:935"].exists)
        for hidden in 936...939 {
            XCTAssertFalse(app.buttons["seerr.discovery.shelf.popularMovies.movie:\(hidden)"].exists)
        }
        movie.tap()
        XCTAssertTrue(app.navigationBars["Exact Popular Movie Details"].waitForExistence(timeout: 10), app.debugDescription)
        tapVisible(app.navigationBars.firstMatch.buttons["BackButton"].firstMatch, in: app)
        let upcomingMovie = app.buttons["seerr.discovery.shelf.upcomingMovies.movie:941"]
        reveal(upcomingMovie, in: app)
        let series = app.buttons["seerr.discovery.shelf.popularSeries.tv:934"]
        tapVisible(series, in: app)
        XCTAssertTrue(app.navigationBars["Exact Popular Series Details"].waitForExistence(timeout: 10), app.debugDescription)
        tapVisible(app.navigationBars.firstMatch.buttons["BackButton"].firstMatch, in: app)
        let upcomingSeries = app.buttons["seerr.discovery.shelf.upcomingSeries.tv:942"]
        reveal(upcomingSeries, in: app)
        let expected = ["/discover/movies", "/discover/tv", "/discover/movies/upcoming", "/discover/tv/upcoming"]
        let first = try await shelfReceipt(fixture)
        for path in expected { XCTAssertGreaterThan(first.calls(path, user: "viewer"), 0) }
        XCTAssertEqual(first.calls("/movie/934", user: "viewer"), 1)
        XCTAssertEqual(first.calls("/tv/934", user: "viewer"), 1)
        XCTAssertTrue(first.mutations.isEmpty)

        openShelfEditor(in: app)
        reveal(app.switches["seerr.discovery.shelves.toggle.upcomingSeries"], in: app)
        setShelf("upcomingSeries", enabled: false, in: app)
        closeShelfEditor(in: app)
        let picker = app.descendants(matching: .any)["seerr.discovery.feed"].firstMatch
        for _ in 0..<6 where !picker.exists || !picker.isHittable { app.swipeDown() }
        choose("Trending", in: app)
        choose("Shelves", in: app)
        reveal(app.buttons["seerr.discovery.shelf.popularSeries.tv:934"], in: app)
        XCTAssertFalse(upcomingSeries.exists)
        let hidden = try await shelfReceipt(fixture)
        XCTAssertEqual(hidden.calls("/discover/tv/upcoming", user: "viewer"), first.calls("/discover/tv/upcoming", user: "viewer"))
        XCTAssertTrue(hidden.mutations.isEmpty)
    }

    private struct ShelfReceipt: Decodable {
        struct Read: Decodable {
            let user: String
            let path: String
            let requestedBy: String?
            let query: [String: String]?
        }

        let reads: [Read]
        let mutations: [String]
        let unauthorized: [String]?
        let held: Bool
        let managedHeld: Bool?
        let managedFinished: Bool?
        let genreHeld: Bool?
        let genreFinished: Bool?

        var categoryPages: [Read] {
            reads.filter { entry in ["genre", "studio", "network"].contains { entry.query?[$0] != nil } }
        }

        var managedPages: [Read] {
            reads.filter { $0.query?["keywords"] != nil || $0.query?["watchProviders"] != nil }
        }

        func calls(_ path: String, user: String) -> Int {
            reads.filter { $0.path == path && $0.user == user }.count
        }
    }

    private func discoverShelvesFixture() throws -> URL {
        guard ProcessInfo.processInfo.environment["MOONFIN_SEERR_DISCOVER_SHELVES_FIXTURE"] == "1",
              let address = ProcessInfo.processInfo.environment["MOONFIN_SEERR_RECENT_DISCOVER_FIXTURE_URL"],
              let fixture = URL(string: address), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the opt-in signed Discover Shelves fixture.")
        }
        return fixture
    }

    private func shelfReceipt(_ fixture: URL, until condition: (ShelfReceipt) -> Bool = { _ in true }) async throws -> ShelfReceipt {
        let state = fixture.appendingPathComponent("shelf-fixture/state")
        for _ in 0..<40 {
            let (data, response) = try await URLSession.shared.data(from: state)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let receipt = try JSONDecoder().decode(ShelfReceipt.self, from: data)
            if condition(receipt) { return receipt }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw NSError(domain: "Discover Shelves fixture", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "Expected Discover read never arrived."])
    }

    @MainActor
    private func openShelfEditor(in app: XCUIApplication) {
        tapVisible(app.buttons["seerr.discovery.settings"], in: app)
        tapVisible(app.buttons["seerr.discovery.shelves.settings"], in: app)
        XCTAssertTrue(app.navigationBars["Discover Shelves"].waitForExistence(timeout: 10), app.debugDescription)
    }

    @MainActor
    private func closeShelfEditor(in app: XCUIApplication) {
        tapVisible(app.navigationBars["Discover Shelves"].buttons["BackButton"].firstMatch, in: app)
        tapVisible(app.navigationBars["Discover Settings"].buttons["BackButton"].firstMatch, in: app)
    }

    @MainActor
    private func setShelf(_ name: String, enabled: Bool, in app: XCUIApplication) {
        let toggle = app.switches["seerr.discovery.shelves.toggle.\(name)"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 8), app.debugDescription)
        let value = enabled ? "1" : "0"
        if toggle.value as? String != value {
            let control = toggle.switches.firstMatch
            if control.exists {
                control.tap()
            } else {
                toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
            }
            // Toggling moves the row between enabled and disabled groups.
            reveal(toggle, in: app)
        }
        let updated = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: toggle)
        XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 5), .completed, app.debugDescription)
    }

    @MainActor
    private func tapVisible(_ element: XCUIElement, in app: XCUIApplication) {
        reveal(element, in: app)
        element.tap()
    }

    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<6 where !element.exists || !element.isHittable { app.swipeUp() }
        if !element.exists || !element.isHittable {
            for _ in 0..<6 where !element.exists || !element.isHittable { app.swipeDown() }
        }
        XCTAssertTrue(element.exists && element.isHittable, app.debugDescription)
    }

    @MainActor
    private func choose(_ name: String, in app: XCUIApplication) {
        let menu = app.descendants(matching: .any)["seerr.discovery.feed"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 8), app.debugDescription)
        menu.tap()
        let option = app.buttons[name]
        XCTAssertTrue(option.waitForExistence(timeout: 8), app.debugDescription)
        option.tap()
    }

    @MainActor
    private func openDiscover(username: String) throws -> XCUIApplication {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_SEERR_RECENT_DISCOVER_FIXTURE_URL"],
              URL(string: address)?.host == "127.0.0.1" else {
            throw XCTSkip("Run with the loopback Seerr recent Discover fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        connect(username: username, address: address, in: app)
        enterDiscover(in: app)
        return app
    }

    @MainActor
    private func connect(username: String, address: String, in app: XCUIApplication) {
        for (field, value) in [(app.textFields["login.address"], address),
                               (app.textFields["login.username"], username)] {
            tapVisible(field, in: app)
            field.typeText(value)
        }
        tapVisible(app.buttons["login.signIn"], in: app)
    }

    @MainActor
    private func enterDiscover(in app: XCUIApplication) {
        let libraries = app.buttons.matching(identifier: "rectangle.stack").firstMatch
        XCTAssertTrue(libraries.waitForExistence(timeout: 12), app.debugDescription)
        libraries.tap()
        let discover = app.buttons["catalog.seerr"]
        XCTAssertTrue(discover.waitForExistence(timeout: 12), app.debugDescription)
        discover.tap()
        XCTAssertTrue(app.buttons["seerr.discovery.item.movie:4"].waitForExistence(timeout: 8), app.debugDescription)
    }
}
#elseif os(tvOS)
final class SeerrRecentDiscoveryUITests: XCTestCase {
    @MainActor
    func testSiriManagedRailRetriesThenKeepsItsExactCardAndSeeAllSnapshot() async throws {
        struct Receipt: Decodable {
            struct Read: Decodable { let user: String; let path: String; let query: [String: String] }
            let reads: [Read]
            let mutations: [String]

            var moviePages: [Read] {
                reads.filter { $0.path == "/discover/movies" && $0.query["keywords"] != nil }
            }
        }
        let env = ProcessInfo.processInfo.environment
        guard env["MOONFIN_TV_SEERR_MANAGED_RAIL_FIXTURE"] == "1",
              let origin = env["MOONFIN_SEERR_RECENT_DISCOVER_FIXTURE_URL"].flatMap(URL.init(string:)),
              origin.host == "127.0.0.1" else {
            throw XCTSkip("Run with the signed Apple TV Discover managed rail fixture and seed.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }

        func receipt() async throws -> Receipt {
            let (data, response) = try await URLSession.shared.data(from: origin.appending(path: "shelf-fixture/state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func focused(_ element: XCUIElement) -> Bool {
            guard element.exists, element.frame.intersects(app.frame) else { return false }
            if element.hasFocus || element.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus) {
                return true
            }
            if element.identifier.hasPrefix("seerr.discovery.managed.82:13.") { return false }
            let cell = app.cells.containing(element.elementType, identifier: element.identifier).firstMatch
            return cell.exists && (cell.hasFocus || cell.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func expectFocus(_ element: XCUIElement) {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(element) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 7), .completed, app.debugDescription)
        }
        func move(_ direction: XCUIRemote.Button, toward element: XCUIElement, limit: Int = 8) {
            for _ in 0..<limit where !focused(element) { remote.press(direction) }
            expectFocus(element)
        }
        func expectLabel(_ label: String, for element: XCUIElement) {
            let predicate = NSPredicate(format: "label == %@", label)
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)],
                                          timeout: 8), .completed, app.debugDescription)
        }

        let tabs = app.tabBars.buttons
        let libraries = tabs["Libraries"].firstMatch
        XCTAssertTrue(libraries.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<8 where !tabs.allElementsBoundByIndex.contains(where: focused) { remote.press(.up) }
        move(.right, toward: libraries)
        let discover = app.buttons["catalog.seerr"].firstMatch
        if !discover.waitForExistence(timeout: 2) { remote.press(.select) }
        XCTAssertTrue(discover.waitForExistence(timeout: 12), app.debugDescription)
        move(.down, toward: app.cells["Discover and Request"].firstMatch, limit: 12)
        remote.press(.select)
        let feed = app.segmentedControls["seerr.discovery.feed"].firstMatch
        XCTAssertTrue(feed.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<8 where !feed.buttons.allElementsBoundByIndex.contains(where: focused) { remote.press(.down) }
        move(.left, toward: feed.buttons["Trending"])
        move(.right, toward: feed.buttons["Shelves"], limit: 1)
        remote.press(.select)

        let row = "seerr.discovery.managed.82:13"
        let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", row + ".movie:"))
        let more = app.buttons[row + ".more"].firstMatch
        let late = cards[row + ".movie:965"].firstMatch
        let heading = app.staticTexts[row + ".heading"].firstMatch
        let first = cards[row + ".movie:961"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(heading.exists, app.debugDescription)
        for _ in 0..<8 where !cards.allElementsBoundByIndex.contains(where: focused) { remote.press(.down) }
        move(.right, toward: more, limit: 10)
        expectLabel("Load More", for: more)
        let preview = try await receipt()
        let initialPages = preview.moviePages.compactMap { $0.query["page"] }
        XCTAssertFalse(initialPages.isEmpty)
        XCTAssertTrue(initialPages.allSatisfy { $0 == "1" })

        remote.press(.select)
        expectLabel("Try Again", for: more)
        expectFocus(more)
        let failed = try await receipt()
        XCTAssertEqual(failed.moviePages.compactMap { $0.query["page"] }, initialPages + ["2"])

        remote.press(.select)
        expectLabel("Load More", for: more)
        expectFocus(more)
        XCTAssertFalse(late.exists)
        XCTAssertFalse(cards[row + ".movie:967"].exists)
        let filtered = try await receipt()
        XCTAssertEqual(filtered.moviePages.compactMap { $0.query["page"] }, initialPages + ["2", "2"])

        remote.press(.select)
        XCTAssertTrue(late.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(more.waitForNonExistence(timeout: 8))
        expectFocus(late)
        remote.press(.select)
        XCTAssertTrue(app.navigationBars["Exact Inline Managed Film Details"].waitForExistence(timeout: 10), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(late.waitForExistence(timeout: 8))
        expectFocus(late)

        let all = app.buttons[row + ".all"].firstMatch
        move(.right, toward: all, limit: 1)
        remote.press(.select)
        XCTAssertTrue(app.navigationBars["Inline Film Shelf"].waitForExistence(timeout: 8), app.debugDescription)
        let available = app.buttons["seerr.related.item.movie:967"].firstMatch
        let lateInList = app.buttons["seerr.related.item.movie:965"].firstMatch
        move(.down, toward: available, limit: 15)
        XCTAssertTrue(lateInList.exists, "TV See All preserves available titles in the loaded snapshot.")
        XCTAssertFalse(app.buttons["seerr.shelf.more"].exists)
        remote.press(.menu)
        XCTAssertTrue(heading.waitForExistence(timeout: 8))
        expectFocus(all)
        XCTAssertTrue(late.exists)

        let final = try await receipt()
        XCTAssertEqual(final.moviePages.map(\.query),
                       (initialPages + ["2", "2", "3"]).map { ["keywords": "2301", "page": $0] })
        XCTAssertTrue(final.moviePages.allSatisfy { $0.user == "viewer" })
        XCTAssertEqual(final.reads.filter { $0.path == "/movie/965" && $0.user == "viewer" }.count, 1)
        XCTAssertEqual(final.reads.filter { $0.path == "/settings/discover" }.count,
                       preview.reads.filter { $0.path == "/settings/discover" }.count)
        XCTAssertTrue(final.mutations.isEmpty)
    }

    // Pinned Requests keeps the Newest and Last Modified control in the TV focusable filter strip.
    @MainActor
    func testSiriRequestsSortKeepsPendingPagingAndReturnsToTheExactRow() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["MOONFIN_TV_SEERR_REQUEST_SORT_FIXTURE"] == "1",
              let origin = env["MOONFIN_SEERR_REQUEST_MANAGEMENT_FIXTURE_URL"].flatMap(URL.init(string:)),
              origin.host == "127.0.0.1" else {
            throw XCTSkip("Run with the signed Apple TV Requests sort fixture and viewer seed.")
        }
        struct Receipt: Decodable {
            struct Query: Decodable, Equatable {
                let sort: String
                let filter: String
                let skip: Int
                let requester: Int
            }

            let queries: [Query]
            let held: Bool
            let settled: Bool
            let unauthorized: Int
            let peerTitleReads: Int
            let writes: Int
            let playback: Int
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }

        func fixture(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: origin.appending(path: "fixture/request-sort/" + action))
            request.setValue("MediaBrowser Token=\"fixture-viewer\"", forHTTPHeaderField: "Authorization")
            if action == "release" { request.httpMethod = "POST" }
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func until(_ ready: (Receipt) -> Bool) async throws -> Receipt {
            var receipt = try await fixture()
            for _ in 0..<26 where !ready(receipt) {
                try await Task.sleep(for: .milliseconds(250))
                receipt = try await fixture()
            }
            XCTAssertTrue(ready(receipt))
            return receipt
        }

        func focused(_ element: XCUIElement) -> Bool {
            guard element.exists, element.frame.intersects(app.frame) else { return false }
            if element.hasFocus || element.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus) {
                return true
            }
            let cell = app.cells.containing(element.elementType, identifier: element.identifier).firstMatch
            return cell.exists && (cell.hasFocus || cell.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func expectFocus(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            let waiting = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(element) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [waiting], timeout: 8), .completed, app.debugDescription, file: file, line: line)
        }
        func move(_ direction: XCUIRemote.Button, toward element: XCUIElement, limit: Int = 8,
                  file: StaticString = #filePath, line: UInt = #line) {
            for _ in 0..<limit where !focused(element) { remote.press(direction) }
            expectFocus(element, file: file, line: line)
        }
        func ordered(_ ids: [Int], file: StaticString = #filePath, line: UInt = #line) {
            let items = ids.map(row)
            for item in items {
                XCTAssertTrue(item.waitForExistence(timeout: 8), app.debugDescription, file: file, line: line)
            }
            XCTAssertTrue(zip(items, items.dropFirst()).allSatisfy { $0.frame.minY < $1.frame.minY },
                          app.debugDescription, file: file, line: line)
        }
        func row(_ id: Int) -> XCUIElement { app.buttons["seerr.requests.row.\(id)"].firstMatch }
        func displays(_ value: String, in element: XCUIElement) -> Bool {
            guard element.exists else { return false }
            return element.label.contains(value) || (element.value as? String)?.contains(value) == true
                || element.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", value)).firstMatch.exists
        }

        let tabs = app.tabBars.buttons
        let libraries = tabs["Libraries"].firstMatch
        XCTAssertTrue(libraries.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<8 where !tabs.allElementsBoundByIndex.contains(where: focused) { remote.press(.up) }
        move(.right, toward: libraries)
        let discover = app.buttons["catalog.seerr"].firstMatch
        if !discover.waitForExistence(timeout: 2) { remote.press(.select) }
        XCTAssertTrue(discover.waitForExistence(timeout: 12), app.debugDescription)
        move(.down, toward: app.cells["Discover and Request"].firstMatch, limit: 12)
        remote.press(.select)

        let feed = app.segmentedControls["seerr.discovery.feed"].firstMatch
        XCTAssertTrue(feed.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<8 where !feed.buttons.allElementsBoundByIndex.contains(where: focused) { remote.press(.down) }
        move(.left, toward: feed.buttons["Trending"])
        move(.right, toward: feed.buttons["Shelves"], limit: 1)
        remote.press(.select)
        let requests = app.buttons["seerr.discovery.shortcut.requests"].firstMatch
        let shortcuts = [app.buttons["seerr.discovery.shortcut.movies"].firstMatch,
                         app.buttons["seerr.discovery.shortcut.series"].firstMatch, requests]
        XCTAssertTrue(requests.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<8 where !shortcuts.contains(where: focused) { remote.press(.down) }
        move(.right, toward: requests, limit: 2)
        remote.press(.select)

        let sort = app.buttons["seerr.requests.sort"].firstMatch
        let status = app.buttons["seerr.requests.filter"].firstMatch
        let more = app.buttons["seerr.requests.more"].firstMatch
        func moveToSort() {
            for _ in 0..<8 where !focused(sort) {
                remote.press(focused(status) ? .down : .up)
            }
            expectFocus(sort)
        }
        XCTAssertTrue(sort.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(displays("Newest", in: sort), app.debugDescription)
        ordered([601, 606])
        move(.up, toward: status)
        remote.press(.select)
        let pending = app.cells.containing(NSPredicate(format: "label == %@", "Pending")).firstMatch
        XCTAssertTrue(pending.waitForExistence(timeout: 8), app.debugDescription)
        move(.down, toward: pending, limit: 2)
        remote.press(.select)
        ordered([601, 602])
        XCTAssertTrue(displays("Pending", in: status), app.debugDescription)
        XCTAssertFalse(row(606).exists)
        move(.down, toward: more)
        remote.press(.select)
        _ = try await until { $0.held }

        moveToSort()
        remote.press(.select)
        ordered([605, 604])
        expectFocus(sort)
        XCTAssertTrue(displays("Last Modified", in: sort), app.debugDescription)
        XCTAssertTrue(displays("Pending", in: status), app.debugDescription)
        _ = try await fixture("release")
        _ = try await until { $0.settled }
        ordered([605, 604])
        XCTAssertFalse(row(603).exists)
        move(.down, toward: more)
        remote.press(.select)
        ordered([605, 604, 603, 602])
        XCTAssertFalse(row(601).exists)
        XCTAssertFalse(row(699).exists)

        let exact = row(603)
        if !focused(exact) {
            let before = [status, sort, row(605), row(604)].contains(where: focused)
            move(before ? .down : .up, toward: exact)
        }
        remote.press(.select)
        let details = app.navigationBars["Request Details"].firstMatch
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Crossed Request Three"].exists, app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(details.waitForNonExistence(timeout: 8), app.debugDescription)
        expectFocus(exact)
        ordered([605, 604, 603, 602])
        XCTAssertTrue(displays("Last Modified", in: sort), app.debugDescription)
        XCTAssertTrue(displays("Pending", in: status), app.debugDescription)

        var peer = URLRequest(url: origin.appending(path: "Moonfin/Seerr/Api/request").appending(queryItems: [
            .init(name: "skip", value: "0"), .init(name: "take", value: "25"), .init(name: "sort", value: "modified"),
            .init(name: "filter", value: "pending"), .init(name: "requestedBy", value: "88"),
        ]))
        peer.setValue("MediaBrowser Token=\"fixture-viewer\"", forHTTPHeaderField: "Authorization")
        let (_, denied) = try await URLSession.shared.data(for: peer)
        XCTAssertEqual((denied as? HTTPURLResponse)?.statusCode, 403)

        moveToSort()
        remote.press(.select)
        ordered([601, 602])
        expectFocus(sort)
        XCTAssertTrue(displays("Newest", in: sort), app.debugDescription)
        XCTAssertTrue(displays("Pending", in: status), app.debugDescription)
        let final = try await fixture()
        XCTAssertEqual(final.queries, [
            .init(sort: "added", filter: "all", skip: 0, requester: 42),
            .init(sort: "added", filter: "pending", skip: 0, requester: 42),
            .init(sort: "added", filter: "pending", skip: 2, requester: 42),
            .init(sort: "modified", filter: "pending", skip: 0, requester: 42),
            .init(sort: "modified", filter: "pending", skip: 2, requester: 42),
            .init(sort: "added", filter: "pending", skip: 0, requester: 42),
        ])
        XCTAssertEqual(final.unauthorized, 1)
        XCTAssertEqual(final.peerTitleReads, 0)
        XCTAssertEqual(final.writes, 0)
        XCTAssertEqual(final.playback, 0)
    }

    @MainActor
    func testSiriRemoteDiscoverTypedBrowseFiltersContinueAndRestoreTheExactTitle() async throws {
        struct Receipt: Decodable {
            struct Read: Decodable { let user: String; let path: String; let query: [String: String] }
            let reads: [Read]
            let mutations: [String]
        }
        let env = ProcessInfo.processInfo.environment
        guard env["MOONFIN_TV_SEERR_BROWSE_FILTERS_FIXTURE"] == "1",
              let origin = env["MOONFIN_SEERR_RECENT_DISCOVER_FIXTURE_URL"].flatMap(URL.init(string:)),
              origin.host == "127.0.0.1" else {
            throw XCTSkip("Run with the signed Apple TV Discover Browse filters fixture and seed.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }

        func receipt() async throws -> Receipt {
            let (data, response) = try await URLSession.shared.data(from: origin.appending(path: "shelf-fixture/state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func browseReads(_ state: Receipt, kind: String) -> [Receipt.Read] {
            state.reads.filter { $0.user == "viewer" && $0.path == "/discover/" + kind && $0.query["sortBy"] != nil }
        }
        func focused(_ element: XCUIElement) -> Bool {
            guard element.exists, element.frame.intersects(app.frame) else { return false }
            if element.hasFocus || element.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus) {
                return true
            }
            let cell = app.cells.containing(element.elementType, identifier: element.identifier).firstMatch
            return cell.exists && (cell.hasFocus || cell.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func expectFocus(_ element: XCUIElement) {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(element) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 7), .completed, app.debugDescription)
        }
        func move(_ direction: XCUIRemote.Button, toward element: XCUIElement, limit: Int = 8) {
            for _ in 0..<limit where !focused(element) { remote.press(direction) }
            expectFocus(element)
        }
        func pressSelect(on element: XCUIElement) {
            expectFocus(element)
            remote.press(.select)
        }

        let tabs = app.tabBars.buttons
        let libraries = tabs["Libraries"].firstMatch
        XCTAssertTrue(libraries.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<8 where !tabs.allElementsBoundByIndex.contains(where: focused) { remote.press(.up) }
        move(.right, toward: libraries)
        let discover = app.buttons["catalog.seerr"].firstMatch
        if !discover.waitForExistence(timeout: 2) { remote.press(.select) }
        XCTAssertTrue(discover.waitForExistence(timeout: 12), app.debugDescription)
        move(.down, toward: app.cells["Discover and Request"].firstMatch, limit: 12)
        remote.press(.select)

        let feed = app.segmentedControls["seerr.discovery.feed"].firstMatch
        XCTAssertTrue(feed.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<8 where !feed.buttons.allElementsBoundByIndex.contains(where: focused) { remote.press(.down) }
        let trending = feed.buttons["Trending"]
        move(.left, toward: trending)
        let shelves = feed.buttons["Shelves"]
        XCTAssertTrue(shelves.waitForExistence(timeout: 8), app.debugDescription)
        move(.right, toward: shelves, limit: 1)
        remote.press(.select)

        let movies = app.buttons["seerr.discovery.shortcut.movies"].firstMatch
        let series = app.buttons["seerr.discovery.shortcut.series"].firstMatch
        let requests = app.buttons["seerr.discovery.shortcut.requests"].firstMatch
        XCTAssertTrue(movies.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<8 where ![movies, series, requests].contains(where: focused) { remote.press(.down) }
        move(.left, toward: movies, limit: 3)
        pressSelect(on: movies)

        let all = app.buttons["seerr.discovery.shortcut.availability.all"].firstMatch
        let available = app.buttons["seerr.discovery.shortcut.availability.available"].firstMatch
        let requested = app.buttons["seerr.discovery.shortcut.availability.requested"].firstMatch
        let reset = app.buttons["seerr.discovery.shortcut.resetResults"].firstMatch
        let statusRow = [all, available, requested, reset]
        let initials = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "seerr.discovery.shortcut.initial."))
        let anyInitial = initials["seerr.discovery.shortcut.initial.any"].firstMatch
        let more = app.buttons["seerr.discovery.shortcut.more"].firstMatch
        func item(_ kind: String, _ id: Int) -> XCUIElement {
            app.buttons["seerr.related.item.\(kind):\(id)"].firstMatch
        }
        func chooseInitial(_ letter: String) {
            move(.left, toward: all, limit: 2)
            for _ in 0..<3 where !initials.allElementsBoundByIndex.contains(where: focused) { remote.press(.down) }
            move(.left, toward: anyInitial, limit: 10)
            let option = initials["seerr.discovery.shortcut.initial." + letter].firstMatch
            move(.right, toward: option, limit: 2)
            pressSelect(on: option)
            expectFocus(option)
            XCTAssertTrue(option.isSelected, app.debugDescription)
        }

        let firstMovie = item("movie", 910)
        XCTAssertTrue(firstMovie.waitForExistence(timeout: 10), app.debugDescription)
        let before = try await receipt()
        XCTAssertTrue(all.exists && all.isSelected, app.debugDescription)
        move(.up, toward: all)
        move(.right, toward: available, limit: 1)
        pressSelect(on: available)
        XCTAssertTrue(firstMovie.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(more.waitForExistence(timeout: 8), app.debugDescription)
        expectFocus(available)
        let limited = try await receipt()
        XCTAssertEqual(browseReads(limited, kind: "movies").dropFirst(browseReads(before, kind: "movies").count)
            .compactMap { $0.query["page"] }, (1...6).map(String.init))

        move(.down, toward: more)
        pressSelect(on: more)
        let exactMovie = item("movie", 914)
        XCTAssertTrue(exactMovie.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(item("movie", 913).exists)
        XCTAssertFalse(item("tv", 914).exists)
        let continued = try await receipt()
        XCTAssertEqual(browseReads(continued, kind: "movies").dropFirst(browseReads(limited, kind: "movies").count)
            .compactMap { $0.query["page"] }, ["7", "8"])
        move(.down, toward: exactMovie)
        pressSelect(on: exactMovie)
        XCTAssertTrue(app.navigationBars["Exact Filtered Movie Details"].waitForExistence(timeout: 10), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(exactMovie.waitForExistence(timeout: 8), app.debugDescription)
        expectFocus(exactMovie)
        XCTAssertTrue(available.isSelected)
        let afterBack = try await receipt()
        XCTAssertEqual(browseReads(afterBack, kind: "movies").count, browseReads(continued, kind: "movies").count)

        for _ in 0..<4 where !statusRow.contains(where: focused) { remote.press(.up) }
        move(.left, toward: all, limit: 3)
        move(.right, toward: requested, limit: 2)
        pressSelect(on: requested)
        let requestedMovie = item("movie", 911)
        XCTAssertTrue(requestedMovie.waitForExistence(timeout: 8), app.debugDescription)
        chooseInitial("A")
        XCTAssertTrue(requestedMovie.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(firstMovie.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(requested.isSelected)
        expectFocus(initials["seerr.discovery.shortcut.initial.A"].firstMatch)

        remote.press(.menu)
        XCTAssertTrue(series.waitForExistence(timeout: 8), app.debugDescription)
        expectFocus(movies)
        move(.right, toward: series, limit: 1)
        pressSelect(on: series)
        let firstSeries = item("tv", 920)
        XCTAssertTrue(firstSeries.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(all.isSelected, app.debugDescription)
        move(.up, toward: all)
        move(.right, toward: available, limit: 1)
        pressSelect(on: available)
        chooseInitial("#")
        let exactSeries = item("tv", 914)
        XCTAssertTrue(exactSeries.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(firstSeries.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(item("movie", 914).exists)
        move(.down, toward: exactSeries)
        pressSelect(on: exactSeries)
        XCTAssertTrue(app.navigationBars["Exact Filtered Series Details"].waitForExistence(timeout: 10), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(exactSeries.waitForExistence(timeout: 8), app.debugDescription)
        expectFocus(exactSeries)
        XCTAssertTrue(available.isSelected)

        let final = try await receipt()
        XCTAssertEqual(final.reads.filter { $0.path == "/movie/914" && $0.user == "viewer" }.count, 1)
        XCTAssertEqual(final.reads.filter { $0.path == "/tv/914" && $0.user == "viewer" }.count, 1)
        XCTAssertTrue((browseReads(final, kind: "movies") + browseReads(final, kind: "tv"))
            .allSatisfy { $0.query.keys.sorted() == ["page", "sortBy"] })
        XCTAssertFalse(final.reads.contains { $0.user != "viewer" && $0.path.hasPrefix("/discover/") })
        XCTAssertTrue(final.mutations.isEmpty)
    }
}
#endif
