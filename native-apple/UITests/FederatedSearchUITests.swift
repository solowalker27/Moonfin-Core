import XCTest

#if os(iOS)
final class FederatedSearchUITests: XCTestCase {
    @MainActor
    func testSearchesTwoOpenServersAndUsesTheForeignProfilesPINBeforeShowingItsTitle() throws {
        let app = try launchWithTwoOpenServers()
        tap(app.tabBars.buttons["Search"])
        tap(app.buttons["catalog.search.scope"])
        tap(app.buttons["All Open Servers"])

        let field = app.searchFields.firstMatch
        tap(field)
        field.typeText("Alien")
        openAlphaTitle(in: app)
    }

    @MainActor
    func testMergedMovieLibraryUsesBothServersAndKeepsTheLibrariesTabWhenOpeningATitle() throws {
        let app = try launchWithTwoOpenServers()
        tap(app.tabBars.buttons["Libraries"])
        let merged = app.descendants(matching: .any)["catalog.merged-library.movies"].firstMatch
        if !merged.waitForExistence(timeout: 3) {
            tap(app.buttons["catalog.libraries.scope"])
            tap(app.descendants(matching: .any)["Merge Movie and TV Libraries"].firstMatch)
        }
        tap(merged)
        openAlphaTitle(in: app)
        XCTAssertTrue(app.tabBars.buttons["Libraries"].isSelected)
    }

    @MainActor
    func testPeopleArrivingLateKeepsTheSelectedMovieCategoryAndChannelNamesAreSearchable() async throws {
        let url = try fixtureURL()
        let app = launchChooser()
        signIn(on: url.appendingPathComponent("alpha"), with: app)
        tap(app.tabBars.buttons["Search"])

        let field = app.searchFields.firstMatch
        tap(field)
        field.typeText("Alice")
        XCTAssertTrue(app.buttons["Alice Film"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Alice Actor"].exists)

        let categories = app.descendants(matching: .any)["catalog.search.category"].firstMatch
        tap(categories)
        tap(app.buttons["Movies"])
        XCTAssertFalse(app.buttons["Alice Show"].exists)

        _ = try await URLSession.shared.data(from: url.appendingPathComponent("release-people"))
        tap(categories)
        XCTAssertTrue(app.buttons["People"].waitForExistence(timeout: 10))
        XCTAssertEqual(categories.value as? String, "Movies")
        tap(app.buttons["All Results"])
        XCTAssertTrue(app.buttons["Alice Actor"].waitForExistence(timeout: 10))

        tap(field)
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Alice".count) + "tele CULT")
        XCTAssertTrue(app.buttons["Télé Culture"].waitForExistence(timeout: 10))
    }

    @MainActor
    private func launchWithTwoOpenServers() throws -> XCUIApplication {
        let url = try fixtureURL()
        let app = launchChooser()
        signIn(on: url.appendingPathComponent("alpha"), with: app)
        tap(app.tabBars.buttons["Settings"])
        tap(app.buttons["Switch or Add Account"])
        signIn(on: url.appendingPathComponent("beta"), with: app)
        return app
    }

    private func fixtureURL() throws -> URL {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_FEDERATED_FIXTURE_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run this opt-in test with the local multi-server search fixture.")
        }
        return url
    }

    @MainActor
    private func launchChooser() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()

        return app
    }

    @MainActor
    private func openAlphaTitle(in app: XCUIApplication) {
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label == %@", "Beta Alien")).firstMatch
            .waitForExistence(timeout: 12))
        let alpha = app.buttons.matching(NSPredicate(format: "label == %@", "Alpha Alien")).firstMatch
        tap(alpha)
        tap(app.buttons["Open on Alpha Fixture"])

        let pin = app.secureTextFields["profilePIN.verify"]
        tap(pin)
        XCTAssertFalse(app.staticTexts["Alpha Feature Details"].exists)
        pin.typeText("4821")
        tap(app.buttons["Unlock"])

        XCTAssertTrue(app.staticTexts["Alpha Feature Details"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.buttons["detail.play"].exists)
        XCTAssertFalse(app.staticTexts["Beta Feature Details"].exists)
    }

    @MainActor
    private func signIn(on address: URL, with app: XCUIApplication) {
        let addressField = app.textFields["login.address"]
        let username = app.textFields["login.username"]
        let password = app.secureTextFields["login.password"]
        scrollTo(addressField, in: app)
        tap(addressField)
        addressField.typeText(address.absoluteString)
        scrollTo(username, in: app)
        tap(username)
        username.typeText("fixture-viewer")
        scrollTo(password, in: app)
        tap(password)
        password.typeText("fixture-password")
        let signIn = app.buttons["login.signIn"]
        scrollTo(signIn, in: app)
        tap(signIn)
        XCTAssertTrue(addressField.waitForNonExistence(timeout: 12))
        let postponePasswordSave = app.sheets["Save Password?"].buttons["Not Now"]
        if postponePasswordSave.waitForExistence(timeout: 3) { postponePasswordSave.tap() }
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 12))
    }

    @MainActor
    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<5 where !element.isHittable { app.swipeUp() }
    }

    @MainActor
    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), "Expected \(element)")
        element.tap()
    }
}
#endif
