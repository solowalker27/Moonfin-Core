#if os(iOS)
import Foundation
import UIKit
import XCTest

final class DownloadActivityUITests: XCTestCase {
    private struct State: Decodable {
        struct Transfer: Decodable {
            let item: String
            let device: String
            let session: String?
            let source: String?
        }
        struct Event: Decodable {
            let event: String
            let item: String?
            let device: String
            let session: String
            let source: String?
            let ticks: Int64
            let usesWritableItem: Bool
        }
        let requests: [Transfer]
        let events: [Event]
        let device: String

        func after(_ earlier: State) -> State {
            State(requests: Array(requests.dropFirst(earlier.requests.count)),
                  events: Array(events.dropFirst(earlier.events.count)), device: device)
        }
    }

    @MainActor
    func testManualAndSmartConversionsReportTheirOwnSessionWhileOtherSavesStaySilent() async throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("Run this complete walkthrough on iPhone.") }
        let (app, url) = try launchFixture()
        let previous = try await state(url)
        openSettings(in: app)
        let reporting = app.switches["settings.downloads.reportActivity"].firstMatch
        XCTAssertTrue(reporting.waitForExistence(timeout: 8), app.debugDescription)
        setReporting(true, on: reporting, in: app)
        choose("Mobile (360p)", from: app.buttons["settings.downloads.defaultQuality"].firstMatch, in: app)
        closeSettings(in: app)

        try await download("manual", title: "Activity Manual", quality: "Mobile (360p)", url: url, in: app)
        try await download("original", title: "Activity Original", quality: "Original", url: url, in: app)
        openTitle("series", title: "Activity Series", in: app)
        let smart = app.buttons["detail.smartDownloads"].firstMatch
        for _ in 0..<7 where !smart.isHittable { app.swipeUp() }
        tap(smart, in: app)
        tap(app.buttons["smartDownloads.save"].firstMatch, in: app)
        closeTitle(in: app)
        let reported = try await waitForState(url, after: previous) {
            $0.events.filter { $0.event == "Stopped" }.count == 2
        }
        XCTAssertEqual(Set(reported.requests.map(\.item)), ["manual", "original", "episode"])
        try assertSession("manual", from: reported, events: ["Playing", "Progress", "Stopped"])
        try assertSession("episode", from: reported, events: ["Playing", "Stopped"])
        let original = try XCTUnwrap(reported.requests.first { $0.item == "original" })
        XCTAssertNil(original.session)
        XCTAssertEqual(original.device, reported.device)

        openSettings(in: app)
        setReporting(false, on: reporting, in: app)
        closeSettings(in: app)
        try await download("silent", title: "Activity Silent", quality: "Mobile (360p)", url: url, in: app)
        tab("Downloads", in: app)
        XCTAssertTrue(app.buttons["downloads.item.silent"].firstMatch.waitForExistence(timeout: 15), app.debugDescription)
        let after = try await state(url).after(previous)
        XCTAssertEqual(after.events.count, reported.events.count)
        let silent = try XCTUnwrap(after.requests.first { $0.item == "silent" })
        XCTAssertNotNil(silent.session)
        XCTAssertEqual(silent.device, after.device)
        openSettings(in: app)
        setReporting(true, on: reporting, in: app)
        choose("Original", from: app.buttons["settings.downloads.defaultQuality"].firstMatch, in: app)
    }

    @MainActor
    func testIPadDownloadSettingsAppliesToAnActualConvertedTransfer() async throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("Run this top-tab walkthrough on iPad.") }
        let (app, url) = try launchFixture()
        let previous = try await state(url)
        openSettings(in: app)
        let reporting = app.switches["settings.downloads.reportActivity"].firstMatch
        XCTAssertTrue(reporting.waitForExistence(timeout: 8), app.debugDescription)
        let wasEnabled = reporting.value as? String == "1"
        setReporting(!wasEnabled, on: reporting, in: app)
        setReporting(wasEnabled, on: reporting, in: app)
        closeSettings(in: app)

        openTitle("silent", title: "Activity Silent", in: app)
        let action = app.buttons["detail.download"].firstMatch
        for _ in 0..<6 where !action.isHittable { app.swipeUp() }
        choose("Mobile (360p)", from: action, in: app)
        let state = try await waitForState(url, after: previous) { state in
            state.requests.contains { $0.item == "silent" }
                && (!wasEnabled || state.events.contains { $0.event == "Stopped" })
        }
        let transfer = try XCTUnwrap(state.requests.first { $0.item == "silent" })
        XCTAssertNotNil(transfer.session)
        if wasEnabled {
            try assertSession("silent", from: state, events: ["Playing", "Stopped"])
        } else {
            XCTAssertEqual(transfer.device, state.device)
            XCTAssertTrue(state.events.isEmpty)
        }
    }

    @MainActor
    private func launchFixture() throws -> (XCUIApplication, URL) {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_DOWNLOAD_ACTIVITY_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Download Activity fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
            "-downloadWiFiOnly", "NO", "-downloadStorageLimitMB", "0", "-detailStyleDefault", "native"]
        app.launch()
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], "viewer")] {
            revealLoginControl(field, in: app)
            tap(field, in: app)
            field.typeText(value)
        }
        let signIn = app.buttons["login.signIn"]
        revealLoginControl(signIn, in: app)
        tap(signIn, in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        return (app, url)
    }

    private func assertSession(_ item: String, from state: State, events: [String]) throws {
        let transfer = try XCTUnwrap(state.requests.first { $0.item == item })
        let session = try XCTUnwrap(transfer.session)
        XCTAssertNotEqual(transfer.device, state.device)
        let relevant = state.events.filter { $0.session == session }
        XCTAssertEqual(relevant.map(\.event), events)
        XCTAssertTrue(relevant.allSatisfy {
            $0.device == transfer.device && $0.source == transfer.source && $0.ticks == 90_000_003 && !$0.usesWritableItem
        })
        XCTAssertTrue(relevant.dropLast().allSatisfy { $0.item == item })
        XCTAssertNil(relevant.last?.item)
    }

    private func state(_ url: URL) async throws -> State {
        let (body, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/activity"))
        return try JSONDecoder().decode(State.self, from: body)
    }

    private func waitForState(_ url: URL, after previous: State? = nil, _ matches: (State) -> Bool) async throws -> State {
        for _ in 0..<130 {
            let observed = try await state(url)
            let relevant = previous.map { observed.after($0) } ?? observed
            if matches(relevant) { return relevant }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTFail("The fixture did not observe the expected transfer state")
        throw URLError(.timedOut)
    }

    @MainActor
    private func download(_ item: String, title: String, quality: String, url: URL, in app: XCUIApplication) async throws {
        openTitle(item, title: title, in: app)
        let button = app.buttons["detail.download"].firstMatch
        for _ in 0..<6 where !button.isHittable { app.swipeUp() }
        choose(quality, from: button, in: app)
        closeTitle(in: app)
        _ = try await waitForState(url) { $0.requests.contains { $0.item == item } }
    }

    @MainActor
    private func openTitle(_ item: String, title: String, in app: XCUIApplication) {
        tab("Search", in: app)
        let search = app.searchFields.firstMatch
        tap(search, in: app)
        let clear = search.buttons["Clear text"].firstMatch
        if clear.isHittable { clear.tap() }
        // Clearing the native iPad search field can end editing.
        let entry = search.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.5))
        entry.tap()
        if !app.keyboards.firstMatch.waitForExistence(timeout: 3) { entry.tap() }
        search.typeText(title)
        tap(app.buttons["catalog.item.\(item)"].firstMatch, in: app)
    }

    @MainActor
    private func closeTitle(in app: XCUIApplication) {
        let quickLookClose = app.buttons["detail.quickLook.close"].firstMatch
        tap(quickLookClose.exists ? quickLookClose : app.navigationBars.buttons["BackButton"].firstMatch, in: app)
        let close = app.navigationBars["Search"].buttons["Close"].firstMatch
        if close.isHittable {
            tap(close, in: app)
        } else {
            let hide = app.keyboards.buttons["Hide keyboard"].firstMatch
            let submit = app.keyboards.buttons["Search"].firstMatch
            if hide.isHittable { tap(hide, in: app) }
            else if submit.isHittable { tap(submit, in: app) }
        }
    }

    @MainActor
    private func setReporting(_ enabled: Bool, on row: XCUIElement, in app: XCUIApplication) {
        let expected = enabled ? "1" : "0"
        if row.value as? String != expected {
            let control = row.switches.firstMatch
            if control.exists {
                tap(control, in: app)
            } else {
                XCTAssertTrue(row.isHittable, app.debugDescription)
                row.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
            }
        }
        XCTAssertEqual(row.value as? String, expected, app.debugDescription)
    }

    @MainActor
    private func openSettings(in app: XCUIApplication) {
        tab("Settings", in: app)
        let picker = app.buttons["settings.downloads.defaultQuality"].firstMatch
        if !picker.exists {
            let row = app.buttons["settings.downloads"].firstMatch
            for _ in 0..<9 where !row.isHittable { app.swipeUp() }
            tap(row, in: app)
        }
    }

    @MainActor
    private func closeSettings(in app: XCUIApplication) {
        tap(app.navigationBars.buttons["BackButton"].firstMatch, in: app)
    }

    @MainActor
    private func choose(_ title: String, from control: XCUIElement, in app: XCUIApplication) {
        tap(control, in: app)
        tap(app.buttons[title].firstMatch, in: app)
    }

    @MainActor
    private func tab(_ title: String, in app: XCUIApplication) {
        let phone = app.tabBars.buttons[title].firstMatch
        let tab = phone.exists ? phone : app.buttons[title].firstMatch
        for _ in 0..<4 where !tab.isHittable { app.swipeDown() }
        tap(tab, in: app)
    }

    @MainActor
    private func revealLoginControl(_ control: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<36 where !control.exists { app.swipeUp(velocity: .fast) }
        let form = app.collectionViews.firstMatch
        let upper = form.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.26))
        let lower = form.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.51))
        let navigationBottom = app.navigationBars.firstMatch.frame.maxY
        let keyboard = app.keyboards.firstMatch
        for _ in 0..<8 {
            let midpoint = control.frame.midY
            let keyboardTop = keyboard.exists ? keyboard.frame.minY : app.frame.maxY
            let fieldBottom = keyboardTop > navigationBottom ? min(keyboardTop, app.frame.maxY) : app.frame.maxY
            if control.isHittable, midpoint > navigationBottom + 24, midpoint < fieldBottom - 24 { break }
            if midpoint <= navigationBottom + 24 {
                upper.press(forDuration: 0.05, thenDragTo: lower)
            } else {
                lower.press(forDuration: 0.05, thenDragTo: upper)
            }
        }
    }

    @MainActor
    private func tap(_ element: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(element.isHittable, app.debugDescription)
        element.tap()
    }
}
#endif
