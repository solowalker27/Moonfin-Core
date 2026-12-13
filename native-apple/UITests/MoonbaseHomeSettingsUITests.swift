import XCTest

#if os(iOS)
final class MoonbaseHomeSettingsUITests: XCTestCase {
    @MainActor
    func testSignedSyncSkipsStaleRevisionThenImportsAndAppendsExactlyOnce() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_HOME_SETTINGS_SYNC_URL"],
              let base = URL(string: address), base.host == "127.0.0.1" else {
            throw XCTSkip("Run with the signed Moonbase Home settings fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()

        func tap(_ element: XCUIElement, scrolling: Bool = false) {
            if scrolling {
                for _ in 0..<15 where !element.isHittable { app.swipeUp() }
            }
            XCTAssertTrue(element.waitForExistence(timeout: 10), app.debugDescription)
            element.tap()
        }

        func writeCount() async throws -> Int {
            let (data, _) = try await URLSession.shared.data(from: base.appendingPathComponent("fixture/state"))
            return try JSONDecoder().decode([String: Int].self, from: data)["writes"] ?? 0
        }

        for (field, value) in [(app.textFields["login.address"], address),
                               (app.textFields["login.username"], "viewer")] {
            tap(field, scrolling: true)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"], scrolling: true)
        tap(app.buttons["home.options"])
        tap(app.buttons["Edit Home"])
        tap(app.buttons["home.external-rows.manage"], scrolling: true)
        tap(app.buttons["home.external-rows.add"])
        let name = app.textFields["home.external-rows.title"]
        tap(name)
        name.typeText("Phone Picks")
        let reference = app.textFields["home.external-rows.reference"]
        tap(reference)
        reference.typeText("55")
        tap(app.buttons["home.external-rows.save"])
        let sync = app.buttons["home.external-rows.sync"]
        tap(sync)
        let conflict = app.alerts["Couldn’t Sync External Rows"]
        XCTAssertTrue(conflict.waitForExistence(timeout: 10), app.debugDescription)
        let initialWrites = try await writeCount()
        XCTAssertEqual(initialWrites, 0)
        tap(conflict.buttons["OK"])

        tap(sync)
        let serverRow = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Server Picks")).firstMatch
        XCTAssertTrue(serverRow.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Imported 1 row. Published 1 new row."].waitForExistence(timeout: 8), app.debugDescription)
        let successfulWrites = try await writeCount()
        XCTAssertEqual(successfulWrites, 1)
        tap(sync)
        XCTAssertTrue(app.staticTexts["External rows are up to date."].waitForExistence(timeout: 10), app.debugDescription)
        let idempotentWrites = try await writeCount()
        XCTAssertEqual(idempotentWrites, 1)
    }

    @MainActor
    func testSeasonalPreferencesOptInAndRetryWithoutOverwritingOtherFields() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_SEASONAL_HOME_SYNC_URL"],
              let base = URL(string: address), base.host == "127.0.0.1" else {
            throw XCTSkip("Run with the signed seasonal Home sync fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()

        func tap(_ element: XCUIElement, scrolling: Bool = false) {
            if scrolling {
                for _ in 0..<14 where !element.isHittable { app.swipeUp(velocity: .fast) }
            }
            XCTAssertTrue(element.waitForExistence(timeout: 10), app.debugDescription)
            element.tap()
        }

        func setSwitch(_ element: XCUIElement, to enabled: Bool) async {
            for _ in 0..<14 where !element.isHittable { app.swipeUp(velocity: .fast) }
            XCTAssertTrue(element.waitForExistence(timeout: 8), app.debugDescription)
            let value = enabled ? "1" : "0"
            if element.value as? String != value {
                let control = element.switches.firstMatch
                if control.exists {
                    control.tap()
                } else {
                    element.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
                }
            }
            let updated = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: element)
            await fulfillment(of: [updated], timeout: 8)
        }

        func revealEditorRow(_ element: XCUIElement) {
            let viewport = app.frame.insetBy(dx: 20, dy: 145)
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.60, dy: 0.78))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.60, dy: 0.41))
            for _ in 0..<14 {
                if element.exists {
                    let frame = element.frame
                    if viewport.contains(CGPoint(x: frame.midX, y: frame.midY)) { return }
                }
                start.press(forDuration: 0.09, thenDragTo: end)
            }
        }

