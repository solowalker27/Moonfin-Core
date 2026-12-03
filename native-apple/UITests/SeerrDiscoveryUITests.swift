import XCTest

#if os(iOS)
final class SeerrDiscoveryUITests: XCTestCase {
    @MainActor
    func testDiscoveryFiltersAndWatchlistAcrossAuthenticatedProxy() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_SEERR_DISCOVERY_FIXTURE_URL"],
              URL(string: address)?.host == "127.0.0.1" else { throw XCTSkip("Run with the loopback Seerr discovery fixture.") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()

        func tap(_ element: XCUIElement) {
            for _ in 0..<5 where !element.isHittable { app.swipeUp() }
            XCTAssertTrue(element.isHittable, app.debugDescription)
            element.tap()
        }

        for (field, value) in [(app.textFields["login.address"], address),
                               (app.textFields["login.username"], "viewer")] {
            tap(field)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"])
        let libraries = app.tabBars.buttons["Libraries"]
        XCTAssertTrue(libraries.waitForExistence(timeout: 12), app.debugDescription)
        libraries.tap()

        func element(_ identifier: String) -> XCUIElement {
            app.descendants(matching: .any)[identifier].firstMatch
        }

        let discover = app.buttons["catalog.seerr"]
        XCTAssertTrue(discover.waitForExistence(timeout: 12), app.debugDescription)
        discover.tap()
        let watchlist = element("seerr.watchlist")
        let movie = element("seerr.discovery.item.movie:42")
        let movieSaved = element("seerr.watchlist.item.movie:42")
        let seriesSaved = element("seerr.watchlist.item.tv:42")
        let membership = element("seerr.title.watchlist")

        XCTAssertTrue(watchlist.waitForExistence(timeout: 8), app.debugDescription)
        watchlist.tap()
        XCTAssertTrue(seriesSaved.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(movieSaved.exists)
        element("seerr.watchlist.more").tap()
        XCTAssertTrue(element("seerr.watchlist.item.movie:52").waitForExistence(timeout: 8), app.debugDescription)
        app.navigationBars["Watchlist"].buttons.firstMatch.tap()

        XCTAssertTrue(movie.waitForExistence(timeout: 8), app.debugDescription)
        movie.tap()
        XCTAssertTrue(membership.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(membership.label, "Add to Watchlist")
        membership.tap()
        expectation(for: NSPredicate(format: "label == %@", "Remove from Watchlist"), evaluatedWith: membership)
        waitForExpectations(timeout: 8)
        app.navigationBars["Harbor Movie"].buttons.firstMatch.tap()

        XCTAssertTrue(watchlist.waitForExistence(timeout: 8), app.debugDescription)
        watchlist.tap()
        XCTAssertTrue(movieSaved.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(seriesSaved.exists)
        movieSaved.tap()
        XCTAssertTrue(membership.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(membership.label, "Remove from Watchlist")
        membership.tap()
        let titleNav = app.navigationBars["Harbor Movie"]
        if titleNav.exists { titleNav.buttons.firstMatch.tap() }
        XCTAssertTrue(seriesSaved.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(movieSaved.waitForNonExistence(timeout: 8), app.debugDescription)
        app.navigationBars["Watchlist"].buttons.firstMatch.tap()

        let feed = element("seerr.discovery.feed")
        XCTAssertTrue(feed.waitForExistence(timeout: 8), app.debugDescription)
        feed.tap()
        let movies = app.buttons["Movies"].firstMatch
        XCTAssertTrue(movies.waitForExistence(timeout: 8), app.debugDescription)
        movies.tap()
        let filters = element("seerr.discovery.filters")
        XCTAssertTrue(filters.waitForExistence(timeout: 8), app.debugDescription)
        filters.tap()
        let genres = app.buttons["Genres"].firstMatch
        XCTAssertTrue(genres.waitForExistence(timeout: 8), app.debugDescription)
        genres.tap()
        let drama = element("seerr.genre.18")
        XCTAssertTrue(drama.waitForExistence(timeout: 8), app.debugDescription)
        drama.switches.firstMatch.tap()
        element("seerr.discovery.filters.apply").tap()
        XCTAssertTrue(app.staticTexts["Filtered Film"].waitForExistence(timeout: 8), app.debugDescription)
    }
}
#endif
