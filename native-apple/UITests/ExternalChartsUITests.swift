import XCTest

#if os(iOS)
final class ExternalChartsUITests: XCTestCase {
    @MainActor
    func testSignedChartsPageOpenLibraryAndPinToHomeWithoutSeerr() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_EXTERNAL_CHARTS_URL"],
              URL(string: address)?.host == "127.0.0.1" else {
            throw XCTSkip("Run with the external charts loopback fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()

        func reveal(_ element: XCUIElement, byScrollingDown: Bool = true) {
            for _ in 0..<12 where !element.isHittable {
                if byScrollingDown { app.swipeUp() } else { app.swipeDown() }
            }
            XCTAssertTrue(element.isHittable, app.debugDescription)
        }

        func back(from title: String) {
            app.navigationBars[title].buttons["BackButton"].tap()
        }

        for (field, value) in [(app.textFields["login.address"], address),
                               (app.textFields["login.username"], "viewer")] {
            reveal(field)
            field.tap()
            field.typeText(value)
        }
        let signIn = app.buttons["login.signIn"]
        reveal(signIn)
        signIn.tap()
        let libraries = app.buttons.matching(identifier: "rectangle.stack").firstMatch
        XCTAssertTrue(libraries.waitForExistence(timeout: 12), app.debugDescription)
        libraries.tap()

        let charts = app.buttons["catalog.external-charts"]
        XCTAssertTrue(charts.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(app.buttons["catalog.seerr"].exists)
        charts.tap()
        XCTAssertTrue(app.navigationBars["External Charts"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["external-chart.row.tmdb_netflix"].exists)
        let popular = app.buttons["external-chart.row.tmdb_popular_movies"]
        reveal(popular)
        popular.tap()

        let first = app.buttons["external-chart.title.movie:tmdb:501"]
        XCTAssertTrue(first.waitForExistence(timeout: 10), app.debugDescription)
        let renamed = NSPredicate(format: "label CONTAINS %@", "The Renamed Library Copy")
        expectation(for: renamed, evaluatedWith: first)
        waitForExpectations(timeout: 12)
        let pin = app.switches["external-chart.pin"]
        XCTAssertTrue(pin.waitForExistence(timeout: 5), app.debugDescription)
        let pinControl = pin.switches.firstMatch.exists ? pin.switches.firstMatch : pin
        pinControl.tap()
        first.tap()
        XCTAssertTrue(app.navigationBars["Details"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["The Renamed Library Copy"].exists, app.debugDescription)
        back(from: "Details")

        let outside = app.buttons["external-chart.title.movie:tmdb:502"]
        reveal(outside)
        outside.tap()
        XCTAssertTrue(app.navigationBars["Chart Movie 2"].waitForExistence(timeout: 8), app.debugDescription)
        back(from: "Chart Movie 2")

        let nextPage = app.buttons["external-chart.load-more"]
        reveal(nextPage)
        nextPage.tap()
        let final = app.buttons["external-chart.title.movie:tmdb:526"]
        reveal(final)
        XCTAssertFalse(nextPage.exists)
        back(from: "Popular Movies")
        reveal(app.buttons["external-chart.row.mdblist_most_watched_week_movies"])
        back(from: "External Charts")

        let home = app.buttons.matching(identifier: "house").firstMatch
        reveal(home, byScrollingDown: false)
        home.tap()
        XCTAssertTrue(app.buttons["home.external-chart.tmdb_popular_movies"].waitForExistence(timeout: 12),
                      app.debugDescription)
        let homeCopy = app.buttons["external-chart.title.movie:tmdb:501"]
        reveal(homeCopy)
        expectation(for: renamed, evaluatedWith: homeCopy)
        waitForExpectations(timeout: 12)
        homeCopy.tap()
        XCTAssertTrue(app.navigationBars["Details"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["The Renamed Library Copy"].exists, app.debugDescription)
    }
}
#endif