        for (field, value) in [(app.textFields["login.address"], address),
                               (app.textFields["login.username"], "viewer")] {
            tap(field, scrolling: true)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"], scrolling: true)
        let network = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons["Allow"].firstMatch
        if network.exists { network.tap() }
        tap(app.buttons["home.options"])
        tap(app.buttons["Edit Home"])
        let settings = app.buttons["home.seasonal.settings"].firstMatch
        revealEditorRow(settings)
        XCTAssertTrue(settings.waitForExistence(timeout: 8), app.debugDescription)
        settings.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5)).tap()
        XCTAssertTrue(app.navigationBars["Seasonal Row"].waitForExistence(timeout: 8), app.debugDescription)

        let sync = app.switches["home.seasonal.sync"]
        let allYear = app.switches["home.seasonal.all-year"]
        let country = app.buttons["home.seasonal.country"]
        XCTAssertTrue(allYear.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(allYear.value as? String, "0")
        XCTAssertEqual(sync.value as? String, "0")
        await setSwitch(sync, to: true)
        let imported = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: allYear)
        await fulfillment(of: [imported], timeout: 10)
        XCTAssertTrue(country.label.contains("Canada") || country.value as? String == "Canada", country.debugDescription)

        let (_, armed) = try await URLSession.shared.data(from: base.appending(path: "fixture/arm-stale"))
        XCTAssertEqual((armed as? HTTPURLResponse)?.statusCode, 200)
        await setSwitch(allYear, to: false)
        let stale = try await seasonalState(base) { $0.stale }
        XCTAssertTrue(stale.writes.isEmpty)
        tap(app.buttons["home.seasonal.sync-now"])
        let saved = try await seasonalState(base) { $0.writes.count == 1 }
        XCTAssertEqual(saved.writes, [["seasonalRowAllYear"]])

        tap(app.navigationBars["Seasonal Row"].buttons.firstMatch)
        let row = app.switches["home.row.builtin:seasonal"]
        revealEditorRow(row)
        XCTAssertTrue(row.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(row.value as? String, "0") // The server's explicit layout wins over the top-level flag.
        await setSwitch(row, to: true)
        tap(app.buttons["Done"])
        let finished = try await seasonalState(base) { $0.queries.contains(["country": ["CA"]]) && $0.writes.count == 2 }
        XCTAssertEqual(finished.writes, [["seasonalRowAllYear"], ["homeSections", "seasonalRowEnabled"]])
        XCTAssertTrue(app.buttons["catalog.item.seasonal-owned"].waitForExistence(timeout: 10), app.debugDescription)
    }

    @MainActor
    func testPublishedRemovalPreservesConcurrentRowsAndRetriesWithoutASecondWrite() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_HOME_ROW_REMOVAL_URL"],
              let base = URL(string: address), base.host == "127.0.0.1" else {
            throw XCTSkip("Run with the signed Moonbase row removal fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()

        func tap(_ element: XCUIElement, scrolling: Bool = false) {
            if scrolling {
                let viewport = app.frame.insetBy(dx: 18, dy: 140)
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.60, dy: 0.78))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.60, dy: 0.41))
                for _ in 0..<12 {
                    if element.exists, viewport.contains(CGPoint(x: element.frame.midX, y: element.frame.midY)) { break }
                    start.press(forDuration: 0.08, thenDragTo: end)
                }
            }
            XCTAssertTrue(element.waitForExistence(timeout: 10), app.debugDescription)
            element.tap()
        }

        func tapLoginControl(_ element: XCUIElement) {
            let screen = app.frame
            let origin = app.coordinate(withNormalizedOffset: .zero)
            for _ in 0..<24 {
                let keyboard = app.keyboards.firstMatch
                let bottom = keyboard.exists ? keyboard.frame.minY - 12 : screen.maxY - 50
                let top = screen.minY + 180
                let frame = element.exists ? element.frame : .null
                if !frame.isNull, frame.midY >= top, frame.midY <= bottom, element.isHittable {
                    element.tap()
                    return
                }
                let upper = origin.withOffset(CGVector(dx: screen.width * 0.62, dy: top + 16 - screen.minY))
                let lower = origin.withOffset(CGVector(dx: screen.width * 0.62, dy: bottom - 16 - screen.minY))
                if !frame.isNull, frame.midY < top {
                    upper.press(forDuration: 0.05, thenDragTo: lower)
                } else {
                    lower.press(forDuration: 0.05, thenDragTo: upper)
                }
            }
            XCTFail("Could not reach \(element) in the login form.\n\(app.debugDescription)")
        }

        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], "viewer")] {
            tapLoginControl(field)
            field.typeText(value)
        }
        tapLoginControl(app.buttons["login.signIn"])
        tap(app.buttons["home.options"])
        tap(app.buttons["Edit Home"])
        tap(app.buttons["home.external-rows.manage"], scrolling: true)
        let sync = app.buttons["home.external-rows.sync"]
        tap(sync)
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Server Picks")).firstMatch
        XCTAssertTrue(app.staticTexts["Imported 1 row."].waitForExistence(timeout: 10), app.debugDescription)
        tap(row)
        tap(app.buttons["home.external-rows.remove"], scrolling: true)
        let confirmation = app.alerts["Remove External Row"].firstMatch
        tap(confirmation.buttons["Queue Moonbase Removal"])
        let pending = app.buttons["home.external-rows.cancel-moonbase-removals"]
        XCTAssertTrue(pending.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(row.exists)

        let (_, response) = try await URLSession.shared.data(from: base.appending(path: "fixture/arm-removal-race"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let failure = app.alerts["Couldn’t Sync External Rows"].firstMatch
        tap(sync)
        XCTAssertTrue(failure.waitForExistence(timeout: 10), app.debugDescription)
        let conflict = try await removalState(base)
        XCTAssertTrue(conflict.raced)
        XCTAssertEqual(conflict.writes, 0)
        XCTAssertTrue(conflict.rows.contains("custom_row_170"))
        tap(failure.buttons["OK"])
        XCTAssertTrue(pending.exists)

        tap(sync)
        XCTAssertTrue(failure.waitForExistence(timeout: 10), app.debugDescription)
        let interrupted = try await removalState(base)
        XCTAssertTrue(interrupted.lostReceipt)
        XCTAssertEqual(interrupted.writes, 1)
        XCTAssertEqual(interrupted.rows, ["future_builtin", "future-duplicate-name"])
        tap(failure.buttons["OK"])
        XCTAssertTrue(pending.exists)

        tap(sync)
        XCTAssertTrue(app.staticTexts["Imported 1 row. Removed 1 row from Moonbase."].waitForExistence(timeout: 10),
                      app.debugDescription)
        XCTAssertTrue(pending.waitForNonExistence(timeout: 8), app.debugDescription)
        let confirmed = try await removalState(base)
        XCTAssertEqual(confirmed.writes, 1)
        XCTAssertEqual(confirmed.rows, interrupted.rows)

        let inherited = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Inherited Picks")).firstMatch
        tap(inherited)
        tap(app.buttons["home.external-rows.remove"], scrolling: true)
        XCTAssertTrue(confirmation.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(confirmation.buttons["Queue Moonbase Removal"].exists)
    }

    private struct RemovalState: Decodable {
        let writes: Int
        let raced: Bool
        let lostReceipt: Bool
        let rows: [String]
    }

    private func removalState(_ base: URL) async throws -> RemovalState {
        let (data, response) = try await URLSession.shared.data(from: base.appending(path: "fixture/state"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        return try JSONDecoder().decode(RemovalState.self, from: data)
    }

    private struct SeasonalState: Decodable {
        let stale: Bool
        let writes: [[String]]
        let queries: [[String: [String]]]
    }

    private func seasonalState(_ base: URL, until predicate: (SeasonalState) -> Bool) async throws -> SeasonalState {
        for _ in 0..<40 {
            let (data, response) = try await URLSession.shared.data(from: base.appending(path: "fixture/state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let value = try JSONDecoder().decode(SeasonalState.self, from: data)
            if predicate(value) { return value }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw NSError(domain: "Seasonal Home settings fixture", code: 1)
    }
}
#endif
