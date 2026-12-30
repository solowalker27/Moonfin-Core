import XCTest

#if os(iOS)
final class DownloadStorageCapUITests: XCTestCase {
    // Flutter’s sync field table carries the quality preset, Wi-Fi flag and integer MiB limit.
    @MainActor
    func testStockJellyfinImportsAndPublishesOnlyTheActiveMobileDownloadPolicy() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_DOWNLOAD_SYNC_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let key = environment["MOONFIN_DOWNLOAD_SYNC_KEY"] else {
            throw XCTSkip("Run with the installed Moonbase download settings fixture.")
        }
        continueAfterFailure = false

        struct Receipt: Decodable {
            let writes: Int
            let accepted: Int
            let wrongScope: Int
            let mediaReads: Int
            let originalDownloads: Int
            let unrelatedPreserved: Bool
            let peerPreserved: Bool
            let savedOriginalsPreserved: Bool
            let revised: Bool
            let lostReceipt: Bool
            let mobileQuality: String
            let mobileWiFiOnly: Bool
            let mobileStorageMiB: Int
        }
        func state(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/\(action)"))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-defaultDownloadQuality", "original", "-downloadWiFiOnly", "NO", "-downloadStorageLimitMB", "0",
                               "-autoDownloadEnabled", "NO"]
        app.launch()
        defer { app.terminate() }

