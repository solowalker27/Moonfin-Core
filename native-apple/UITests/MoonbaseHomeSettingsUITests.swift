import XCTest

#if os(iOS)
final class MoonbaseHomeSettingsUITests: XCTestCase {
    @MainActor
    func testMusicTimeSyncImportsAndPublishesOnlyAfterExplicitConfirmation() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_MUSIC_TIME_SYNC_URL"],
              let base = URL(string: address), base.host == "127.0.0.1" else {
            throw XCTSkip("Run with the signed Music Playback Time sync fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()

        func tap(_ control: XCUIElement, scroll: Bool = false) {
            if scroll {
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.72))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.42))
                for _ in 0..<12 where !control.isHittable { start.press(forDuration: 0.05, thenDragTo: end) }
            }
            XCTAssertTrue(control.waitForExistence(timeout: 10), app.debugDescription)
            control.tap()
        }

        signIn(to: address, in: app)
        tap(app.tabBars.buttons["Settings"].firstMatch)
        let search = app.searchFields.firstMatch
        tap(search)
        search.typeText("music playback time")
        tap(app.buttons["settings.search.result.music-playback-time"].firstMatch)
        tap(app.buttons["settings.playback.musicTime.sync"].firstMatch, scroll: true)

        let initial = try await musicSyncState(base)
        XCTAssertEqual(initial.imports, 0)
        XCTAssertTrue(initial.writes.isEmpty)
        let enable = app.switches["settings.musicTime.sync.enabled"]
        XCTAssertTrue(enable.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(enable.value as? String, "0")
        tap(enable.switches.firstMatch)
        XCTAssertEqual(enable.value as? String, "1")
        let optedIn = try await musicSyncState(base)
        XCTAssertEqual(optedIn.imports, 0)
        tap(app.buttons["settings.musicTime.sync.import"])
        XCTAssertTrue(app.staticTexts["Imported from Moonbase."].waitForExistence(timeout: 8), app.debugDescription)
        let selector = app.buttons["settings.playback.musicTime"].firstMatch
        XCTAssertTrue(selector.staticTexts["Time remaining"].waitForExistence(timeout: 8), app.debugDescription)
        tap(selector)
        tap(app.buttons["Ends at"].firstMatch)
        XCTAssertTrue(selector.staticTexts["Ends at"].waitForExistence(timeout: 8), app.debugDescription)

        let (_, armed) = try await URLSession.shared.data(from: base.appending(path: "fixture/arm-stale"))
        XCTAssertEqual((armed as? HTTPURLResponse)?.statusCode, 200)
        let publish = app.buttons["settings.musicTime.sync.publish"]
        let confirmation = app.alerts["Publish Music Playback Time?"].firstMatch
        tap(publish)
        XCTAssertTrue(confirmation.waitForExistence(timeout: 8), app.debugDescription)
        let unconfirmed = try await musicSyncState(base)
        XCTAssertTrue(unconfirmed.writes.isEmpty)
        tap(confirmation.buttons["Publish"])
        let conflict = app.alerts["Couldn’t Sync Music Playback Time"].firstMatch
        XCTAssertTrue(conflict.waitForExistence(timeout: 8), app.debugDescription)
        let stale = try await musicSyncState(base)
        XCTAssertTrue(stale.stale)
        XCTAssertTrue(stale.writes.isEmpty)
        tap(conflict.buttons["OK"])
        XCTAssertTrue(selector.staticTexts["Ends at"].exists)
        tap(publish)
        tap(confirmation.buttons["Publish"])
        XCTAssertTrue(app.staticTexts["Published to Moonbase."].waitForExistence(timeout: 8), app.debugDescription)
        let final = try await musicSyncState(base)
        XCTAssertEqual(final.writes, [["musicPlaybackTimeDisplay": "endsAt"]])
        XCTAssertTrue(final.preserved)
    }

    @MainActor
    func testVideoTimelineSyncImportsLabelsAndPublishesOnlyConfirmedDifferences() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_VIDEO_TIME_SYNC_URL"],
              let base = URL(string: address), base.host == "127.0.0.1" else {
            throw XCTSkip("Run with the signed Video Timeline sync fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()

        func tap(_ control: XCUIElement, scrolling: Bool = false) {
            if scrolling {
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.76))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.47))
                for _ in 0..<10 where !control.isHittable { start.press(forDuration: 0.08, thenDragTo: end) }
            }
            XCTAssertTrue(control.waitForExistence(timeout: 8), app.debugDescription)
            control.tap()
        }

        func enable(_ toggle: XCUIElement) {
            XCTAssertTrue(toggle.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(toggle.value as? String, "0")
            let inner = toggle.switches.firstMatch
            if inner.exists && inner.isHittable { inner.tap() }
            else { toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap() }
            let on = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: toggle)
            XCTAssertEqual(XCTWaiter.wait(for: [on], timeout: 5), .completed, app.debugDescription)
        }

        func fixtureState() async throws -> VideoSyncState {
            let (data, response) = try await URLSession.shared.data(from: base.appending(path: "fixture/state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(VideoSyncState.self, from: data)
        }

        signIn(to: address, in: app)
        tap(app.tabBars.buttons["Settings"].firstMatch)
        let search = app.searchFields.firstMatch
        tap(search)
        search.typeText("video timeline")
        tap(app.buttons["settings.search.result.video-timeline"].firstMatch)
        let overlay = app.switches["settings.videoTimeline.enabled"]
        enable(overlay)
        let sync = app.buttons["settings.videoTimeline.sync"].firstMatch
        tap(sync, scrolling: true)
        let initial = try await fixtureState()
        XCTAssertEqual(initial.resolvedReads, 0)
        XCTAssertTrue(initial.writes.isEmpty)

        enable(app.switches["settings.videoTimeline.sync.enabled"])
        let optedIn = try await fixtureState()
        XCTAssertEqual(optedIn.resolvedReads, 0)
        tap(app.buttons["settings.videoTimeline.sync.import"])
        XCTAssertTrue(app.staticTexts["Imported from Moonbase."].waitForExistence(timeout: 8), app.debugDescription)
        tap(app.navigationBars["Video Timeline Sync"].buttons.firstMatch)
        for _ in 0..<5 where !overlay.isHittable { app.swipeDown() }
        XCTAssertEqual(overlay.value as? String, "1")
        let center = app.buttons["settings.videoTimeline.aboveCenter"]
        let right = app.buttons["settings.videoTimeline.belowRight"]
        XCTAssertTrue(center.staticTexts["Time"].exists)
        for _ in 0..<5 where !right.isHittable { app.swipeUp() }
        XCTAssertTrue(right.staticTexts["Time remaining"].exists, app.debugDescription)
        tap(right)
        tap(app.buttons["Ends at"].firstMatch)
        XCTAssertTrue(right.staticTexts["Ends at"].exists)
        tap(sync, scrolling: true)

        let publish = app.buttons["settings.videoTimeline.sync.publish"]
        let confirmation = app.alerts["Publish Video Timeline Labels?"].firstMatch
        tap(publish)
        XCTAssertTrue(confirmation.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(confirmation.staticTexts["Below bar, right · Ends at"].exists, app.debugDescription)
        let unconfirmed = try await fixtureState()
        XCTAssertTrue(unconfirmed.writes.isEmpty)
        let (_, armed) = try await URLSession.shared.data(from: base.appending(path: "fixture/arm-stale"))
        XCTAssertEqual((armed as? HTTPURLResponse)?.statusCode, 200)
        tap(confirmation.buttons["Publish"])
        let conflict = app.alerts["Couldn’t Sync Video Timeline Labels"].firstMatch
        XCTAssertTrue(conflict.waitForExistence(timeout: 8), app.debugDescription)
        let stale = try await fixtureState()
        XCTAssertTrue(stale.stale)
        XCTAssertTrue(stale.writes.isEmpty)
        tap(conflict.buttons["OK"])
        tap(publish)
        tap(confirmation.buttons["Publish"])
        XCTAssertTrue(app.staticTexts["Published to Moonbase."].waitForExistence(timeout: 8), app.debugDescription)
        let final = try await fixtureState()
        XCTAssertEqual(final.writes, [["playbackTimeBelowRight": "endsAt"]])
        XCTAssertTrue(final.preserved)

        tap(publish)
        XCTAssertTrue(app.staticTexts["No supported label changes to publish."].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(confirmation.exists)
        let repeated = try await fixtureState()
        XCTAssertEqual(repeated.writes, final.writes)
    }

    private struct VideoSyncState: Decodable {
        let resolvedReads: Int
        let stale: Bool
        let writes: [[String: String]]
        let preserved: Bool
    }

    private struct MusicSyncState: Decodable {
        let imports: Int
        let stale: Bool
        let writes: [[String: String]]
        let preserved: Bool
    }

    private func musicSyncState(_ base: URL) async throws -> MusicSyncState {
        let (data, response) = try await URLSession.shared.data(from: base.appending(path: "fixture/state"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        return try JSONDecoder().decode(MusicSyncState.self, from: data)
    }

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

        signIn(to: address, in: app)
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

        signIn(to: address, in: app)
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

        signIn(to: address, in: app)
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

    @MainActor
    func testLinkedRowEditConfirmsExactReadbackAndUnlinkedEditsStayLocal() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_HOME_ROW_EDIT_URL"],
              let base = URL(string: address), base.host == "127.0.0.1" else {
            throw XCTSkip("Run with the signed Moonbase linked row edit fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()

        func tap(_ element: XCUIElement, scrolling: Bool = false) {
            if scrolling {
                let form = app.collectionViews.containing(.switch, identifier: "home.activity.merge").firstMatch
                let bounds = form.exists ? form.frame : app.frame
                let viewport = bounds.insetBy(dx: 18, dy: 28)
                let origin = app.coordinate(withNormalizedOffset: .zero)
                let x = bounds.minX - app.frame.minX + bounds.width * 0.60
                let y = bounds.minY - app.frame.minY
                let start = origin.withOffset(CGVector(dx: x, dy: y + bounds.height * 0.78))
                let end = origin.withOffset(CGVector(dx: x, dy: y + bounds.height * 0.41))
                for _ in 0..<12 {
                    if element.exists, viewport.contains(CGPoint(x: element.frame.midX, y: element.frame.midY)) { break }
                    start.press(forDuration: 0.08, thenDragTo: end)
                }
            }
            XCTAssertTrue(element.waitForExistence(timeout: 10), app.debugDescription)
            element.tap()
        }

        func enterTitle(_ title: String, replacing old: String = "") {
            let name = app.textFields["home.external-rows.title"]
            tap(name)
            if !old.isEmpty {
                name.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
                name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count))
            }
            name.typeText(title)
            XCTAssertEqual(name.value as? String, title)
        }

        func savedRow(_ title: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        }

        func arm(_ action: String) async throws {
            let (_, response) = try await URLSession.shared.data(from: base.appending(path: "fixture/" + action))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        }

        func state() async throws -> LinkedEditState {
            let (data, response) = try await URLSession.shared.data(from: base.appending(path: "fixture/state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(LinkedEditState.self, from: data)
        }

        signIn(to: address, in: app)
        tap(app.buttons["home.options"])
        tap(app.buttons["Edit Home"])
        tap(app.buttons["home.external-rows.manage"], scrolling: true)
        tap(app.buttons["home.external-rows.sync"])
        XCTAssertTrue(app.staticTexts["Imported 1 row."].waitForExistence(timeout: 10), app.debugDescription)
        let save = app.buttons["home.external-rows.save"]
        let confirm = app.alerts["Save Row to Moonbase?"]
        let failure = app.alerts["Couldn’t Save Moonbase Row"]
        tap(savedRow("Server Picks"))
        enterTitle("Phone Updated Picks", replacing: "Server Picks")
        tap(save)

        // Flutter's validated edit keeps the stable plugin section, position and enabled state.
        XCTAssertTrue(confirm.waitForExistence(timeout: 8), app.debugDescription)
        let pending = try await state()
        XCTAssertEqual(pending.writes, 0)
        XCTAssertEqual(pending.title, "Server Picks")
        try await arm("race")
        tap(confirm.buttons["Save to Moonbase"])
        XCTAssertTrue(failure.waitForExistence(timeout: 8), app.debugDescription)
        let raced = try await state()
        XCTAssertEqual(raced.writes, 0)
        XCTAssertEqual(raced.title, "Changed Elsewhere")
        tap(failure.buttons["OK"])
        XCTAssertTrue(app.navigationBars["Edit External Row"].exists)

        try await arm("restore-and-revoke")
        tap(save)
        tap(confirm.buttons["Save to Moonbase"])
        XCTAssertTrue(failure.waitForExistence(timeout: 8), app.debugDescription)
        let revoked = try await state()
        XCTAssertTrue(revoked.revoked)
        XCTAssertEqual(revoked.writes, 0)
        tap(failure.buttons["OK"])
        tap(app.navigationBars["Edit External Row"].buttons.firstMatch)
        XCTAssertTrue(savedRow("Server Picks").waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(savedRow("Phone Updated Picks").exists)

        tap(savedRow("Server Picks"))
        enterTitle("Phone Updated Picks", replacing: "Server Picks")
        try await arm("lose-receipt")
        tap(save)
        tap(confirm.buttons["Save to Moonbase"])
        XCTAssertTrue(failure.waitForExistence(timeout: 8), app.debugDescription)
        let lost = try await state()
        XCTAssertTrue(lost.lostReceipt)
        XCTAssertEqual(lost.writes, 1)
        XCTAssertTrue(lost.preserved)
        tap(failure.buttons["OK"])
        XCTAssertTrue(app.navigationBars["Edit External Row"].exists)
        tap(save)
        tap(confirm.buttons["Save to Moonbase"])
        XCTAssertTrue(savedRow("Phone Updated Picks").waitForExistence(timeout: 8), app.debugDescription)
        let confirmed = try await state()
        XCTAssertEqual(confirmed.writes, 1)
        XCTAssertEqual(confirmed.title, "Phone Updated Picks")
        XCTAssertTrue(confirmed.preserved)

        tap(app.buttons["home.external-rows.add"])
        enterTitle("Local Picks")
        let reference = app.textFields["home.external-rows.reference"]
        tap(reference)
        reference.typeText("55")
        tap(save)
        tap(savedRow("Local Picks"))
        enterTitle("Local Changed Picks", replacing: "Local Picks")
        tap(save)
        XCTAssertTrue(savedRow("Local Changed Picks").waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(confirm.exists)
        let local = try await state()
        XCTAssertEqual(local.writes, 1)
        XCTAssertTrue(local.preserved)
    }

    @MainActor
    func testSyncAdoptsAnOwnedPeerEditAndKeepsTheLocalOverride() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_HOME_ROW_PEER_URL"],
              let base = URL(string: address), base.host == "127.0.0.1" else {
            throw XCTSkip("Run with the signed Moonbase peer Home row fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()

        func tap(_ element: XCUIElement, scroll: Bool = false) {
            if scroll {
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

        func savedRow(_ title: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        }

        func changePeer(_ path: String) async throws {
            let (_, reply) = try await URLSession.shared.data(from: base.appending(path: "fixture/" + path))
            XCTAssertEqual((reply as? HTTPURLResponse)?.statusCode, 200)
        }

        func expectRead(_ count: Int) async throws {
            for _ in 0..<40 {
                let (data, reply) = try await URLSession.shared.data(from: base.appending(path: "fixture/state"))
                XCTAssertEqual((reply as? HTTPURLResponse)?.statusCode, 200)
                let state = try JSONDecoder().decode([String: Int].self, from: data)
                XCTAssertEqual(state["writes"], 0)
                if let reads = state["reads"], reads >= count { return }
                try await Task.sleep(for: .milliseconds(150))
            }
            XCTFail("The fixture did not see the authorized resolved profile read.")
        }

        signIn(to: address, in: app)
        tap(app.buttons["home.options"])
        tap(app.buttons["Edit Home"])
        tap(app.buttons["home.external-rows.manage"], scroll: true)
        let sync = app.buttons["home.external-rows.sync"]
        let upToDate = app.staticTexts["External rows are up to date."]
        tap(sync)
        XCTAssertTrue(app.staticTexts["Imported 1 row."].waitForExistence(timeout: 8), app.debugDescription)
        let original = savedRow("Server Picks")
        XCTAssertTrue(original.exists, app.debugDescription)
        let localID = original.identifier
        XCTAssertTrue(localID.hasPrefix("home.external-rows.saved."))

        try await changePeer("peer-with-mismatch")
        tap(sync)
        try await expectRead(2)
        XCTAssertTrue(upToDate.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(original.exists, app.debugDescription)
        XCTAssertFalse(savedRow("Unconfirmed Picks").exists)

        try await changePeer("confirm-peer")
        tap(sync)
        try await expectRead(3)
        let peer = savedRow("From Other iPhone")
        XCTAssertTrue(peer.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(peer.identifier, localID)
        tap(peer)
        let reference = app.textFields["home.external-rows.reference"]
        XCTAssertTrue(reference.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(reference.value as? String, "26")

        let name = app.textFields["home.external-rows.title"]
        tap(name)
        name.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "From Other iPhone".count))
        name.typeText("Local Override Picks")
        tap(app.buttons["home.external-rows.save"])
        let confirm = app.alerts["Save Row to Moonbase?"]
        tap(confirm.buttons["Save on This Device"])
        let local = savedRow("Local Override Picks")
        XCTAssertTrue(local.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(local.identifier, localID)

        try await changePeer("another-peer")
        tap(sync)
        try await expectRead(4)
        XCTAssertTrue(upToDate.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(local.exists)
        XCTAssertFalse(savedRow("Later Peer Picks").exists)
    }

    @MainActor
    func testLinkedVisibilityIsLocalUntilExplicitlyPublishedAndCanRecoverReadback() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_HOME_ROW_VISIBILITY_URL"],
              let base = URL(string: address), base.host == "127.0.0.1" else {
            throw XCTSkip("Run with the signed Moonbase row visibility fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()

        var homeFormBounds: CGRect?

        func tap(_ element: XCUIElement, scrolling: Bool = false, towardTop: Bool = false) {
            if scrolling {
                let form: CGRect
                if app.navigationBars["Edit External Row"].exists {
                    let editor = app.collectionViews.containing(.textField, identifier: "home.external-rows.title").firstMatch
                    form = editor.exists ? editor.frame : homeFormBounds ?? app.frame
                } else if let homeFormBounds {
                    form = homeFormBounds
                } else {
                    let editor = app.collectionViews.containing(.switch, identifier: "home.activity.merge").firstMatch
                    form = editor.exists ? editor.frame : app.frame
                    homeFormBounds = form
                }
                let viewport = form.insetBy(dx: 12, dy: 28)
                let origin = app.coordinate(withNormalizedOffset: .zero)
                let x = form.minX + form.width * 0.6 - app.frame.minX
                let upper = origin.withOffset(CGVector(dx: x, dy: form.minY + form.height * 0.34 - app.frame.minY))
                let lower = origin.withOffset(CGVector(dx: x, dy: form.minY + form.height * 0.76 - app.frame.minY))
                for _ in 0..<16 {
                    if element.exists, viewport.contains(CGPoint(x: element.frame.midX, y: element.frame.midY)) { break }
                    if towardTop { upper.press(forDuration: 0.08, thenDragTo: lower) }
                    else { lower.press(forDuration: 0.08, thenDragTo: upper) }
                }
            }
            XCTAssertTrue(element.waitForExistence(timeout: 10), app.debugDescription)
            let toggle = element.switches.firstMatch
            if element.elementType == .switch, toggle.exists, toggle.isHittable { toggle.tap() }
            else { element.tap() }
        }

        func arm(_ action: String) async throws {
            let (_, response) = try await URLSession.shared.data(from: base.appending(path: "fixture/" + action))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        }

        func state() async throws -> VisibilityState {
            let (data, response) = try await URLSession.shared.data(from: base.appending(path: "fixture/state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(VisibilityState.self, from: data)
        }

        let baseline = try await state()
        let initiallyVisible = baseline.enabled ?? true
        let publishVisible = !initiallyVisible
        signIn(to: address, in: app)
        tap(app.buttons["home.options"])
        tap(app.buttons["Edit Home"])
        XCTAssertTrue(app.navigationBars["Edit Home"].waitForExistence(timeout: 8), app.debugDescription)
        let manage = app.buttons["home.external-rows.manage"]
        tap(manage, scrolling: true)
        tap(app.buttons["home.external-rows.sync"])
        XCTAssertTrue(app.staticTexts["Imported 1 row."].waitForExistence(timeout: 10), app.debugDescription)
        let saved = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Server Picks")).firstMatch
        XCTAssertTrue(saved.exists, app.debugDescription)
        let uuid = try XCTUnwrap(saved.identifier.split(separator: ".").last)
        let toggle = app.switches["home.row.external-chart:custom:" + uuid]
        let editorBack = app.navigationBars["Edit External Row"].buttons.firstMatch
        let listBack = app.navigationBars["External Rows"].buttons.firstMatch
        tap(listBack)
        tap(toggle, scrolling: true)
        XCTAssertEqual(toggle.value as? String, publishVisible ? "1" : "0")
        let local = try await state()
        XCTAssertEqual(local.writes, 0)
        XCTAssertEqual(local.enabled, baseline.enabled)

        tap(manage, scrolling: true, towardTop: true)
        tap(saved)
        XCTAssertTrue(app.navigationBars["Edit External Row"].waitForExistence(timeout: 8), app.debugDescription)
        let publish = app.buttons["home.external-rows.visibility.publish"]
        let confirm = app.alerts["Publish Row Visibility?"]
        let failed = app.alerts["Couldn’t Publish Row Visibility"]
        tap(publish, scrolling: true)
        XCTAssertTrue(confirm.waitForExistence(timeout: 8), app.debugDescription)
        let message = publishVisible ? "Show this row in your Moonbase Home profile." :
            "Hide this row in your Moonbase Home profile."
        XCTAssertTrue(confirm.staticTexts[message].exists)
        let pending = try await state()
        XCTAssertEqual(pending.writes, 0)
        try await arm("race")
        tap(confirm.buttons["Publish"])
        XCTAssertTrue(failed.waitForExistence(timeout: 8), app.debugDescription)
        let raced = try await state()
        XCTAssertEqual(raced.writes, 0)
        XCTAssertEqual(raced.title, "Changed Elsewhere")
        XCTAssertEqual(raced.enabled, baseline.enabled)
        tap(failed.buttons["OK"])

        try await arm("restore")
        try await arm("lose-receipt")
        tap(publish)
        tap(confirm.buttons["Publish"])
        XCTAssertTrue(failed.waitForExistence(timeout: 8), app.debugDescription)
        let lost = try await state()
        XCTAssertTrue(lost.lostReceipt)
        XCTAssertEqual(lost.writes, 1)
        XCTAssertTrue(lost.preserved)
        tap(failed.buttons["OK"])
        tap(publish)
        tap(confirm.buttons["Publish"])
        XCTAssertTrue(app.staticTexts["Visibility published to Moonbase."].waitForExistence(timeout: 8), app.debugDescription)
        let confirmed = try await state()
        XCTAssertEqual(confirmed.writes, 1)
        XCTAssertEqual(confirmed.enabled, publishVisible)
        XCTAssertTrue(confirmed.preserved)

        tap(editorBack)
        tap(listBack)
        tap(toggle, scrolling: true)
        XCTAssertEqual(toggle.value as? String, initiallyVisible ? "1" : "0")
        let unpublished = try await state()
        XCTAssertEqual(unpublished.writes, 1)
        XCTAssertEqual(unpublished.enabled, publishVisible)
    }

    @MainActor
    func testLinkedOrderRemainsLocalUntilConfirmedAndRecoversWithoutASecondPost() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_HOME_ROW_ORDER_URL"],
              let base = URL(string: address), base.host == "127.0.0.1" else {
            throw XCTSkip("Run with the signed Moonbase linked row order fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        var homeForm: CGRect?

        func tap(_ element: XCUIElement, scrolling: Bool = false, towardTop: Bool = false) {
            if scrolling {
                let form: CGRect
                if let homeForm {
                    form = homeForm
                } else {
                    let collection = app.collectionViews.containing(.switch, identifier: "home.activity.merge").firstMatch
                    form = collection.exists ? collection.frame : app.frame
                    homeForm = form
                }
                let viewport = form.insetBy(dx: 12, dy: 28)
                let origin = app.coordinate(withNormalizedOffset: .zero)
                let x = form.minX + form.width * 0.6 - app.frame.minX
                let upper = origin.withOffset(CGVector(dx: x, dy: form.minY + form.height * 0.36 - app.frame.minY))
                let lower = origin.withOffset(CGVector(dx: x, dy: form.minY + form.height * 0.78 - app.frame.minY))
                for _ in 0..<16 {
                    if element.exists, viewport.contains(CGPoint(x: element.frame.midX, y: element.frame.midY)) { break }
                    if towardTop { upper.press(forDuration: 0.08, thenDragTo: lower) }
                    else { lower.press(forDuration: 0.08, thenDragTo: upper) }
                }
            }
            XCTAssertTrue(element.waitForExistence(timeout: 10), app.debugDescription)
            element.tap()
        }

        func arm(_ action: String) async throws {
            let (_, response) = try await URLSession.shared.data(from: base.appending(path: "fixture/" + action))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        }

        func state() async throws -> LinkedOrderState {
            let (data, response) = try await URLSession.shared.data(from: base.appending(path: "fixture/state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(LinkedOrderState.self, from: data)
        }

        func saved(_ title: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        }

        signIn(to: address, in: app)
        tap(app.buttons["home.options"])
        tap(app.buttons["Edit Home"])
        XCTAssertTrue(app.navigationBars["Edit Home"].waitForExistence(timeout: 8), app.debugDescription)
        let manage = app.buttons["home.external-rows.manage"]
        tap(manage, scrolling: true)
        tap(app.buttons["home.external-rows.sync"])
        XCTAssertTrue(app.staticTexts["Imported 3 rows."].waitForExistence(timeout: 10), app.debugDescription)
        let alpha = saved("Alpha Picks")
        let beta = saved("Beta Picks")
        XCTAssertTrue(alpha.exists && beta.exists, app.debugDescription)
        let alphaID = try XCTUnwrap(alpha.identifier.split(separator: ".").last)
        let betaID = try XCTUnwrap(beta.identifier.split(separator: ".").last)
        let alphaToggleID = "home.row.external-chart:custom:" + alphaID
        let betaToggleID = "home.row.external-chart:custom:" + betaID

        tap(app.navigationBars["External Rows"].buttons.firstMatch)
        let moveUp = app.cells.containing(.switch, identifier: betaToggleID).buttons["Move Up"].firstMatch
        tap(moveUp, scrolling: true)
        let alphaToggle = app.switches[alphaToggleID]
        let betaToggle = app.switches[betaToggleID]
        XCTAssertTrue(alphaToggle.exists && betaToggle.exists, app.debugDescription)
        XCTAssertLessThan(betaToggle.frame.minY, alphaToggle.frame.minY)
        let local = try await state()
        XCTAssertEqual(local.writes, 0)
        XCTAssertEqual(local.linkedOrder, ["Custom_Row_170", "Custom_Row_171", "Custom_Row_172"])
        tap(manage, scrolling: true, towardTop: true)

        let publish = app.buttons["home.external-rows.order.publish"]
        let confirm = app.alerts["Publish Linked Row Order?"]
        let failed = app.alerts["Couldn’t Publish Linked Row Order"]
        tap(publish)
        XCTAssertTrue(confirm.waitForExistence(timeout: 8), app.debugDescription)
        let preview = confirm.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: "\n")
        let previewBeta = try XCTUnwrap(preview.range(of: "Beta Picks"))
        let previewAlpha = try XCTUnwrap(preview.range(of: "Alpha Picks"))
        XCTAssertLessThan(previewBeta.lowerBound, previewAlpha.lowerBound)
        XCTAssertFalse(preview.contains("Disabled Picks"))
        let unconfirmed = try await state()
        XCTAssertEqual(unconfirmed.writes, 0)
        try await arm("race")
        tap(confirm.buttons["Publish"])
        XCTAssertTrue(failed.waitForExistence(timeout: 8), app.debugDescription)
        let raced = try await state()
        XCTAssertEqual(raced.writes, 0)
        XCTAssertTrue(raced.raced)
        tap(failed.buttons["OK"])

        try await arm("restore")
        try await arm("lose-receipt")
        tap(publish)
        tap(confirm.buttons["Publish"])
        XCTAssertTrue(failed.waitForExistence(timeout: 8), app.debugDescription)
        let interrupted = try await state()
        XCTAssertEqual(interrupted.writes, 1)
        XCTAssertTrue(interrupted.lostReceipt)
        XCTAssertTrue(interrupted.preserved)
        tap(failed.buttons["OK"])

        tap(publish)
        tap(confirm.buttons["Publish"])
        XCTAssertTrue(app.staticTexts["Linked row order published to Moonbase."].waitForExistence(timeout: 8), app.debugDescription)
        let confirmed = try await state()
        XCTAssertEqual(confirmed.writes, 1)
        XCTAssertEqual(confirmed.linkedOrder, ["Custom_Row_171", "Custom_Row_170", "Custom_Row_172"])
        XCTAssertTrue(confirmed.preserved)
    }

    @MainActor
    func testSyncReceivesCompletePeerOrderAndPreservesTheLocalMove() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_HOME_ROW_PEER_ORDER_URL"],
              let base = URL(string: address), base.host == "127.0.0.1" else {
            throw XCTSkip("Run with the signed Moonbase receiving-order fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        var homeForm: CGRect?

        func scrollIntoView(_ element: XCUIElement, towardTop: Bool = false) {
            let form: CGRect
            if let homeForm {
                form = homeForm
            } else {
                let collection = app.collectionViews.containing(.switch, identifier: "home.activity.merge").firstMatch
                form = collection.exists ? collection.frame : app.frame
                homeForm = form
            }
            let viewport = form.insetBy(dx: 12, dy: 28)
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let x = form.minX + form.width * 0.6 - app.frame.minX
            let upper = origin.withOffset(CGVector(dx: x, dy: form.minY + form.height * 0.36 - app.frame.minY))
            let lower = origin.withOffset(CGVector(dx: x, dy: form.minY + form.height * 0.78 - app.frame.minY))
            for _ in 0..<16 {
                if element.exists, viewport.contains(CGPoint(x: element.frame.midX, y: element.frame.midY)) { break }
                if towardTop { upper.press(forDuration: 0.08, thenDragTo: lower) }
                else { lower.press(forDuration: 0.08, thenDragTo: upper) }
            }
        }

        func tap(_ element: XCUIElement, scrolling: Bool = false, towardTop: Bool = false) {
            if scrolling { scrollIntoView(element, towardTop: towardTop) }
            XCTAssertTrue(element.waitForExistence(timeout: 10), app.debugDescription)
            element.tap()
        }

        func changePeer(_ path: String) async throws {
            let (_, response) = try await URLSession.shared.data(from: base.appending(path: "fixture/" + path))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        }

        func expectRead(_ count: Int) async throws {
            for _ in 0..<40 {
                let (data, response) = try await URLSession.shared.data(from: base.appending(path: "fixture/state"))
                XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
                let state = try JSONDecoder().decode([String: Int].self, from: data)
                XCTAssertEqual(state["writes"], 0)
                if let reads = state["reads"], reads >= count { return }
                try await Task.sleep(for: .milliseconds(150))
            }
            XCTFail("The fixture did not receive the expected authorized resolved read.")
        }

        func saved(_ title: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        }

        func assertOrder(_ elements: [XCUIElement]) {
            for element in elements { XCTAssertTrue(element.exists, app.debugDescription) }
            let positions = elements.map { $0.frame.minY }
            XCTAssertEqual(positions, positions.sorted(), app.debugDescription)
            XCTAssertEqual(Set(positions).count, elements.count, app.debugDescription)
        }

        signIn(to: address, in: app)
        tap(app.buttons["home.options"])
        tap(app.buttons["Edit Home"])
        XCTAssertTrue(app.navigationBars["Edit Home"].waitForExistence(timeout: 8), app.debugDescription)
        let manage = app.buttons["home.external-rows.manage"]
        tap(manage, scrolling: true)
        let sync = app.buttons["home.external-rows.sync"]
        let inSync = app.staticTexts["External rows are up to date."]
        tap(sync)
        XCTAssertTrue(app.staticTexts["Imported 4 rows."].waitForExistence(timeout: 10), app.debugDescription)
        let alpha = saved("Alpha Picks")
        let beta = saved("Beta Picks")
        let gamma = saved("Gamma Picks")
        assertOrder([alpha, beta, gamma])
        let originalAlpha = alpha.identifier
        let originalBeta = beta.identifier
        let originalGamma = gamma.identifier

        try await changePeer("partial")
        tap(sync)
        try await expectRead(2)
        XCTAssertTrue(inSync.waitForExistence(timeout: 8), app.debugDescription)
        assertOrder([alpha, beta, gamma])

        try await changePeer("verified")
        tap(sync)
        try await expectRead(3)
        XCTAssertTrue(app.staticTexts["Linked row order imported from Moonbase."].waitForExistence(timeout: 8), app.debugDescription)
        assertOrder([beta, alpha, gamma])
        XCTAssertEqual(alpha.identifier, originalAlpha)
        XCTAssertEqual(beta.identifier, originalBeta)
        XCTAssertEqual(gamma.identifier, originalGamma)

        let alphaID = try XCTUnwrap(originalAlpha.split(separator: ".").last)
        let betaID = try XCTUnwrap(originalBeta.split(separator: ".").last)
        let gammaID = try XCTUnwrap(originalGamma.split(separator: ".").last)
        let alphaToggleID = "home.row.external-chart:custom:" + alphaID
        let betaToggleID = "home.row.external-chart:custom:" + betaID
        let gammaToggleID = "home.row.external-chart:custom:" + gammaID
        let alphaToggle = app.switches[alphaToggleID]
        let betaToggle = app.switches[betaToggleID]
        let gammaToggle = app.switches[gammaToggleID]
        let listBack = app.navigationBars["External Rows"].buttons.firstMatch
        tap(listBack)
        let alphaCell = app.cells.containing(.switch, identifier: alphaToggleID)
        let move = alphaCell.buttons["Move Up"].firstMatch
        let gammaMarker = app.cells.containing(.switch, identifier: gammaToggleID).buttons["Move Up"].firstMatch
        tap(move, scrolling: true)
        scrollIntoView(gammaMarker)
        assertOrder([alphaToggle, betaToggle, gammaToggle])

        try await changePeer("another")
        tap(manage, scrolling: true, towardTop: true)
        tap(sync)
        try await expectRead(4)
        XCTAssertTrue(inSync.waitForExistence(timeout: 8), app.debugDescription)
        tap(listBack)
        scrollIntoView(gammaMarker)
        XCTAssertTrue(gammaMarker.exists, app.debugDescription)
        assertOrder([alphaToggle, betaToggle, gammaToggle])
    }

    @MainActor
    func testMixedOrderPublishesOwnedGenresAndLinkedRowWhileKeepingInheritedStudios() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_HOME_ROW_MIXED_ORDER_URL"],
              let base = URL(string: address), base.host == "127.0.0.1" else {
            throw XCTSkip("Run with the signed Moonbase mixed-order fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        var homeForm: CGRect?

        func tap(_ element: XCUIElement, scrolling: Bool = false, towardTop: Bool = false) {
            if scrolling {
                let form: CGRect
                if let homeForm {
                    form = homeForm
                } else {
                    let collection = app.collectionViews.containing(.switch, identifier: "home.activity.merge").firstMatch
                    form = collection.exists ? collection.frame : app.frame
                    homeForm = form
                }
                let viewport = form.insetBy(dx: 12, dy: 28)
                let origin = app.coordinate(withNormalizedOffset: .zero)
                let x = form.minX + form.width * 0.6 - app.frame.minX
                let upper = origin.withOffset(CGVector(dx: x, dy: form.minY + form.height * 0.36 - app.frame.minY))
                let lower = origin.withOffset(CGVector(dx: x, dy: form.minY + form.height * 0.78 - app.frame.minY))
                for _ in 0..<16 {
                    if element.exists, viewport.contains(CGPoint(x: element.frame.midX, y: element.frame.midY)) { break }
                    if towardTop { upper.press(forDuration: 0.08, thenDragTo: lower) }
                    else { lower.press(forDuration: 0.08, thenDragTo: upper) }
                }
            }
            XCTAssertTrue(element.waitForExistence(timeout: 10), app.debugDescription)
            let toggle = element.switches.firstMatch
            if element.elementType == .switch, toggle.exists, toggle.isHittable { toggle.tap() }
            else { element.tap() }
        }

        func changeFixture(_ path: String) async throws {
            let (_, response) = try await URLSession.shared.data(from: base.appending(path: "fixture/" + path))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        }

        func state() async throws -> MixedOrderState {
            let (data, response) = try await URLSession.shared.data(from: base.appending(path: "fixture/state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(MixedOrderState.self, from: data)
        }

        signIn(to: address, in: app)
        tap(app.buttons["home.options"])
        tap(app.buttons["Edit Home"])
        XCTAssertTrue(app.navigationBars["Edit Home"].waitForExistence(timeout: 8), app.debugDescription)
        let manage = app.buttons["home.external-rows.manage"]
        tap(manage, scrolling: true)
        tap(app.buttons["home.external-rows.sync"])
        XCTAssertTrue(app.staticTexts["Imported 2 rows."].waitForExistence(timeout: 10), app.debugDescription)
        tap(app.navigationBars["External Rows"].buttons.firstMatch)
        let genres = app.switches["home.row.builtin:genres"]
        let studios = app.switches["home.row.builtin:studios"]
        tap(genres, scrolling: true)
        tap(studios, scrolling: true)
        XCTAssertEqual(genres.value as? String, "1")
        XCTAssertEqual(studios.value as? String, "1")
        let local = try await state()
        XCTAssertEqual(local.writes, 0)
        XCTAssertEqual(local.order, ["Custom_Row_170", "genres", "Custom_Row_172"])
        tap(manage, scrolling: true, towardTop: true)

        let publish = app.buttons["home.external-rows.mixed-order.publish"]
        let confirm = app.alerts["Publish Home Row Order?"]
        let failure = app.alerts["Couldn’t Publish Home Row Order"]
        tap(publish)
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), app.debugDescription)
        let preview = confirm.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: "\n")
        let genrePreview = try XCTUnwrap(preview.range(of: "Genres"))
        let alphaPreview = try XCTUnwrap(preview.range(of: "Alpha Picks"))
        XCTAssertLessThan(genrePreview.lowerBound, alphaPreview.lowerBound)
        XCTAssertFalse(preview.contains("Studios"))
        XCTAssertFalse(preview.contains("Disabled Picks"))
        let unconfirmed = try await state()
        XCTAssertEqual(unconfirmed.writes, 0)

        try await changeFixture("race")
        tap(confirm.buttons["Publish"])
        XCTAssertTrue(failure.waitForExistence(timeout: 8), app.debugDescription)
        let raced = try await state()
        XCTAssertEqual(raced.writes, 0)
        XCTAssertTrue(raced.raced)
        tap(failure.buttons["OK"])

        try await changeFixture("restore")
        try await changeFixture("lose-receipt")
        tap(publish)
        tap(confirm.buttons["Publish"])
        XCTAssertTrue(failure.waitForExistence(timeout: 8), app.debugDescription)
        let interrupted = try await state()
        XCTAssertEqual(interrupted.writes, 1)
        XCTAssertTrue(interrupted.lostReceipt)
        XCTAssertTrue(interrupted.preserved)
        tap(failure.buttons["OK"])

        tap(publish)
        tap(confirm.buttons["Publish"])
        XCTAssertTrue(app.staticTexts["Home row order published to Moonbase."].waitForExistence(timeout: 8), app.debugDescription)
        let confirmed = try await state()
        XCTAssertEqual(confirmed.order, ["genres", "Custom_Row_170", "Custom_Row_172"])
        XCTAssertEqual(confirmed.writes, 1)
        XCTAssertTrue(confirmed.preserved)
    }

    @MainActor
    func testMixedHomeOrderPublishesMergedActivityAsAnAdjacentPairAndRejectsStaleMode() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_HOME_ROW_ACTIVITY_ORDER_URL"],
              let base = URL(string: address), base.host == "127.0.0.1" else {
            throw XCTSkip("Run with the signed Moonbase grouped activity order fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()

        func tap(_ element: XCUIElement, scrolling: Bool = false) {
            if scrolling {
                let collection = app.collectionViews.containing(.switch, identifier: "home.activity.merge").firstMatch
                let form = collection.exists ? collection.frame : app.frame
                let viewport = form.insetBy(dx: 12, dy: 28)
                let origin = app.coordinate(withNormalizedOffset: .zero)
                let x = form.minX + form.width * 0.6 - app.frame.minX
                let upper = origin.withOffset(CGVector(dx: x, dy: form.minY + form.height * 0.38 - app.frame.minY))
                let lower = origin.withOffset(CGVector(dx: x, dy: form.minY + form.height * 0.78 - app.frame.minY))
                for _ in 0..<14 {
                    if element.exists, viewport.contains(CGPoint(x: element.frame.midX, y: element.frame.midY)) { break }
                    lower.press(forDuration: 0.08, thenDragTo: upper)
                }
            }
            XCTAssertTrue(element.waitForExistence(timeout: 10), app.debugDescription)
            let toggle = element.switches.firstMatch
            if element.elementType == .switch, toggle.exists, toggle.isHittable { toggle.tap() }
            else { element.tap() }
        }

        func changeFixture(_ path: String) async throws {
            let (_, response) = try await URLSession.shared.data(from: base.appending(path: "fixture/" + path))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        }

        func state() async throws -> ActivityOrderState {
            let (data, response) = try await URLSession.shared.data(from: base.appending(path: "fixture/state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(ActivityOrderState.self, from: data)
        }

        signIn(to: address, in: app)
        tap(app.buttons["home.options"])
        tap(app.buttons["Edit Home"])
        XCTAssertTrue(app.navigationBars["Edit Home"].waitForExistence(timeout: 8), app.debugDescription)
        let merge = app.switches["home.activity.merge"]
        XCTAssertTrue(merge.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(merge.value as? String, "0")
        tap(merge)
        XCTAssertEqual(merge.value as? String, "1")

        tap(app.buttons["home.external-rows.manage"], scrolling: true)
        tap(app.buttons["home.external-rows.sync"])
        XCTAssertTrue(app.staticTexts["Imported 2 rows."].waitForExistence(timeout: 10), app.debugDescription)
        let original = try await state()
        XCTAssertEqual(original.writes, 0)
        XCTAssertTrue(original.merged)
        XCTAssertEqual(original.order, ["Custom_Row_170", "resume", "nextup", "Custom_Row_172"])

        let publish = app.buttons["home.external-rows.mixed-order.publish"]
        let confirmation = app.alerts["Publish Home Row Order?"]
        let failure = app.alerts["Couldn’t Publish Home Row Order"]
        tap(publish)
        XCTAssertTrue(confirmation.waitForExistence(timeout: 10), app.debugDescription)
        let preview = confirmation.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: "\n")
        let combined = try XCTUnwrap(preview.range(of: "Continue Watching & Next Up"))
        let alpha = try XCTUnwrap(preview.range(of: "Alpha Picks"))
        XCTAssertLessThan(combined.lowerBound, alpha.lowerBound)
        XCTAssertEqual(preview.components(separatedBy: "Next Up").count, 2)

        try await changeFixture("stale-grouping")
        tap(confirmation.buttons["Publish"])
        XCTAssertTrue(failure.waitForExistence(timeout: 8), app.debugDescription)
        let stale = try await state()
        XCTAssertFalse(stale.merged)
        XCTAssertEqual(stale.writes, 0)
        XCTAssertEqual(stale.order, original.order)
        tap(failure.buttons["OK"])

        try await changeFixture("restore-grouping")
        try await changeFixture("lose-receipt")
        tap(publish)
        tap(confirmation.buttons["Publish"])
        XCTAssertTrue(failure.waitForExistence(timeout: 8), app.debugDescription)
        let lost = try await state()
        XCTAssertEqual(lost.writes, 1)
        XCTAssertTrue(lost.lostReceipt)
        XCTAssertTrue(lost.preserved)
        tap(failure.buttons["OK"])

        tap(publish)
        tap(confirmation.buttons["Publish"])
        XCTAssertTrue(app.staticTexts["Home row order published to Moonbase."].waitForExistence(timeout: 8), app.debugDescription)
        let confirmed = try await state()
        XCTAssertEqual(confirmed.writes, 1)
        XCTAssertTrue(confirmed.merged)
        XCTAssertTrue(confirmed.preserved)
        XCTAssertEqual(confirmed.order, ["resume", "nextup", "Custom_Row_170", "Custom_Row_172"])
    }

    @MainActor
    func testJellyfinMixedHomeOrderSynchronizesBothFavoriteShelves() async throws {
        try await checkJellyfinHomeOrder(builtinsOnly: false)
    }

    @MainActor
    func testJellyfinBuiltinHomeOrderRequiresAnOwnedMobileLayout() async throws {
        try await checkJellyfinHomeOrder(builtinsOnly: true)
    }

    @MainActor
    func testJellyfinHomeVisibilityImportsOnlyFreshOwnedMobileShelves() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_FAVORITE_HOME_ORDER_URL"],
              let base = URL(string: address), base.host == "127.0.0.1",
              let password = environment["MOONFIN_FAVORITE_HOME_ORDER_PASSWORD"],
              let key = environment["MOONFIN_FAVORITE_HOME_ORDER_KEY"] else {
            throw XCTSkip("Run the installed Moonbase Home shelf visibility workflow.")
        }
        struct State: Decodable {
            let attempts: Int
            let writes: Int
            let raced: Bool
            let preserved: Bool
            let visibility: [String: String]
            let peerUnchanged: Bool
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        defer { app.terminate() }

        func fixture(_ path: String, method: String = "GET") async throws -> State {
            var request = URLRequest(url: base.appending(path: "fixture/" + path))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Favorite-Order-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(State.self, from: data)
        }

        for (field, value) in [(app.textFields["login.address"], address),
                               (app.textFields["login.username"], "favorite-order-viewer"),
                               (app.secureTextFields["login.password"], password)] {
            tapLoginControl(field, in: app)
            field.typeText(value)
        }
        tapLoginControl(app.buttons["login.signIn"], in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)
        if app.buttons["Not Now"].waitForExistence(timeout: 2) { tapHomeSyncControl(app.buttons["Not Now"], in: app) }

        let form = app.navigationBars["Edit Home"]
        let manage = app.buttons["home.layout-order.manage"]
        let sync = app.buttons["home.layout-visibility.import"]
        let pane = app.navigationBars["Home Order Sync"]
        let back = pane.buttons.firstMatch
        let error = app.alerts["Couldn’t Import Shelf Visibility"]
        let recent = app.switches["home.row.builtin:recentlyReleased"]
        let movies = app.switches["home.row.supplement:favoriteMovies"]
        let shows = app.switches["home.row.supplement:favoriteShows"]
        let genres = app.switches["home.row.builtin:genres"]
        let studios = app.switches["home.row.builtin:studios"]
        let firstState = [(recent, "1"), (movies, "0"), (shows, "1"), (genres, "0"), (studios, "1")]

        func openEditor() {
            tapHomeSyncControl(app.buttons["home.options"], in: app)
            tapHomeSyncControl(app.buttons["Edit Home"], in: app)
            XCTAssertTrue(form.waitForExistence(timeout: 8), app.debugDescription)
        }

        func openImportPane() {
            revealHomeSyncControl(manage, in: app, towardTop: true)
            for _ in 0..<3 where !pane.exists {
                manage.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.58)).tap()
                if pane.waitForExistence(timeout: 2) { break }
            }
            XCTAssertTrue(pane.exists, app.debugDescription)
        }

        func closeImportPane() {
            tapHomeSyncControl(back, in: app)
            XCTAssertTrue(form.waitForExistence(timeout: 8), app.debugDescription)
        }

        func verifyRows(_ expected: [(XCUIElement, String)], fromBottom: Bool = false) {
            for (index, pair) in expected.enumerated() {
                let (row, value) = pair
                revealHomeSyncControl(row, in: app, towardTop: fromBottom && index == 0)
                XCTAssertEqual(row.value as? String, value, row.debugDescription)
            }
        }

        openEditor()
        for row in [recent, shows, studios] { tapHomeSyncControl(row, in: app, scroll: true) }
        verifyRows(firstState, fromBottom: true)
        openImportPane()
        tapHomeSyncControl(sync, in: app)
        XCTAssertTrue(error.waitForExistence(timeout: 8), app.debugDescription)
        let inherited = try await fixture("state")
        XCTAssertTrue(inherited.visibility.isEmpty)
        XCTAssertEqual(inherited.attempts, 0)
        tapHomeSyncControl(error.buttons["OK"], in: app)
        closeImportPane()
        verifyRows(firstState)

        _ = try await fixture("own-mobile-layout", method: "POST")
        _ = try await fixture("race", method: "POST")
        openImportPane()
        tapHomeSyncControl(sync, in: app)
        XCTAssertTrue(error.waitForExistence(timeout: 8), app.debugDescription)
        let changed = try await fixture("state")
        XCTAssertTrue(changed.raced)
        XCTAssertEqual(changed.attempts, 0)
        tapHomeSyncControl(error.buttons["OK"], in: app)
        closeImportPane()
        verifyRows(firstState)

        _ = try await fixture("restore-visibility", method: "POST")
        openImportPane()
        tapHomeSyncControl(sync, in: app)
        XCTAssertTrue(app.staticTexts["Home shelf visibility imported from Moonbase."].waitForExistence(timeout: 8), app.debugDescription)
        tapHomeSyncControl(sync, in: app)
        XCTAssertTrue(app.staticTexts["Home shelf visibility is up to date."].waitForExistence(timeout: 8), app.debugDescription)
        let imported = try await fixture("state")
        XCTAssertEqual(imported.visibility["favoritemovies"], "true")
        XCTAssertEqual(imported.visibility["favoriteseries"], "false")
        XCTAssertEqual(imported.visibility["genres"], "null")
        XCTAssertNil(imported.visibility["studios"])
        XCTAssertEqual(imported.attempts, 0)
        XCTAssertEqual(imported.writes, 0)
        XCTAssertTrue(imported.preserved && imported.peerUnchanged)
        closeImportPane()
        verifyRows([(recent, "0"), (movies, "1"), (shows, "0"), (genres, "1"), (studios, "1")])
        tapHomeSyncControl(form.buttons["Done"], in: app)
        assertHomeSyncShelfOrder(["Favorite Movies", "Genres"], in: app)
    }

    @MainActor
    func testJellyfinHomeVisibilityPublishesOnlyConfirmedOwnedShelfEdits() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_FAVORITE_HOME_ORDER_URL"],
              let base = URL(string: address), base.host == "127.0.0.1",
              let password = environment["MOONFIN_FAVORITE_HOME_ORDER_PASSWORD"],
              let key = environment["MOONFIN_FAVORITE_HOME_ORDER_KEY"] else {
            throw XCTSkip("Run the installed Moonbase shelf visibility publish workflow.")
        }
        struct State: Decodable {
            let attempts: Int
            let writes: Int
            let raced: Bool
            let preserved: Bool
            let lostReceipt: Bool
            let ownerOrder: [String]
            let visibility: [String: String]
            let peerUnchanged: Bool
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        defer { app.terminate() }

        func fixture(_ path: String, method: String = "GET") async throws -> State {
            var request = URLRequest(url: base.appending(path: "fixture/" + path))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Favorite-Order-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(State.self, from: data)
        }

        for (field, value) in [(app.textFields["login.address"], address),
                               (app.textFields["login.username"], "favorite-order-viewer"),
                               (app.secureTextFields["login.password"], password)] {
            tapLoginControl(field, in: app)
            field.typeText(value)
        }
        tapLoginControl(app.buttons["login.signIn"], in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)
        if app.buttons["Not Now"].waitForExistence(timeout: 2) { tapHomeSyncControl(app.buttons["Not Now"], in: app) }

        let form = app.navigationBars["Edit Home"]
        let manage = app.buttons["home.layout-order.manage"]
        let pane = app.navigationBars["Home Order Sync"]
        let back = pane.buttons.firstMatch
        let publish = app.buttons["home.layout-visibility.publish"]
        let verify = app.buttons["home.layout-visibility.verify"]
        let confirmation = app.alerts["Publish Shelf Visibility?"]
        let error = app.alerts["Couldn’t Publish Shelf Visibility"]
        let movies = app.switches["home.row.supplement:favoriteMovies"]
        let shows = app.switches["home.row.supplement:favoriteShows"]
        let studios = app.switches["home.row.builtin:studios"]

        func openEditor() {
            tapHomeSyncControl(app.buttons["home.options"], in: app)
            tapHomeSyncControl(app.buttons["Edit Home"], in: app)
            XCTAssertTrue(form.waitForExistence(timeout: 8), app.debugDescription)
        }

        func openPane(fromBottom: Bool = false) {
            revealHomeSyncControl(manage, in: app, towardTop: fromBottom)
            for _ in 0..<3 where !pane.exists {
                manage.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.58)).tap()
                if pane.waitForExistence(timeout: 2) { break }
            }
            XCTAssertTrue(pane.exists, app.debugDescription)
        }

        func returnToEditor() {
            tapHomeSyncControl(back, in: app)
            XCTAssertTrue(form.waitForExistence(timeout: 8), app.debugDescription)
        }

        openEditor()
        tapHomeSyncControl(movies, in: app, scroll: true)
        tapHomeSyncControl(studios, in: app, scroll: true)
        openPane(fromBottom: true)
        tapHomeSyncControl(publish, in: app)
        XCTAssertTrue(error.waitForExistence(timeout: 8), app.debugDescription)
        let inherited = try await fixture("state")
        XCTAssertEqual(inherited.attempts, 0)
        XCTAssertTrue(inherited.visibility.isEmpty)
        tapHomeSyncControl(error.buttons["OK"], in: app)

        _ = try await fixture("own-mobile-layout", method: "POST")
        tapHomeSyncControl(publish, in: app)
        XCTAssertTrue(app.staticTexts["No shelf visibility changes to publish."].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(confirmation.exists)
        let noOp = try await fixture("state")
        XCTAssertEqual(noOp.attempts, 0)
        XCTAssertEqual(noOp.visibility["favoritemovies"], "true")
        XCTAssertNil(noOp.visibility["studios"])
        returnToEditor()

        tapHomeSyncControl(movies, in: app, scroll: true)
        tapHomeSyncControl(shows, in: app, scroll: true)
        XCTAssertEqual(movies.value as? String, "0")
        XCTAssertEqual(shows.value as? String, "1")
        openPane(fromBottom: true)
        tapHomeSyncControl(publish, in: app)
        XCTAssertTrue(confirmation.waitForExistence(timeout: 8), app.debugDescription)
        let preview = confirmation.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: "\n")
        XCTAssertTrue(preview.contains("Hide Favorite Movies"))
        XCTAssertTrue(preview.contains("Show Favorite Shows"))
        XCTAssertFalse(preview.contains("Studios"))
        XCTAssertFalse(preview.contains("Genres"))
        tapHomeSyncControl(confirmation.buttons["Cancel"], in: app)
        let cancelled = try await fixture("state")
        XCTAssertEqual(cancelled.attempts, 0)

        tapHomeSyncControl(publish, in: app)
        _ = try await fixture("race", method: "POST")
        tapHomeSyncControl(confirmation.buttons["Publish"], in: app)
        XCTAssertTrue(error.waitForExistence(timeout: 8), app.debugDescription)
        let stale = try await fixture("state")
        XCTAssertTrue(stale.raced)
        XCTAssertEqual(stale.attempts, 0)
        tapHomeSyncControl(error.buttons["OK"], in: app)

        _ = try await fixture("restore-and-lose-receipt", method: "POST")
        tapHomeSyncControl(publish, in: app)
        tapHomeSyncControl(confirmation.buttons["Publish"], in: app)
        XCTAssertTrue(error.waitForExistence(timeout: 8), app.debugDescription)
        let accepted = try await fixture("state")
        XCTAssertEqual(accepted.writes, 1)
        XCTAssertTrue(accepted.lostReceipt && accepted.preserved && accepted.peerUnchanged)
        tapHomeSyncControl(error.buttons["OK"], in: app)
        returnToEditor()
        tapHomeSyncControl(form.buttons["Done"], in: app)
        openEditor()
        openPane()
        XCTAssertFalse(publish.exists)
        tapHomeSyncControl(verify, in: app)
        XCTAssertTrue(app.staticTexts["Home shelf visibility verified on Moonbase."].waitForExistence(timeout: 8), app.debugDescription)
        let final = try await fixture("state")
        XCTAssertEqual(final.attempts, 1)
        XCTAssertEqual(final.writes, 1)
        XCTAssertTrue(final.preserved && final.peerUnchanged)
        XCTAssertEqual(final.ownerOrder, ["favoriteseries", "genres", "favoritemovies"])
        XCTAssertEqual(final.visibility["favoritemovies"], "false")
        XCTAssertEqual(final.visibility["favoriteseries"], "true")
        XCTAssertEqual(final.visibility["genres"], "null")
        XCTAssertNil(final.visibility["studios"])
        XCTAssertFalse(verify.exists)
        XCTAssertFalse(publish.exists)
        returnToEditor()
        tapHomeSyncControl(form.buttons["Done"], in: app)
        assertHomeSyncShelfOrder(["Favorite Shows"], in: app)
    }

    @MainActor
    func testJellyfinBuiltinHomeActivityOrderRequiresTheExactOwnedPair() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_FAVORITE_HOME_ORDER_URL"],
              let base = URL(string: address), base.host == "127.0.0.1",
              let password = environment["MOONFIN_FAVORITE_HOME_ORDER_PASSWORD"],
              let key = environment["MOONFIN_FAVORITE_HOME_ORDER_KEY"] else {
            throw XCTSkip("Run the installed Moonbase built-in activity order workflow.")
        }
        struct State: Decodable {
            let attempts: Int
            let writes: Int
            let raced: Bool
            let preserved: Bool
            let ownedMode: Bool?
            let resolvedMode: Bool
            let ownerOrder: [String]
            let visibility: [String: Bool]
            let peerUnchanged: Bool
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        defer { app.terminate() }

        func fixture(_ path: String, method: String = "GET") async throws -> State {
            var request = URLRequest(url: base.appending(path: "fixture/" + path))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Favorite-Order-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(State.self, from: data)
        }

        for (field, value) in [(app.textFields["login.address"], address),
                               (app.textFields["login.username"], "favorite-order-viewer"),
                               (app.secureTextFields["login.password"], password)] {
            tapLoginControl(field, in: app)
            field.typeText(value)
        }
        tapLoginControl(app.buttons["login.signIn"], in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)
        if app.buttons["Not Now"].waitForExistence(timeout: 2) { tapHomeSyncControl(app.buttons["Not Now"], in: app) }

        let form = app.navigationBars["Edit Home"]
        let manage = app.buttons["home.layout-order.manage"]
        let pane = app.navigationBars["Home Order Sync"]
        let back = pane.buttons.firstMatch
        let sync = app.buttons["home.external-rows.sync"]
        let publish = app.buttons["home.external-rows.mixed-order.publish"]
        let confirmation = app.alerts["Publish Home Row Order?"]
        let error = app.alerts["Couldn’t Publish Home Row Order"]
        let published = app.staticTexts["Home row order published to Moonbase."]
        let imported = app.staticTexts["Home row order imported from Moonbase."]
        let favorites = app.switches["home.row.supplement:favoriteMovies"]
        let grouping = app.switches["home.activity.merge"]
        let combined = "Continue Watching & Next Up"

        func openEditor() {
            tapHomeSyncControl(app.buttons["home.options"], in: app)
            tapHomeSyncControl(app.buttons["Edit Home"], in: app)
            XCTAssertTrue(form.waitForExistence(timeout: 8), app.debugDescription)
        }

        func openPane(fromBottom: Bool = false) {
            revealHomeSyncControl(manage, in: app, towardTop: fromBottom)
            for _ in 0..<3 where !pane.exists {
                manage.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.58)).tap()
                if pane.waitForExistence(timeout: 2) { break }
            }
            XCTAssertTrue(pane.exists, app.debugDescription)
        }

        func showHome() {
            tapHomeSyncControl(back, in: app)
            XCTAssertTrue(form.waitForExistence(timeout: 8), app.debugDescription)
            tapHomeSyncControl(form.buttons["Done"], in: app)
        }

        openEditor()
        tapHomeSyncControl(favorites, in: app, scroll: true)
        openPane(fromBottom: true)
        tapHomeSyncControl(sync, in: app)
        XCTAssertTrue(app.staticTexts["External rows are up to date."].waitForExistence(timeout: 8), app.debugDescription)
        let inherited = try await fixture("state")
        XCTAssertNil(inherited.ownedMode)
        XCTAssertFalse(inherited.resolvedMode)
        XCTAssertEqual(inherited.attempts, 0)
        showHome()
        assertHomeSyncShelfOrder(["Continue Watching", "Next Up", "Favorite Movies"], in: app, fromFeatured: true)

        _ = try await fixture("activity-split", method: "POST")
        openEditor()
        openPane()
        tapHomeSyncControl(sync, in: app)
        XCTAssertTrue(imported.waitForExistence(timeout: 8), app.debugDescription)
        showHome()
        assertHomeSyncShelfOrder(["Next Up", "Favorite Movies", "Continue Watching"], in: app, fromFeatured: true)

        openEditor()
        tapHomeSyncControl(grouping, in: app, scroll: true)
        XCTAssertEqual(grouping.value as? String, "1")
        openPane()
        for phase in ["activity-omitted", "activity-ambiguous"] {
            _ = try await fixture(phase, method: "POST")
            tapHomeSyncControl(publish, in: app)
            XCTAssertTrue(error.waitForExistence(timeout: 8), app.debugDescription)
            let refused = try await fixture("state")
            XCTAssertEqual(refused.attempts, 0)
            tapHomeSyncControl(error.buttons["OK"], in: app)
        }

        _ = try await fixture("activity-merged", method: "POST")
        tapHomeSyncControl(sync, in: app)
        XCTAssertTrue(imported.waitForExistence(timeout: 8), app.debugDescription)
        showHome()
        assertHomeSyncShelfOrder(["Favorite Movies", combined], in: app, fromFeatured: true)
        XCTAssertFalse(app.staticTexts["Next Up"].exists)

        _ = try await fixture("activity-shifted", method: "POST")
        openEditor()
        openPane()
        tapHomeSyncControl(publish, in: app)
        XCTAssertTrue(confirmation.waitForExistence(timeout: 8), app.debugDescription)
        let preview = confirmation.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: "\n")
        let moviePosition = try XCTUnwrap(preview.range(of: "Favorite Movies")?.lowerBound)
        let activityPosition = try XCTUnwrap(preview.range(of: combined)?.lowerBound)
        XCTAssertLessThan(moviePosition, activityPosition)
        XCTAssertFalse(preview.split(separator: "\n").contains("Next Up"))
        _ = try await fixture("race", method: "POST")
        tapHomeSyncControl(confirmation.buttons["Publish"], in: app)
        XCTAssertTrue(error.waitForExistence(timeout: 8), app.debugDescription)
        let stale = try await fixture("state")
        XCTAssertTrue(stale.raced)
        XCTAssertEqual(stale.ownedMode, false)
        XCTAssertEqual(stale.attempts, 0)
        tapHomeSyncControl(error.buttons["OK"], in: app)

        _ = try await fixture("activity-shifted", method: "POST")
        tapHomeSyncControl(publish, in: app)
        tapHomeSyncControl(confirmation.buttons["Publish"], in: app)
        XCTAssertTrue(published.waitForExistence(timeout: 8), app.debugDescription)
        tapHomeSyncControl(publish, in: app)
        tapHomeSyncControl(confirmation.buttons["Publish"], in: app)
        XCTAssertTrue(published.waitForExistence(timeout: 8), app.debugDescription)
        let final = try await fixture("state")
        XCTAssertEqual(final.writes, 1)
        XCTAssertEqual(final.attempts, 1)
        XCTAssertEqual(final.ownedMode, true)
        XCTAssertTrue(final.resolvedMode && final.preserved && final.peerUnchanged)
        XCTAssertEqual(final.ownerOrder, ["favoritemovies", "resume", "nextup"])
        XCTAssertEqual(final.visibility["resume"], true)
        XCTAssertEqual(final.visibility["nextup"], false)
        showHome()
        assertHomeSyncShelfOrder(["Favorite Movies", combined], in: app, fromFeatured: true)
    }

    @MainActor
    func testJellyfinCanAdoptOwnedMoonbaseOrderAfterMovingALocalShelf() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_FAVORITE_HOME_ORDER_URL"],
              let base = URL(string: address), base.host == "127.0.0.1",
              let password = environment["MOONFIN_FAVORITE_HOME_ORDER_PASSWORD"],
              let key = environment["MOONFIN_FAVORITE_HOME_ORDER_KEY"] else {
            throw XCTSkip("Run the installed Moonbase local order conflict workflow.")
        }
        struct State: Decodable {
            let attempts: Int
            let writes: Int
            let raced: Bool
            let ownerOrder: [String]
            let preserved: Bool
            let peerUnchanged: Bool
            let activityMutations: Int
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        defer { app.terminate() }

        func fixture(_ path: String, method: String = "GET") async throws -> State {
            var request = URLRequest(url: base.appending(path: "fixture/" + path))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Favorite-Order-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(State.self, from: data)
        }

        for (field, value) in [(app.textFields["login.address"], address),
                               (app.textFields["login.username"], "favorite-order-viewer"),
                               (app.secureTextFields["login.password"], password)] {
            tapLoginControl(field, in: app)
            field.typeText(value)
        }
        tapLoginControl(app.buttons["login.signIn"], in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)
        if app.buttons["Not Now"].waitForExistence(timeout: 2) { tapHomeSyncControl(app.buttons["Not Now"], in: app) }

        let form = app.navigationBars["Edit Home"]
        let manage = app.buttons["home.layout-order.manage"]
        let pane = app.navigationBars["Home Order Sync"]
        let back = pane.buttons.firstMatch
        let sync = app.buttons["home.external-rows.sync"]
        let adopt = app.buttons["home.layout-order.adopt"]
        let confirmation = app.alerts["Use Moonbase Home Order?"]
        let failure = app.alerts["Couldn’t Use Moonbase Home Order"]
        let defaultLocalOrder = ["Next Up", "Continue Watching", "Favorite Movies", "Favorite Shows", "Genres"]
        let importedOrder = ["Next Up", "Continue Watching", "Favorite Shows", "Genres", "Favorite Movies"]

        func openEditor() {
            tapHomeSyncControl(app.buttons["home.options"], in: app)
            tapHomeSyncControl(app.buttons["Edit Home"], in: app)
            XCTAssertTrue(form.waitForExistence(timeout: 8), app.debugDescription)
        }

        func openPane(fromBottom: Bool = false) {
            revealHomeSyncControl(manage, in: app, towardTop: fromBottom)
            for _ in 0..<3 where !pane.exists {
                manage.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.58)).tap()
                if pane.waitForExistence(timeout: 2) { break }
            }
            XCTAssertTrue(pane.exists, app.debugDescription)
        }

        func verifyHome(_ expected: [String]) {
            tapHomeSyncControl(back, in: app)
            XCTAssertTrue(form.waitForExistence(timeout: 8), app.debugDescription)
            tapHomeSyncControl(form.buttons["Done"], in: app)
            assertHomeSyncShelfOrder(expected, in: app, fromFeatured: true)
        }

        openEditor()
        for id in ["supplement:favoriteMovies", "supplement:favoriteShows", "builtin:genres"] {
            let row = app.switches["home.row." + id]
            tapHomeSyncControl(row, in: app, scroll: true)
            XCTAssertEqual(row.value as? String, "1")
        }
        let nextUp = app.cells.containing(.switch, identifier: "home.row.builtin:next").buttons["Move Up"].firstMatch
        tapHomeSyncControl(nextUp, in: app, scroll: true, towardTop: true)
        openPane(fromBottom: true)

        tapHomeSyncControl(adopt, in: app)
        XCTAssertTrue(failure.waitForExistence(timeout: 8), app.debugDescription)
        let inherited = try await fixture("state")
        XCTAssertTrue(inherited.ownerOrder.isEmpty)
        XCTAssertEqual(inherited.attempts, 0)
        tapHomeSyncControl(failure.buttons["OK"], in: app)
        _ = try await fixture("own-mobile-layout", method: "POST")
        tapHomeSyncControl(sync, in: app)
        XCTAssertTrue(app.staticTexts["External rows are up to date."].waitForExistence(timeout: 8), app.debugDescription)
        verifyHome(defaultLocalOrder)

        openEditor()
        openPane()
        tapHomeSyncControl(adopt, in: app)
        XCTAssertTrue(confirmation.waitForExistence(timeout: 8), app.debugDescription)
        let preview = confirmation.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: "\n")
        let previewPositions = try ["Favorite Shows", "Genres", "Favorite Movies"].map { try XCTUnwrap(preview.range(of: $0)?.lowerBound) }
        XCTAssertEqual(previewPositions, previewPositions.sorted())
        XCTAssertFalse(preview.contains("Next Up"))
        XCTAssertFalse(preview.contains("Continue Watching"))
        tapHomeSyncControl(confirmation.buttons["Cancel"], in: app)
        let cancelled = try await fixture("state")
        XCTAssertEqual(cancelled.attempts, 0)
        XCTAssertTrue(cancelled.preserved)

        tapHomeSyncControl(adopt, in: app)
        XCTAssertTrue(confirmation.waitForExistence(timeout: 8), app.debugDescription)
        _ = try await fixture("race", method: "POST")
        tapHomeSyncControl(confirmation.buttons["Use Order"], in: app)
        XCTAssertTrue(failure.waitForExistence(timeout: 8), app.debugDescription)
        let stale = try await fixture("state")
        XCTAssertTrue(stale.raced)
        XCTAssertEqual(stale.attempts, 0)
        tapHomeSyncControl(failure.buttons["OK"], in: app)
        verifyHome(defaultLocalOrder)

        _ = try await fixture("restore-order", method: "POST")
        openEditor()
        openPane()
        tapHomeSyncControl(adopt, in: app)
        tapHomeSyncControl(confirmation.buttons["Use Order"], in: app)
        XCTAssertTrue(app.staticTexts["Moonbase Home order applied."].waitForExistence(timeout: 8), app.debugDescription)
        let final = try await fixture("state")
        XCTAssertEqual(final.attempts, 0)
        XCTAssertEqual(final.writes, 0)
        XCTAssertEqual(final.activityMutations, 0)
        XCTAssertEqual(final.ownerOrder, ["favoriteseries", "genres", "favoritemovies"])
        XCTAssertTrue(final.preserved && final.peerUnchanged)
        verifyHome(importedOrder)
    }

    @MainActor
    private func checkJellyfinHomeOrder(builtinsOnly: Bool) async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_FAVORITE_HOME_ORDER_URL"],
              let base = URL(string: address), base.host == "127.0.0.1",
              let password = environment["MOONFIN_FAVORITE_HOME_ORDER_PASSWORD"],
              let key = environment["MOONFIN_FAVORITE_HOME_ORDER_KEY"] else {
            throw XCTSkip("Run the disposable Jellyfin and Moonbase mixed Favorites fixture.")
        }
        struct State: Decodable {
            let writes: Int
            let raced: Bool
            let lostReceipt: Bool
            let ownerOrder: [String]
            let preserved: Bool
            let stockFavorites: [String]
            let peerUnchanged: Bool
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        defer { app.terminate() }

        func tap(_ element: XCUIElement, scroll: Bool = false, towardTop: Bool = false) {
            tapHomeSyncControl(element, in: app, scroll: scroll, towardTop: towardTop)
        }

        func fixture(_ path: String, method: String = "GET") async throws -> State {
            var request = URLRequest(url: base.appending(path: "fixture/" + path))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Favorite-Order-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(State.self, from: data)
        }

        func editHome() {
            tap(app.buttons["home.options"])
            tap(app.buttons["Edit Home"])
            XCTAssertTrue(app.navigationBars["Edit Home"].waitForExistence(timeout: 8), app.debugDescription)
        }

        func assertShelfOrder(_ names: [String]) {
            assertHomeSyncShelfOrder(names, in: app)
        }

        for (field, value) in [(app.textFields["login.address"], address),
                               (app.textFields["login.username"], "favorite-order-viewer"),
                               (app.secureTextFields["login.password"], password)] {
            tapLoginControl(field, in: app)
            field.typeText(value)
        }
        tapLoginControl(app.buttons["login.signIn"], in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)
        if app.buttons["Not Now"].waitForExistence(timeout: 2) { tap(app.buttons["Not Now"]) }

        let manage = app.buttons[builtinsOnly ? "home.layout-order.manage" : "home.external-rows.manage"]
        let sync = app.buttons["home.external-rows.sync"]
        let movies = app.switches["home.row.supplement:favoriteMovies"]
        let shows = app.switches["home.row.supplement:favoriteShows"]
        let form = app.navigationBars["Edit Home"]
        let externalBack = app.navigationBars[builtinsOnly ? "Home Order Sync" : "External Rows"].buttons.firstMatch
        let customTitle = "Exact Mixed Picks"
        let published = app.staticTexts["Home row order published to Moonbase."]
        let publish = app.buttons["home.external-rows.mixed-order.publish"]
        let confirm = app.alerts["Publish Home Row Order?"]
        let error = app.alerts["Couldn’t Publish Home Row Order"]
        let anchorID: String
        editHome()
        if builtinsOnly {
            XCTAssertFalse(app.buttons["home.external-rows.manage"].exists)
            anchorID = "home.row.builtin:genres"
        } else {
            tap(manage, scroll: true)
            tap(sync)
            XCTAssertTrue(app.staticTexts["Imported 1 row."].waitForExistence(timeout: 10), app.debugDescription)
            let linkedRow = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", customTitle)).firstMatch
            let linkedID = try XCTUnwrap(linkedRow.identifier.split(separator: ".").last)
            anchorID = "home.row.external-chart:custom:" + linkedID
            tap(externalBack)
        }
        tap(movies, scroll: true)
        tap(shows, scroll: true)
        XCTAssertEqual(movies.value as? String, "1")
        XCTAssertEqual(shows.value as? String, "1")
        if builtinsOnly {
            let genres = app.switches[anchorID]
            tap(genres, scroll: true)
            XCTAssertEqual(genres.value as? String, "1")
        }

        tap(manage, scroll: true, towardTop: true)
        if builtinsOnly {
            tap(sync)
            XCTAssertTrue(app.staticTexts["External rows are up to date."].waitForExistence(timeout: 10), app.debugDescription)
            tap(publish)
            XCTAssertTrue(error.waitForExistence(timeout: 8), app.debugDescription)
            let inherited = try await fixture("state")
            XCTAssertEqual(inherited.writes, 0)
            XCTAssertTrue(inherited.ownerOrder.isEmpty)
            tap(error.buttons["OK"])
            tap(externalBack)
            tap(form.buttons["Done"])
            assertShelfOrder(["Favorite Movies", "Favorite Shows", "Genres"])

            _ = try await fixture("own-mobile-layout", method: "POST")
            editHome()
            tap(manage, scroll: true)
        }
        tap(sync)
        XCTAssertTrue(app.staticTexts["Home row order imported from Moonbase."].waitForExistence(timeout: 10), app.debugDescription)
        if builtinsOnly {
            tap(publish)
            tap(confirm.buttons["Publish"])
            XCTAssertTrue(published.waitForExistence(timeout: 8), app.debugDescription)
            let noOp = try await fixture("state")
            XCTAssertEqual(noOp.writes, 0)
            XCTAssertEqual(noOp.ownerOrder, ["favoriteseries", "genres", "favoritemovies"])
        }
        tap(externalBack)
        tap(form.buttons["Done"])
        let anchorTitle = builtinsOnly ? "Genres" : customTitle
        assertShelfOrder(["Favorite Shows", anchorTitle, "Favorite Movies"])

        editHome()
        let moveUp = app.cells.containing(.switch, identifier: anchorID).buttons["Move Up"].firstMatch
        tap(moveUp, scroll: true)
        tap(manage, scroll: true, towardTop: true)
        tap(publish)
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), app.debugDescription)
        let preview = confirm.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: "\n")
        let positions = try [anchorTitle, "Favorite Shows", "Favorite Movies"].map { try XCTUnwrap(preview.range(of: $0)?.lowerBound) }
        XCTAssertEqual(positions, positions.sorted())
        XCTAssertFalse(preview.contains("Collections"))
        let anchorWire = builtinsOnly ? "genres" : "custom_row_170"
        let before = try await fixture("state")
        XCTAssertEqual(before.writes, 0)
        XCTAssertEqual(before.ownerOrder, ["favoriteseries", anchorWire, "favoritemovies"])

        _ = try await fixture("race", method: "POST")
        tap(confirm.buttons["Publish"])
        XCTAssertTrue(error.waitForExistence(timeout: 8), app.debugDescription)
        let rejected = try await fixture("state")
        XCTAssertEqual(rejected.writes, 0)
        XCTAssertTrue(rejected.raced)
        tap(error.buttons["OK"])

        _ = try await fixture("restore-and-lose-receipt", method: "POST")
        tap(publish)
        tap(confirm.buttons["Publish"])
        XCTAssertTrue(error.waitForExistence(timeout: 8), app.debugDescription)
        let interrupted = try await fixture("state")
        XCTAssertEqual(interrupted.writes, 1)
        XCTAssertTrue(interrupted.lostReceipt && interrupted.preserved && interrupted.peerUnchanged)
        tap(error.buttons["OK"])

        tap(publish)
        tap(confirm.buttons["Publish"])
        XCTAssertTrue(published.waitForExistence(timeout: 8), app.debugDescription)
        let finished = try await fixture("state")
        XCTAssertEqual(finished.ownerOrder, [anchorWire, "favoriteseries", "favoritemovies"])
        XCTAssertEqual(finished.writes, 1)
        XCTAssertTrue(finished.preserved && finished.peerUnchanged)
        XCTAssertEqual(Set(finished.stockFavorites), Set(["Movie", "Series"]))
        tap(externalBack)
        tap(form.buttons["Done"])
        assertShelfOrder([anchorTitle, "Favorite Shows", "Favorite Movies"])
    }

    @MainActor
    private func tapHomeSyncControl(_ element: XCUIElement, in app: XCUIApplication, scroll: Bool = false, towardTop: Bool = false) {
        if scroll { revealHomeSyncControl(element, in: app, towardTop: towardTop) }
        XCTAssertTrue(element.waitForExistence(timeout: 8), app.debugDescription)
        if element.elementType == .switch {
            element.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        } else {
            element.tap()
        }
    }

    @MainActor
    private func revealHomeSyncControl(_ element: XCUIElement, in app: XCUIApplication, towardTop: Bool = false) {
        let form = app.collectionViews.firstMatch
        let frame = (form.exists ? form.frame : app.frame).insetBy(dx: 8, dy: 24)
        let navigation = app.navigationBars["Edit Home"].firstMatch
        let top = navigation.exists ? max(navigation.frame.maxY + 24, frame.minY) : frame.minY
        let viewport = CGRect(x: frame.minX, y: top, width: frame.width, height: frame.maxY - top)
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let x = viewport.midX - app.frame.minX
        let upper = origin.withOffset(CGVector(dx: x, dy: viewport.minY + viewport.height * 0.33 - app.frame.minY))
        let lower = origin.withOffset(CGVector(dx: x, dy: viewport.minY + viewport.height * 0.79 - app.frame.minY))
        for _ in 0..<15 {
            if element.exists, element.isHittable, viewport.contains(CGPoint(x: element.frame.midX, y: element.frame.midY)) { break }
            if towardTop { upper.press(forDuration: 0.07, thenDragTo: lower) }
            else { lower.press(forDuration: 0.07, thenDragTo: upper) }
        }
        XCTAssertTrue(element.waitForExistence(timeout: 8), app.debugDescription)
    }

    @MainActor
    private func assertHomeSyncShelfOrder(_ names: [String], in app: XCUIApplication, fromFeatured: Bool = false) {
        let scroll = app.scrollViews.firstMatch
        let top = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.33))
        let bottom = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.78))
        if fromFeatured {
            let featured = app.buttons["catalog.featured"].firstMatch
            for _ in 0..<10 {
                if featured.exists && featured.isHittable { break }
                top.press(forDuration: 0.08, thenDragTo: bottom)
            }
            XCTAssertTrue(featured.isHittable, app.debugDescription)
        } else {
            let latest = app.staticTexts["Recently Added"].firstMatch
            for _ in 0..<6 where !latest.isHittable { scroll.swipeDown(velocity: .slow) }
        }
        var reached: [String] = []
        for _ in 0..<14 {
            let viewport = scroll.frame.insetBy(dx: 0, dy: 20)
            let visible = names.compactMap { name -> (String, CGFloat)? in
                let heading = app.staticTexts[name].firstMatch
                guard heading.exists, viewport.contains(CGPoint(x: heading.frame.midX, y: heading.frame.midY)) else { return nil }
                return (name, heading.frame.minY)
            }.sorted { $0.1 < $1.1 }
            for (name, _) in visible where !reached.contains(name) { reached.append(name) }
            if reached.count == names.count { break }
            bottom.press(forDuration: 0.08, thenDragTo: top)
        }
        XCTAssertEqual(reached, names, app.debugDescription)
    }

    @MainActor
    func testSyncReceivesOwnedMixedOrderAndKeepsADeliberateLocalMove() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_HOME_ROW_PEER_MIXED_URL"],
              let base = URL(string: address), base.host == "127.0.0.1" else {
            throw XCTSkip("Run with the signed Moonbase receiving mixed-order fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        var homeForm: CGRect?

        func scrollIntoView(_ element: XCUIElement, towardTop: Bool = false) {
            let form: CGRect
            if let homeForm {
                form = homeForm
            } else {
                let collection = app.collectionViews.containing(.switch, identifier: "home.activity.merge").firstMatch
                form = collection.exists ? collection.frame : app.frame
                homeForm = form
            }
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let x = form.minX + form.width * 0.6 - app.frame.minX
            let upper = origin.withOffset(CGVector(dx: x, dy: form.minY + form.height * 0.36 - app.frame.minY))
            let lower = origin.withOffset(CGVector(dx: x, dy: form.minY + form.height * 0.78 - app.frame.minY))
            for _ in 0..<16 {
                if element.exists, form.insetBy(dx: 12, dy: 28).contains(CGPoint(x: element.frame.midX, y: element.frame.midY)) { return }
                if towardTop { upper.press(forDuration: 0.08, thenDragTo: lower) }
                else { lower.press(forDuration: 0.08, thenDragTo: upper) }
            }
        }

        func tap(_ element: XCUIElement, scrolling: Bool = false, towardTop: Bool = false) {
            if scrolling { scrollIntoView(element, towardTop: towardTop) }
            XCTAssertTrue(element.waitForExistence(timeout: 10), app.debugDescription)
            let inner = element.switches.firstMatch
            if element.elementType == .switch, inner.exists, inner.isHittable { inner.tap() }
            else { element.tap() }
        }

        func changePeer(_ phase: String) async throws {
            let (_, response) = try await URLSession.shared.data(from: base.appending(path: "fixture/" + phase))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        }

        func expectReads(_ reads: Int, races: Int? = nil) async throws {
            let (data, response) = try await URLSession.shared.data(from: base.appending(path: "fixture/state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let state = try JSONDecoder().decode([String: Int].self, from: data)
            XCTAssertEqual(state["writes"], 0)
            XCTAssertEqual(state["reads"], reads)
            if let races { XCTAssertEqual(state["races"], races) }
        }

        func openHomeForm() {
            tap(app.buttons["home.options"])
            tap(app.buttons["Edit Home"])
            XCTAssertTrue(app.navigationBars["Edit Home"].waitForExistence(timeout: 8), app.debugDescription)
        }

        func assertShelfOrder(_ first: String, _ second: String) {
            tap(app.navigationBars["Edit Home"].buttons["Done"])
            let firstShelf = app.staticTexts[first]
            let secondShelf = app.staticTexts[second]
            XCTAssertTrue(firstShelf.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(secondShelf.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertLessThan(firstShelf.frame.minY, secondShelf.frame.minY, app.debugDescription)
            XCTAssertFalse(app.staticTexts["Studios"].exists, app.debugDescription)
        }

        signIn(to: address, in: app)
        openHomeForm()
        let manage = app.buttons["home.external-rows.manage"]
        let sync = app.buttons["home.external-rows.sync"]
        let back = app.navigationBars["External Rows"].buttons.firstMatch
        let upToDate = app.staticTexts["External rows are up to date."]
        let importedOrder = app.staticTexts["Home row order imported from Moonbase."]
        tap(manage, scrolling: true)
        tap(sync)
        XCTAssertTrue(app.staticTexts["Imported 2 rows."].waitForExistence(timeout: 10), app.debugDescription)
        let savedAlpha = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Alpha Picks")).firstMatch
        let alphaID = try XCTUnwrap(savedAlpha.identifier.split(separator: ".").last)
        let alphaToggleID = "home.row.external-chart:custom:" + alphaID
        let genres = app.switches["home.row.builtin:genres"]
        tap(back)
        scrollIntoView(genres)
        XCTAssertTrue(genres.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<3 where genres.value as? String != "1" {
            genres.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        }
        XCTAssertEqual(genres.value as? String, "1", app.debugDescription)
        assertShelfOrder("Genres", "Alpha Picks")

        try await changePeer("partial")
        openHomeForm()
        tap(manage, scrolling: true)
        tap(sync)
        XCTAssertTrue(upToDate.waitForExistence(timeout: 8), app.debugDescription)
        try await expectReads(2)
        tap(back)
        assertShelfOrder("Genres", "Alpha Picks")

        try await changePeer("raced")
        openHomeForm()
        tap(manage, scrolling: true)
        tap(sync)
        XCTAssertTrue(upToDate.waitForExistence(timeout: 8), app.debugDescription)
        try await expectReads(3)
        tap(back)
        assertShelfOrder("Genres", "Alpha Picks")

        try await changePeer("verified")
        openHomeForm()
        tap(manage, scrolling: true)
        tap(sync)
        XCTAssertTrue(importedOrder.waitForExistence(timeout: 8), app.debugDescription)
        try await expectReads(4, races: 1)
        tap(back)
        assertShelfOrder("Alpha Picks", "Genres")

        openHomeForm()
        let moveAlphaDown = app.cells.containing(.switch, identifier: alphaToggleID).buttons["Move Down"].firstMatch
        tap(moveAlphaDown, scrolling: true)
        assertShelfOrder("Alpha Picks", "Genres")
        try await changePeer("baseline")
        openHomeForm()
        tap(manage, scrolling: true)
        tap(sync)
        XCTAssertTrue(upToDate.waitForExistence(timeout: 8), app.debugDescription)
        try await expectReads(5, races: 1)
        tap(back)
        assertShelfOrder("Alpha Picks", "Genres")
    }

    @MainActor
    func testActivityGroupingSyncIsOptInAndPublishesOnlyAfterFreshConfirmation() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_HOME_ACTIVITY_SETTING_URL"],
              let base = URL(string: address), base.host == "127.0.0.1" else {
            throw XCTSkip("Run with the signed Moonbase activity-grouping fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()

        func tap(_ element: XCUIElement) {
            XCTAssertTrue(element.waitForExistence(timeout: 10), app.debugDescription)
            element.tap()
        }

        func setSwitch(_ element: XCUIElement, to expected: String) {
            XCTAssertTrue(element.waitForExistence(timeout: 10), app.debugDescription)
            for _ in 0..<3 where element.value as? String != expected {
                element.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
            }
            XCTAssertEqual(element.value as? String, expected, app.debugDescription)
        }

        func changeFixture(_ phase: String) async throws {
            let (_, response) = try await URLSession.shared.data(from: base.appending(path: "fixture/" + phase))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        }

        func state() async throws -> ActivityGroupingState {
            let (data, response) = try await URLSession.shared.data(from: base.appending(path: "fixture/state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(ActivityGroupingState.self, from: data)
        }

        signIn(to: address, in: app)
        tap(app.buttons["home.options"])
        tap(app.buttons["Edit Home"])
        let arrangement = app.switches["home.activity.merge"]
        XCTAssertTrue(arrangement.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(arrangement.value as? String, "0")
        let localDefault = try await state()
        XCTAssertTrue(localDefault.merged)
        XCTAssertEqual(localDefault.reads, 0)
        XCTAssertEqual(localDefault.writes, 0)

        tap(app.buttons["home.activity.sync.open"])
        XCTAssertTrue(app.navigationBars["Activity Grouping Sync"].waitForExistence(timeout: 8), app.debugDescription)
        let optIn = app.switches["home.activity.sync.enabled"]
        XCTAssertTrue(optIn.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(optIn.value as? String, "0")
        let importSetting = app.buttons["home.activity.sync.import"]
        let publish = app.buttons["home.activity.sync.publish"]
        XCTAssertFalse(importSetting.exists)
        XCTAssertFalse(publish.exists)

        setSwitch(optIn, to: "1")
        tap(importSetting)
        XCTAssertTrue(app.staticTexts["Imported from Moonbase."].waitForExistence(timeout: 8), app.debugDescription)
        let grouping = app.switches["home.activity.sync.merge"]
        XCTAssertEqual(grouping.value as? String, "1")
        let imported = try await state()
        XCTAssertTrue(imported.merged)
        XCTAssertEqual(imported.reads, 1)
        XCTAssertEqual(imported.writes, 0)

        setSwitch(grouping, to: "0")
        let confirm = app.alerts["Publish Activity Grouping?"]
        let failure = app.alerts["Couldn’t Sync Activity Grouping"]
        tap(publish)
        XCTAssertTrue(confirm.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(confirm.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Separate Rows")).firstMatch.exists)
        try await changeFixture("stale")
        tap(confirm.buttons["Publish"])
        XCTAssertTrue(failure.waitForExistence(timeout: 8), app.debugDescription)
        let stale = try await state()
        XCTAssertTrue(stale.merged)
        XCTAssertEqual(stale.writes, 0)
        tap(failure.buttons["OK"])

        tap(publish)
        XCTAssertTrue(confirm.waitForExistence(timeout: 8), app.debugDescription)
        try await changeFixture("revoke")
        tap(confirm.buttons["Publish"])
        XCTAssertTrue(failure.waitForExistence(timeout: 8), app.debugDescription)
        let revoked = try await state()
        XCTAssertTrue(revoked.merged)
        XCTAssertEqual(revoked.writes, 0)
        tap(failure.buttons["OK"])

        try await changeFixture("restore")
        tap(publish)
        tap(confirm.buttons["Publish"])
        XCTAssertTrue(app.staticTexts["Published to Moonbase."].waitForExistence(timeout: 8), app.debugDescription)
        let saved = try await state()
        XCTAssertFalse(saved.merged)
        XCTAssertEqual(saved.writes, 1)
        XCTAssertEqual(saved.reads, 1)
        XCTAssertTrue(saved.preserved)

        tap(app.navigationBars["Activity Grouping Sync"].buttons.firstMatch)
        XCTAssertEqual(arrangement.value as? String, "0")
    }

    private struct ActivityGroupingState: Decodable {
        let merged: Bool
        let writes: Int
        let reads: Int
        let preserved: Bool
    }

    @MainActor
    func testSyncReceivesSplitAndGroupedActivityOnlyWithVerifiedProfileMode() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_HOME_ROW_PEER_ACTIVITY_URL"],
              let base = URL(string: address), base.host == "127.0.0.1" else {
            throw XCTSkip("Run with the signed Moonbase receiving activity-order fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()

        func scrollInEditor(_ element: XCUIElement) {
            let editor = app.collectionViews.containing(.switch, identifier: "home.activity.merge").firstMatch
            let form = editor.exists ? editor.frame : app.frame
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let x = form.minX + form.width * 0.6 - app.frame.minX
            let upper = origin.withOffset(CGVector(dx: x, dy: form.minY + form.height * 0.36 - app.frame.minY))
            let lower = origin.withOffset(CGVector(dx: x, dy: form.minY + form.height * 0.78 - app.frame.minY))
            for _ in 0..<16 {
                if element.exists, form.insetBy(dx: 12, dy: 28).contains(CGPoint(x: element.frame.midX, y: element.frame.midY)) { return }
                lower.press(forDuration: 0.08, thenDragTo: upper)
            }
        }

        func tap(_ element: XCUIElement, scrolling: Bool = false) {
            if scrolling { scrollInEditor(element) }
            XCTAssertTrue(element.waitForExistence(timeout: 10), app.debugDescription)
            element.tap()
        }

        func openHomeForm() {
            tap(app.buttons["home.options"])
            tap(app.buttons["Edit Home"])
            XCTAssertTrue(app.navigationBars["Edit Home"].waitForExistence(timeout: 8), app.debugDescription)
        }

        func assertShelfOrder(_ labels: [String], hidden: [String] = []) {
            tap(app.navigationBars["Edit Home"].buttons["Done"])
            let shelves = labels.map { app.staticTexts[$0] }
            for shelf in shelves { XCTAssertTrue(shelf.waitForExistence(timeout: 10), app.debugDescription) }
            let positions = shelves.map { $0.frame.minY }
            XCTAssertEqual(positions, positions.sorted(), app.debugDescription)
            XCTAssertEqual(Set(positions).count, positions.count, app.debugDescription)
            for label in hidden { XCTAssertFalse(app.staticTexts[label].exists, app.debugDescription) }
        }

        func changePeer(_ phase: String) async throws {
            let (_, response) = try await URLSession.shared.data(from: base.appending(path: "fixture/" + phase))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        }

        func expectReads(_ reads: Int, races: Int? = nil) async throws {
            let (data, response) = try await URLSession.shared.data(from: base.appending(path: "fixture/state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let state = try JSONDecoder().decode(PeerActivityOrderState.self, from: data)
            XCTAssertEqual(state.writes, 0)
            XCTAssertEqual(state.reads, reads)
            if let races { XCTAssertEqual(state.races, races) }
        }

        let manage = app.buttons["home.external-rows.manage"]
        let sync = app.buttons["home.external-rows.sync"]
        let back = app.navigationBars["External Rows"].buttons.firstMatch
        let upToDate = app.staticTexts["External rows are up to date."]
        let importedOrder = app.staticTexts["Home row order imported from Moonbase."]
        let merged = "Continue Watching & Next Up"
        let split = ["Continue Watching", "Next Up", "Alpha Picks"]

        signIn(to: address, in: app)
        openHomeForm()
        let grouping = app.switches["home.activity.merge"]
        XCTAssertTrue(grouping.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(grouping.value as? String, "0")
        tap(manage, scrolling: true)
        tap(sync)
        XCTAssertTrue(app.staticTexts["Imported 2 rows."].waitForExistence(timeout: 10), app.debugDescription)
        let savedAlpha = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Alpha Picks")).firstMatch
        let alphaID = try XCTUnwrap(savedAlpha.identifier.split(separator: ".").last)
        tap(back)
        assertShelfOrder(split, hidden: [merged])

        try await changePeer("split")
        openHomeForm()
        tap(manage, scrolling: true)
        tap(sync)
        XCTAssertTrue(importedOrder.waitForExistence(timeout: 8), app.debugDescription)
        try await expectReads(2)
        tap(back)
        assertShelfOrder(["Continue Watching", "Alpha Picks", "Next Up"], hidden: [merged])

        openHomeForm()
        XCTAssertTrue(grouping.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<3 where grouping.value as? String != "1" {
            grouping.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        }
        XCTAssertEqual(grouping.value as? String, "1", app.debugDescription)
        assertShelfOrder([merged, "Alpha Picks"], hidden: Array(split.prefix(2)))

        for (index, phase) in ["inherited", "raced", "merged"].enumerated() {
            try await changePeer(phase)
            openHomeForm()
            XCTAssertEqual(grouping.value as? String, "1")
            tap(manage, scrolling: true)
            tap(sync)
            XCTAssertTrue((phase == "merged" ? importedOrder : upToDate).waitForExistence(timeout: 8), app.debugDescription)
            try await expectReads(index + 3, races: index == 0 ? 0 : 1)
            tap(back)
            let expected = phase == "merged" ? ["Alpha Picks", merged] : [merged, "Alpha Picks"]
            assertShelfOrder(expected, hidden: Array(split.prefix(2)))
        }

        openHomeForm()
        let alphaToggleID = "home.row.external-chart:custom:" + alphaID
        let moveAlphaDown = app.cells.containing(.switch, identifier: alphaToggleID).buttons["Move Down"].firstMatch
        tap(moveAlphaDown, scrolling: true)
        assertShelfOrder(["Alpha Picks", merged], hidden: Array(split.prefix(2)))
        try await changePeer("original")
        openHomeForm()
        tap(manage, scrolling: true)
        tap(sync)
        XCTAssertTrue(upToDate.waitForExistence(timeout: 8), app.debugDescription)
        try await expectReads(6, races: 1)
        tap(back)
        assertShelfOrder(["Alpha Picks", merged], hidden: Array(split.prefix(2)))
    }

    private struct PeerActivityOrderState: Decodable {
        let reads: Int
        let writes: Int
        let races: Int
    }

    @MainActor
    func testOptInContinueListeningPagesAndResumesTheExactAudioTitle() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_HOME_LISTENING_URL"],
              let base = URL(string: address), base.host == "127.0.0.1" else {
            throw XCTSkip("Run with the signed Home Continue Listening fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO",
                               "-resumePlayback", "YES"]
        app.launch()

        func tap(_ element: XCUIElement) {
            XCTAssertTrue(element.waitForExistence(timeout: 10), app.debugDescription)
            element.tap()
        }

        func state() async throws -> HomeListeningState {
            let (data, response) = try await URLSession.shared.data(from: base.appending(path: "_fixture/listening"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(HomeListeningState.self, from: data)
        }

        func openHomeEditor() {
            tap(app.buttons["home.options"])
            tap(app.buttons["Edit Home"])
            XCTAssertTrue(app.navigationBars["Edit Home"].waitForExistence(timeout: 8), app.debugDescription)
        }

        func scrollToListening(_ element: XCUIElement) {
            let editor = app.collectionViews.containing(.switch, identifier: "home.activity.merge").firstMatch
            let form = editor.exists ? editor.frame : app.frame
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let x = form.minX + form.width * 0.6 - app.frame.minX
            let upper = origin.withOffset(CGVector(dx: x, dy: form.minY + form.height * 0.36 - app.frame.minY))
            let lower = origin.withOffset(CGVector(dx: x, dy: form.minY + form.height * 0.78 - app.frame.minY))
            for _ in 0..<15 {
                if element.exists, form.insetBy(dx: 12, dy: 30).contains(CGPoint(x: element.frame.midX, y: element.frame.midY)) { break }
                lower.press(forDuration: 0.08, thenDragTo: upper)
            }
        }

        func setListening(_ element: XCUIElement, to value: String) {
            for _ in 0..<3 where element.value as? String != value {
                element.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
            }
            XCTAssertEqual(element.value as? String, value, app.debugDescription)
        }

        signIn(to: address, in: app)
        openHomeEditor()
        let initial = try await state()
        XCTAssertEqual(initial.offsets, [])
        XCTAssertEqual(initial.playbackInfo, 0)
        let setting = app.switches["home.row.builtin:resumeAudio"]
        scrollToListening(setting)
        XCTAssertTrue(setting.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(setting.value as? String, "0")
        setListening(setting, to: "1")
        tap(app.navigationBars["Edit Home"].buttons["Done"])

        let heading = app.staticTexts["catalog.shelf.heading.builtin:resumeAudio"]
        XCTAssertTrue(heading.waitForExistence(timeout: 12), app.debugDescription)
        let first = app.buttons["catalog.item.fixture-audiobook"].firstMatch
        XCTAssertTrue(first.exists, app.debugDescription)
        XCTAssertFalse(app.buttons["catalog.item.fixture-listening-video"].exists)
        XCTAssertFalse(app.buttons["catalog.item.fixture-listening-finished"].exists)
        tap(app.buttons["home.listening.loadMore"])
        XCTAssertTrue(app.buttons["catalog.item.fixture-listening-second"].waitForExistence(timeout: 8), app.debugDescription)
        let paged = try await state()
        XCTAssertEqual(paged.offsets, [0, 3])
        XCTAssertEqual(paged.playbackInfo, 0)

        tap(first)
        let resume = app.buttons["detail.play"]
        XCTAssertTrue(resume.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(resume.label.contains("Resume"), app.debugDescription)
        tap(resume)
        XCTAssertTrue(app.staticTexts["playback.audio.title"].waitForExistence(timeout: 14), app.debugDescription)
        XCTAssertEqual(app.staticTexts["playback.audio.title"].label, "The Music Fixture")
        XCTAssertFalse(app.buttons["playback.audio.controls"].exists)
        var playing = try await state()
        for _ in 0..<30 where playing.starts.isEmpty || playing.streams == 0 {
            try await Task.sleep(for: .milliseconds(200))
            playing = try await state()
        }
        XCTAssertEqual(playing.playbackInfo, 1)
        XCTAssertGreaterThan(playing.streams, 0)
        XCTAssertEqual(playing.starts.first?.id, "fixture-audiobook")
        XCTAssertEqual(playing.starts.first?.ticks, 160_000_000)
        tap(app.playerCloseControl)
    }

    private struct HomeListeningState: Decodable {
        struct Start: Decodable {
            let id: String
            let ticks: Int64
        }

        let offsets: [Int]
        let starts: [Start]
        let playbackInfo: Int
        let streams: Int
    }

    private struct ActivityOrderState: Decodable {
        let merged: Bool
        let order: [String]
        let writes: Int
        let lostReceipt: Bool
        let preserved: Bool
    }

    private struct MixedOrderState: Decodable {
        let writes: Int
        let order: [String]
        let raced: Bool
        let lostReceipt: Bool
        let preserved: Bool
    }

    private struct LinkedOrderState: Decodable {
        let writes: Int
        let linkedOrder: [String]
        let raced: Bool
        let lostReceipt: Bool
        let preserved: Bool
    }

    private struct VisibilityState: Decodable {
        let title: String
        let enabled: Bool?
        let writes: Int
        let lostReceipt: Bool
        let preserved: Bool
    }

    private struct LinkedEditState: Decodable {
        let writes: Int
        let title: String
        let revoked: Bool
        let lostReceipt: Bool
        let preserved: Bool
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

    @MainActor
    private func signIn(to address: String, in app: XCUIApplication) {
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], "viewer")] {
            tapLoginControl(field, in: app)
            let focused = app.textFields.matching(
                NSPredicate(format: "identifier == %@ AND hasKeyboardFocus == true", field.identifier)
            ).firstMatch
            if !focused.waitForExistence(timeout: 3) { tapLoginControl(field, in: app) }
            XCTAssertTrue(focused.waitForExistence(timeout: 5), app.debugDescription)
            field.typeText(value)
        }
        tapLoginControl(app.buttons["login.signIn"], in: app)
    }

    @MainActor
    private func tapLoginControl(_ element: XCUIElement, in app: XCUIApplication) {
        let screen = app.frame
        let origin = app.coordinate(withNormalizedOffset: .zero)
        for _ in 0..<24 {
            let keyboard = app.keyboards.firstMatch
            let keyboardContainer = app.otherElements["inputView"].firstMatch
            let keyboardTop = [keyboard, keyboardContainer].filter(\.exists).map { $0.frame.minY }.min()
            let bottom = keyboardTop.map { $0 - 12 } ?? screen.maxY - 50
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
}
#endif
