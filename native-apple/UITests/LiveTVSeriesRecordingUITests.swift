import Foundation
import XCTest

#if os(iOS)
final class LiveTVSeriesRecordingUITests: XCTestCase {
    @MainActor
    func testJellyfinEditsSeriesAndKeepsRecordingActions() async throws {
        try await exercise(provider: "Jellyfin", addressKey: "MOONFIN_JELLYFIN_DVR_URL")
    }

    @MainActor
    func testEmbyEditsSeriesAndPreservesChannelBindings() async throws {
        try await exercise(provider: "Emby", addressKey: "MOONFIN_EMBY_DVR_URL")
    }

    @MainActor
    func testScheduledRecordingsGroupsEligibleTimersAndCancelsOnlyTheConfirmedTimer() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_LIVE_DVR_SCHEDULE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1",
              let provider = environment["MOONFIN_LIVE_DVR_SCHEDULE_PROVIDER"] else {
            throw XCTSkip("Run with the authenticated scheduled recordings fixture.")
        }
        continueAfterFailure = false
        let app = signIn(provider: provider, address: address)
        openLiveTV(in: app)
        tap(app.buttons["Scheduled Recordings"])
        XCTAssertTrue(app.navigationBars["Scheduled Recordings"].waitForExistence(timeout: 10))

        func row(_ title: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        }
        let later = row("Later Today")
        let active = row("Active Now")
        let tomorrow = row("Tomorrow Timer")
        XCTAssertTrue(later.waitForExistence(timeout: 10))
        XCTAssertTrue(active.exists)
        XCTAssertTrue(tomorrow.exists)
        for excluded in ["Cancelled Timer", "Completed Timer", "Failed Timer", "Ended Timer", "Unset Start Timer"] {
            XCTAssertFalse(row(excluded).exists, "Provider-ineligible timer was displayed: \(excluded)")
        }
        let todayHeader = app.staticTexts["Today"]
        let tomorrowHeader = app.staticTexts["Tomorrow"]
        XCTAssertTrue(todayHeader.exists)
        XCTAssertTrue(tomorrowHeader.exists)
        XCTAssertLessThan(todayHeader.frame.midY, later.frame.midY)
        XCTAssertLessThan(later.frame.midY, active.frame.midY)
        XCTAssertLessThan(active.frame.midY, tomorrowHeader.frame.midY)
        XCTAssertLessThan(tomorrowHeader.frame.midY, tomorrow.frame.midY)

        let confirm = app.buttons["Cancel Recording"]
        func enterConfirmation(for timer: XCUIElement) {
            tap(timer)
            XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        }
        func checkNoWrites() async throws {
            let fixture = try await scheduleFixtureState(at: url)
            XCTAssertTrue(fixture.deleteAttempts.isEmpty)
            XCTAssertTrue(fixture.unexpectedWrites.isEmpty)
        }

        try await checkNoWrites()
        enterConfirmation(for: tomorrow)
        try await changeScheduleFixture(at: url, phase: "changed")
        tap(confirm)
        let error = app.alerts.firstMatch
        XCTAssertTrue(error.waitForExistence(timeout: 8))
        tap(error.buttons["OK"])
        try await checkNoWrites()

        enterConfirmation(for: tomorrow)
        try await changeScheduleFixture(at: url, phase: "external")
        tap(confirm)
        XCTAssertTrue(tomorrow.waitForNonExistence(timeout: 8))
        try await checkNoWrites()

        enterConfirmation(for: later)
        try await changeScheduleFixture(at: url, phase: "revoked")
        tap(confirm)
        XCTAssertTrue(error.waitForExistence(timeout: 8))
        tap(error.buttons["OK"])
        try await checkNoWrites()

        enterConfirmation(for: later)
        try await changeScheduleFixture(at: url, phase: "valid")
        tap(confirm)
        XCTAssertTrue(later.waitForNonExistence(timeout: 8))
        XCTAssertTrue(active.exists)

        enterConfirmation(for: active)
        try await changeScheduleFixture(at: url, phase: "ambiguous")
        tap(confirm)
        XCTAssertTrue(active.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["No Scheduled Recordings"].waitForExistence(timeout: 8))

