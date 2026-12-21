import XCTest

#if os(iOS)
final class CompressedComicReaderUITests: XCTestCase {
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
