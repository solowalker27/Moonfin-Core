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
