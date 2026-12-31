import XCTest

#if os(iOS)
final class HomeVisibilityUITests: XCTestCase {
    // test/ui/widgets/focus/context_action_home_dismissals_test.dart
    func testHideFromContinueWatchingAndRestoreFromHomeOptions() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo"]
        app.launch()
        let episode = app.buttons["catalog.item.harbor-lights-pilot"]
        XCTAssertTrue(episode.waitForExistence(timeout: 10))
        episode.press(forDuration: 1)
        app.buttons["Hide from Continue Watching"].tap()
        XCTAssertTrue(episode.waitForNonExistence(timeout: 8))
        app.buttons["home.options"].tap()
        app.buttons["Restore Hidden Titles"].tap()
        XCTAssertTrue(episode.waitForExistence(timeout: 10))
        episode.tap()
        let action = app.buttons["detail.play"]
        XCTAssertTrue(action.waitForExistence(timeout: 8))
        XCTAssertTrue(action.label.contains("Resume"))
    }


    // Pinned Library poster options belong to the viewer and are independent from Home.
    @MainActor
    func testStockJellyfinLibraryAndHomePostersUseIndependentViewerVisibility() async throws {
        struct Receipt: Decodable {
            struct Counts: Decodable {
                let target: Int
                let finished: Int
            }

            let viewer: Counts
            let peer: Counts
            let favoriteReads: [String]
            let signedIn: [String]
            let writes: [String]
            let playback: [String]
        }

        let environment = ProcessInfo.processInfo.environment
        guard let stock = StockHomeFixture.configured(),
              let serverName = environment["MOONFIN_HOME_PRESENTATION_SERVER"],
              let peer = environment["MOONFIN_HOME_PRESENTATION_PEER"],
              let peerPassword = environment["MOONFIN_HOME_PRESENTATION_PEER_PASSWORD"],
              let target = environment["MOONFIN_HOME_UNWATCHED_SERIES"],
              let finished = environment["MOONFIN_HOME_UNWATCHED_FINISHED"],
              let library = environment["MOONFIN_HOME_UNWATCHED_LIBRARY"],
              let movieLibrary = environment["MOONFIN_POSTER_MOVIE_LIBRARY"] else {
            throw XCTSkip("Run the dedicated stock Jellyfin Favorite Shows count integration.")
        }
        continueAfterFailure = false
        let app = openHome(stock, extraArguments: ["-showServerMessagesButton", "NO"])
        defer { app.terminate() }

        let heading = app.staticTexts["catalog.shelf.heading.supplement:favoriteShows"].firstMatch
        let favoriteRow = app.switches["home.row.supplement:favoriteShows"].firstMatch
        let hideCount = app.switches["settings.homeRows.hideUnwatchedCount"].firstMatch
        let libraryProgress = app.switches["settings.library.hideWatchProgress"].firstMatch
        let libraryCount = app.switches["settings.library.hideUnwatchedCount"].firstMatch
        let showsBar = app.navigationBars["Home Next Up Television"]
        let movieBar = app.navigationBars["Home Recovery Movies"]

        func reveal(_ item: XCUIElement, towardBottom: Bool = true) {
            for _ in 0..<8 where !item.exists || !item.isHittable {
                if towardBottom { app.swipeUp() } else { app.swipeDown() }
            }
            XCTAssertTrue(item.exists && item.isHittable, app.debugDescription)
        }
        func tab(_ label: String) {
            let tabs = app.tabBars.buttons
            let collapsed = tabs.matching(NSPredicate(format: "value CONTAINS %@", "Collapsed")).firstMatch
            if collapsed.exists { collapsed.tap() }
            let next = tabs[label].firstMatch
            XCTAssertTrue(next.waitForExistence(timeout: 8), app.debugDescription)
            next.tap()
        }
        func set(_ toggle: XCUIElement, to enabled: Bool) {
            reveal(toggle)
            let expected = enabled ? "1" : "0"
            if toggle.value as? String != expected {
                let control = toggle.switches.firstMatch
                if control.exists, control.isHittable { control.tap() }
                else { toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap() }
            }
            let updated = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected), object: toggle)
            XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 5), .completed, app.debugDescription)
        }
        func enableFavoriteShows() {
            let options = app.buttons["home.options"].firstMatch
            reveal(options, towardBottom: false)
            options.tap()
            app.buttons["Edit Home"].firstMatch.tap()
            set(favoriteRow, to: true)
            app.navigationBars["Edit Home"].buttons["Done"].firstMatch.tap()
        }
        func openRows() {
            tab("Settings")
            let rows = app.buttons["settings.homeRows"].firstMatch
            for _ in 0..<8 where !rows.isHittable { app.swipeDown() }
            reveal(rows)
            rows.tap()
            XCTAssertTrue(hideCount.waitForExistence(timeout: 8), app.debugDescription)
        }
        func closeRows() {
            app.navigationBars["Home Rows"].buttons["BackButton"].firstMatch.tap()
            tab("Home")
        }
        func homeCard(_ id: String) throws -> XCUIElement {
            reveal(heading)
            let cards = app.buttons.matching(identifier: "catalog.item." + id)
            for _ in 0..<4 {
                let candidates = cards.allElementsBoundByIndex.filter {
                    $0.isHittable && $0.frame.midY > heading.frame.midY
                }
                if let card = candidates.min(by: { $0.frame.midY < $1.frame.midY }) { return card }
                app.swipeUp()
            }
            XCTFail("The expected Favorite Shows occurrence was never visible. " + app.debugDescription)
            throw NSError(domain: "Favorite Shows", code: 1)
        }
        func assertBadge(_ expected: String?, for id: String) throws {
            let card = try homeCard(id)
            XCTAssertEqual(card.value as? String ?? "", expected ?? "", card.debugDescription)
        }
        func openLibrary(_ id: String, bar: XCUIElement) {
            tab("Libraries")
            reveal(app.buttons["catalog.library." + id].firstMatch)
            app.buttons["catalog.library." + id].firstMatch.tap()
            XCTAssertTrue(bar.waitForExistence(timeout: 8), app.debugDescription)
        }
        func libraryBadge(_ expected: String, id: String) {
            let card = app.buttons["catalog.item." + id].firstMatch
            reveal(card)
            XCTAssertEqual(card.value as? String ?? "", expected, card.debugDescription)
        }
        func showLibraryOptions() {
            tab("Settings")
            reveal(libraryProgress)
            reveal(libraryCount)
        }
        func homeProgress(_ expected: String) {
            tab("Home")
            let resume = app.buttons["catalog.item." + stock.oldTitle].firstMatch
            reveal(resume, towardBottom: false)
            XCTAssertEqual(resume.value as? String ?? "", expected, resume.debugDescription)
        }
        func dismissPasswordPrompt() {
            let prompt = app.sheets["Save Password?"].firstMatch
            let notNow = prompt.buttons["Not Now"].firstMatch
            if notNow.waitForExistence(timeout: 2) {
                notNow.tap()
                if !prompt.waitForNonExistence(timeout: 2), notNow.isHittable {
                    notNow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                }
                XCTAssertTrue(prompt.waitForNonExistence(timeout: 6), prompt.debugDescription)
            }
        }
        func switchProfiles() {
            tab("Settings")
            let switcher = app.buttons["Switch or Add Account"].firstMatch
            reveal(switcher, towardBottom: false)
            switcher.tap()
        }

        dismissPasswordPrompt()
        enableFavoriteShows()
        try assertBadge("Unwatched: 2", for: target)
        try assertBadge(nil, for: finished)
        homeProgress("30%")
        showLibraryOptions()
        XCTAssertEqual(libraryProgress.value as? String, "0")
        XCTAssertEqual(libraryCount.value as? String, "0")
        openLibrary(movieLibrary, bar: movieBar)
        libraryBadge("30%", id: stock.oldTitle)
        movieBar.buttons["BackButton"].tap()
        openLibrary(library, bar: showsBar)
        libraryBadge("Unwatched: 2 · 33%", id: target)
        libraryBadge("", id: finished)
        showsBar.buttons["BackButton"].tap()

        showLibraryOptions()
        set(libraryProgress, to: true)
        openLibrary(movieLibrary, bar: movieBar)
        libraryBadge("", id: stock.oldTitle)
        app.buttons["catalog.item." + stock.oldTitle].firstMatch.tap()
        let movieDetails = app.navigationBars["Details"]
        XCTAssertTrue(movieDetails.waitForExistence(timeout: 8), app.debugDescription)
        let resume = app.buttons["detail.play"].firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout: 8) && resume.label.contains("Resume"), app.debugDescription)
        movieDetails.buttons["BackButton"].tap()
        libraryBadge("", id: stock.oldTitle)
        movieBar.buttons["BackButton"].tap()
        openLibrary(library, bar: showsBar)
        libraryBadge("Unwatched: 2", id: target)
        showsBar.buttons["BackButton"].tap()
        homeProgress("30%")
        try assertBadge("Unwatched: 2", for: target)

        showLibraryOptions()
        set(libraryCount, to: true)
        set(libraryProgress, to: false)
        openLibrary(movieLibrary, bar: movieBar)
        libraryBadge("30%", id: stock.oldTitle)
        movieBar.buttons["BackButton"].tap()
        tab("Home")
        try assertBadge("Unwatched: 2", for: target)
        openRows()
        XCTAssertEqual(hideCount.value as? String, "0")
        set(hideCount, to: true)
        closeRows()
        try assertBadge(nil, for: target)
        try homeCard(target).tap()
        let details = app.navigationBars["Details"]
        XCTAssertTrue(details.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Home Next Up Series"].firstMatch.exists, app.debugDescription)
        details.buttons["BackButton"].tap()
        try assertBadge(nil, for: target)

        openLibrary(library, bar: showsBar)
        let libraryCard = app.buttons["catalog.item." + target].firstMatch
        reveal(libraryCard)
        XCTAssertEqual(libraryCard.value as? String ?? "", "33%")
        libraryCard.tap()
        XCTAssertTrue(details.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Home Next Up Series"].firstMatch.exists, app.debugDescription)
        details.buttons["BackButton"].tap()
        libraryBadge("33%", id: target)
        showsBar.buttons["BackButton"].tap()

        switchProfiles()
        connectHome(in: app, url: stock.url, username: peer, password: peerPassword)
        dismissPasswordPrompt()
        enableFavoriteShows()
        try assertBadge("Unwatched: 1", for: target)
        try assertBadge(nil, for: finished)
        showLibraryOptions()
        XCTAssertEqual(libraryProgress.value as? String, "0")
        XCTAssertEqual(libraryCount.value as? String, "0")
        openLibrary(movieLibrary, bar: movieBar)
        libraryBadge("40%", id: stock.oldTitle)
        movieBar.buttons["BackButton"].tap()
        openLibrary(library, bar: showsBar)
        libraryBadge("Unwatched: 1 · 67%", id: target)
        showsBar.buttons["BackButton"].tap()
        switchProfiles()
        let owner = app.buttons.matching(
            NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", stock.username, serverName)
        ).firstMatch
        reveal(owner)
        owner.tap()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12))
        try assertBadge(nil, for: target)
        openRows()
        XCTAssertEqual(hideCount.value as? String, "1")
        set(hideCount, to: false)
        closeRows()
        try assertBadge("Unwatched: 2", for: target)
        showLibraryOptions()
        XCTAssertEqual(libraryProgress.value as? String, "0")
        XCTAssertEqual(libraryCount.value as? String, "1")
        openLibrary(library, bar: showsBar)
        libraryBadge("33%", id: target)
        showsBar.buttons["BackButton"].tap()

        struct BookmarkReceipt: Decodable {
            struct Bookmark: Decodable { let bookmark: Int64; let played: Bool }
            let viewer: Bookmark
            let peer: Bookmark
        }
        let (bookmarkData, bookmarkResponse) = try await URLSession.shared.data(for: stock.request("home-presentation", method: "GET"))
        XCTAssertEqual((bookmarkResponse as? HTTPURLResponse)?.statusCode, 200)
        let bookmarks = try JSONDecoder().decode(BookmarkReceipt.self, from: bookmarkData)
        XCTAssertEqual(bookmarks.viewer.bookmark, 180_000_000)
        XCTAssertEqual(bookmarks.peer.bookmark, 240_000_000)
        XCTAssertFalse(bookmarks.viewer.played || bookmarks.peer.played)

        let (data, response) = try await URLSession.shared.data(for: stock.request("home-unwatched", method: "GET"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        XCTAssertEqual(receipt.viewer.target, 2)
        XCTAssertEqual(receipt.viewer.finished, 0)
        XCTAssertEqual(receipt.peer.target, 1)
        XCTAssertEqual(receipt.peer.finished, 0)
        XCTAssertEqual(Set(receipt.favoriteReads), Set(["viewer", "peer"]))
        XCTAssertEqual(Set(receipt.signedIn), Set(["viewer", "peer"]))
        XCTAssertTrue(receipt.writes.isEmpty)
        XCTAssertTrue(receipt.playback.isEmpty)
    }

    // The pinned Home Looks toggles hide only an authorized Home card's description or progress.
    @MainActor
    func testStockJellyfinHomeDescriptionAndProgressStayIndependentAndViewerScoped() async throws {
        struct Receipt: Decodable {
            struct WatchState: Decodable {
                let bookmark: Int64
                let played: Bool
            }

            let viewer: WatchState
            let peer: WatchState
            let signedIn: [String]
            let writes: [String]
            let playback: [String]
        }

        let environment = ProcessInfo.processInfo.environment
        guard let stock = StockHomeFixture.configured(),
              let plot = environment["MOONFIN_HOME_PRESENTATION_PLOT"],
              let serverName = environment["MOONFIN_HOME_PRESENTATION_SERVER"],
              let peer = environment["MOONFIN_HOME_PRESENTATION_PEER"],
              let peerPassword = environment["MOONFIN_HOME_PRESENTATION_PEER_PASSWORD"] else {
            throw XCTSkip("Run the dedicated stock Jellyfin Home card presentation integration.")
        }
        continueAfterFailure = false
        let app = openHome(stock, extraArguments: ["-showServerMessagesButton", "NO"])
        defer { app.terminate() }

        let card = app.buttons["catalog.item." + stock.oldTitle].firstMatch
        let panel = app.descendants(matching: .any)["home.carousel.resume"].firstMatch
        let description = app.switches["settings.homeRows.hideDescription"].firstMatch
        let progress = app.switches["settings.homeRows.hideWatchProgress"].firstMatch
        func reveal(_ element: XCUIElement, towardBottom: Bool = true) {
            for _ in 0..<7 where !element.exists || !element.isHittable {
                if towardBottom { app.swipeUp() } else { app.swipeDown() }
            }
            XCTAssertTrue(element.exists && element.isHittable, app.debugDescription)
        }
        func tab(_ label: String) {
            let tabs = app.tabBars.buttons
            let button = tabs[label].firstMatch
            let collapsed = tabs.matching(NSPredicate(format: "value CONTAINS %@", "Collapsed")).firstMatch
            if collapsed.exists { collapsed.tap() }
            XCTAssertTrue(button.waitForExistence(timeout: 8), app.debugDescription)
            button.tap()
        }
        func openRows() {
            tab("Settings")
            let rows = app.buttons["settings.homeRows"].firstMatch
            reveal(rows)
            rows.tap()
            XCTAssertTrue(description.waitForExistence(timeout: 8), app.debugDescription)
        }
        func dismissRows() {
            app.navigationBars["Home Rows"].buttons.firstMatch.tap()
            tab("Home")
        }
        func checkHome(overview: Bool, bookmark: String?) {
            XCTAssertTrue(card.waitForExistence(timeout: 12), app.debugDescription)
            if !card.isHittable { reveal(card) }
            XCTAssertTrue(panel.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(panel.label.contains(plot), overview, panel.debugDescription)
            XCTAssertEqual(card.value as? String ?? "", bookmark ?? "", card.debugDescription)
        }
        func set(_ toggle: XCUIElement, to enabled: Bool) {
            reveal(toggle)
            let wanted = enabled ? "1" : "0"
            if toggle.value as? String != wanted {
                let control = toggle.switches.firstMatch
                if control.exists, control.isHittable {
                    control.tap()
                } else {
                    toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
                }
            }
            let updated = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", wanted), object: toggle)
            XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 5), .completed, toggle.debugDescription)
        }
        func receipt() async throws -> Receipt {
            let (data, response) = try await URLSession.shared.data(for: stock.request("home-presentation", method: "GET"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        openRows()
        reveal(app.buttons["settings.homeRows.style.carousel"].firstMatch)
        app.buttons["settings.homeRows.style.carousel"].firstMatch.tap()
        XCTAssertEqual(description.value as? String, "0")
        XCTAssertEqual(progress.value as? String, "0")
        dismissRows()
        checkHome(overview: true, bookmark: "30%")

        openRows()
        set(description, to: true)
        dismissRows()
        checkHome(overview: false, bookmark: "30%")

        openRows()
        set(description, to: false)
        set(progress, to: true)
        dismissRows()
        checkHome(overview: true, bookmark: nil)

        openRows()
        set(description, to: true)
        dismissRows()
        checkHome(overview: false, bookmark: nil)
        card.tap()
        let detailPlay = app.buttons["detail.play"].firstMatch
        XCTAssertTrue(detailPlay.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(detailPlay.label.contains("Resume"))
        reveal(app.staticTexts[plot].firstMatch)
        let detailBack = app.navigationBars["Details"].buttons["BackButton"].firstMatch
        XCTAssertTrue(detailBack.exists)
        detailBack.tap()
        checkHome(overview: false, bookmark: nil)

        tab("Settings")
        let switchAccount = app.buttons["Switch or Add Account"].firstMatch
        reveal(switchAccount, towardBottom: false)
        switchAccount.tap()
        connectHome(in: app, url: stock.url, username: peer, password: peerPassword)
        checkHome(overview: true, bookmark: "40%")
        tab("Settings")
        reveal(switchAccount, towardBottom: false)
        switchAccount.tap()
        let savedViewer = app.buttons.matching(
            NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", stock.username, serverName)
        ).firstMatch
        reveal(savedViewer)
        savedViewer.tap()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)
        checkHome(overview: false, bookmark: nil)
        openRows()
        XCTAssertEqual(description.value as? String, "1")
        XCTAssertEqual(progress.value as? String, "1")

        let observed = try await receipt()
        XCTAssertEqual(observed.viewer.bookmark, 180_000_000)
        XCTAssertEqual(observed.peer.bookmark, 240_000_000)
        XCTAssertFalse(observed.viewer.played)
        XCTAssertFalse(observed.peer.played)
        XCTAssertEqual(Set(observed.signedIn), Set(["viewer", "peer"]))
        XCTAssertTrue(observed.writes.isEmpty)
        XCTAssertTrue(observed.playback.isEmpty)
    }

    // test/ui/screens/home/home_row_failure_test.dart
    @MainActor
    func testStockJellyfinHomeRetainsFailedResumeShelfUntilAnAuthorizedRefresh() async throws {
        guard let stock = StockHomeFixture.configured() else {
            throw XCTSkip("Run the disposable stock Jellyfin Home recovery integration.")
        }
        continueAfterFailure = false
        let app = openHome(stock)
        let oldTitle = stock.oldTitle
        let newTitle = stock.newTitle
        let healthyTitle = stock.healthyTitle

        let resume = app.staticTexts["catalog.shelf.heading.builtin:resume"]
        let latest = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@", "catalog.shelf.heading.builtin:latest")).firstMatch
        func inResume(_ id: String) -> Bool {
            guard resume.exists, latest.exists else { return false }
            let lower = resume.frame.maxY
            let upper = latest.frame.minY
            return app.buttons.matching(identifier: "catalog.item." + id).allElementsBoundByIndex.contains {
                $0.frame.midY > lower && $0.frame.midY < upper
            }
        }
        XCTAssertTrue(resume.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(latest.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(inResume(oldTitle), app.debugDescription)
        XCTAssertFalse(inResume(newTitle))
        XCTAssertLessThan(resume.frame.minY, latest.frame.minY)

        let latestTile = app.buttons["catalog.item." + healthyTitle].firstMatch
        XCTAssertTrue(latestTile.exists)
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.73))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.62))
        start.press(forDuration: 0.08, thenDragTo: end)
        let anchor = resume.frame.minY
        let options = app.buttons["home.options"]
        let refreshHome = app.buttons["home.refresh"]

        func refresh(after previous: HomeRecoveryReceipt, until updated: (HomeRecoveryReceipt) -> Bool) async throws {
            XCTAssertTrue(options.waitForExistence(timeout: 6))
            options.tap()
            XCTAssertTrue(refreshHome.waitForExistence(timeout: 6), "Home Options provides an accessible Refresh Home action.")
            refreshHome.tap()
            for _ in 0..<35 {
                let receipt = try await stock.fixture()
                if updated(receipt), receipt.latestReads > previous.latestReads {
                    try await Task.sleep(for: .milliseconds(850))
                    XCTAssertEqual(receipt.wrongViewer, 0)
                    return
                }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTFail("Home did not issue its deliberate refresh to the exact Jellyfin viewer.")
        }

        let failed = try await stock.fixture("fail")
        try await refresh(after: failed) { $0.resumeFailures > failed.resumeFailures }
        XCTAssertTrue(inResume(oldTitle), "A transient refresh must keep the viewer’s visible Continue Watching item.")
        XCTAssertFalse(inResume(newTitle))
        XCTAssertTrue(latest.exists)
        XCTAssertTrue(latestTile.exists)
        XCTAssertLessThan(resume.frame.minY, latest.frame.minY, "The unaffected shelf must remain after Continue Watching.")
        XCTAssertEqual(resume.frame.minY, anchor, accuracy: 16, "Refreshing a failed shelf keeps the current vertical position.")

        let restored = try await stock.fixture("recover")
        try await refresh(after: restored) { $0.resumeSuccesses > restored.resumeSuccesses }
        XCTAssertTrue(inResume(newTitle), app.debugDescription)
        XCTAssertFalse(inResume(oldTitle), "A successful refresh replaces a stale bookmark with the stock response.")
        XCTAssertTrue(latest.exists)
        XCTAssertTrue(latestTile.exists)
        XCTAssertLessThan(resume.frame.minY, latest.frame.minY)

        let empty = try await stock.fixture("empty")
        try await refresh(after: empty) { $0.resumeSuccesses > empty.resumeSuccesses }
        XCTAssertTrue(resume.waitForNonExistence(timeout: 8), "An authorized empty result clears the old shelf.")
        XCTAssertTrue(latest.exists)
    }

    // test/ui/screens/home/home_row_failure_test.dart
    @MainActor
    func testStockJellyfinHomeRetainsNextUpThroughAnIsolatedTemporaryFailure() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let stock = StockHomeFixture.configured(),
              let second = environment["MOONFIN_HOME_NEXT_UP_SECOND"],
              let third = environment["MOONFIN_HOME_NEXT_UP_THIRD"] else {
            throw XCTSkip("Run the disposable stock Jellyfin Next Up integration.")
        }
        continueAfterFailure = false
        let app = openHome(stock)
        let resume = app.staticTexts["catalog.shelf.heading.builtin:resume"]
        let nextUp = app.staticTexts["catalog.shelf.heading.builtin:next"]
        let latest = app.staticTexts["catalog.shelf.heading.builtin:latest"]
        let healthyResume = app.buttons["catalog.item." + stock.oldTitle].firstMatch
        let healthyLatest = app.buttons["catalog.item." + stock.healthyTitle].firstMatch

        func inNextUp(_ id: String) -> Bool {
            guard nextUp.exists, latest.exists else { return false }
            let lower = nextUp.frame.maxY
            let upper = latest.frame.minY
            return app.buttons.matching(identifier: "catalog.item." + id).allElementsBoundByIndex.contains {
                $0.frame.midY > lower && $0.frame.midY < upper
            }
        }

        func expectHealthyRows() {
            XCTAssertTrue(resume.exists)
            XCTAssertTrue(latest.exists)
            XCTAssertTrue(healthyResume.exists)
            XCTAssertTrue(healthyLatest.exists)
            XCTAssertLessThan(resume.frame.minY, latest.frame.minY)
        }

        func expectNextUp(_ item: String) {
            XCTAssertTrue(nextUp.exists)
            XCTAssertTrue(inNextUp(item), app.debugDescription)
            XCTAssertLessThan(resume.frame.minY, nextUp.frame.minY)
            XCTAssertLessThan(nextUp.frame.minY, latest.frame.minY)
        }

        func refresh(_ action: String, waitsFor change: (HomeRecoveryReceipt, HomeRecoveryReceipt) -> Bool) async throws {
            let before = try await stock.fixture(action)
            tapHomeRefresh(in: app)
            let after = try await stock.wait(.seconds(8)) {
                change(before, $0) && $0.resumeSuccesses > before.resumeSuccesses && $0.latestReads > before.latestReads
            }
            XCTAssertTrue(change(before, after), "Refresh must read the exact Next Up route for the ordinary viewer.")
            XCTAssertGreaterThan(after.resumeSuccesses, before.resumeSuccesses)
            XCTAssertGreaterThan(after.latestReads, before.latestReads)
            XCTAssertEqual(after.wrongViewer, 0)
            try await Task.sleep(for: .milliseconds(850))
        }

        XCTAssertTrue(nextUp.waitForExistence(timeout: 12), app.debugDescription)
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.76))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.57))
        start.press(forDuration: 0.08, thenDragTo: end)
        XCTAssertTrue(latest.waitForExistence(timeout: 8), app.debugDescription)
        expectHealthyRows()
        expectNextUp(second)
        XCTAssertFalse(inNextUp(third))
        let anchor = nextUp.frame.minY

        try await refresh("next-fail") { $1.nextUpFailures > $0.nextUpFailures }
        expectHealthyRows()
        XCTAssertTrue(nextUp.exists, "A temporary Next Up 503 must retain the episodic shelf.")
        expectNextUp(second)
        XCTAssertEqual(nextUp.frame.minY, anchor, accuracy: 16)

        try await refresh("next-recover") { $1.nextUpSuccesses > $0.nextUpSuccesses }
        expectHealthyRows()
        expectNextUp(third)
        XCTAssertFalse(inNextUp(second))

        try await refresh("next-deny") { $1.nextUpDenials > $0.nextUpDenials }
        XCTAssertTrue(nextUp.waitForNonExistence(timeout: 8), "A denied Next Up response clears the shelf.")
        expectHealthyRows()

        try await refresh("next-restore") { $1.nextUpSuccesses > $0.nextUpSuccesses }
        expectNextUp(third)
        try await refresh("next-empty") { $1.nextUpSuccesses > $0.nextUpSuccesses }
        XCTAssertTrue(nextUp.waitForNonExistence(timeout: 8), "A genuine empty Next Up response clears the shelf.")
        expectHealthyRows()
    }

    // test/ui/widgets/focus/context_action_play_test.dart
    @MainActor
    func testStockJellyfinHomeContextResumesAndPlaysThroughExactDetails() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let stock = StockHomeFixture.configured(),
              let movieSource = environment["MOONFIN_HOME_PLAY_RESUME_SOURCE"],
              let episodeSource = environment["MOONFIN_HOME_PLAY_EPISODE_SOURCE"],
              let second = environment["MOONFIN_HOME_NEXT_UP_SECOND"],
              let third = environment["MOONFIN_HOME_NEXT_UP_THIRD"] else {
            throw XCTSkip("Run the disposable stock Jellyfin Home activity playback integration.")
        }
        continueAfterFailure = false
        let app = openHome(stock, extraArguments: ["-resumePlayback", "YES", "-applyEDL", "NO"])
        let movie = app.buttons["catalog.item." + stock.oldTitle].firstMatch
        let episode = app.buttons["catalog.item." + second].firstMatch
        let action = app.buttons["home.activity.play"]
        let detailBack = app.navigationBars["Details"].buttons["BackButton"].firstMatch

        func waitForSession(item: String?, source: String? = nil, near ticks: Int64 = 0) async throws {
            let deadline = ContinuousClock.now + .seconds(10)
            var sessions = try await stock.playback()
            while ContinuousClock.now < deadline {
                if let item {
                    if let session = sessions.first(where: { $0.item == item && $0.source == source }),
                       let position = session.positionTicks, abs(position - ticks) <= 25_000_000 {
                        XCTAssertEqual(sessions.count, 1)
                        return
                    }
                } else if sessions.isEmpty {
                    return
                }
                try await Task.sleep(for: .milliseconds(200))
                sessions = try await stock.playback()
            }
            let actual = sessions.map { "\($0.item) / \($0.source ?? "unknown source") at \($0.positionTicks ?? -1)" }
            XCTFail("Stock Jellyfin did not report the expected exact playback session. Last receipt: \(actual)")
        }

        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.76))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.57))
        func reveal(_ card: XCUIElement) {
            for _ in 0..<3 where !card.isHittable {
                if card.frame.midY < app.frame.minY + 140 { app.swipeDown() }
                else { start.press(forDuration: 0.08, thenDragTo: end) }
            }
            XCTAssertTrue(card.isHittable, card.debugDescription)
        }

        XCTAssertTrue(movie.waitForExistence(timeout: 10))
        start.press(forDuration: 0.08, thenDragTo: end)
        reveal(movie)
        movie.tap()
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 8), app.debugDescription)
        let initial = try await stock.playback()
        XCTAssertTrue(initial.isEmpty, "The default single tap still opens Details without starting playback.")
        XCTAssertTrue(detailBack.waitForExistence(timeout: 6))
        detailBack.tap()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 8))

        reveal(movie)
        movie.press(forDuration: 0.85)
        XCTAssertTrue(app.buttons["Hide from Continue Watching"].waitForExistence(timeout: 5))
        XCTAssertTrue(action.waitForExistence(timeout: 5), "A bookmarked Home activity card must offer Resume in its native menu.")
        XCTAssertEqual(action.label, "Resume")
        action.tap()
        try await waitForSession(item: stock.oldTitle, source: movieSource, near: 180_000_000)
        app.revealPlayerCloseControl().tap()
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Home Original Bookmark"].exists)
        try await waitForSession(item: nil)
        detailBack.tap()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 8))

        reveal(episode)
        episode.press(forDuration: 0.85)
        XCTAssertTrue(action.waitForExistence(timeout: 5), "An unopened Next Up episode must offer Play.")
        XCTAssertEqual(action.label, "Play")
        action.tap()
        try await waitForSession(item: second, source: episodeSource)

        let queue = app.buttons["playback.queue"]
        if !queue.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.41)).tap()
        }
        XCTAssertTrue(queue.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(queue.value as? String, "Journey 2")
        queue.tap()
        XCTAssertTrue(app.navigationBars["Playback Queue"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["playback.queue.item." + third].exists, "The normal queue contains the exact next authorized episode.")
        app.buttons["Done"].tap()
        app.revealPlayerCloseControl().tap()
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Journey 2"].exists)
        try await waitForSession(item: nil)
        detailBack.tap()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 8))
    }

    // test/ui/screens/home/home_reachability_reload_test.dart
    @MainActor
    func testStockJellyfinHomeAutomaticallyReloadsOnRealTransportRecovery() async throws {
        guard let stock = StockHomeFixture.configured() else {
            throw XCTSkip("Run the disposable stock Jellyfin Home transport integration.")
        }
        continueAfterFailure = false
        let app = openHome(stock)
        let resume = app.staticTexts["catalog.shelf.heading.builtin:resume"]
        let latest = app.staticTexts["catalog.shelf.heading.builtin:latest"]
        func inResume(_ id: String) -> Bool {
            guard resume.exists, latest.exists else { return false }
            let lower = resume.frame.maxY
            let upper = latest.frame.minY
            return app.buttons.matching(identifier: "catalog.item." + id).allElementsBoundByIndex.contains {
                $0.frame.midY > lower && $0.frame.midY < upper
            }
        }

        XCTAssertTrue(resume.waitForExistence(timeout: 10))
        XCTAssertTrue(latest.waitForExistence(timeout: 8))
        XCTAssertTrue(inResume(stock.oldTitle))
        XCTAssertFalse(inResume(stock.newTitle))
        let starting = try await stock.fixture()
        XCTAssertGreaterThan(starting.resumeSuccesses, 0)
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.73))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.62))
        start.press(forDuration: 0.08, thenDragTo: end)

        // A 503 from one Home row is not a transport outage while the server still answers.
        let failed = try await stock.fixture("fail")
        tapHomeRefresh(in: app)
        let temporary = try await stock.wait(.seconds(8)) { $0.resumeFailures > failed.resumeFailures }
        XCTAssertGreaterThan(temporary.resumeFailures, failed.resumeFailures)
        XCTAssertTrue(inResume(stock.oldTitle))
        let beforeOutage = try await stock.fixture("restore")
        try await Task.sleep(for: .seconds(2))
        let stable = try await stock.fixture()
        XCTAssertEqual(stable.resumeSuccesses, beforeOutage.resumeSuccesses)

        let disconnected = try await stock.fixture("transport-down")
        do {
            _ = try await URLSession.shared.data(for: stock.request("transport-check", method: "GET"))
            XCTFail("The simulator must observe a real connection loss without an HTTP response.")
        } catch let error as URLError {
            XCTAssertTrue([.networkConnectionLost, .cannotConnectToHost, .badServerResponse].contains(error.code))
        }
        let out = try await stock.wait(.seconds(33)) { $0.pingDrops >= disconnected.pingDrops + 2 }
        XCTAssertGreaterThan(out.fixtureDrops, disconnected.fixtureDrops)
        XCTAssertTrue(inResume(stock.oldTitle))

        let unavailable = try await stock.fixture("probe-503")
        let unavailableRead = try await stock.wait(.seconds(out.pingDrops > 0 ? 12 : 2)) { $0.pingUnavailable > unavailable.pingUnavailable }
        XCTAssertEqual(unavailableRead.resumeSuccesses, stable.resumeSuccesses, "HTTP 503 must not publish a recovery.")
        XCTAssertTrue(inResume(stock.oldTitle))

        let denied = try await stock.fixture("probe-403")
        let deniedRead = try await stock.wait(.seconds(out.pingDrops > 0 ? 22 : 2)) { $0.pingDenied > denied.pingDenied }
        XCTAssertEqual(deniedRead.resumeSuccesses, stable.resumeSuccesses, "HTTP 403 must not publish a recovery.")
        XCTAssertTrue(inResume(stock.oldTitle))

        XCUIDevice.shared.press(.home)
        let background = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in app.state != .runningForeground }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [background], timeout: 6), .completed)
        let recovered = try await stock.fixture("probe-healthy")
        // Cover the next scheduled retry while the app is in the background.
        try await Task.sleep(for: .seconds(out.pingDrops > 0 ? 22 : 1))
        let away = try await stock.fixture()
        XCTAssertEqual(away.pingSuccesses, recovered.pingSuccesses, "An inactive Home does not keep probing.")
        XCTAssertEqual(away.resumeSuccesses, recovered.resumeSuccesses)
        app.activate()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 8))
        let updated = try await stock.wait(.seconds(out.pingDrops > 0 ? 15 : 8)) { $0.resumeSuccesses > recovered.resumeSuccesses }
        XCTAssertEqual(updated.resumeSuccesses, recovered.resumeSuccesses + 1,
                       "A successful real Ping must trigger exactly one automatic resume reload.")
        XCTAssertGreaterThan(out.pingDrops, disconnected.pingDrops)
        XCTAssertGreaterThan(unavailableRead.pingUnavailable, unavailable.pingUnavailable)
        XCTAssertGreaterThan(deniedRead.pingDenied, denied.pingDenied)
        XCTAssertGreaterThan(updated.pingSuccesses, recovered.pingSuccesses)
        XCTAssertEqual(updated.wrongViewer, 0)
        let replacement = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in inResume(stock.newTitle) }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [replacement], timeout: 6), .completed)
        XCTAssertFalse(inResume(stock.oldTitle))
        XCTAssertTrue(latest.exists)

        tapHomeRefresh(in: app)
        let explicit = try await stock.wait(.seconds(8)) { $0.resumeSuccesses > updated.resumeSuccesses }
        XCTAssertEqual(explicit.resumeSuccesses, updated.resumeSuccesses + 1)
        XCTAssertEqual(explicit.wrongViewer, 0)
    }

    @MainActor
    private func tapHomeRefresh(in app: XCUIApplication) {
        let options = app.buttons["home.options"]
        let refresh = app.buttons["home.refresh"]
        for _ in 0..<2 {
            guard options.waitForExistence(timeout: 4) else { break }
            options.tap()
            if refresh.waitForExistence(timeout: 3), refresh.isEnabled {
                refresh.tap()
                return
            }
        }
        XCTFail("The existing Home Options Refresh action did not open.")
    }

    @MainActor
    private func openHome(_ stock: StockHomeFixture, extraArguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-alwaysAuthenticateSavedProfiles", "NO",
                               "-startupAccountBehavior", "chooseEveryTime", "-mergeOpenServerLibraries", "NO"] + extraArguments
        app.launch()
        connectHome(in: app, url: stock.url, username: stock.username, password: stock.password)
        return app
    }

    @MainActor
    private func connectHome(in app: XCUIApplication, url: URL, username: String, password: String) {
        for (field, value) in [(app.textFields["login.address"], url.absoluteString), (app.textFields["login.username"], username),
                               (app.secureTextFields["login.password"], password)] {
            for _ in 0..<8 where !field.isHittable { app.swipeUp() }
            XCTAssertTrue(field.waitForExistence(timeout: 10))
            if field.value as? String != value {
                field.tap()
                field.typeText(value)
            }
        }
        let signIn = app.buttons["login.signIn"]
        for _ in 0..<8 where !signIn.isHittable { app.swipeUp() }
        XCTAssertTrue(signIn.waitForExistence(timeout: 10))
        signIn.tap()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12))
        let skipPasswordSave = app.buttons["Not Now"]
        if skipPasswordSave.waitForExistence(timeout: 2) { skipPasswordSave.tap() }
    }

    private struct StockHomeFixture {
        let url: URL
        let controlURL: URL
        let username: String
        let password: String
        let key: String
        let oldTitle: String
        let newTitle: String
        let healthyTitle: String

        static func configured() -> Self? {
            let environment = ProcessInfo.processInfo.environment
            guard let address = environment["MOONFIN_HOME_RECOVERY_URL"],
                  let url = URL(string: address), url.host() == "127.0.0.1",
                  let username = environment["MOONFIN_HOME_RECOVERY_USER"],
                  let password = environment["MOONFIN_HOME_RECOVERY_PASSWORD"],
                  let key = environment["MOONFIN_HOME_RECOVERY_KEY"],
                  let oldTitle = environment["MOONFIN_HOME_RECOVERY_OLD_ITEM"],
                  let newTitle = environment["MOONFIN_HOME_RECOVERY_NEW_ITEM"],
                  let healthyTitle = environment["MOONFIN_HOME_RECOVERY_HEALTHY_ITEM"] else { return nil }
            let control = environment["MOONFIN_HOME_PLAY_CONTROL_URL"].flatMap { URL(string: $0) } ?? url
            guard control.host == "127.0.0.1" else { return nil }
            return .init(url: url, controlURL: control, username: username, password: password, key: key,
                         oldTitle: oldTitle, newTitle: newTitle, healthyTitle: healthyTitle)
        }

        func request(_ action: String, method: String) -> URLRequest {
            var request = URLRequest(url: controlURL.appending(path: "fixture/" + action))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            request.httpMethod = method
            return request
        }

        func fixture(_ action: String = "state") async throws -> HomeRecoveryReceipt {
            let (data, response) = try await URLSession.shared.data(for: request(action, method: action == "state" ? "GET" : "POST"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(HomeRecoveryReceipt.self, from: data)
        }

        func playback() async throws -> [HomeActivityPlayback] {
            let (data, response) = try await URLSession.shared.data(for: request("playing", method: "GET"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode([HomeActivityPlayback].self, from: data)
        }

        func wait(_ timeout: Duration, until changed: (HomeRecoveryReceipt) -> Bool) async throws -> HomeRecoveryReceipt {
            let deadline = ContinuousClock.now + timeout
            var receipt = try await fixture()
            while !changed(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(250))
                receipt = try await fixture()
            }
            return receipt
        }
    }

    private struct HomeActivityPlayback: Decodable {
        let item: String
        let source: String?
        let positionTicks: Int64?
    }

    private struct HomeRecoveryReceipt: Decodable {
        let resumeFailures: Int
        let resumeSuccesses: Int
        let latestReads: Int
        let wrongViewer: Int
        let pingSuccesses: Int
        let pingDrops: Int
        let pingUnavailable: Int
        let pingDenied: Int
        let fixtureDrops: Int
        let nextUpSuccesses: Int
        let nextUpFailures: Int
        let nextUpDenials: Int
    }
}
#elseif os(tvOS)
final class HomeVisibilityUITests: XCTestCase {
    // The pinned Home row key handler reveals the adjacent populated Carousel shelf.
    @MainActor
    func testAppleTVStockJellyfinCarouselMovesBetweenExactHomeRows() async throws {
        struct Receipt: Decodable {
            let favoriteReads: [String]
            let writes: [String]
            let playback: [String]
        }
        let env = ProcessInfo.processInfo.environment
        guard let endpoint = env["MOONFIN_HOME_RECOVERY_URL"].flatMap(URL.init(string:)), endpoint.host == "127.0.0.1",
              let key = env["MOONFIN_HOME_RECOVERY_KEY"], let movieID = env["MOONFIN_HOME_RECOVERY_OLD_ITEM"],
              let firstID = env["MOONFIN_HOME_UNWATCHED_SERIES"], let secondID = env["MOONFIN_HOME_UNWATCHED_FINISHED"],
              let plot = env["MOONFIN_HOME_PRESENTATION_PLOT"] else {
            throw XCTSkip("Use the isolated stock Apple TV Carousel focus fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        let movie = app.buttons["catalog.item." + movieID].firstMatch
        let first = app.buttons["catalog.item." + firstID].firstMatch
        let second = app.buttons["catalog.item." + secondID].firstMatch
        let upperPanel = app.staticTexts["home.carousel.resume"].firstMatch
        let lowerPanel = app.staticTexts["home.carousel.supplement:favoriteShows"].firstMatch
        let lowerHeading = app.staticTexts["catalog.shelf.heading.supplement:favoriteShows"].firstMatch
        let details = app.navigationBars["Details"].firstMatch

        func focused(_ target: XCUIElement) -> Bool {
            target.exists && (target.hasFocus || target.otherElements.allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func waitForFocus(_ target: XCUIElement, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
            let event = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(target) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [event], timeout: 5), .completed, message + "\n" + app.debugDescription,
                           file: file, line: line)
        }
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: endpoint.appending(path: "fixture/home-unwatched"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (bytes, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: bytes)
        }

        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(movie.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<8 where !focused(movie) { remote.press(.down) }
        waitForFocus(movie, "Begin at the exact authorized Continue Watching Movie.")
        XCTAssertTrue(upperPanel.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(upperPanel.label.contains(plot), app.debugDescription)
        let deadline = ContinuousClock.now + .seconds(8)
        var stock = try await receipt()
        while !stock.favoriteReads.contains("viewer"), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
            stock = try await receipt()
        }
        XCTAssertEqual(stock.favoriteReads, ["viewer"])
        print("Carousel viewport \(app.frame), upper panel \(upperPanel.frame) before one Down.")
        remote.press(.down)
        waitForFocus(first, "One Siri Down must reveal the adjacent authorized Favorite Shows row and focus its first card.")
        XCTAssertTrue(lowerHeading.exists && lowerHeading.frame.intersects(app.frame), app.debugDescription)
        XCTAssertTrue(lowerPanel.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(lowerPanel.label.contains("Home Next Up Series"), app.debugDescription)

        remote.press(.right)
        waitForFocus(second, "Ordinary Siri Right stays on the same authorized row and moves exactly one card.")
        XCTAssertTrue(lowerPanel.label.contains("Home Watched Series"), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Home Watched Series"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(details.waitForNonExistence(timeout: 8), app.debugDescription)
        waitForFocus(second, "One Menu returns to the exact selected Series card, not the first card.")
        XCTAssertTrue(lowerPanel.label.contains("Home Watched Series"), app.debugDescription)

        remote.press(.up)
        waitForFocus(movie, "One Siri Up must return focus to the exact previous Continue Watching Movie.")
        XCTAssertTrue(upperPanel.label.contains(plot), app.debugDescription)
        stock = try await receipt()
        XCTAssertTrue(stock.writes.isEmpty && stock.playback.isEmpty)
    }

    // Flutter Home Looks exposes independent description, progress, and unwatched settings.
    @MainActor
    func testAppleTVStockJellyfinHomeCardVisibilityIsIndependentAndViewerScoped() async throws {
        struct Receipt: Decodable {
            struct Bookmark: Decodable {
                let bookmark: Int
                let played: Bool
            }
            struct Counts: Decodable {
                let target: Int
                let finished: Int
            }
            struct Bookmarks: Decodable {
                let viewer: Bookmark
                let peer: Bookmark
                let writes: [String]
                let playback: [String]
            }
            struct Unwatched: Decodable {
                let viewer: Counts
                let peer: Counts
                let favoriteReads: [String]
                let signedIn: [String]
            }
        }

        let env = ProcessInfo.processInfo.environment
        guard let endpoint = env["MOONFIN_HOME_RECOVERY_URL"].flatMap(URL.init(string:)), endpoint.host == "127.0.0.1",
              let key = env["MOONFIN_HOME_RECOVERY_KEY"], let movieID = env["MOONFIN_HOME_RECOVERY_OLD_ITEM"],
              let seriesID = env["MOONFIN_HOME_UNWATCHED_SERIES"], let finishedID = env["MOONFIN_HOME_UNWATCHED_FINISHED"],
              let plot = env["MOONFIN_HOME_PRESENTATION_PLOT"], let viewer = env["MOONFIN_HOME_RECOVERY_USER"],
              let peer = env["MOONFIN_HOME_PRESENTATION_PEER"] else {
            throw XCTSkip("Use the isolated stock Apple TV Home card visibility fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        let home = app.navigationBars["Home"].firstMatch
        let account = home.buttons["Switch or Add Account"].firstMatch
        let accountPicker = app.navigationBars["Connect to a Server"].firstMatch
        let rowSetting = app.buttons["settings.homeRows"].firstMatch
        let rowsBar = app.navigationBars["Home Rows"].firstMatch
        let details = app.navigationBars["Details"].firstMatch
        let flags = ["hideDescription", "hideWatchProgress", "hideUnwatchedCount"]

        func node(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        func control(_ flag: String) -> XCUIElement { node("settings.homeRows." + flag) }
        func card(_ id: String) -> XCUIElement { app.buttons["catalog.item." + id].firstMatch }
        func focused(_ target: XCUIElement) -> Bool {
            guard target.exists, target.frame.intersects(app.frame) else { return false }
            if target.hasFocus || target.otherElements.allElementsBoundByIndex.contains(where: \.hasFocus) { return true }
            let row = target.identifier.isEmpty ? app.cells[target.label].firstMatch
                : app.cells.containing(.any, identifier: target.identifier).firstMatch
            return row.exists && (row.hasFocus || row.otherElements.allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func waitForFocus(_ target: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            let event = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(target) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [event], timeout: 5), .completed, app.debugDescription, file: file, line: line)
        }
        func move(_ direction: XCUIRemote.Button, to target: XCUIElement, limit: Int = 16,
                  file: StaticString = #filePath, line: UInt = #line) {
            for _ in 0..<limit where !focused(target) { remote.press(direction) }
            waitForFocus(target, file: file, line: line)
        }
        func tab(_ name: String) {
            let bar = app.tabBars.firstMatch
            let target = bar.buttons[name].firstMatch
            func selectedTab() -> XCUIElement? { bar.buttons.allElementsBoundByIndex.first(where: \.hasFocus) }
            for _ in 0..<16 where selectedTab() == nil { remote.press(.up) }
            for _ in 0..<8 where !focused(target) {
                guard let current = selectedTab() else { break }
                remote.press(current.frame.midX < target.frame.midX ? .right : .left)
            }
            waitForFocus(target)
            if name == "Home" {
                XCTAssertTrue(home.waitForExistence(timeout: 8), app.debugDescription)
            }
        }
        func openRows() {
            tab("Settings")
            let cell = app.cells.containing(.button, identifier: "settings.homeRows").firstMatch
            for _ in 0..<28 where !rowSetting.hasFocus && !cell.hasFocus { remote.press(.down) }
            waitForFocus(rowSetting)
            remote.press(.select)
            XCTAssertTrue(rowsBar.waitForExistence(timeout: 8) && control(flags[0]).waitForExistence(timeout: 8),
                          app.debugDescription)
        }
        func closeRows() {
            remote.press(.menu)
            XCTAssertTrue(rowsBar.waitForNonExistence(timeout: 8), app.debugDescription)
            waitForFocus(rowSetting)
            // One root Menu returns to the native tab bar from a previously scrolled Settings list.
            remote.press(.menu)
            tab("Home")
        }
        func expectValue(_ flag: String, _ hidden: Bool) {
            let target = control(flag)
            let value = hidden ? "1" : "0"
            let event = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in target.value as? String == value }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [event], timeout: 5), .completed, flag + " " + app.debugDescription)
        }
        func hide(_ flag: String) {
            let target = control(flag)
            let controls = flags.map(control)
            for _ in 0..<9 where !focused(target) {
                if let current = controls.first(where: focused) {
                    remote.press(current.frame.midY < target.frame.midY ? .down : .up)
                } else {
                    remote.press(.down)
                }
            }
            waitForFocus(target)
            expectValue(flag, false)
            remote.press(.select)
            expectValue(flag, true)
            waitForFocus(target)
        }
        func selectStyle(_ id: String, in direction: XCUIRemote.Button) {
            let style = app.buttons["settings.homeRows.style." + id].firstMatch
            move(direction, to: style, limit: 12)
            remote.press(.select)
            XCTAssertTrue(style.isSelected, app.debugDescription)
        }
        func checkMovie(carouselDescription: Bool?, bookmark: String?, inspectDetails: Bool = false) {
            let movie = card(movieID)
            tab("Home")
            XCTAssertTrue(movie.waitForExistence(timeout: 12), app.debugDescription)
            move(.down, to: movie)
            if let carouselDescription {
                let panel = node("home.carousel.resume")
                XCTAssertTrue(panel.waitForExistence(timeout: 8), app.debugDescription)
                XCTAssertEqual(panel.label.contains(plot), carouselDescription, panel.debugDescription)
            }
            XCTAssertEqual(movie.value as? String ?? "", bookmark ?? "", movie.debugDescription)
            if inspectDetails {
                remote.press(.select)
                XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
                XCTAssertTrue(app.staticTexts[plot].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
                remote.press(.menu)
                XCTAssertTrue(details.waitForNonExistence(timeout: 8) && home.exists, app.debugDescription)
                waitForFocus(movie)
            }
        }
        func checkFavoriteCounts(_ count: String?) {
            let series = card(seriesID)
            let finished = card(finishedID)
            let heading = app.staticTexts["catalog.shelf.heading.supplement:favoriteShows"].firstMatch
            for _ in 0..<10 where !focused(series) && !focused(finished) { remote.press(.down) }
            XCTAssertTrue(heading.waitForExistence(timeout: 8) && series.exists && finished.exists, app.debugDescription)
            XCTAssertLessThan(heading.frame.midY, series.frame.midY, app.debugDescription)
            for _ in 0..<4 where !focused(series) { remote.press(.left) }
            for _ in 0..<4 where !focused(series) { remote.press(.right) }
            waitForFocus(series)
            XCTAssertEqual(series.value as? String ?? "", count ?? "", series.debugDescription)
            XCTAssertFalse((finished.value as? String ?? "").contains("Unwatched"), finished.debugDescription)
        }
        func switchViewer(_ username: String) {
            tab("Home")
            for _ in 0..<8 where !focused(account) {
                let watchTogether = home.buttons["Watch Together"].firstMatch
                if focused(watchTogether) { remote.press(.left) }
                else if focused(app.tabBars.buttons["Home"].firstMatch) { remote.press(.down) }
                else { remote.press(.up) }
            }
            waitForFocus(account)
            remote.press(.select)
            XCTAssertTrue(accountPicker.waitForExistence(timeout: 8))
            let button = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", username)).firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 8))
            for _ in 0..<7 where !focused(button) { remote.press(.up) }
            for _ in 0..<5 where !focused(button) { remote.press(.down) }
            waitForFocus(button)
            remote.press(.select)
            XCTAssertTrue(accountPicker.waitForNonExistence(timeout: 12) && home.exists, app.debugDescription)
        }
        func receipt<T: Decodable>(_ name: String, as type: T.Type) async throws -> T {
            var request = URLRequest(url: endpoint.appending(path: "fixture/" + name))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(type, from: data)
        }

        XCTAssertTrue(home.waitForExistence(timeout: 12), app.debugDescription)
        checkMovie(carouselDescription: true, bookmark: "30%")
        openRows()
        for flag in flags { expectValue(flag, false) }
        hide(flags[0])
        closeRows()
        checkMovie(carouselDescription: false, bookmark: "30%", inspectDetails: true)

        openRows()
        hide(flags[1])
        closeRows()
        checkMovie(carouselDescription: false, bookmark: nil)

        openRows()
        selectStyle("v1", in: .up)
        closeRows()
        checkMovie(carouselDescription: nil, bookmark: nil)
        checkFavoriteCounts("Unwatched: 2")

        openRows()
        hide(flags[2])
        closeRows()
        app.terminate()
        app.launch()
        XCTAssertTrue(home.waitForExistence(timeout: 12), app.debugDescription)
        checkMovie(carouselDescription: nil, bookmark: nil)
        checkFavoriteCounts(nil)

        switchViewer(peer)
        openRows()
        for flag in flags { expectValue(flag, false) }
        closeRows()
        checkMovie(carouselDescription: nil, bookmark: "40%")
        checkFavoriteCounts("Unwatched: 1")
        openRows()
        selectStyle("carousel", in: .down)
        closeRows()
        checkMovie(carouselDescription: true, bookmark: "40%")

        switchViewer(viewer)
        checkMovie(carouselDescription: false, bookmark: nil)
        openRows()
        for flag in flags { expectValue(flag, true) }
        closeRows()

        let bookmarks = try await receipt("home-presentation", as: Receipt.Bookmarks.self)
        XCTAssertEqual(bookmarks.viewer.bookmark, 180_000_000)
        XCTAssertEqual(bookmarks.peer.bookmark, 240_000_000)
        XCTAssertFalse(bookmarks.viewer.played || bookmarks.peer.played)
        XCTAssertTrue(bookmarks.writes.isEmpty && bookmarks.playback.isEmpty)
        let counts = try await receipt("home-unwatched", as: Receipt.Unwatched.self)
        XCTAssertEqual(counts.viewer.target, 2)
        XCTAssertEqual(counts.peer.target, 1)
        XCTAssertEqual(counts.viewer.finished, 0)
        XCTAssertEqual(counts.peer.finished, 0)
        XCTAssertEqual(counts.favoriteReads, ["peer", "viewer"])
        XCTAssertEqual(counts.signedIn, ["peer", "viewer"])
    }
}
#endif
