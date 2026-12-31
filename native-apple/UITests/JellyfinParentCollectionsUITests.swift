#if os(iOS)
import XCTest

final class JellyfinParentCollectionsUITests: XCTestCase {
    @MainActor
    func testStockJellyfinDetailsShowsExactParentCollectionsAndHonorsVisibility() async throws {
        let env = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_JELLYFIN_PARENT_COLLECTIONS_"
        guard let address = env[prefix + "URL"], let origin = URL(string: address), origin.host == "127.0.0.1",
              let username = env[prefix + "USER"], let password = env[prefix + "PASSWORD"],
              let key = env[prefix + "KEY"], let stockData = env[prefix + "STOCK"]?.data(using: .utf8) else {
            throw XCTSkip("Run the stock Jellyfin parent Collections fixture.")
        }
        struct Stock: Decodable {
            let movie, other, series, denied, moviesLibrary, seriesLibrary: String
            let collections: [String: String]
        }
        struct Trace: Decodable {
            let reads: [String]
            let transport: [String]
            let writes: [String]
        }
        let stock = try JSONDecoder().decode(Stock.self, from: stockData)
        let movieCollection = try XCTUnwrap(stock.collections["Harbor Movie Collection"])
        let sharedCollection = try XCTUnwrap(stock.collections["Harbor Mixed Collection"])
        let unrelated = try XCTUnwrap(stock.collections["Unrelated Harbor Collection"])
        let deniedBox = try XCTUnwrap(stock.collections["Restricted Harbor Collection"])
        let app = XCUIApplication()
        continueAfterFailure = false
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        defer { app.terminate() }

        func node(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        func card(_ id: String) -> XCUIElement { app.buttons["catalog.item.\(id)"].firstMatch }
        func group(_ id: String) -> XCUIElement { node("detail.parent-collection.\(id)") }
        func member(_ id: String, inside collection: String) -> XCUIElement {
            group(collection).buttons["catalog.item.\(id)"].firstMatch
        }

        func tap(_ element: XCUIElement) {
            for _ in 0..<8 {
                if element.isHittable { break }
                app.swipeUp()
            }
            XCTAssertTrue(element.waitForExistence(timeout: 8), app.debugDescription)
            element.tap()
        }

        func tab(_ name: String) {
            let target = app.tabBars.buttons[name].firstMatch
            let collapsed = app.tabBars.buttons.matching(NSPredicate(format: "value CONTAINS %@", "Collapsed")).firstMatch
            for _ in 0..<5 {
                if target.isHittable { break }
                if collapsed.exists, collapsed.isHittable { collapsed.tap() }
                else { app.swipeDown() }
            }
            XCTAssertTrue(target.isHittable, app.debugDescription)
            target.tap()
        }

        func back() { tap(app.navigationBars.buttons["BackButton"].firstMatch) }

        func openLibrary(_ id: String, name: String) {
            tab("Libraries")
            if !app.navigationBars[name].exists {
                if !app.navigationBars["Libraries"].exists { back() }
                tap(node("catalog.library.\(id)"))
            }
            XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 8), app.debugDescription)
        }

        func currentTitle(_ name: String) -> XCUIElement {
            app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "detail.style.", name)).firstMatch
        }

        func readTrace() async throws -> Trace {
            var request = URLRequest(url: origin.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (bytes, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Trace.self, from: bytes)
        }

        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], username),
                               (app.secureTextFields["login.password"], password)] {
            tap(field)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"])
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)
        let prompt = app.sheets["Save Password?"].firstMatch
        let notNow = prompt.buttons["Not Now"].firstMatch
        if notNow.waitForExistence(timeout: 3) {
            notNow.tap()
            if !prompt.waitForNonExistence(timeout: 2), notNow.isHittable {
                notNow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            XCTAssertTrue(prompt.waitForNonExistence(timeout: 5), app.debugDescription)
        }

        openLibrary(stock.moviesLibrary, name: "Harbor Films")
        tap(card(stock.movie))
        XCTAssertTrue(currentTitle("Harbor Lantern").waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["detail.play"].exists)
        XCTAssertTrue(group(movieCollection).waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(group(sharedCollection).waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(group(unrelated).exists || group(deniedBox).exists || member(stock.denied, inside: sharedCollection).exists)
        let collectionCard = member(movieCollection, inside: movieCollection)
        let first = member(stock.movie, inside: movieCollection)
        let second = member(stock.other, inside: movieCollection)
        XCTAssertTrue(collectionCard.exists && first.exists && second.exists, app.debugDescription)
        XCTAssertLessThan(collectionCard.frame.minX, first.frame.minX)
        XCTAssertLessThan(first.frame.minX, second.frame.minX)
        tap(collectionCard)
        XCTAssertTrue(currentTitle("Harbor Movie Collection").waitForExistence(timeout: 8), app.debugDescription)
        back()
        XCTAssertTrue(currentTitle("Harbor Lantern").waitForExistence(timeout: 8))
        XCTAssertTrue(group(movieCollection).exists)
        back()

        openLibrary(stock.seriesLibrary, name: "Harbor Shows")
        tap(card(stock.series))
        XCTAssertTrue(currentTitle("Harbor Series").waitForExistence(timeout: 8))
        XCTAssertTrue(group(sharedCollection).waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(group(movieCollection).exists || group(unrelated).exists || group(deniedBox).exists)
        let series = member(stock.series, inside: sharedCollection)
        let movie = member(stock.movie, inside: sharedCollection)
        XCTAssertTrue(series.exists && movie.exists, app.debugDescription)
        XCTAssertLessThan(series.frame.minX, movie.frame.minX)
        XCTAssertFalse(member(stock.denied, inside: sharedCollection).exists)
        tap(movie)
        XCTAssertTrue(currentTitle("Harbor Lantern").waitForExistence(timeout: 8), app.debugDescription)
        back()
        XCTAssertTrue(currentTitle("Harbor Series").waitForExistence(timeout: 8))
        XCTAssertTrue(group(sharedCollection).exists)
        back()

        tab("Settings")
        let search = app.searchFields.firstMatch
        tap(search)
        search.typeText("details sections")
        tap(app.buttons["settings.search.result.detail-sections"])
        let setting = app.switches["settings.details-sections.collections"].firstMatch
        XCTAssertTrue(setting.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(setting.value as? String, "1")
        let control = setting.switches.firstMatch
        (control.exists ? control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                        : setting.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5))).tap()
        XCTAssertEqual(setting.value as? String, "0")
        back()
        let beforeHidden = try await readTrace()
        XCTAssertFalse(beforeHidden.reads.isEmpty)
        openLibrary(stock.moviesLibrary, name: "Harbor Films")
        tap(card(stock.movie))
        XCTAssertTrue(currentTitle("Harbor Lantern").waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["detail.play"].exists)
        XCTAssertTrue(group(movieCollection).waitForNonExistence(timeout: 5))
        XCTAssertFalse(group(sharedCollection).exists)
        let afterHidden = try await readTrace()
        XCTAssertEqual(afterHidden.reads, beforeHidden.reads)
        XCTAssertTrue(afterHidden.transport.isEmpty && afterHidden.writes.isEmpty)
    }
}
#endif