        let fixture = try await scheduleFixtureState(at: url)
        XCTAssertEqual(fixture.deleteAttempts, ["scheduled", "active"])
        XCTAssertEqual(fixture.deletions, ["scheduled", "active"])
        XCTAssertEqual(fixture.exactReads.filter { $0 == "scheduled" }, ["scheduled", "scheduled"])
        XCTAssertEqual(fixture.exactReads.filter { $0 == "active" }, ["active", "active"])
        XCTAssertGreaterThanOrEqual(fixture.policyReads, 5)
        XCTAssertGreaterThanOrEqual(fixture.listReads, 1)
        XCTAssertTrue(fixture.invalidReads.isEmpty)
        XCTAssertTrue(fixture.unexpectedWrites.isEmpty)
        XCTAssertTrue(fixture.tunerReads.isEmpty)
    }

    private func changeScheduleFixture(at url: URL, phase: String) async throws {
        var request = URLRequest(url: url.appending(path: "fixture/phase/\(phase)"))
        request.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
    }

    private func scheduleFixtureState(at url: URL) async throws -> ScheduleFixtureState {
        let (data, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/state"))
        return try JSONDecoder().decode(ScheduleFixtureState.self, from: data)
    }

    private struct ScheduleFixtureState: Decodable {
        let policyReads: Int
        let listReads: Int
        let exactReads: [String]
        let invalidReads: [String]
        let deleteAttempts: [String]
        let deletions: [String]
        let unexpectedWrites: [String]
        let tunerReads: [String]
    }

    @MainActor
    private func exercise(provider: String, addressKey: String) async throws {
        guard let address = ProcessInfo.processInfo.environment[addressKey],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated series recording fixture.")
        }
        continueAfterFailure = false
        let app = signIn(provider: provider, address: address)
        editExistingSeries(in: app, provider: provider)

        tap(app.buttons["Existing Series"])
        tap(app.buttons["dvr.series.episodes"])
        XCTAssertTrue(app.buttons["New Episodes Only"].waitForExistence(timeout: 6))
        tap(app.navigationBars.buttons.firstMatch)
        app.swipeUp()
        tap(app.buttons["dvr.series.cancelRecording"])
        tap(app.buttons["Cancel Recording"])
        XCTAssertTrue(app.navigationBars["Series Recordings"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Existing Series"].exists)

        tap(app.navigationBars.buttons.firstMatch)
        tap(app.buttons["Fixture Channel"])
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Upcoming Series")).firstMatch)
        tap(app.buttons["Record"])
        XCTAssertTrue(app.staticTexts["Recording Scheduled"].waitForExistence(timeout: 8))
        tap(app.buttons["Record Series"])
        tap(app.buttons["Episodes Not Already Recorded"])
        XCTAssertTrue(app.staticTexts["Series Recording Scheduled"].waitForExistence(timeout: 8))

        let (data, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/state"))
        let state = try JSONDecoder().decode(FixtureState.self, from: data)
        XCTAssertEqual(state.updates, 1)
        XCTAssertEqual(state.deleted, 1)
        XCTAssertEqual(state.singleCreated, 1)
        XCTAssertEqual(state.seriesCreated, 1)
        XCTAssertGreaterThanOrEqual(state.ruleLoads, 3)
    }

    @MainActor
    private func signIn(provider: String, address: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        for (field, text) in [(app.textFields["login.address"], address), (app.textFields["login.username"], "viewer")] {
            reveal(field, in: app)
            tap(field)
            field.typeText(text)
            if field.identifier == "login.address", provider == "Emby" {
                let providerPicker = app.buttons["login.type"]
                reveal(providerPicker, in: app)
                tap(providerPicker)
                tap(app.buttons["Emby"])
            }
        }
        let signIn = app.buttons["login.signIn"]
        reveal(signIn, in: app)
        tap(signIn)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12))
        return app
    }

    @MainActor
    private func openLiveTV(in app: XCUIApplication) {
        let libraries = app.tabBars.buttons["Libraries"]
        let liveTV = app.buttons["Live TV"]
        XCTAssertTrue(libraries.waitForExistence(timeout: 10))
        for _ in 0..<3 {
            if liveTV.exists { break }
            if !libraries.isHittable { app.swipeDown() }
            libraries.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        if !liveTV.exists {
            let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            screenshot.lifetime = .keepAlways
            add(screenshot)
        }
        tap(liveTV)
    }

    @MainActor
    private func editExistingSeries(in app: XCUIApplication, provider: String) {
        openLiveTV(in: app)
        tap(app.buttons["Series Recordings"])
        tap(app.buttons["Existing Series"])
        XCTAssertTrue(app.navigationBars["Series Settings"].waitForExistence(timeout: 6))

        let save = app.buttons["dvr.series.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 6))
        XCTAssertFalse(save.isEnabled)
        tap(app.buttons["dvr.series.episodes"])
        XCTAssertTrue(app.buttons["Episodes Not Already Recorded"].waitForExistence(timeout: 6), app.debugDescription)
        tap(app.buttons["New Episodes Only"])
        XCTAssertTrue(save.isEnabled)
        if provider == "Jellyfin" {
            let anyChannel = app.switches["dvr.series.anyChannel"]
            XCTAssertTrue(anyChannel.waitForExistence(timeout: 8))
            let control = anyChannel.switches.firstMatch
            if control.exists {
                control.tap()
            } else {
                anyChannel.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
            }
            XCTAssertEqual(anyChannel.value as? String, "1")
        } else {
            XCTAssertFalse(app.switches["dvr.series.anyChannel"].exists)
        }
        tap(app.buttons["dvr.series.prePadding"])
        tap(app.buttons["1 minute"])
        tap(app.buttons["dvr.series.keep"])
        tap(app.buttons["10"])
        tap(save)
        XCTAssertTrue(app.navigationBars["Series Recordings"].waitForExistence(timeout: 10))
    }

    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<30 {
            if element.isHittable { return }
            app.swipeUp()
        }
    }

    private struct FixtureState: Decodable {
        let updates: Int
        let deleted: Int
        let singleCreated: Int
        let seriesCreated: Int
        let ruleLoads: Int
    }

    @MainActor
    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), element.debugDescription)
        element.tap()
    }
}
#endif
