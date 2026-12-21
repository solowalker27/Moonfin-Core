import XCTest

#if os(iOS)
final class HomeVisibilityUITests: XCTestCase {
    // test/ui/widgets/focus/context_action_home_dismissals_test.dart
    func testHideFromContinueWatchingAndRestoreFromHomeOptions() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo"]
        app.launch()
        let episode = app.buttons["catalog.item.harbor-lights-pilot"]
        XCTAssertTrue(episode.waitForExistence(timeout: 10))
        episode.press(forDuration: 1)
        app.buttons["Hide from Continue Watching"].tap()
        XCTAssertTrue(episode.waitForNonExistence(timeout: 8))
        app.buttons["home.options"].tap()
        app.buttons["Restore Hidden Titles"].tap()
        XCTAssertTrue(episode.waitForExistence(timeout: 10))
        episode.tap()
        let action = app.buttons["detail.play"]
        XCTAssertTrue(action.waitForExistence(timeout: 8))
        XCTAssertTrue(action.label.contains("Resume"))
    }


    // test/ui/screens/home/home_row_failure_test.dart
    @MainActor
    func testStockJellyfinHomeRetainsFailedResumeShelfUntilAnAuthorizedRefresh() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_HOME_RECOVERY_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1",
              let username = environment["MOONFIN_HOME_RECOVERY_USER"],
              let password = environment["MOONFIN_HOME_RECOVERY_PASSWORD"],
              let fixtureKey = environment["MOONFIN_HOME_RECOVERY_KEY"],
              let oldTitle = environment["MOONFIN_HOME_RECOVERY_OLD_ITEM"],
              let newTitle = environment["MOONFIN_HOME_RECOVERY_NEW_ITEM"],
              let healthyTitle = environment["MOONFIN_HOME_RECOVERY_HEALTHY_ITEM"] else {
            throw XCTSkip("Run the disposable stock Jellyfin Home recovery integration.")
        }
        continueAfterFailure = false

        func fixture(_ action: String = "state") async throws -> HomeRecoveryReceipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.setValue(fixtureKey, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            if action != "state" { request.httpMethod = "POST" }
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(HomeRecoveryReceipt.self, from: data)
        }

        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-alwaysAuthenticateSavedProfiles", "NO",
                               "-startupAccountBehavior", "chooseEveryTime", "-mergeOpenServerLibraries", "NO"]
        app.launch()
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], username),
                               (app.secureTextFields["login.password"], password)] {
            for _ in 0..<8 where !field.isHittable { app.swipeUp() }
            XCTAssertTrue(field.waitForExistence(timeout: 10))
            field.tap()
            field.typeText(value)
        }
        let signIn = app.buttons["login.signIn"]
        for _ in 0..<8 where !signIn.isHittable { app.swipeUp() }
        XCTAssertTrue(signIn.waitForExistence(timeout: 10))
        signIn.tap()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12))
        let skipPasswordSave = app.buttons["Not Now"]
        if skipPasswordSave.waitForExistence(timeout: 2) { skipPasswordSave.tap() }

        let resume = app.staticTexts["catalog.shelf.heading.builtin:resume"]
        let latest = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@", "catalog.shelf.heading.builtin:latest")).firstMatch
        func inResume(_ id: String) -> Bool {
            guard resume.exists, latest.exists else { return false }
            let lower = resume.frame.maxY
            let upper = latest.frame.minY
            return app.buttons.matching(identifier: "catalog.item." + id).allElementsBoundByIndex.contains {
                $0.frame.midY > lower && $0.frame.midY < upper
            }
        }
        XCTAssertTrue(resume.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(latest.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(inResume(oldTitle), app.debugDescription)
        XCTAssertFalse(inResume(newTitle))
        XCTAssertLessThan(resume.frame.minY, latest.frame.minY)

        let latestTile = app.buttons["catalog.item." + healthyTitle].firstMatch
        XCTAssertTrue(latestTile.exists)
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.73))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.62))
        start.press(forDuration: 0.08, thenDragTo: end)
        let anchor = resume.frame.minY
        let options = app.buttons["home.options"]
        let refreshHome = app.buttons["home.refresh"]

        func refresh(after previous: HomeRecoveryReceipt, until updated: (HomeRecoveryReceipt) -> Bool) async throws {
            XCTAssertTrue(options.waitForExistence(timeout: 6))
            options.tap()
            XCTAssertTrue(refreshHome.waitForExistence(timeout: 6), "Home Options provides an accessible Refresh Home action.")
            refreshHome.tap()
            for _ in 0..<35 {
                let receipt = try await fixture()
                if updated(receipt), receipt.latestReads > previous.latestReads {
                    try await Task.sleep(for: .milliseconds(850))
                    XCTAssertEqual(receipt.wrongViewer, 0)
                    return
                }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTFail("Home did not issue its deliberate refresh to the exact Jellyfin viewer.")
        }

        let failed = try await fixture("fail")
        try await refresh(after: failed) { $0.resumeFailures > failed.resumeFailures }
        XCTAssertTrue(inResume(oldTitle), "A transient refresh must keep the viewer’s visible Continue Watching item.")
        XCTAssertFalse(inResume(newTitle))
        XCTAssertTrue(latest.exists)
        XCTAssertTrue(latestTile.exists)
        XCTAssertLessThan(resume.frame.minY, latest.frame.minY, "The unaffected shelf must remain after Continue Watching.")
        XCTAssertEqual(resume.frame.minY, anchor, accuracy: 16, "Refreshing a failed shelf keeps the current vertical position.")

        let restored = try await fixture("recover")
        try await refresh(after: restored) { $0.resumeSuccesses > restored.resumeSuccesses }
        XCTAssertTrue(inResume(newTitle), app.debugDescription)
        XCTAssertFalse(inResume(oldTitle), "A successful refresh replaces a stale bookmark with the stock response.")
        XCTAssertTrue(latest.exists)
        XCTAssertTrue(latestTile.exists)
        XCTAssertLessThan(resume.frame.minY, latest.frame.minY)

        let empty = try await fixture("empty")
        try await refresh(after: empty) { $0.resumeSuccesses > empty.resumeSuccesses }
        XCTAssertTrue(resume.waitForNonExistence(timeout: 8), "An authorized empty result clears the old shelf.")
        XCTAssertTrue(latest.exists)
    }

    private struct HomeRecoveryReceipt: Decodable {
        let resumeFailures: Int
        let resumeSuccesses: Int
        let latestReads: Int
        let wrongViewer: Int
    }
}
#endif
