import XCTest

#if os(iOS)
final class DownloadSelectionUITests: XCTestCase {
    @MainActor
    func testCancelsAMixedSelectionThenDeletesOnlyTheConfirmedSavedShow() {
        continueAfterFailure = false
        let app = XCUIApplication()
        // The demo creates a fresh temporary download store and copies only the bundled fixture video.
        app.launchArguments = ["--demo"]
        app.launch()
        selectTab("Search", in: app)
        saveTitle("Landfall", id: "harbor-lights-pilot", in: app)
        saveTitle("Night Watch", id: "harbor-lights-night-watch", in: app)
        saveTitle("Silent Coast", id: "silent-coast", in: app)
        openDownloadsAfterSearch(in: app)
        XCTAssertTrue(app.navigationBars["Downloads"].waitForExistence(timeout: 10), app.debugDescription)
        let show = app.buttons["downloads.series.harbor-lights"].firstMatch
        tap(show, in: app)
        XCTAssertTrue(app.buttons["downloads.item.harbor-lights-pilot"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["downloads.item.harbor-lights-night-watch"].exists, app.debugDescription)
        tap(app.navigationBars.buttons["BackButton"].firstMatch, in: app)

        tap(app.buttons["downloads.selection.start"], in: app)
        let showSelection = app.buttons["downloads.selection.series.harbor-lights"]
        let movieSelection = app.buttons["downloads.selection.item.silent-coast"]
        tap(showSelection, in: app)
        tap(movieSelection, in: app)
        let remove = app.buttons["downloads.selection.delete"]
        tap(remove, in: app)
        let confirm = app.alerts["Delete Selected Downloads"]
        XCTAssertTrue(confirm.staticTexts["Delete 3 downloaded items?"].waitForExistence(timeout: 8), app.debugDescription)
        tap(confirm.buttons["Cancel"], in: app)
        XCTAssertTrue(showSelection.isSelected)
        XCTAssertTrue(movieSelection.isSelected)

        tap(movieSelection, in: app)
        tap(remove, in: app)
        XCTAssertTrue(confirm.staticTexts["Delete 2 downloaded items?"].waitForExistence(timeout: 8), app.debugDescription)
        tap(confirm.buttons["Delete"], in: app)
        XCTAssertTrue(show.waitForNonExistence(timeout: 8), app.debugDescription)
        let savedMovie = app.buttons["downloads.item.silent-coast"]
        XCTAssertTrue(savedMovie.waitForExistence(timeout: 8), app.debugDescription)
        let storage = app.descendants(matching: .any)["downloads.storage.summary"].firstMatch
        XCTAssertTrue(storage.label.contains("1 item"), app.debugDescription)
        tap(savedMovie, in: app)
        XCTAssertTrue(app.buttons["playback.timeline.open"].waitForExistence(timeout: 8), app.debugDescription)
        let close = app.revealPlayerCloseControl()
        if !close.waitForExistence(timeout: 2) { _ = app.revealPlayerCloseControl() }
        XCTAssertTrue(close.waitForExistence(timeout: 8), app.debugDescription)
    }

    @MainActor
    func testDownloadedRowsShowOfflineMetadataQualityAndIndividualSizes() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo"]
        app.launch()
        selectTab("Search", in: app)
        saveTitle("Silent Coast", id: "silent-coast", in: app)
        saveTitle("Landfall", id: "harbor-lights-pilot", in: app)
        openDownloadsAfterSearch(in: app)

        let movie = app.buttons["downloads.item.silent-coast"].firstMatch
        XCTAssertTrue(movie.waitForExistence(timeout: 8), app.debugDescription)
        let movieText = visibleText(in: movie)
        XCTAssertTrue(movieText.contains("2025 • PG • Movie"), movieText)
        XCTAssertTrue(movieText.localizedCaseInsensitiveContains("KB"), movieText)

        let show = app.buttons["downloads.series.harbor-lights"].firstMatch
        XCTAssertTrue(show.waitForExistence(timeout: 8), app.debugDescription)
        let showText = visibleText(in: show)
        XCTAssertTrue(showText.contains("1 episode"), showText)
        XCTAssertTrue(showText.localizedCaseInsensitiveContains("KB"), showText)
        tap(show, in: app)

        let episode = app.buttons["downloads.item.harbor-lights-pilot"].firstMatch
        XCTAssertTrue(episode.waitForExistence(timeout: 8), app.debugDescription)
        let episodeText = visibleText(in: episode)
        XCTAssertTrue(episodeText.contains("S1 E1 • Original"), episodeText)
        XCTAssertTrue(episodeText.localizedCaseInsensitiveContains("KB"), episodeText)
    }

    @MainActor
    private func visibleText(in row: XCUIElement) -> String {
        ([row.label, row.value as? String ?? ""] + row.staticTexts.allElementsBoundByIndex.map(\.label))
            .joined(separator: " ")
    }

    @MainActor
    private func openDownloadsAfterSearch(in app: XCUIApplication) {
        let closeSearch = app.navigationBars["Search"].buttons["Close"].firstMatch
        if closeSearch.isHittable {
            tap(closeSearch, in: app)
        } else {
            let clear = app.searchFields.firstMatch.buttons["Clear text"].firstMatch
            if clear.isHittable { tap(clear, in: app) }
            let hideKeyboard = app.keyboards.buttons["Hide keyboard"].firstMatch
            if hideKeyboard.isHittable { tap(hideKeyboard, in: app) }
        }

        selectTab("Downloads", in: app)
    }

    @MainActor
    private func saveTitle(_ title: String, id: String, in app: XCUIApplication) {
        let search = app.searchFields.firstMatch
        tap(search, in: app)
        let clear = search.buttons["Clear text"].firstMatch
        if clear.exists {
            tap(clear, in: app)
            tap(search, in: app)
        }
        search.typeText(title)
        tap(app.buttons["catalog.item.\(id)"].firstMatch, in: app)
        let download = app.buttons["detail.download"].firstMatch
        for _ in 0..<5 where !download.isHittable { app.swipeUp() }
        tap(download, in: app)
        let closeQuickLook = app.buttons["detail.quickLook.close"].firstMatch
        let leaveTitle = closeQuickLook.exists ? closeQuickLook : app.navigationBars.buttons["BackButton"].firstMatch
        tap(leaveTitle, in: app)
    }

    @MainActor
    private func selectTab(_ name: String, in app: XCUIApplication) {
        let phoneTab = app.tabBars.buttons[name].firstMatch
        let tab = phoneTab.exists ? phoneTab : app.buttons[name].firstMatch
        for _ in 0..<4 where !tab.isHittable { app.swipeDown() }
        tap(tab, in: app)
    }

    @MainActor
    private func tap(_ element: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(element.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(element.isHittable, app.debugDescription)
        element.tap()
    }
}
#endif
