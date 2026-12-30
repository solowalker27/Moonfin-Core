#if os(iOS)
import UIKit
import XCTest

final class SettingsSearchUITests: XCTestCase {
    @MainActor
    func testSearchNavigatesToExistingPreferencesAndHidesServerOnlyResultsInDemo() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo"]
        app.launch()
        let settings = app.tabBars.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        XCTAssertFalse(app.keyboards.firstMatch.exists)

        search("resume rewind", in: app)
        tapResult("resume-rewind", in: app)
        XCTAssertTrue(app.navigationBars["Playback"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["settings.playback.resumeRewind"].firstMatch.waitForExistence(timeout: 8))
        app.navigationBars["Playback"].buttons.firstMatch.tap()

        search("wifi downloads", in: app)
        tapResult("wifi-downloads", in: app)
        XCTAssertTrue(app.navigationBars["Download Settings"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.switches["settings.downloads.wifiOnly"].firstMatch.exists)
        app.navigationBars["Download Settings"].buttons.firstMatch.tap()

        search("cover flow", in: app)
        tapResult("home-rows", in: app)
        XCTAssertTrue(app.navigationBars["Home Rows"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["settings.homeRows.style.v1"].firstMatch.exists)
        app.navigationBars["Home Rows"].buttons.firstMatch.tap()

        search("server administration", in: app)
        XCTAssertTrue(app.staticTexts["No Settings Found"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["settings.search.result.administration"].exists)
    }

    @MainActor
    func testSearchRetiresAdministrationAfterSwitchingToViewer() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_BACKUPS_FIXTURE_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run with the local administrator and viewer fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()

        func connect(_ username: String) {
            for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], username)] {
                for _ in 0..<8 where !field.isHittable { app.swipeUp() }
                XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
                field.tap()
                field.typeText(value)
            }
            app.buttons["login.signIn"].tap()
            let tab = app.tabBars.buttons["Settings"].firstMatch
            XCTAssertTrue(tab.waitForExistence(timeout: 12), app.debugDescription)
            tab.tap()
        }

        connect("admin")
        search("server dashboard", in: app)
        tapResult("administration", in: app)
        XCTAssertTrue(app.navigationBars["Server Administration"].waitForExistence(timeout: 10), app.debugDescription)
        app.navigationBars["Server Administration"].buttons.firstMatch.tap()

        let switchAccount = app.buttons["Switch or Add Account"].firstMatch
        XCTAssertTrue(switchAccount.waitForExistence(timeout: 8), app.debugDescription)
        switchAccount.tap()
        connect("viewer")
        search("server dashboard", in: app)
        XCTAssertTrue(app.staticTexts["No Settings Found"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["settings.search.result.administration"].exists)
    }