        func reveal(_ element: XCUIElement) {
            for _ in 0..<25 where !element.isHittable { app.swipeUp() }
            XCTAssertTrue(element.isHittable, app.debugDescription)
        }
        func signIn(_ owner: String) throws {
            let name = try XCTUnwrap(environment["MOONFIN_DOWNLOAD_SYNC_\(owner)_NAME"])
            let password = try XCTUnwrap(environment["MOONFIN_DOWNLOAD_SYNC_\(owner)_PASSWORD"])
            for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], name),
                                   (app.secureTextFields["login.password"], password)] {
                reveal(field)
                tap(field, in: app)
                if field.value as? String != value { field.typeText(value) }
            }
            let submit = app.buttons["login.signIn"].firstMatch
            reveal(submit)
            tap(submit, in: app)
            XCTAssertTrue(submit.waitForNonExistence(timeout: 15), app.debugDescription)
            XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
            let postpone = app.sheets["Save Password?"].buttons["Not Now"]
            if postpone.waitForExistence(timeout: 3) { tap(postpone, in: app) }
        }
        let quality = app.buttons["settings.downloads.defaultQuality"].firstMatch
        let wifi = app.switches["settings.downloads.wifiOnly"].firstMatch
        let limit = app.buttons["settings.downloads.storageLimit"].firstMatch
        func assertPolicy(_ qualityTitle: String, wifiOnly: Bool, storage: String) {
            for _ in 0..<5 where !quality.isHittable { app.swipeDown() }
            XCTAssertTrue(quality.isHittable, app.debugDescription)
            XCTAssertTrue(quality.label.contains(qualityTitle) || (quality.value as? String)?.contains(qualityTitle) == true,
                          quality.debugDescription)
            reveal(wifi)
            XCTAssertEqual(wifi.value as? String, wifiOnly ? "1" : "0")
            reveal(limit)
            XCTAssertEqual(selection(in: limit), storage)
        }
        func openSync() {
            let sync = app.buttons["settings.downloads.sync"].firstMatch
            reveal(sync)
            tap(sync, in: app)
            XCTAssertTrue(app.navigationBars["Download Settings Sync"].waitForExistence(timeout: 8), app.debugDescription)
        }
        func closeSync() {
            tap(app.navigationBars["Download Settings Sync"].buttons.firstMatch, in: app)
            XCTAssertTrue(app.navigationBars["Download Settings"].waitForExistence(timeout: 8), app.debugDescription)
        }

        try signIn("OWNER")
        _ = openSettings(in: app)
        assertPolicy("Original", wifiOnly: false, storage: "No Limit")
        openSync()
        tap(app.buttons["download-policy-sync.import"].firstMatch, in: app)
        XCTAssertTrue(app.staticTexts["Download settings imported from Moonbase."].waitForExistence(timeout: 8), app.debugDescription)
        closeSync()
        assertPolicy("High (1080p)", wifiOnly: false, storage: "5 GB")
        let imported = try await state()
        XCTAssertEqual(imported.writes, 0)
        XCTAssertTrue(imported.savedOriginalsPreserved)
        XCTAssertTrue(imported.peerPreserved)

        for _ in 0..<5 where !quality.isHittable { app.swipeDown() }
        choose("Mobile (360p)", in: quality, app: app)
        reveal(wifi)
        let switchControl = wifi.switches.firstMatch
        if switchControl.isHittable {
            tap(switchControl, in: app)
        } else {
            wifi.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        }
        reveal(limit)
        choose("10 GB", in: limit, app: app)
        assertPolicy("Mobile (360p)", wifiOnly: true, storage: "10 GB")
        openSync()
        let publish = app.buttons["download-policy-sync.publish"].firstMatch
        let review = app.alerts["Publish Download Settings?"]
        let syncError = app.alerts["Couldn’t Sync Downloads"]
        tap(publish, in: app)
        XCTAssertTrue(review.waitForExistence(timeout: 8), app.debugDescription)
        let raced = try await state("change-unrelated")
        XCTAssertTrue(raced.revised)
        tap(review.buttons["Publish"], in: app)
        XCTAssertTrue(syncError.staticTexts["Moonbase download settings changed. Review them again."]
            .waitForExistence(timeout: 8), app.debugDescription)
        tap(syncError.buttons["OK"], in: app)
        let declined = try await state()
        XCTAssertEqual(declined.writes, 0)
        XCTAssertTrue(declined.savedOriginalsPreserved)

        tap(publish, in: app)
        tap(review.buttons["Publish"], in: app)
        let verify = app.buttons["download-policy-sync.verify"].firstMatch
        XCTAssertTrue(syncError.waitForExistence(timeout: 8), app.debugDescription)
        tap(syncError.buttons["OK"], in: app)
        tap(verify, in: app)
        XCTAssertTrue(app.staticTexts["Download settings verified on Moonbase."].waitForExistence(timeout: 8), app.debugDescription)
        closeSync()
        assertPolicy("Mobile (360p)", wifiOnly: true, storage: "10 GB")
        let confirmation = XCTAttachment(screenshot: app.screenshot())
        confirmation.name = "The exact owner’s imported and published Mobile download transport settings"
        confirmation.lifetime = .keepAlways
        add(confirmation)

        tap(app.navigationBars["Download Settings"].buttons.firstMatch, in: app)
        let switchAccount = app.buttons["Switch or Add Account"].firstMatch
        for _ in 0..<8 where !switchAccount.isHittable { app.swipeDown() }
        tap(switchAccount, in: app)
        try signIn("PEER")
        _ = openSettings(in: app)
        assertPolicy("Original", wifiOnly: false, storage: "No Limit")
        let final = try await state()
        XCTAssertEqual(final.writes, 1)
        XCTAssertEqual(final.accepted, 1)
        XCTAssertTrue(final.lostReceipt)
        XCTAssertEqual(final.wrongScope, 0)
        XCTAssertEqual(final.originalDownloads, 2)
        XCTAssertEqual(final.mediaReads, 0)
        XCTAssertTrue(final.unrelatedPreserved)
        XCTAssertTrue(final.peerPreserved)
        XCTAssertTrue(final.savedOriginalsPreserved)
        XCTAssertEqual(final.mobileQuality, "mobile360p")
        XCTAssertTrue(final.mobileWiFiOnly)
        XCTAssertEqual(final.mobileStorageMiB, 10_240)
    }

    @MainActor
    func testStorageLimitPersistsAndCappedDemoCanStillPlayASmallSavedFile() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo"]
        app.launch()

        let limit = openSettings(in: app)
        let previousChoice = selection(in: limit)
        XCTAssertFalse(previousChoice.isEmpty)
        if previousChoice == "1 GB" { choose("No Limit", in: limit, app: app) }
        choose("1 GB", in: limit, app: app)
        XCTAssertEqual(selection(in: limit), "1 GB", app.debugDescription)
        app.terminate()
        app.launch()
        XCTAssertEqual(selection(in: openSettings(in: app)), "1 GB", app.debugDescription)

        tap(app.navigationBars.buttons["BackButton"].firstMatch, in: app)
        selectTab("Home", in: app)
        tap(app.buttons["catalog.featured"].firstMatch, in: app)
        let download = app.buttons["detail.download"].firstMatch
        for _ in 0..<5 where !download.isHittable { app.swipeUp() }
        tap(download, in: app)
        let closeQuickLook = app.buttons["detail.quickLook.close"].firstMatch
        tap(closeQuickLook.exists ? closeQuickLook : app.navigationBars.buttons["BackButton"].firstMatch, in: app)
        selectTab("Downloads", in: app)
        let saved = app.buttons["downloads.item.silent-coast"].firstMatch
        tap(saved, in: app)
        tap(app.playerCloseControl.firstMatch, in: app)

        if previousChoice != "1 GB" {
            let preference = openSettings(in: app)
            choose(previousChoice, in: preference, app: app)
            XCTAssertEqual(selection(in: preference), previousChoice, app.debugDescription)
        }
    }

    @MainActor
    private func openSettings(in app: XCUIApplication) -> XCUIElement {
        selectTab("Settings", in: app)
        let limit = app.buttons["settings.downloads.storageLimit"].firstMatch
        if !limit.exists {
            let link = app.buttons["settings.downloads"].firstMatch
            for _ in 0..<9 where !link.isHittable { app.swipeUp() }
            tap(link, in: app)
        }
        XCTAssertTrue(limit.waitForExistence(timeout: 8), app.debugDescription)
        return limit
    }

    @MainActor
    private func selection(in limit: XCUIElement) -> String {
        if let value = limit.value as? String, !value.isEmpty { return value }
        let prefix = "Storage Limit, "
        return limit.label.hasPrefix(prefix) ? String(limit.label.dropFirst(prefix.count)) : ""
    }

    @MainActor
    private func choose(_ title: String, in limit: XCUIElement, app: XCUIApplication) {
        tap(limit, in: app)
        tap(app.buttons[title].firstMatch, in: app)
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
