import XCTest

#if os(iOS)
final class SiloLibraryNavigationUITests: XCTestCase {
    @MainActor
    func testPINScopedProfileCanReorderHideAndRestoreItsSiloLibraries() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_SILO_LIBRARY_NAVIGATION_FIXTURE"] == "1",
              let address = environment["MOONFIN_SILO_FIXTURE_URL"],
              URL(string: address)?.host == "127.0.0.1" else {
            throw XCTSkip("Run with the local Silo navigation-settings fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()

        let silo = app.descendants(matching: .any)["login.silo"].firstMatch
        for _ in 0..<22 {
            if silo.exists && silo.isHittable { break }
            app.swipeUp()
        }
        tap(silo)
        for (value, field) in [(address, app.textFields["silo.address"]), ("viewer", app.textFields["silo.username"]),
                               ("fixture-password", app.secureTextFields["silo.password"])] {
            tap(field)
            field.typeText(value)
        }
        tap(app.buttons["silo.signIn"])
        let postponePasswordSave = app.sheets["Save Password?"].buttons["Not Now"]
        if postponePasswordSave.waitForExistence(timeout: 3) { postponePasswordSave.tap() }
        tap(app.buttons["silo.profile.fixture-family"])
        let pin = app.secureTextFields["silo.pin"]
        tap(pin)
        pin.typeText("1234")
        tap(app.buttons["silo.unlock"])

        let movies = app.buttons["silo.library.1"]
        let shows = app.buttons["silo.library.2"]
        let archive = app.buttons["silo.library.3"]
        XCTAssertTrue(movies.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(shows.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertLessThan(movies.frame.minY, shows.frame.minY)
        XCTAssertFalse(archive.exists)

        let settings = app.buttons["silo.library.navigation-settings"]
        tap(settings)
        tap(app.buttons["library.navigation.order.2"])
        tap(app.buttons["Move Up"])
        let showsToggle = app.switches["library.navigation.2"].firstMatch
        let moviesToggle = app.switches["library.navigation.1"].firstMatch
        let reordered = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            showsToggle.isEnabled && showsToggle.frame.minY < moviesToggle.frame.minY
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [reordered], timeout: 12), .completed, app.debugDescription)
        tap(app.navigationBars["Library Navigation"].buttons.firstMatch)
        XCTAssertTrue(shows.waitForExistence(timeout: 10))
        XCTAssertLessThan(shows.frame.minY, movies.frame.minY)

        tap(settings)
        toggle(moviesToggle, to: "0", in: app)
        toggle(app.switches["library.navigation.3"].firstMatch, to: "1", in: app)
        tap(app.navigationBars["Library Navigation"].buttons.firstMatch)
        XCTAssertTrue(archive.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(movies.exists)
        XCTAssertLessThan(shows.frame.minY, archive.frame.minY)
    }

    @MainActor
    private func toggle(_ control: XCUIElement, to value: String, in app: XCUIApplication) {
        XCTAssertTrue(control.waitForExistence(timeout: 10), app.debugDescription)
        control.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let updated = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@ AND enabled == YES", value),
                                               object: control)
        XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 12), .completed, app.debugDescription)
    }

    @MainActor
    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), element.debugDescription)
        element.tap()
    }
}
#endif
