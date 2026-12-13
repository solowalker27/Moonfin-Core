import Foundation
import XCTest

#if os(iOS)
final class AetherCompatibilityUITests: XCTestCase {
    @MainActor
    func testUnsupportedMatroskaOffersCompatibilityPlaybackInTheNativePlayer() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_AETHER_COMPATIBILITY_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated loopback Matroska fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-applyEDL", "YES"]
        app.launch()
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], "viewer")] {
            tap(field, in: app)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"], in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10))
        tap(app.tabBars.buttons["Search"], in: app)
        let field = app.searchFields.firstMatch
        tap(field, in: app)
        field.typeText("Fixture Matroska")
        let movie = app.buttons["catalog.item.11111111111111111111111111111111"]
        tap(movie, in: app)
        tap(app.buttons["detail.play"], in: app)
        let alert = app.alerts["Playback Unavailable"]
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        alert.buttons["Try Compatibility Playback"].tap()

        let toggle = app.buttons["playback.compatibility.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 12))
        XCTAssertEqual(toggle.label, "Pause")
        toggle.tap()
        let paused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Play"), object: toggle)
        XCTAssertEqual(XCTWaiter.wait(for: [paused], timeout: 5), .completed)
        app.buttons["playback-close"].tap()
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 8))
    }

    @MainActor
    func testCompatibilityTimelineUsesTheDecodedSourceClockAndHidesWithTheControls() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_AETHER_TIMELINE_FIXTURE_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run the authenticated Matroska fixture with --video-timeline.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime", "-applyEDL", "YES"]
        app.launch()
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], "viewer")] {
            tap(field, in: app)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"], in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10), app.debugDescription)

        func tab(_ label: String) -> XCUIElement {
            let compact = app.tabBars.buttons[label].firstMatch
            return compact.exists ? compact : app.buttons[label].firstMatch
        }

        tap(tab("Settings"), in: app)
        let settingsSearch = app.searchFields.firstMatch
        tap(settingsSearch, in: app)
        settingsSearch.typeText("video timeline")
        tap(app.buttons["settings.search.result.video-timeline"], in: app)
        let enable = app.switches["settings.videoTimeline.enabled"]
        XCTAssertTrue(enable.waitForExistence(timeout: 8), app.debugDescription)
        if enable.value as? String != "1" {
            let inner = enable.switches.firstMatch
            if inner.exists && inner.isHittable { inner.tap() }
            else { enable.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap() }
        }
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: enable)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 4), .completed, app.debugDescription)

        tap(tab("Search"), in: app)
        let field = app.searchFields.firstMatch
        tap(field, in: app)
        field.typeText("Fixture Matroska")
        let movie = app.buttons["catalog.item.11111111111111111111111111111111"]
        tap(movie, in: app)
        tap(app.buttons["detail.play"], in: app)
        let alert = app.alerts["Playback Unavailable"]
        XCTAssertTrue(alert.waitForExistence(timeout: 10), app.debugDescription)
        tap(alert.buttons["Try Compatibility Playback"], in: app)

        let slider = app.sliders["playback.videoTimeline.slider"]
        let elapsed = app.staticTexts["playback.videoTimeline.belowLeft"]
        let total = app.staticTexts["playback.videoTimeline.belowRight"]
        let end = app.staticTexts["playback.videoTimeline.aboveRight"]
        let toggle = app.buttons["playback.compatibility.toggle"]
        let speed = app.buttons["playback.speed"]
        let close = app.buttons["playback-close"]
        XCTAssertTrue(slider.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertEqual(total.label, "3:00", app.debugDescription)
        XCTAssertEqual(toggle.label, "Pause")
        tap(toggle, in: app)
        let paused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Play"), object: toggle)
        XCTAssertEqual(XCTWaiter.wait(for: [paused], timeout: 5), .completed)

        func seconds() -> Int? {
            guard elapsed.exists else { return nil }
            let fields = elapsed.label.split(separator: ":").compactMap { Int($0) }
            return fields.count == 2 ? fields[0] * 60 + fields[1] : nil
        }

        slider.adjust(toNormalizedSliderPosition: 0.25)
        let sought = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            seconds().map { (34...68).contains($0) } ?? false
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [sought], timeout: 8), .completed, app.debugDescription)
        let soughtSource = try XCTUnwrap(seconds())
        let originalEnd = end.label
        tap(speed, in: app)
        tap(app.buttons["2×"], in: app)
        let changedRate = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in end.label != originalEnd }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [changedRate], timeout: 5), .completed, app.debugDescription)
        XCTAssertEqual(toggle.label, "Play")
        XCTAssertLessThanOrEqual(abs(try XCTUnwrap(seconds()) - soughtSource), 1)

        let state = url.appendingPathComponent("fixture/state").appending(queryItems: [
            URLQueryItem(name: "item", value: "11111111111111111111111111111111")
        ])
        let (seekReceipt, _) = try await URLSession.shared.data(from: state)
        let seekReports = try JSONDecoder().decode(Reports.self, from: seekReceipt)
        XCTAssertTrue(seekReports.events.contains {
            $0.event == "progress" && $0.paused == true && abs(Double($0.ticks) / 10_000_000 - Double(soughtSource)) < 3
        }, app.debugDescription)

        tap(toggle, in: app)
        let hidden = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !slider.exists && !toggle.exists && !close.exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 9), .completed, app.debugDescription)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.42)).tap()
        XCTAssertTrue(slider.waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertTrue(toggle.isHittable && close.isHittable)
        tap(toggle, in: app)
        let finalPaused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Play"), object: toggle)
        XCTAssertEqual(XCTWaiter.wait(for: [finalPaused], timeout: 5), .completed)
        let finalSource = try XCTUnwrap(seconds())
        tap(close, in: app)
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 8))

        let deadline = ContinuousClock.now + .seconds(8)
        var reports: Reports?
        repeat {
            let (data, _) = try await URLSession.shared.data(from: state)
            reports = try JSONDecoder().decode(Reports.self, from: data)
            if reports?.events.last?.event == "stop" { break }
            try await Task.sleep(for: .milliseconds(120))
        } while ContinuousClock.now < deadline
        let stop = try XCTUnwrap(reports?.events.last)
        XCTAssertEqual(stop.event, "stop")
        XCTAssertEqual(stop.session, "fixture-play-session")
        XCTAssertEqual(stop.method, "DirectPlay")
        XCTAssertEqual(Double(stop.ticks) / 10_000_000, Double(finalSource), accuracy: 2)
    }

    private struct Reports: Decodable {
        struct Event: Decodable {
            let event: String
            let session: String?
            let method: String?
            let ticks: Int64
            let paused: Bool?
        }
        let events: [Event]
    }

    @MainActor
    private func tap(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<5 where !element.isHittable { app.swipeUp() }
        XCTAssertTrue(element.waitForExistence(timeout: 10), element.debugDescription)
        element.tap()
    }
}
#endif