    // Flutter Settings routes preview the affected screen and preserve the saved appearance choice.
    @MainActor
    func testStockJellyfinIPadAppearancePreviewsKeepChoicesAcrossWidthsAndEntryPoints() async throws {
        let env = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_IPAD_APPEARANCE_PREVIEWS_"
        guard UIDevice.current.userInterfaceIdiom == .pad,
              let address = env[prefix + "URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let username = env[prefix + "USERNAME"], let password = env[prefix + "PASSWORD"],
              let key = env[prefix + "KEY"] else {
            throw XCTSkip("Run the stock Jellyfin Appearance fixture on a dedicated iPad.")
        }
        struct Receipt: Decodable {
            let exactTitleAnswers: Int
            let details: [String]
            let invalid: [String]
            let settingsWrites: [String]
            let playbackRequests: [String]
        }

        let device = XCUIDevice.shared
        let app = XCUIApplication()
        continueAfterFailure = false
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        device.orientation = .portrait
        app.launch()
        defer {
            app.terminate()
            device.orientation = .portrait
        }

        func until(_ predicate: @escaping () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
            let waiting = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in predicate() }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [waiting], timeout: 10), .completed, app.debugDescription, file: file, line: line)
        }
        func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            for _ in 0..<7 where !element.isHittable { app.swipeUp() }
            XCTAssertTrue(element.isHittable, app.debugDescription, file: file, line: line)
            element.tap()
        }
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func record(_ label: String, choice: XCUIElement, sample: XCUIElement) {
            let text = "\(label) app: \(app.frame), choice: \(choice.frame), preview: \(sample.frame)"
            print(text)
            let attachment = XCTAttachment(string: text)
            attachment.name = label
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], username),
                               (app.secureTextFields["login.password"], password)] {
            tap(field)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"])
        XCTAssertTrue(app.textFields["login.address"].waitForNonExistence(timeout: 12))
        let notNow = app.sheets["Save Password?"].buttons["Not Now"]
        if notNow.waitForExistence(timeout: 3) { tap(notNow) }
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        let before = try await receipt()
        device.orientation = .landscapeLeft
        until { app.frame.width > app.frame.height }
        let settingsTab = app.cells["gearshape"].firstMatch
        XCTAssertTrue(settingsTab.waitForExistence(timeout: 10), app.debugDescription)
        settingsTab.tap()

        let settings = app.navigationBars["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8), app.debugDescription)
        let detail = app.navigationBars["Detail Style"]
        let detailPreview = app.descendants(matching: .any)["settings.detailStyle.preview"].firstMatch
        let firstDetail = app.buttons["settings.detailStyle.style.classic"].firstMatch
        let quickLook = app.buttons["settings.detailStyle.style.quickLook"].firstMatch
        let modernDetail = app.buttons["settings.detailStyle.style.modern"].firstMatch
        search("detail style", in: app)
        tapResult("detail-style", in: app)
        until { detail.exists && (detailPreview.value as? String) == "Nouveau"
            && firstDetail.exists && firstDetail.frame.maxX < detailPreview.frame.minX }
        record("IPad Detail Style landscape", choice: firstDetail, sample: detailPreview)
        tap(quickLook)
        until { quickLook.isSelected && (detailPreview.value as? String) == "Quick Look" }

        device.orientation = .portrait
        until { app.frame.width < app.frame.height && detail.exists && quickLook.isSelected
            && (detailPreview.value as? String) == "Quick Look" && detailPreview.frame.maxY < firstDetail.frame.minY }
        record("IPad Detail Style portrait", choice: firstDetail, sample: detailPreview)
        tap(modernDetail)
        until { modernDetail.isSelected && (detailPreview.value as? String) == "Modern" }
        tap(detail.buttons["BackButton"].firstMatch)
        XCTAssertTrue(settings.waitForExistence(timeout: 8), app.debugDescription)
        let detailRow = app.descendants(matching: .any)["settings.detailStyle"].firstMatch
        tap(detailRow)
        until { detail.exists && modernDetail.isSelected && (detailPreview.value as? String) == "Modern" }
        tap(detail.buttons["BackButton"].firstMatch)
        XCTAssertTrue(settings.waitForExistence(timeout: 8))

        let rows = app.navigationBars["Home Rows"]
        let rowsPreview = app.descendants(matching: .any)["settings.homeRows.preview"].firstMatch
        let classicRows = app.buttons["settings.homeRows.style.v1"].firstMatch
        let modernRows = app.buttons["settings.homeRows.style.v2"].firstMatch
        let carousel = app.buttons["settings.homeRows.style.carousel"].firstMatch
        let rowsLink = app.descendants(matching: .any)["settings.homeRows"].firstMatch
        tap(rowsLink)
        until { rows.exists && (rowsPreview.value as? String) == "Classic"
            && classicRows.exists && rowsPreview.frame.maxY < classicRows.frame.minY }
        record("IPad Home Rows portrait", choice: classicRows, sample: rowsPreview)
        tap(carousel)
        until { carousel.isSelected && (rowsPreview.value as? String) == "Carousel" }

        device.orientation = .landscapeLeft
        until { app.frame.width > app.frame.height && rows.exists && carousel.isSelected
            && (rowsPreview.value as? String) == "Carousel" && classicRows.frame.maxX < rowsPreview.frame.minX }
        record("IPad Home Rows landscape", choice: classicRows, sample: rowsPreview)
        tap(modernRows)
        until { modernRows.isSelected && (rowsPreview.value as? String) == "Modern" }
        tap(rows.buttons["BackButton"].firstMatch)
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        search("cover flow", in: app)
        tapResult("home-rows", in: app)
        until { rows.exists && modernRows.isSelected && (rowsPreview.value as? String) == "Modern" }

        let final = try await receipt()
        XCTAssertEqual(final.exactTitleAnswers, before.exactTitleAnswers)
        XCTAssertEqual(final.details, before.details)
        XCTAssertTrue(final.invalid.isEmpty)
        XCTAssertTrue(final.settingsWrites.isEmpty)
        XCTAssertTrue(final.playbackRequests.isEmpty)
    }

    @MainActor
    private func search(_ term: String, in app: XCUIApplication) {
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        field.tap()
        field.typeText(term)
    }

    @MainActor
    private func tapResult(_ id: String, in app: XCUIApplication) {
        let result = app.buttons["settings.search.result.\(id)"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 8), app.debugDescription)
        result.tap()
    }
}
#endif
