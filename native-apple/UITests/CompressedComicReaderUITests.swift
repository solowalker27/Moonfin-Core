import XCTest

#if os(iOS)
final class CompressedComicReaderUITests: XCTestCase {
    @MainActor
    func testStockJellyfinReaderMarksReadAndUnreadWithoutLosingItsPlaceOrBookmark() async throws {
        let env = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_JELLYFIN_READER_READ_"
        guard let address = env[prefix + "URL"], let origin = URL(string: address), origin.host == "127.0.0.1",
              let username = env[prefix + "USER"], let password = env[prefix + "PASSWORD"],
              let key = env[prefix + "KEY"], let stockData = env[prefix + "STOCK"]?.data(using: .utf8) else {
            throw XCTSkip("Run the disposable stock Jellyfin Reader read-state fixture.")
        }
        struct Stock: Decodable { let library, comic, denied: String }
        struct Trace: Decodable {
            let states: [String]
            let held: Bool
            let transport, unexpected: [String]
        }
        let stock = try JSONDecoder().decode(Stock.self, from: stockData)
        let app = XCUIApplication()
        continueAfterFailure = false
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        defer { app.terminate() }

        let finished = app.buttons["detail.book-read-state"]
        let hubState = app.buttons["bookReader.read-state"]
        let position = app.descendants(matching: .any)["bookReader.position"].firstMatch
        let contents = app.navigationBars["Contents"]
        func expect(_ button: XCUIElement, _ label: String) {
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                button.exists && button.label.contains(label)
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 8), .completed, app.debugDescription)
        }
        func readTrace(_ action: String = "state", until condition: (Trace) -> Bool = { _ in true }) async throws -> Trace {
            var request = URLRequest(url: origin.appending(path: "fixture/\(action)"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            if action == "release" { request.httpMethod = "POST" }
            for _ in 0..<36 {
                let (bytes, response) = try await URLSession.shared.data(for: request)
                XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
                let trace = try JSONDecoder().decode(Trace.self, from: bytes)
                if condition(trace) { return trace }
                try await Task.sleep(for: .milliseconds(250))
            }
            throw NSError(domain: "Jellyfin Reader fixture", code: 1)
        }
        func showReaderControls() {
            if !app.buttons["bookReader.contents"].isHittable {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.48)).tap()
            }
        }
        func showHub() {
            showReaderControls()
            tap(app.buttons["bookReader.contents"].firstMatch, in: app)
            XCTAssertTrue(contents.waitForExistence(timeout: 8), app.debugDescription)
        }

        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], username),
                               (app.secureTextFields["login.password"], password)] {
            tap(field, in: app)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"], in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        let passwordSheet = app.sheets["Save Password?"].firstMatch
        let notNow = passwordSheet.buttons["Not Now"].firstMatch
        if notNow.waitForExistence(timeout: 3) {
            notNow.tap()
            if !passwordSheet.waitForNonExistence(timeout: 2), notNow.isHittable {
                notNow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            XCTAssertTrue(passwordSheet.waitForNonExistence(timeout: 5), app.debugDescription)
        }

        tap(app.tabBars.buttons["Libraries"].firstMatch, in: app)
        tap(app.descendants(matching: .any)["catalog.library.\(stock.library)"].firstMatch, in: app)
        tap(app.buttons["catalog.library.books-titles"], in: app)
        let comic = app.buttons["books.titles.item.\(stock.comic)"]
        XCTAssertTrue(comic.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["books.titles.item.\(stock.denied)"].exists)
        tap(comic, in: app)
        expect(finished, "Mark as Read")
        let untouched = try await readTrace()
        XCTAssertTrue(untouched.states.isEmpty)
        tap(finished, in: app)
        expect(finished, "Mark Unread")
        let marked = try await readTrace()
        XCTAssertEqual(marked.states, ["POST"])

        tap(app.buttons["bookReader.open"], in: app)
        XCTAssertTrue(app.images["Page 3"].waitForExistence(timeout: 10), app.debugDescription)
        showReaderControls()
        XCTAssertTrue(position.label.contains("Page 3 of 4"), app.debugDescription)
        tap(app.buttons["bookReader.bookmark"].firstMatch, in: app)
        showReaderControls()
        tap(app.buttons["bookReader.next"].firstMatch, in: app)
        XCTAssertTrue(app.images["Page 4"].waitForExistence(timeout: 8), app.debugDescription)
        let before = try await readTrace(until: { $0.held })
        XCTAssertEqual(before.states, ["POST"])

        showHub()
        expect(hubState, "Mark Unread")
        tap(hubState, in: app)
        let waiting = try await readTrace()
        XCTAssertEqual(waiting.states, ["POST"])
        _ = try await readTrace("release")
        expect(hubState, "Mark as Read")
        let unread = try await readTrace()
        XCTAssertEqual(unread.states, ["POST", "DELETE"])
        tap(app.buttons["Bookmarks"].firstMatch, in: app)
        XCTAssertTrue(app.buttons["bookReader.savedPlace.2"].waitForExistence(timeout: 8), app.debugDescription)
        tap(contents.buttons["Done"].firstMatch, in: app)
        XCTAssertTrue(app.images["Page 4"].exists, app.debugDescription)
        showReaderControls()
        tap(app.buttons["bookReader.done"].firstMatch, in: app)
        expect(finished, "Mark as Read")
        let final = try await readTrace()
        XCTAssertEqual(final.states, ["POST", "DELETE"])
        XCTAssertTrue(final.transport.isEmpty && final.unexpected.isEmpty)
    }

    @MainActor
    func testStockJellyfinBooksTitlesFormatsKeepTheExactSelectedTitle() throws {
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_JELLYFIN_BOOK_TITLES_"
        guard let address = environment[prefix + "URL"], let origin = URL(string: address), origin.host == "127.0.0.1",
              let username = environment[prefix + "USER"], let password = environment[prefix + "PASSWORD"],
              let stockData = environment[prefix + "STOCK"]?.data(using: .utf8) else {
            throw XCTSkip("Run with the signed iPhone stock Book Titles fixture.")
        }
        struct Stock: Decodable {
            let library: String
            let book: String
            let audiobook: String
            let comic: String
            let privateBook: String
        }
        let stock = try JSONDecoder().decode(Stock.self, from: stockData)
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        defer { app.terminate() }
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], username),
                               (app.secureTextFields["login.password"], password)] {
            tap(field, in: app)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"], in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15))
        let passwordSheet = app.sheets["Save Password?"].firstMatch
        let notNow = passwordSheet.buttons["Not Now"].firstMatch
        if notNow.waitForExistence(timeout: 3) {
            notNow.tap()
            if !passwordSheet.waitForNonExistence(timeout: 2), notNow.isHittable {
                notNow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            XCTAssertTrue(passwordSheet.waitForNonExistence(timeout: 5), app.debugDescription)
        }
        let home = app.tabBars.buttons["Home"].firstMatch
        let libraries = app.tabBars.buttons["Libraries"].firstMatch
        for _ in 0..<5 where !libraries.isHittable {
            if (home.value as? String)?.contains("Collapsed") == true { home.tap() }
            else { app.swipeDown() }
        }
        XCTAssertTrue(libraries.isHittable, app.debugDescription)
        libraries.tap()
        XCTAssertTrue(app.navigationBars["Libraries"].waitForExistence(timeout: 8))
        let library = app.descendants(matching: .any)["catalog.library.\(stock.library)"].firstMatch
        tap(library, in: app)
        XCTAssertTrue(app.buttons["catalog.library.books-series"].waitForExistence(timeout: 8))
        let titlesLink = app.buttons["catalog.library.books-titles"].firstMatch
        tap(titlesLink, in: app)
        let titlesBar = app.navigationBars["Titles"].firstMatch
        XCTAssertTrue(titlesBar.waitForExistence(timeout: 8))
        let picker = app.segmentedControls["books.titles.format"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 8), app.debugDescription)
        func title(_ id: String) -> XCUIElement { app.buttons["books.titles.item.\(id)"].firstMatch }
        let identifiers = [stock.book, stock.audiobook, stock.comic]
        XCTAssertTrue(identifiers.map(title).allSatisfy(\.exists))
        XCTAssertFalse(title(stock.privateBook).exists)

        for (label, id, name) in [("Books", stock.book, "Peregrine Field Guide"),
                                  ("Audiobooks", stock.audiobook, "Peregrine Narration"),
                                  ("Comics", stock.comic, "Wind Atlas Comic")] {
            let option = picker.buttons[label].firstMatch
            tap(option, in: app)
            let exact = title(id)
            XCTAssertTrue(exact.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(option.isSelected)
            XCTAssertFalse(identifiers.filter { $0 != id }.map(title).contains(where: \.exists))
            XCTAssertFalse(title(stock.privateBook).exists)
            tap(exact, in: app)
            XCTAssertTrue(app.staticTexts[name].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
            tap(app.navigationBars.buttons.firstMatch, in: app)
            XCTAssertTrue(titlesBar.waitForExistence(timeout: 8))
            XCTAssertTrue(option.isSelected && exact.exists)
            XCTAssertFalse(identifiers.filter { $0 != id }.map(title).contains(where: \.exists))
        }

        tap(picker.buttons["All"].firstMatch, in: app)
        XCTAssertTrue(identifiers.map(title).allSatisfy(\.exists))
        tap(titlesBar.buttons.firstMatch, in: app)
        XCTAssertTrue(titlesLink.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["catalog.library.books-series"].exists)
    }

    @MainActor
    func testStockJellyfinBookFavoritesAreScopedByViewerLibraryAndFormat() throws {
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_JELLYFIN_BOOK_FAVORITES_"
        guard let address = environment[prefix + "URL"], let origin = URL(string: address), origin.host == "127.0.0.1",
              let username = environment[prefix + "USER"], let password = environment[prefix + "PASSWORD"],
              let stockData = environment[prefix + "STOCK"]?.data(using: .utf8) else {
            throw XCTSkip("Run with the signed iPhone stock Book Favorites fixture.")
        }
        struct Stock: Decodable {
            let library: String
            let book: String
            let audiobook: String
            let comic: String
            let privateBook: String
            let peerComic: String
        }
        let stock = try JSONDecoder().decode(Stock.self, from: stockData)
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        defer { app.terminate() }
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], username),
                               (app.secureTextFields["login.password"], password)] {
            tap(field, in: app)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"], in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15))
        let passwordSheet = app.sheets["Save Password?"].firstMatch
        let notNow = passwordSheet.buttons["Not Now"].firstMatch
        if notNow.waitForExistence(timeout: 3) {
            notNow.tap()
            if !passwordSheet.waitForNonExistence(timeout: 2), notNow.isHittable {
                notNow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            XCTAssertTrue(passwordSheet.waitForNonExistence(timeout: 5), app.debugDescription)
        }
        let home = app.tabBars.buttons["Home"].firstMatch
        let libraries = app.tabBars.buttons["Libraries"].firstMatch
        for _ in 0..<5 where !libraries.isHittable {
            if (home.value as? String)?.contains("Collapsed") == true { home.tap() }
            else { app.swipeDown() }
        }
        XCTAssertTrue(libraries.isHittable, app.debugDescription)
        libraries.tap()
        XCTAssertTrue(app.navigationBars["Libraries"].waitForExistence(timeout: 8))
        let library = app.descendants(matching: .any)["catalog.library.\(stock.library)"].firstMatch
        tap(library, in: app)
        XCTAssertTrue(app.buttons["catalog.library.books-series"].waitForExistence(timeout: 8))
        let favoritesLink = app.buttons["catalog.library.books-favorites"].firstMatch
        tap(favoritesLink, in: app)
        let favoritesBar = app.navigationBars["Favorites"].firstMatch
        XCTAssertTrue(favoritesBar.waitForExistence(timeout: 8))
        let picker = app.segmentedControls["books.favorites.format"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 8), app.debugDescription)
        func title(_ id: String) -> XCUIElement { app.buttons["books.favorites.item.\(id)"].firstMatch }
        let identifiers = [stock.book, stock.audiobook, stock.comic]
        XCTAssertFalse(title(stock.privateBook).exists || title(stock.peerComic).exists)

        for (label, id, name) in [("Books", stock.book, "Peregrine Field Guide"),
                                  ("Audiobooks", stock.audiobook, "Peregrine Narration"),
                                  ("Comics", stock.comic, "Wind Atlas Comic")] {
            let option = picker.buttons[label].firstMatch
            tap(option, in: app)
            let exact = title(id)
            for _ in 0..<16 where !exact.isHittable {
                app.swipeUp()
            }
            XCTAssertTrue(exact.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(option.isSelected)
            XCTAssertFalse(identifiers.filter { $0 != id }.map(title).contains(where: \.exists))
            XCTAssertFalse(title(stock.privateBook).exists || title(stock.peerComic).exists)
            tap(exact, in: app)
            XCTAssertTrue(app.staticTexts[name].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
            tap(app.navigationBars.buttons.firstMatch, in: app)
            XCTAssertTrue(favoritesBar.waitForExistence(timeout: 8))
            XCTAssertTrue(option.isSelected && exact.exists)
            XCTAssertFalse(identifiers.filter { $0 != id }.map(title).contains(where: \.exists))
        }

        tap(favoritesBar.buttons.firstMatch, in: app)
        XCTAssertTrue(favoritesLink.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["catalog.library.books-series"].exists)
    }

    @MainActor
    func testStockJellyfinBooksSeriesAndAuthorizedFolderGrouping() async throws {
        let data = ProcessInfo.processInfo.environment
        let keyPrefix = "MOONFIN_JELLYFIN_BOOK_SERIES_"
        guard let address = data[keyPrefix + "URL"], let url = URL(string: address), url.host == "127.0.0.1",
              let username = data[keyPrefix + "USER"], let password = data[keyPrefix + "PASSWORD"],
              let token = data[keyPrefix + "KEY"], let stockData = data[keyPrefix + "STOCK"]?.data(using: .utf8) else {
            throw XCTSkip("Run the signed iPhone stock Books Series fixture.")
        }
        struct Stock: Decodable {
            let library: String
            let paper: [String]
            let harbor: [String]
            let footnotes: [String]
            let loose: String
            let denied: String
        }
        let stock = try JSONDecoder().decode(Stock.self, from: stockData)
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        defer { app.terminate() }
        func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        func member(_ id: String) -> XCUIElement { app.buttons["books.series.member.\(id)"].firstMatch }
        func goBack(from title: String) { tap(app.navigationBars[title].buttons.firstMatch, in: app) }
        func selectTab(_ name: String, destination: String) {
            let tab = app.tabBars.buttons[name].firstMatch
            let home = app.tabBars.buttons["Home"].firstMatch
            for _ in 0..<5 where !tab.isHittable {
                if (home.value as? String)?.contains("Collapsed") == true { home.tap() }
                else { app.swipeDown() }
            }
            XCTAssertTrue(tab.isHittable, app.debugDescription)
            tab.tap()
            XCTAssertTrue(app.navigationBars[destination].waitForExistence(timeout: 8), app.debugDescription)
        }
        let openSeries = app.buttons["catalog.library.books-series"].firstMatch
        let seriesBar = app.navigationBars["Series"].firstMatch
        let harbor = app.staticTexts["Harbor Cases"].firstMatch
        let paper = app.staticTexts["Paper Skies"].firstMatch
        let folderSetting = app.switches["settings.library.book-folders-as-series"].firstMatch
        let unavailable = app.staticTexts["Book Folders Unavailable"].firstMatch

        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], username),
                               (app.secureTextFields["login.password"], password)] {
            tap(field, in: app)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"], in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15))
        let passwordSheet = app.sheets["Save Password?"].firstMatch
        let notNow = passwordSheet.buttons["Not Now"].firstMatch
        if notNow.waitForExistence(timeout: 3) {
            notNow.tap()
            XCTAssertTrue(passwordSheet.waitForNonExistence(timeout: 5), app.debugDescription)
        }
        selectTab("Libraries", destination: "Libraries")
        tap(element("catalog.library.\(stock.library)"), in: app)
        tap(openSeries, in: app)
        XCTAssertTrue(seriesBar.waitForExistence(timeout: 8))
        XCTAssertTrue(paper.waitForExistence(timeout: 8))
        XCTAssertFalse(harbor.exists || member(stock.denied).exists || member(stock.loose).exists)
        let ordered = stock.paper.map(member)
        XCTAssertTrue(ordered.allSatisfy(\.exists), app.debugDescription)
        XCTAssertLessThan(ordered[0].frame.minY, ordered[1].frame.minY)
        XCTAssertLessThan(ordered[1].frame.minY, ordered[2].frame.minY)
        tap(ordered[0], in: app)
        XCTAssertTrue(app.staticTexts["Zulu Metadata Chapter"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["bookReader.open"].waitForExistence(timeout: 8))
        tap(app.navigationBars.buttons.firstMatch, in: app)
        XCTAssertTrue(seriesBar.waitForExistence(timeout: 8))
        XCTAssertTrue(ordered[0].exists && paper.exists)
        goBack(from: "Series")
        XCTAssertTrue(openSeries.waitForExistence(timeout: 8))

        selectTab("Settings", destination: "Settings")
        let settingsSearch = app.searchFields.firstMatch
        tap(settingsSearch, in: app)
        settingsSearch.typeText("group items into collections")
        tap(app.buttons["settings.search.result.library-group-collections"], in: app)
        XCTAssertTrue(app.navigationBars["Libraries"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(folderSetting.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(folderSetting.value as? String, "0")
        let control = folderSetting.switches.firstMatch
        if control.exists {
            control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        } else {
            folderSetting.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5)).tap()
        }
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (folderSetting.value as? String) == "1"
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 5), .completed, app.debugDescription)
        goBack(from: "Libraries")
        selectTab("Libraries", destination: "Ordinary Books")
        tap(openSeries, in: app)
        XCTAssertTrue(harbor.waitForExistence(timeout: 8))
        XCTAssertTrue(paper.exists, "Metadata groups across the authorized library are still available.")
        XCTAssertFalse(member(stock.denied).exists || member(stock.loose).exists)
        let harborBooks = stock.harbor.map(member)
        XCTAssertTrue(harborBooks.allSatisfy(\.exists))
        XCTAssertLessThan(harborBooks[0].frame.minY, harborBooks[1].frame.minY)
        XCTAssertTrue(app.staticTexts["Footnotes"].exists)
        XCTAssertTrue(stock.footnotes.map(member).allSatisfy(\.exists))
        tap(harborBooks[0], in: app)
        XCTAssertTrue(app.staticTexts["Zulu Harbor Issue"].firstMatch.waitForExistence(timeout: 8))
        tap(app.navigationBars.buttons.firstMatch, in: app)
        XCTAssertTrue(harborBooks[0].waitForExistence(timeout: 8))
        XCTAssertTrue(harbor.exists)
        goBack(from: "Series")

        var deny = URLRequest(url: url.appending(path: "fixture/book-series/folders-unavailable"))
        deny.httpMethod = "POST"
        deny.setValue(token, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
        let (_, response) = try await URLSession.shared.data(for: deny)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        tap(openSeries, in: app)
        XCTAssertTrue(unavailable.waitForExistence(timeout: 8))
        XCTAssertTrue(paper.waitForExistence(timeout: 8))
        XCTAssertFalse(harbor.exists)
        goBack(from: "Series")
        XCTAssertTrue(openSeries.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["catalog.item.\(stock.loose)"].firstMatch.exists)
    }

    @MainActor
    func testReadsAuthenticatedCBRAndCB7AndReopensTheDownloadedCB7WithoutServerBytes() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_COMICS_FIXTURE_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else { throw XCTSkip("Start the local comics fixture.") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()
        let addressField = app.textFields["login.address"]
        tap(addressField, in: app)
        addressField.typeText(address)
        let username = app.textFields["login.username"]
        tap(username, in: app)
        username.typeText("viewer")
        tap(app.buttons["login.signIn"], in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)

        for id in ["fixture-cbr", "fixture-cb7"] {
            tap(app.buttons["catalog.item.\(id)"], in: app)
            tap(app.buttons["bookReader.open"], in: app)
            XCTAssertTrue(app.images["Page 1"].waitForExistence(timeout: 15), app.debugDescription)
            tap(app.buttons["bookReader.next"], in: app)
            XCTAssertTrue(app.images["Page 2"].waitForExistence(timeout: 10), app.debugDescription)
            tap(app.buttons["bookReader.done"], in: app)
            if id == "fixture-cbr" {
                app.navigationBars.buttons.firstMatch.tap()
            }
        }

        tap(app.buttons["detail.download"], in: app)
        tap(app.buttons["Downloads"].firstMatch, in: app)
        let item = app.buttons["downloads.item.fixture-cb7"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 20), app.debugDescription)
        let before = try await downloadCounts(at: url)
        XCTAssertEqual(before["fixture-cbr"], 1)
        XCTAssertEqual(before["fixture-cb7"], 2)

        let (_, offline) = try await URLSession.shared.data(from: url.appending(path: "_fixture/disable-book-downloads"))
        XCTAssertEqual((offline as? HTTPURLResponse)?.statusCode, 200)
        tap(item, in: app)
        XCTAssertTrue(app.images["Page 2"].waitForExistence(timeout: 15), app.debugDescription)
        let after = try await downloadCounts(at: url)
        XCTAssertEqual(after, before)
    }

    @MainActor
    private func tap(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<5 where !element.isHittable { app.swipeUp() }
        XCTAssertTrue(element.waitForExistence(timeout: 12), app.debugDescription)
        element.tap()
    }

    private func downloadCounts(at address: URL) async throws -> [String: Int] {
        let (data, _) = try await URLSession.shared.data(from: address.appending(path: "_fixture/book-requests"))
        return try JSONDecoder().decode([String: Int].self, from: data)
    }
}
#elseif os(tvOS)
final class CompressedComicReaderUITests: XCTestCase {
    // The pinned Books Favorites format groups preserve the current viewer and exact return focus.
    @MainActor
    func testAppleTVStockJellyfinBookFavoritesKeepViewerLibraryFormatAndSiriFocus() async throws {
        struct Stock: Decodable {
            let viewer: String
            let peer: String
            let library: String
            let libraryName: String
            let privateLibrary: String
            let privateLibraryName: String
            let book: String
            let audiobook: String
            let comic: String
            let privateBook: String
            let peerComic: String
        }
        struct Receipt: Decodable {
            struct Page: Decodable { let authorized: Bool; let offset: String; let viewerID: String; let library: String }
            struct Detail: Decodable { let id: String; let status: Int; let viewer: Bool; let viewerID: String }
            let formatPages: [Page]
            let details: [Detail]
            let mediaReads: [String]
            let mutations: [String]
        }

        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_JELLYFIN_BOOK_FAVORITES_"
        guard let address = environment[prefix + "URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = environment[prefix + "KEY"], let encoded = environment[prefix + "STOCK"],
              let peerName = environment[prefix + "PEER"] else {
            throw XCTSkip("Run with the disposable signed stock Apple TV Books Favorites fixture.")
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(encoded.utf8))
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        defer { app.terminate() }
        let remote = XCUIRemote.shared
        let browseFavorites = app.buttons["catalog.library.books-favorites"].firstMatch
        let toolbar = ["catalog.library.books-titles", "catalog.library.books-series", "catalog.library.books-favorites"]
            .map { app.buttons[$0].firstMatch }
        let catalog = app.navigationBars["Libraries"].firstMatch
        let favorites = app.navigationBars["Favorites"].firstMatch
        let details = app.navigationBars["Details"].firstMatch
        let format = app.buttons["books.favorites.format"].firstMatch

        func receipt() async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (bytes, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: bytes)
        }
        func row(_ id: String) -> XCUIElement { app.buttons["books.favorites.item." + id].firstMatch }
        func focused(_ target: XCUIElement) -> Bool {
            guard target.exists, target.frame.intersects(app.frame) else { return false }
            if target.hasFocus || target.otherElements.allElementsBoundByIndex.contains(where: \.hasFocus) { return true }
            let cell = target.identifier.isEmpty ? app.cells[target.label].firstMatch
                : app.cells.containing(.any, identifier: target.identifier).firstMatch
            return cell.exists && (cell.hasFocus || cell.otherElements.allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func waitForFocus(_ target: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            let event = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(target) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [event], timeout: 6), .completed, app.debugDescription, file: file, line: line)
        }
        func move(_ direction: XCUIRemote.Button, to target: XCUIElement, attempts: Int = 10,
                  file: StaticString = #filePath, line: UInt = #line) {
            for _ in 0..<attempts where !focused(target) { remote.press(direction) }
            waitForFocus(target, file: file, line: line)
        }
        func tab(_ label: String) {
            let tabs = app.tabBars.buttons
            let target = tabs[label].firstMatch
            func active() -> XCUIElement? { tabs.allElementsBoundByIndex.first(where: \.hasFocus) }
            for _ in 0..<12 where active() == nil { remote.press(.up) }
            for _ in 0..<6 where !focused(target) {
                guard let current = active() else { break }
                remote.press(current.frame.midX < target.frame.midX ? .right : .left)
            }
            waitForFocus(target)
        }
        func openLibrary(_ name: String) {
            tab("Libraries")
            if !catalog.waitForExistence(timeout: 2) { remote.press(.select) }
            XCTAssertTrue(catalog.waitForExistence(timeout: 8), app.debugDescription)
            let root = app.cells[name].firstMatch
            move(.down, to: root)
            remote.press(.select)
            XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 8), app.debugDescription)
        }
        func openFavorites() {
            XCTAssertTrue(browseFavorites.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<12 where !toolbar.contains(where: focused) { remote.press(.up) }
            for _ in 0..<5 where !focused(browseFavorites) {
                guard let current = toolbar.first(where: focused) else { break }
                remote.press(current.frame.midX < browseFavorites.frame.midX ? .right : .left)
            }
            waitForFocus(browseFavorites)
            remote.press(.select)
            XCTAssertTrue(favorites.waitForExistence(timeout: 8), app.debugDescription)
        }
        func closeFavorites() {
            remote.press(.menu)
            XCTAssertTrue(favorites.waitForNonExistence(timeout: 8), app.debugDescription)
            waitForFocus(browseFavorites)
            remote.press(.menu)
            XCTAssertTrue(catalog.waitForExistence(timeout: 8), app.debugDescription)
        }
        func focusedMenuItem(_ label: String) -> Bool {
            guard let snapshot = try? app.snapshot() else { return false }
            func includes(_ node: any XCUIElementSnapshot) -> Bool {
                node.label == label || node.identifier == label || node.children.contains(where: includes)
            }
            var pending: [(any XCUIElementSnapshot, (any XCUIElementSnapshot)?)] = [(snapshot, nil)]
            while let (node, parentCell) = pending.popLast() {
                let cell = node.elementType == .cell ? node : parentCell
                if node.hasFocus && (includes(node) || (cell.map(includes) ?? false)) { return true }
                pending.append(contentsOf: node.children.map { ($0, cell) })
            }
            return false
        }
        func chooseFormat(_ label: String) {
            move(.up, to: format)
            remote.press(.select)
            XCTAssertTrue(app.descendants(matching: .any)[label].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<8 where !focusedMenuItem(label) { remote.press(.down) }
            for _ in 0..<8 where !focusedMenuItem(label) { remote.press(.up) }
            XCTAssertTrue(focusedMenuItem(label), app.debugDescription)
            remote.press(.select)
            XCTAssertEqual(format.value as? String, label, app.debugDescription)
        }
        func verifyDetails(_ id: String, as viewer: String, format label: String? = nil) async throws {
            let chosen = row(id)
            XCTAssertTrue(chosen.waitForExistence(timeout: 8), app.debugDescription)
            move(.down, to: chosen, attempts: 8)
            let previous = try await receipt()
            remote.press(.select)
            XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
            let deadline = ContinuousClock.now + .seconds(8)
            var result = try await receipt()
            while result.details.count == previous.details.count, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
                result = try await receipt()
            }
            XCTAssertTrue(result.details.dropFirst(previous.details.count).contains {
                $0.id == id && $0.viewerID == viewer && $0.viewer && $0.status == 200
            })
            remote.press(.menu)
            XCTAssertTrue(details.waitForNonExistence(timeout: 8) && favorites.exists, app.debugDescription)
            waitForFocus(chosen)
            if let label { XCTAssertEqual(format.value as? String, label) }
        }
        func switchToPeer() {
            tab("Home")
            let home = app.navigationBars["Home"].firstMatch
            let accounts = home.buttons["Switch or Add Account"].firstMatch
            let together = home.buttons["Watch Together"].firstMatch
            for _ in 0..<9 where !focused(accounts) {
                if focused(together) { remote.press(.left) }
                else if app.tabBars.buttons["Home"].hasFocus { remote.press(.down) }
                else { remote.press(.up) }
            }
            waitForFocus(accounts)
            remote.press(.select)
            let chooser = app.navigationBars["Connect to a Server"].firstMatch
            XCTAssertTrue(chooser.waitForExistence(timeout: 8), app.debugDescription)
            let row = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", peerName + ",")).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<12 where !focused(row) { remote.press(.up) }
            move(.down, to: row, attempts: 6)
            remote.press(.select)
            XCTAssertTrue(chooser.waitForNonExistence(timeout: 10) && home.waitForExistence(timeout: 10), app.debugDescription)
        }

        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)
        openLibrary(stock.libraryName)
        XCTAssertFalse(app.cells[stock.privateLibraryName].exists)
        openFavorites()
        XCTAssertTrue(format.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertEqual(format.value as? String, "All")
        let favoriteIDs = [stock.book, stock.audiobook, stock.comic]
        XCTAssertFalse(row(stock.privateBook).exists || row(stock.peerComic).exists)
        for (label, id) in [("Books", stock.book), ("Audiobooks", stock.audiobook), ("Comics", stock.comic)] {
            chooseFormat(label)
            XCTAssertFalse(favoriteIDs.filter { $0 != id }.map(row).contains(where: \.exists))
            XCTAssertFalse(row(stock.privateBook).exists || row(stock.peerComic).exists)
            try await verifyDetails(id, as: stock.viewer, format: label)
        }
        closeFavorites()

        switchToPeer()
        openLibrary(stock.libraryName)
        openFavorites()
        XCTAssertTrue(row(stock.peerComic).waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(format.exists || row(stock.privateBook).exists || favoriteIDs.map(row).contains(where: \.exists))
        try await verifyDetails(stock.peerComic, as: stock.peer)
        closeFavorites()

        openLibrary(stock.privateLibraryName)
        openFavorites()
        XCTAssertTrue(row(stock.privateBook).waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(format.exists || row(stock.peerComic).exists || favoriteIDs.map(row).contains(where: \.exists))
        try await verifyDetails(stock.privateBook, as: stock.peer)
        closeFavorites()

        let final = try await receipt()
        XCTAssertEqual(final.formatPages.filter { $0.viewerID == stock.viewer }.map(\.offset), ["0", "60"])
        XCTAssertEqual(final.formatPages.filter { $0.viewerID == stock.peer }.map(\.library), [stock.library, stock.privateLibrary])
        XCTAssertTrue(final.formatPages.allSatisfy(\.authorized))
        XCTAssertEqual(Set(final.details.filter { $0.viewerID == stock.viewer }.map(\.id)), Set(favoriteIDs))
        XCTAssertEqual(Set(final.details.filter { $0.viewerID == stock.peer }.map(\.id)), [stock.peerComic, stock.privateBook])
        XCTAssertTrue(final.mediaReads.isEmpty && final.mutations.isEmpty)
    }

    // Flutter BookTitlesScreen format pills and same-title Back from the opened title panel.
    @MainActor
    func testAppleTVStockJellyfinBookAuthorsKeepsScopedCreditsAndSiriFocus() async throws {
        struct Stock: Decodable {
            struct Authors: Decodable { let riley: String; let morgan: String; let jordan: String }
            struct Books: Decodable {
                let epub: String
                let comic: String
                let other: String
                let audiobook: String
                let uncredited: String
                let foreign: String
            }
            let viewer: String
            let library: String
            let libraryTitle: String
            let authorIDs: Authors
            let bookIDs: Books
            let audioMirrorID: String
            let scopePageSizes: [Int]
        }
        struct Receipt: Decodable {
            struct Page: Decodable {
                let route: String
                let authorized: Bool
                let parent: String?
                let offset: Int
                let types: String?
                let status: Int
            }
            struct Details: Decodable { let item: String; let authorized: Bool; let status: Int }
            let pages: [Page]
            let details: [Details]
            let mediaReads: [String]
            let writes: [String]
            let globalCreditReads: [String]
        }

        let env = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_TV_BOOK_AUTHORS_"
        guard let address = env[prefix + "URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = env[prefix + "KEY"], let encoded = env[prefix + "STOCK"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin Apple TV Books Authors fixture.")
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(encoded.utf8))
        XCTAssertEqual(stock.scopePageSizes, [60, 2])
        func receipt(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observe(_ message: String, _ ready: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(14)
            var result = try await receipt()
            while !ready(result), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(130))
                result = try await receipt()
            }
            XCTAssertTrue(ready(result), message)
            return result
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        let home = app.tabBars.buttons["Home"].firstMatch
        let libraries = app.tabBars.buttons["Libraries"].firstMatch
        let catalog = app.navigationBars["Libraries"].firstMatch
        let library = app.navigationBars[stock.libraryTitle].firstMatch
        let ownedBooks = app.cells[stock.libraryTitle].firstMatch
        let browseActions = ["titles", "series", "favorites", "authors"].map {
            app.buttons["catalog.library.books-" + $0].firstMatch
        }
        let browseAuthors = browseActions[3]
        let page = app.navigationBars["Authors"].firstMatch
        let details = app.navigationBars["Details"].firstMatch
        let retry = app.buttons["Try Again"].firstMatch

        func author(_ id: String) -> XCUIElement {
            app.buttons["books.authors.credit.person." + id].firstMatch
        }
        func title(_ id: String) -> XCUIElement {
            app.buttons["books.authors.item." + id].firstMatch
        }
        func focused(_ target: XCUIElement) -> Bool {
            guard target.exists, target.frame.intersects(app.frame) else { return false }
            if target.hasFocus || target.otherElements.allElementsBoundByIndex.contains(where: \.hasFocus) { return true }
            let cell = target.identifier.isEmpty ? app.cells[target.label].firstMatch
                : app.cells.containing(.any, identifier: target.identifier).firstMatch
            return cell.exists && (cell.hasFocus || cell.otherElements.allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func focus(_ target: XCUIElement, moves: [XCUIRemote.Button]) {
            for move in moves where !focused(target) { remote.press(move) }
            XCTAssertTrue(focused(target), "Expected native focus on \(target.identifier).\n\(app.debugDescription)")
        }
        func expectFocus(_ target: XCUIElement) async throws {
            let deadline = ContinuousClock.now + .seconds(8)
            while !focused(target), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
            XCTAssertTrue(focused(target), app.debugDescription)
        }
        func openTitle(_ id: String) async throws {
            let chosen = title(id)
            XCTAssertTrue(chosen.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(focused(chosen), app.debugDescription)
            let before = try await receipt()
            remote.press(.select)
            XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
            _ = try await observe("Native title Details opens the exact authorized member and never another author’s title.") {
                $0.details.dropFirst(before.details.count).contains { $0.item == id && $0.authorized && $0.status == 200 }
            }
            remote.press(.menu)
            XCTAssertTrue(details.waitForNonExistence(timeout: 8) && page.exists, app.debugDescription)
            try await expectFocus(chosen)
        }

        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        for _ in 0..<16 where !focused(home) && !focused(libraries) { remote.press(.up) }
        focus(libraries, moves: Array(repeating: .right, count: 6))
        if !catalog.waitForExistence(timeout: 2) { remote.press(.select) }
        XCTAssertTrue(catalog.waitForExistence(timeout: 8), app.debugDescription)
        focus(ownedBooks, moves: Array(repeating: .down, count: 12))
        remote.press(.select)
        XCTAssertTrue(library.waitForExistence(timeout: 8) && browseAuthors.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<10 where !browseActions.contains(where: focused) { remote.press(.up) }
        for _ in 0..<6 where !focused(browseAuthors) {
            let previous = browseActions.first(where: focused)
            remote.press(previous.map { $0.frame.midX > browseAuthors.frame.midX } == true ? .left : .right)
        }
        XCTAssertTrue(focused(browseAuthors), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(page.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Book Authors Unavailable"].waitForExistence(timeout: 8), app.debugDescription)
        let refused = try await receipt()
        XCTAssertTrue(refused.pages.contains {
            $0.route == "/Users/" + stock.viewer + "/Items" && $0.parent == stock.library && $0.authorized && $0.status == 403
        })
        XCTAssertFalse(author(stock.authorIDs.riley).exists, app.debugDescription)

        _ = try await receipt("allow-credits")
        focus(retry, moves: [.down, .up, .down])
        remote.press(.select)
        let riley = author(stock.authorIDs.riley)
        let morgan = author(stock.authorIDs.morgan)
        let jordan = author(stock.authorIDs.jordan)
        XCTAssertTrue(riley.waitForExistence(timeout: 10) && morgan.exists && jordan.exists, app.debugDescription)
        XCTAssertFalse(app.buttons["books.authors.credit.artist." + stock.audioMirrorID].exists, app.debugDescription)
        XCTAssertFalse(app.buttons["Taylor Ink"].exists, app.debugDescription)
        XCTAssertLessThan(jordan.frame.minY, morgan.frame.minY)
        XCTAssertLessThan(morgan.frame.minY, riley.frame.minY)

        focus(riley, moves: [.down, .left, .down, .down, .down, .up, .down])
        remote.press(.select)
        let epub = title(stock.bookIDs.epub)
        let comic = title(stock.bookIDs.comic)
        XCTAssertTrue(epub.waitForExistence(timeout: 8) && comic.exists, app.debugDescription)
        XCTAssertFalse(title(stock.bookIDs.foreign).exists || title(stock.bookIDs.uncredited).exists
                       || title(stock.bookIDs.other).exists || title(stock.bookIDs.audiobook).exists, app.debugDescription)
        try await expectFocus(epub)
        try await openTitle(stock.bookIDs.epub)
        focus(comic, moves: [.down, .down])
        try await openTitle(stock.bookIDs.comic)

        focus(morgan, moves: [.left, .left, .up, .up, .down])
        remote.press(.select)
        let other = title(stock.bookIDs.other)
        XCTAssertTrue(other.waitForExistence(timeout: 8) && !comic.exists, app.debugDescription)
        try await expectFocus(other)
        try await openTitle(stock.bookIDs.other)

        focus(jordan, moves: [.left, .left, .up, .up, .down])
        remote.press(.select)
        let audiobook = title(stock.bookIDs.audiobook)
        XCTAssertTrue(audiobook.waitForExistence(timeout: 8) && !other.exists, app.debugDescription)
        try await expectFocus(audiobook)
        try await openTitle(stock.bookIDs.audiobook)

        remote.press(.menu)
        XCTAssertTrue(page.waitForNonExistence(timeout: 8) && library.exists, app.debugDescription)
        try await expectFocus(browseAuthors)
        let final = try await receipt()
        XCTAssertEqual(final.pages.filter { $0.status == 200 }.map(\.offset), [0, 60])
        XCTAssertTrue(final.pages.allSatisfy {
            $0.route == "/Users/" + stock.viewer + "/Items" && $0.parent == stock.library
                && $0.types == "Book,AudioBook" && $0.authorized
        })
        XCTAssertFalse(final.details.contains { $0.item == stock.bookIDs.foreign })
        XCTAssertTrue(final.globalCreditReads.isEmpty && final.mediaReads.isEmpty && final.writes.isEmpty)
    }

    @MainActor
    func testAppleTVStockJellyfinBookTitlesKeepFormatAndExactSiriFocus() async throws {
        struct Stock: Decodable {
            let library: String
            let book: String
            let audiobook: String
            let comic: String
            let privateBook: String
            let order: [String]
        }
        struct Receipt: Decodable {
            struct Page: Decodable {
                let authorized: Bool
                let status: Int
                let parent: String?
                let offset: Int
                let limit: Int
                let types: String?
                let fields: String?
                let total: Int?
                let ids: [String]
            }
            struct Details: Decodable {
                let item: String
                let authorized: Bool
                let status: Int
            }
            let pages: [Page]
            let details: [Details]
            let mediaReads: [String]
            let writes: [String]
        }
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_TV_BOOK_TITLES_"
        guard let address = environment[prefix + "URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = environment[prefix + "KEY"], let encoded = environment[prefix + "STOCK"] else {
            throw XCTSkip("Run with the signed stock Jellyfin Apple TV Books Titles fixture.")
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(encoded.utf8))
        func receipt(_ action: String? = nil) async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: action.map { "fixture/" + $0 } ?? "fixture/state"))
            if action != nil { request.httpMethod = "POST" }
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func observe(_ message: String, until ready: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(14)
            var state = try await receipt()
            while !ready(state), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(120))
                state = try await receipt()
            }
            XCTAssertTrue(ready(state), message)
            return state
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        defer { app.terminate() }
        let remote = XCUIRemote.shared
        let home = app.tabBars.buttons["Home"].firstMatch
        let libraries = app.tabBars.buttons["Libraries"].firstMatch
        let library = app.navigationBars["Fixture Field Books"].firstMatch
        let catalog = app.navigationBars["Libraries"].firstMatch
        let books = app.cells["Fixture Field Books"].firstMatch
        let browseTitles = app.buttons["catalog.library.books-titles"].firstMatch
        let titles = app.navigationBars["Titles"].firstMatch
        let format = app.buttons["books.titles.format"].firstMatch
        let retry = app.buttons["Try Again"].firstMatch
        let details = app.navigationBars["Details"].firstMatch
        func row(_ id: String) -> XCUIElement { app.buttons["books.titles.item." + id].firstMatch }
        func focused(_ target: XCUIElement) -> Bool {
            guard target.exists, target.frame.intersects(app.frame) else { return false }
            if target.hasFocus || target.otherElements.allElementsBoundByIndex.contains(where: \.hasFocus) { return true }
            let cell = target.identifier.isEmpty ? app.cells[target.label].firstMatch
                : app.cells.containing(.any, identifier: target.identifier).firstMatch
            return cell.exists && (cell.hasFocus || cell.otherElements.allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func focus(_ target: XCUIElement, _ direction: XCUIRemote.Button, moves: Int = 18) {
            for _ in 0..<moves where !focused(target) { remote.press(direction) }
            XCTAssertTrue(focused(target), "Expected Siri focus on \(target.identifier).\n\(app.debugDescription)")
        }
        func requireReturn(_ target: XCUIElement) async throws {
            let deadline = ContinuousClock.now + .seconds(8)
            while !focused(target), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
            }
            XCTAssertTrue(focused(target), app.debugDescription)
        }
        func focusedMenuItem(_ label: String) -> Bool {
            guard let snapshot = try? app.snapshot() else { return false }
            func contains(_ node: any XCUIElementSnapshot) -> Bool {
                node.label == label || node.identifier == label || node.children.contains(where: contains)
            }
            var pending: [(any XCUIElementSnapshot, (any XCUIElementSnapshot)?)] = [(snapshot, nil)]
            while let (node, parentCell) = pending.popLast() {
                let cell = node.elementType == .cell ? node : parentCell
                if node.hasFocus && (contains(node) || (cell.map(contains) ?? false)) { return true }
                pending.append(contentsOf: node.children.map { ($0, cell) })
            }
            return false
        }
        func choose(_ label: String) {
            focus(format, .up)
            remote.press(.select)
            XCTAssertTrue(app.descendants(matching: .any)[label].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<8 where !focusedMenuItem(label) { remote.press(.down) }
            for _ in 0..<8 where !focusedMenuItem(label) { remote.press(.up) }
            XCTAssertTrue(focusedMenuItem(label), app.debugDescription)
            remote.press(.select)
            XCTAssertEqual(format.value as? String, label, app.debugDescription)
        }
        func openTitle(_ id: String, format label: String) async throws {
            let chosen = row(id)
            XCTAssertTrue(chosen.waitForExistence(timeout: 8), app.debugDescription)
            focus(chosen, .down, moves: 6)
            let before = try await receipt()
            remote.press(.select)
            XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
            _ = try await observe("The short Select opens the current viewer's exact typed title Details.") {
                $0.details.dropFirst(before.details.count).contains { $0.item == id && $0.authorized && $0.status == 200 }
            }
            remote.press(.menu)
            XCTAssertTrue(details.waitForNonExistence(timeout: 8) && titles.exists, app.debugDescription)
            try await requireReturn(chosen)
            XCTAssertEqual(format.value as? String, label, app.debugDescription)
        }

        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        for _ in 0..<16 where !focused(home) && !focused(libraries) { remote.press(.up) }
        focus(libraries, .right, moves: 6)
        if !catalog.waitForExistence(timeout: 2) { remote.press(.select) }
        XCTAssertTrue(catalog.waitForExistence(timeout: 8), app.debugDescription)
        focus(books, .down)
        remote.press(.select)
        XCTAssertTrue(library.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(browseTitles.waitForExistence(timeout: 8), app.debugDescription)
        focus(browseTitles, .up)
        remote.press(.select)
        XCTAssertTrue(titles.waitForExistence(timeout: 8), app.debugDescription)

        XCTAssertTrue(app.staticTexts["Book Titles Unavailable"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(format.exists || row(stock.book).exists || row(stock.comic).exists)
        let denied = try await observe("The exact ordinary viewer's first typed request was refused.") {
            $0.pages.contains { $0.authorized && $0.status == 403 && $0.offset == 0 && $0.parent == stock.library }
        }
        XCTAssertTrue(denied.details.isEmpty && denied.mediaReads.isEmpty && denied.writes.isEmpty)
        _ = try await receipt("permit")
        focus(retry, .down)
        remote.press(.select)
        XCTAssertTrue(format.waitForExistence(timeout: 12), app.debugDescription)
        try await requireReturn(format)
        XCTAssertEqual(format.value as? String, "All")
        XCTAssertTrue(row(stock.book).exists && row(stock.audiobook).exists, app.debugDescription)
        let snapshot = try await observe("The signed snapshot loads two exact authorized stock pages.") {
            $0.pages.filter { $0.authorized && $0.status == 200 }.count == 2
        }
        let pages = snapshot.pages.filter { $0.status == 200 }
        XCTAssertEqual(pages.map(\.offset), [0, 60])
        XCTAssertEqual(pages.map(\.limit), [60, 60])
        XCTAssertTrue(pages.allSatisfy { $0.authorized && $0.parent == stock.library && $0.total == stock.order.count && $0.types == "Book,AudioBook"
            && $0.fields == "Path,MediaSources" })
        XCTAssertEqual(pages.flatMap(\.ids), stock.order)
        XCTAssertTrue(pages[1].ids.contains(stock.comic))

        choose("Comics")
        XCTAssertFalse(row(stock.book).exists || row(stock.audiobook).exists)
        try await openTitle(stock.comic, format: "Comics")
        choose("Books")
        XCTAssertFalse(row(stock.comic).exists || row(stock.audiobook).exists || row(stock.privateBook).exists)
        try await openTitle(stock.book, format: "Books")
        choose("Audiobooks")
        XCTAssertFalse(row(stock.comic).exists || row(stock.book).exists)
        try await openTitle(stock.audiobook, format: "Audiobooks")
        choose("All")
        XCTAssertTrue(row(stock.book).waitForExistence(timeout: 8), app.debugDescription)
        focus(row(stock.book), .down, moves: 5)
        remote.press(.menu)
        XCTAssertTrue(titles.waitForNonExistence(timeout: 8) && library.exists, app.debugDescription)
        try await requireReturn(browseTitles)
        let final = try await receipt()
        XCTAssertEqual(final.pages.count, 3)
        XCTAssertEqual(Set(final.details.map(\.item)), [stock.book, stock.audiobook, stock.comic])
        XCTAssertTrue(final.details.allSatisfy { $0.authorized && $0.status == 200 })
        XCTAssertTrue(final.mediaReads.isEmpty && final.writes.isEmpty)
        print("Apple TV Books Titles verified exact format and later stock Comic page, stock refusal, Details and both single-level Siri returns.")
    }

    // Flutter BookSeriesScreen groups ordered issues and marks the current viewer's progress.
    @MainActor
    func testAppleTVStockJellyfinBookSeriesKeepsIssueProgressAndSiriFocus() async throws {
        struct Stock: Decodable {
            let paper: [String]
            let harbor: [String]
            let footnotes: [String]
            let harborFolder: String
            let footnotesFolder: String
            let loose: String
            let denied: String
        }
        struct Receipt: Decodable {
            struct Read: Decodable {
                let kinds: String
                let allowed: Bool
                let incomplete: Bool
                let offset: Int
                let limit: Int
            }
            struct Detail: Decodable {
                let id: String
                let status: Int
                let viewer: Bool
            }
            let seriesReads: [Read]
            let details: [Detail]
            let transport: [String]
            let bookMutations: [String]
        }
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_TV_BOOK_SERIES_"
        guard let address = environment[prefix + "URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = environment[prefix + "KEY"], let encoded = environment[prefix + "STOCK"] else {
            throw XCTSkip("Run with the signed Apple TV Jellyfin Books Series fixture.")
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(encoded.utf8))
        func state(_ control: String? = nil) async throws -> Receipt? {
            var request = URLRequest(url: address.appending(path: control.map { "fixture/book-series/" + $0 } ?? "fixture/state"))
            if control != nil { request.httpMethod = "POST" }
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, control == nil ? 200 : 204)
            return control == nil ? try JSONDecoder().decode(Receipt.self, from: data) : nil
        }
        func receipt() async throws -> Receipt {
            let report = try await state()
            return try XCTUnwrap(report)
        }
        func observe(_ message: String, until ready: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(12)
            var report = try await receipt()
            while !ready(report), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
                report = try await receipt()
            }
            XCTAssertTrue(ready(report), message)
            return report
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        defer { app.terminate() }
        let remote = XCUIRemote.shared
        let home = app.tabBars.buttons["Home"].firstMatch
        let libraries = app.tabBars.buttons["Libraries"].firstMatch
        let catalog = app.navigationBars["Libraries"].firstMatch
        let books = app.cells["Ordinary Books"].firstMatch
        let library = app.navigationBars["Ordinary Books"].firstMatch
        let openSeries = app.buttons["catalog.library.books-series"].firstMatch
        let openTitles = app.buttons["catalog.library.books-titles"].firstMatch
        let series = app.navigationBars["Series"].firstMatch
        let details = app.navigationBars["Details"].firstMatch
        let grouping = app.buttons["books.series.grouping"].firstMatch
        let retry = app.buttons["Try Again"].firstMatch
        let unavailable = app.staticTexts["Book Folders Unavailable"].firstMatch

        func member(_ group: String, _ id: String) -> XCUIElement {
            app.buttons["books.series." + group + ".member." + id].firstMatch
        }
        func focused(_ target: XCUIElement) -> Bool {
            guard target.exists, target.frame.intersects(app.frame) else { return false }
            if target.hasFocus || target.otherElements.allElementsBoundByIndex.contains(where: \.hasFocus) { return true }
            let cell = target.identifier.isEmpty ? app.cells[target.label].firstMatch
                : app.cells.containing(.any, identifier: target.identifier).firstMatch
            return cell.exists && (cell.hasFocus || cell.otherElements.allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func focus(_ target: XCUIElement, _ direction: XCUIRemote.Button, moves: Int = 16) {
            for _ in 0..<moves where !focused(target) { remote.press(direction) }
            XCTAssertTrue(focused(target), "Expected Siri focus on \(target.identifier).\\n" + app.debugDescription)
        }
        func waitUntilFocused(_ target: XCUIElement) async throws {
            let deadline = ContinuousClock.now + .seconds(8)
            while !focused(target), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
            XCTAssertTrue(focused(target), "Expected Siri return focus on \(target.identifier).\\n" + app.debugDescription)
        }
        func openIssue(_ target: XCUIElement, id: String) async throws {
            XCTAssertTrue(focused(target), app.debugDescription)
            let before = try await receipt()
            remote.press(.select)
            XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
            _ = try await observe("The selected current-viewer series issue loads its exact stock Details.") {
                $0.details.dropFirst(before.details.count).contains { $0.id == id && $0.viewer && $0.status == 200 }
            }
            remote.press(.menu)
            XCTAssertTrue(details.waitForNonExistence(timeout: 8) && series.exists, app.debugDescription)
            try await waitUntilFocused(target)
        }

        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        for _ in 0..<16 where !focused(home) && !focused(libraries) { remote.press(.up) }
        focus(libraries, .right, moves: 6)
        if !catalog.waitForExistence(timeout: 2) { remote.press(.select) }
        XCTAssertTrue(catalog.waitForExistence(timeout: 8), app.debugDescription)
        focus(books, .down)
        remote.press(.select)
        XCTAssertTrue(library.waitForExistence(timeout: 8), app.debugDescription)
        focus(openTitles, .up)
        focus(openSeries, .right, moves: 5)
        remote.press(.select)
        XCTAssertTrue(series.waitForExistence(timeout: 8), app.debugDescription)

        let paper = "metadata.Paper Skies"
        let first = member(paper, stock.paper[0])
        let next = member(paper, stock.paper[1])
        let unnumbered = member(paper, stock.paper[2])
        XCTAssertTrue(first.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(next.exists && unnumbered.exists, app.debugDescription)
        XCTAssertLessThan(first.frame.midX, next.frame.midX)
        XCTAssertLessThan(next.frame.midX, unnumbered.frame.midX)
        XCTAssertEqual(first.value as? String, "2, Completed")
        XCTAssertEqual(next.value as? String, "10, Up Next")
        XCTAssertEqual(unnumbered.value as? String, "3")
        XCTAssertFalse(member(paper, stock.denied).exists || member(paper, stock.loose).exists)
        let metadata = try await observe("The authorized ordered Series reads include stock offsets zero and sixty.") {
            Set($0.seriesReads.filter { $0.allowed && $0.kinds == "Book,AudioBook" }.map(\.offset)) == [0, 60]
        }
        XCTAssertFalse(metadata.seriesReads.contains { $0.kinds == "Folder" })
        focus(grouping, .up)
        focus(first, .down, moves: 6)
        remote.press(.right)
        try await openIssue(next, id: stock.paper[1])

        _ = try await state("folders-unavailable")
        focus(grouping, .up, moves: 6)
        remote.press(.select)
        let folderOption = app.descendants(matching: .any)["Treat Book Folders as Series"].firstMatch
        XCTAssertTrue(folderOption.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(unavailable.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(next.exists, app.debugDescription)
        XCTAssertEqual(next.value as? String, "10, Up Next")
        XCTAssertFalse(member("folder." + stock.harborFolder, stock.harbor[0]).exists)

        _ = try await state("folders-available")
        focus(retry, .down, moves: 8)
        remote.press(.select)
        XCTAssertTrue(unavailable.waitForNonExistence(timeout: 8), app.debugDescription)
        let harbor = "folder." + stock.harborFolder
        let harborFirst = member(harbor, stock.harbor[0])
        let harborSecond = member(harbor, stock.harbor[1])
        XCTAssertTrue(harborFirst.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(harborSecond.exists, app.debugDescription)
        XCTAssertLessThan(harborFirst.frame.midX, harborSecond.frame.midX)
        XCTAssertEqual(harborFirst.value as? String, "2, Up Next")
        XCTAssertFalse(member("metadata.Harbor East", stock.harbor[0]).exists)
        let footnote = member("folder." + stock.footnotesFolder, stock.footnotes[0])
        focus(grouping, .up, moves: 8)
        focus(footnote, .down, moves: 6)
        XCTAssertTrue((footnote.value as? String)?.contains("Completed") == true, app.debugDescription)
        focus(harborFirst, .down, moves: 4)
        try await openIssue(harborFirst, id: stock.harbor[0])
        remote.press(.menu)
        XCTAssertTrue(series.waitForNonExistence(timeout: 8) && library.exists, app.debugDescription)
        try await waitUntilFocused(openSeries)

        let final = try await receipt()
        XCTAssertTrue(final.seriesReads.allSatisfy { $0.allowed && $0.limit == 60 })
        XCTAssertTrue(final.seriesReads.contains { $0.kinds == "Folder" && $0.incomplete })
        XCTAssertTrue(final.seriesReads.contains { $0.kinds == "Folder" && !$0.incomplete })
        XCTAssertEqual(Set(final.details.map(\.id)), [stock.paper[1], stock.harbor[0]])
        XCTAssertTrue(final.details.allSatisfy { $0.viewer && $0.status == 200 })
        XCTAssertTrue(final.transport.isEmpty && final.bookMutations.isEmpty)
        print("Apple TV Books Series verified numeric issue order, viewer Up Next and completion, exact folder fallback and Siri return focus.")
    }

    @MainActor
    // Pinned book_navigation.dart uses a focus-restoring notice for Read and plays audiobooks separately.
    func testAppleTVStockJellyfinBookReadAndAudiobookPlayback() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = environment["MOONFIN_TV_STOCK_BOOK_KEY"], let encoded = environment["MOONFIN_TV_STOCK_BOOK"] else {
            throw XCTSkip("Run with the stock Jellyfin Apple TV Books fixture.")
        }
        struct Stock: Decodable {
            let library: String
            let book: String
            let audiobook: String
            let audioSource: String
            let privateBook: String
            let bookPositionTicks: Int64
        }
        struct Receipt: Decodable {
            struct CatalogEvent: Decodable {
                let event: String
                let item: String?
                let authorized: Bool
                let status: Int
            }
            struct PlaybackEvent: Decodable {
                let event: String
                let item: String
                let authorized: Bool
                let status: Int
                let source: String?
                let session: String?
                let position: Int64?
            }
            let catalog: [CatalogEvent]
            let transport: [PlaybackEvent]
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(encoded.utf8))
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func waitForReceipt(_ description: String, matching predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(14)
            var current = try await receipt()
            while !predicate(current), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(160))
                current = try await receipt()
            }
            XCTAssertTrue(predicate(current), description)
            return current
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        func element(_ id: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: id).firstMatch
        }
        func focused(_ element: XCUIElement) -> Bool {
            guard element.exists else { return false }
            let host = element.otherElements.firstMatch
            if element.hasFocus || (host.exists && host.hasFocus) { return true }
            guard element.elementType == .button, !element.identifier.isEmpty else { return false }
            return app.cells.containing(.button, identifier: element.identifier).allElementsBoundByIndex.contains(where: \.hasFocus)
        }
        func focus(_ element: XCUIElement, moving directions: [XCUIRemote.Button]) {
            XCTAssertTrue(element.waitForExistence(timeout: 10), app.debugDescription)
            for direction in directions where !focused(element) { remote.press(direction) }
            XCTAssertTrue(focused(element), "Expected remote focus on \(element.identifier) (\(element.label)).\n" + app.debugDescription)
        }
        func select(_ element: XCUIElement, moving directions: [XCUIRemote.Button]) {
            focus(element, moving: directions)
            remote.press(.select)
        }

        let down = Array(repeating: XCUIRemote.Button.down, count: 7)
        let home = element("Home")
        let libraries = element("Libraries")
        XCTAssertTrue(libraries.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<6 where !focused(home) && !focused(libraries) { remote.press(.up) }
        if !focused(libraries) { remote.press(.right) }
        XCTAssertTrue(focused(libraries), app.debugDescription)
        let library = element("catalog.library.\(stock.library)")
        if !library.waitForExistence(timeout: 2) { remote.press(.select) }
        select(library, moving: down)

        let book = element("catalog.item.\(stock.book)")
        let audiobook = element("catalog.item.\(stock.audiobook)")
        select(book, moving: down)
        let read = app.buttons["bookReader.open"].firstMatch
        let title = app.staticTexts["Peregrine Field Guide"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["detail.play"].exists, app.debugDescription)
        XCTAssertTrue(read.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(read.label, stock.bookPositionTicks > 0 ? "Resume Reading" : "Read")
        XCTAssertTrue(read.wait(for: \.hasFocus, toEqual: true, timeout: 8), "Book Details should initially focus its primary Read action.\n" + app.debugDescription)
        let openedBook = try await waitForReceipt("The ordinary viewer must browse the authorized library and open the exact EPUB.") { state in
            state.catalog.contains { $0.event == "browse" && $0.authorized && $0.status == 200 }
                && state.catalog.contains { $0.event == "details" && $0.item == stock.book && $0.authorized && $0.status == 200 }
        }
        XCTAssertFalse(openedBook.catalog.contains { ["document", "bookWrite"].contains($0.event) || $0.item == stock.privateBook })
        XCTAssertTrue(openedBook.transport.isEmpty)

        let notice = app.alerts["Books can't be read on Apple TV"].firstMatch
        let ok = notice.buttons["OK"].firstMatch
        for dismiss in [XCUIRemote.Button.menu, .select] {
            remote.press(.select)
            XCTAssertTrue(notice.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(notice.staticTexts["Open it in Moonfin on a phone, tablet or computer to read it. Audiobooks still play here."].exists,
                          app.debugDescription)
            XCTAssertTrue(ok.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
            remote.press(dismiss)
            XCTAssertTrue(notice.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(title.exists, app.debugDescription)
            XCTAssertTrue(read.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        }
        let afterNotice = try await receipt()
        XCTAssertFalse(afterNotice.catalog.contains { ["document", "bookWrite"].contains($0.event) || $0.item == stock.privateBook })
        XCTAssertTrue(afterNotice.transport.isEmpty)
        remote.press(.menu)
        XCTAssertTrue(read.waitForNonExistence(timeout: 8), app.debugDescription)
        let returnDeadline = ContinuousClock.now + .seconds(8)
        while !focused(book), ContinuousClock.now < returnDeadline { try await Task.sleep(for: .milliseconds(120)) }
        XCTAssertTrue(focused(book), "One further Back must return to the exact EPUB card.\n" + app.debugDescription)
        XCTAssertFalse(element("catalog.item.\(stock.privateBook)").exists)

        select(audiobook, moving: [.right, .right, .down, .right] + down)
        let audioPlay = app.buttons["detail.play"].firstMatch
        XCTAssertTrue(audioPlay.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(read.exists, "The audiobook should show Play instead of Read.")
        select(audioPlay, moving: [.down, .left, .right, .up] + down)
        let nowPlaying = app.staticTexts["playback.audio.title"].firstMatch
        XCTAssertTrue(nowPlaying.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertEqual(nowPlaying.label, "Peregrine Narration")
        let playing = try await waitForReceipt("Stock Jellyfin must serve the neighboring audiobook and report advancing playback.") { state in
            state.catalog.contains { $0.event == "audio" && $0.item == stock.audiobook && $0.authorized && [200, 206].contains($0.status) }
                && state.transport.contains { $0.event == "progress" && $0.item == stock.audiobook && ($0.position ?? 0) > 0 }
        }
        let starts = playing.transport.filter { $0.event == "start" }
        XCTAssertEqual(starts.count, 1)
        let start = try XCTUnwrap(starts.first)
        XCTAssertEqual(start.item, stock.audiobook)
        XCTAssertEqual(start.source, stock.audioSource)
        XCTAssertTrue(start.authorized)
        let session = try XCTUnwrap(start.session)
        remote.press(.menu)
        XCTAssertTrue(nowPlaying.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(audioPlay.waitForExistence(timeout: 8), app.debugDescription)
        let final = try await waitForReceipt("Back must report one Stop for the exact audiobook session.") { state in
            state.transport.contains { $0.event == "stop" && $0.session == session && $0.status == 204 }
        }
        XCTAssertEqual(final.transport.filter { $0.event == "stop" }.map(\.session), [session])
        XCTAssertTrue(final.transport.allSatisfy { $0.authorized && $0.item == stock.audiobook })
        XCTAssertFalse(final.catalog.contains { ["document", "bookWrite"].contains($0.event) || $0.item == stock.privateBook })
    }

    @MainActor
    func testAppleTVJellyfinComicReadExplainsAvailabilityAndRestoresFocus() async throws {
        guard let value = ProcessInfo.processInfo.environment["MOONFIN_TV_JELLYFIN_BOOK_FIXTURE"],
              let baseURL = URL(string: value), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Apple TV Jellyfin Books fixture.")
        }
        struct Receipt: Decodable {
            let libraryReads: Int
            let details: [String]
            let documentRequests: [String]
            let progressRequests: [String]
            let playbackRequests: [String]
        }
        func receipt() async throws -> Receipt {
            let (data, response) = try await URLSession.shared.data(from: baseURL.appending(path: "_fixture/tv-book-requests"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func hasFocus(_ element: XCUIElement) -> Bool {
            guard element.exists else { return false }
            let host = element.otherElements.firstMatch
            return element.hasFocus || (host.exists && host.hasFocus)
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        let home = app.descendants(matching: .any).matching(identifier: "Home").firstMatch
        let libraries = app.descendants(matching: .any).matching(identifier: "Libraries").firstMatch
        XCTAssertTrue(libraries.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<5 where !hasFocus(home) && !hasFocus(libraries) { remote.press(.up) }
        if !hasFocus(libraries) { remote.press(.right) }
        XCTAssertTrue(hasFocus(libraries), app.debugDescription)
        let books = app.cells["Books"].firstMatch
        if !books.waitForExistence(timeout: 3) { remote.press(.select) }
        XCTAssertTrue(books.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<6 where !hasFocus(books) { remote.press(.down) }
        XCTAssertTrue(hasFocus(books), app.debugDescription)
        remote.press(.select)

        let comic = app.descendants(matching: .any).matching(identifier: "catalog.item.fixture-cbz").firstMatch
        XCTAssertTrue(comic.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<6 where !hasFocus(comic) { remote.press(.down) }
        XCTAssertTrue(hasFocus(comic), app.debugDescription)
        remote.press(.select)
        let title = app.staticTexts["Orbit Comics"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 8), app.debugDescription)
        let initial = try await receipt()
        XCTAssertGreaterThan(initial.libraryReads, 0)
        XCTAssertEqual(Set(initial.details), ["fixture-cbz"])
        let read = app.buttons["bookReader.open"].firstMatch
        XCTAssertTrue(read.waitForExistence(timeout: 5), "Apple TV Books Details should expose the Read availability notice.")
        if !hasFocus(read) { remote.press(.down) }
        for _ in 0..<4 where !hasFocus(read) { remote.press(.right) }
        for _ in 0..<4 where !hasFocus(read) { remote.press(.left) }
        XCTAssertTrue(hasFocus(read), app.debugDescription)
        let focused = try await receipt()
        XCTAssertEqual(focused.documentRequests, [])
        XCTAssertEqual(focused.progressRequests, [])
        XCTAssertEqual(focused.playbackRequests, [])

        remote.press(.select)
        let notice = app.alerts["Books can't be read on Apple TV"].firstMatch
        let ok = notice.buttons["OK"].firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(notice.staticTexts["Open it in Moonfin on a phone, tablet or computer to read it. Audiobooks still play here."].exists,
                      app.debugDescription)
        XCTAssertTrue(ok.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        let opened = XCTAttachment(screenshot: app.screenshot())
        opened.name = "Apple TV Read explains device availability for an authorized CBZ"
        opened.lifetime = .keepAlways
        add(opened)

        remote.press(.menu)
        XCTAssertTrue(notice.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(title.exists, app.debugDescription)
        XCTAssertTrue(read.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        let returned = XCTAttachment(screenshot: app.screenshot())
        returned.name = "One Back restores the exact comic’s Read focus"
        returned.lifetime = .keepAlways
        add(returned)

        remote.press(.select)
        XCTAssertTrue(notice.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(ok.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(notice.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(read.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        let after = try await receipt()
        XCTAssertEqual(after.details, initial.details)
        XCTAssertEqual(after.documentRequests, [])
        XCTAssertEqual(after.progressRequests, [])
        XCTAssertEqual(after.playbackRequests, [])
    }
}
#endif
