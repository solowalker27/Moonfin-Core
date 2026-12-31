#if os(iOS)
import XCTest

final class JellyfinParentCollectionsUITests: XCTestCase {
    @MainActor
    func testStockJellyfinBoxSetShowsOnlyConfirmedSeerrMissingMoviesAndRequestsTheExactPart() async throws {
        let env = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_JELLYFIN_BOXSET_MISSING_"
        guard let address = env[prefix + "URL"], let origin = URL(string: address), origin.host == "127.0.0.1",
              let username = env[prefix + "USER"], let password = env[prefix + "PASSWORD"],
              let key = env[prefix + "KEY"], let stockData = env[prefix + "STOCK"]?.data(using: .utf8) else {
            throw XCTSkip("Run the stock Jellyfin BoxSet fixture and the authorized Seerr contract.")
        }
        struct Stock: Decodable {
            let boxes, ordinary, first, late, deniedMovie: String
            let collections: [String: String]
        }
        struct Trace: Decodable {
            let membership: [String]
            let companionReads: [String]
            let requests: [[String: String]]
            let wrongViewer: Int
            let transport, writes: [String]
            let held: Bool
        }
        let stock = try JSONDecoder().decode(Stock.self, from: stockData)
        let collection = try XCTUnwrap(stock.collections["Harbor Franchise BoxSet"])
        let unrelated = try XCTUnwrap(stock.collections["Mixed Harbor BoxSet"])
        let inaccessible = try XCTUnwrap(stock.collections["Restricted Franchise BoxSet"])
        let app = XCUIApplication()
        continueAfterFailure = false
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        defer { app.terminate() }

        func tap(_ target: XCUIElement) {
            for _ in 0..<7 where !target.isHittable { app.swipeUp() }
            for _ in 0..<7 where !target.isHittable { app.swipeDown() }
            XCTAssertTrue(target.isHittable, app.debugDescription)
            target.tap()
        }
        func tab(_ title: String) {
            let target = app.tabBars.buttons[title].firstMatch
            let collapsed = app.tabBars.buttons.matching(NSPredicate(format: "value CONTAINS %@", "Collapsed")).firstMatch
            for _ in 0..<5 where !target.isHittable {
                if collapsed.exists, collapsed.isHittable { collapsed.tap() }
                else { app.swipeDown() }
            }
            XCTAssertTrue(target.isHittable, app.debugDescription)
            target.tap()
        }
        func back() { tap(app.navigationBars.buttons["BackButton"].firstMatch) }
        func card(_ id: String) -> XCUIElement { app.buttons["catalog.item.\(id)"].firstMatch }
        func currentTitle(_ name: String) -> XCUIElement {
            app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "detail.style.", name)).firstMatch
        }
        func readTrace(_ action: String = "state", waitFor condition: (Trace) -> Bool = { _ in true }) async throws -> Trace {
            var request = URLRequest(url: origin.appending(path: "fixture/\(action)"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            if action == "release" { request.httpMethod = "POST" }
            for _ in 0..<40 {
                let (bytes, response) = try await URLSession.shared.data(for: request)
                XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
                let trace = try JSONDecoder().decode(Trace.self, from: bytes)
                if condition(trace) { return trace }
                try await Task.sleep(for: .milliseconds(250))
            }
            throw NSError(domain: "Jellyfin BoxSet fixture", code: 1)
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

        tab("Libraries")
        tap(app.descendants(matching: .any)["catalog.library.\(stock.boxes)"].firstMatch)
        XCTAssertTrue(card(collection).waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(card(inaccessible).exists)
        tap(card(collection))
        XCTAssertTrue(currentTitle("Harbor Franchise BoxSet").waitForExistence(timeout: 8), app.debugDescription)
        let missing = app.buttons["detail.boxset.missing-movie.841103"]
        let held = try await readTrace(waitFor: { $0.held })
        XCTAssertTrue(held.membership.contains(collection + ":0"))
        XCTAssertFalse(held.companionReads.contains("/collection/841100"))
        XCTAssertTrue(card(stock.ordinary).waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(missing.exists || card(stock.deniedMovie).exists)
        _ = try await readTrace("release")
        _ = try await readTrace(waitFor: { $0.companionReads.contains("/collection/841100") })
        for _ in 0..<5 where !missing.isHittable { app.swipeUp() }
        XCTAssertTrue(missing.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["detail.boxset.missing-movie.841012"].exists)
        XCTAssertFalse(app.buttons["detail.boxset.missing-movie.841104"].exists)
        tap(missing)
        XCTAssertTrue(app.navigationBars["Harbor Missing Release"].waitForExistence(timeout: 8), app.debugDescription)
        tap(app.buttons["seerr.request.hd"])
        let send = app.buttons["seerr.request.send"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: send)
        await fulfillment(of: [ready], timeout: 8)
        tap(app.buttons["Cancel"].firstMatch)
        let cancelled = try await readTrace()
        XCTAssertTrue(cancelled.requests.isEmpty)
        tap(app.buttons["seerr.request.hd"])
        let confirm = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: send)
        await fulfillment(of: [confirm], timeout: 8)
        tap(send)
        XCTAssertTrue(app.descendants(matching: .any)["seerr.request.sent"].firstMatch.waitForExistence(timeout: 8),
                      app.debugDescription)
        back()
        XCTAssertTrue(currentTitle("Harbor Franchise BoxSet").waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(missing.exists)
        back()
        let beforeUnrelated = try await readTrace()
        let priorCollectionReads = beforeUnrelated.companionReads.count { $0 == "/collection/841100" }
        tap(card(unrelated))
        XCTAssertTrue(currentTitle("Mixed Harbor BoxSet").waitForExistence(timeout: 8), app.debugDescription)
        _ = try await readTrace { trace in
            trace.membership.contains(unrelated + ":0")
                && trace.companionReads.count { $0 == "/collection/841100" } > priorCollectionReads
        }
        XCTAssertFalse(missing.exists)
        back()

        tab("Settings")
        let search = app.searchFields.firstMatch
        tap(search)
        search.typeText("details sections")
        tap(app.buttons["settings.search.result.detail-sections"])
        let toggle = app.switches["settings.details-sections.missingCollectionMovies"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(toggle.value as? String, "1")
        let control = toggle.switches.firstMatch
        (control.exists ? control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                        : toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5))).tap()
        XCTAssertEqual(toggle.value as? String, "0")
        back()
        let beforeHidden = try await readTrace()
        tab("Libraries")
        tap(card(collection))
        XCTAssertTrue(currentTitle("Harbor Franchise BoxSet").waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(card(stock.ordinary).waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(missing.exists)
        let final = try await readTrace()
        XCTAssertEqual(final.membership, beforeHidden.membership)
        XCTAssertEqual(final.companionReads.filter { $0.hasPrefix("/collection/") },
                       beforeHidden.companionReads.filter { $0.hasPrefix("/collection/") })
        XCTAssertEqual(final.requests, [["mediaId": "841103", "mediaType": "movie", "is4k": "false"]])
        XCTAssertEqual(final.wrongViewer, 0)
        XCTAssertTrue(final.writes.isEmpty && final.transport.isEmpty)
    }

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
