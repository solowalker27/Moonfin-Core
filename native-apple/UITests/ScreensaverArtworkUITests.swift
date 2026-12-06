import XCTest

#if os(iOS)
final class ScreensaverArtworkUITests: XCTestCase {
    @MainActor
    func testPreviewFetchesOnlyTheSelectedLibraryArtwork() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SCREENSAVER_ARTWORK_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run with the local screensaver artwork fixture.")
        }
        let baseline = try await receipt(from: address)
        continueAfterFailure = false
        let app = openScreensaverSettings(address: input)
        tap(app.buttons["screensaver.artworkFilters"], in: app, scroll: true)
        let family = app.switches["screensaver.source.family-source"]
        XCTAssertTrue(family.waitForExistence(timeout: 10), app.debugDescription)
        let control = family.switches.firstMatch
        if control.exists { control.tap() }
        else { family.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap() }
        tap(app.navigationBars["Artwork Filters"].buttons.firstMatch, in: app)
        tap(app.buttons["screensaver.preview"], in: app, scroll: true)
        XCTAssertTrue(app.buttons["screensaver.dismiss"].waitForExistence(timeout: 10))

        for _ in 0..<24 {
            let receipt = try await receipt(from: address)
            if receipt.images > baseline.images {
                XCTAssertEqual(receipt.parent, "family-source")
                return
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTFail("The preview did not request the selected library’s backdrop.")
    }

    @MainActor
    func testMaxAgeRatingPersistsAndThePreviewUsesOnlyTheServerFilteredArtwork() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SCREENSAVER_ARTWORK_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run with the local authenticated screensaver artwork fixture.")
        }
        let baseline = try await receipt(from: address)
        continueAfterFailure = false
        let app = openScreensaverSettings(address: input)
        let filters = app.buttons["screensaver.artworkFilters"]
        let picker = app.buttons["screensaver.maximumAge"]
        let filtersBack = app.navigationBars["Artwork Filters"].buttons.firstMatch
        let preview = app.buttons["screensaver.preview"]
        let dismiss = app.buttons["screensaver.dismiss"]
        tap(filters, in: app, scroll: true)
        XCTAssertTrue(picker.waitForExistence(timeout: 8))
        XCTAssertEqual(picker.value as? String, "Any")
        tap(picker, in: app)
        let option = app.buttons["screensaver.maximumAge.12"].firstMatch
        tap(option.exists ? option : app.buttons["12+"].firstMatch, in: app)
        XCTAssertEqual(picker.value as? String, "12+")

        tap(filtersBack, in: app)
        tap(preview, in: app, scroll: true)
        XCTAssertTrue(dismiss.waitForExistence(timeout: 10))
        var result: Receipt?
        for _ in 0..<30 {
            let receipt = try await receipt(from: address)
            if receipt.images > baseline.images {
                result = receipt
                break
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        let receipt = try XCTUnwrap(result, "The age-filtered screensaver did not fetch an allowed backdrop.")
        XCTAssertEqual(receipt.maximumAge, "12")
        XCTAssertEqual(receipt.restrictedImages, baseline.restrictedImages)
        XCTAssertEqual(receipt.requiresRating, false)
        tap(dismiss, in: app)
        tap(filters, in: app, scroll: true)
        XCTAssertTrue(picker.waitForExistence(timeout: 8))
        XCTAssertEqual(picker.value as? String, "12+")
    }

    private struct Receipt: Decodable {
        let parent: String?
        let images: Int
        let maximumAge: String?
        let requiresRating: Bool?
        let restrictedImages: Int?
    }

    private func receipt(from address: URL) async throws -> Receipt {
        let (data, _) = try await URLSession.shared.data(from: address.appending(path: "fixture/receipt"))
        return try JSONDecoder().decode(Receipt.self, from: data)
    }

    @MainActor
    private func openScreensaverSettings(address: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-screensaver.backdrop", "Library Art"]
        app.launch()
        let server = app.textFields["login.address"]
        for _ in 0..<24 where !server.exists { app.swipeUp(velocity: .fast) }
        for (field, value) in [(server, address), (app.textFields["login.username"], "viewer")] {
            tap(field, in: app, scroll: true)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"], in: app, scroll: true)
        let settingsTab = app.tabBars.buttons["Settings"]
        tap(settingsTab.exists ? settingsTab : app.buttons["gearshape"].firstMatch, in: app)
        tap(app.buttons["settings.screensaver"], in: app, scroll: true)
        return app
    }

    @MainActor
    private func tap(_ element: XCUIElement, in app: XCUIApplication, scroll: Bool = false) {
        if scroll { for _ in 0..<6 where !element.isHittable { app.swipeUp() } }
        XCTAssertTrue(element.waitForExistence(timeout: 12), app.debugDescription)
        element.tap()
    }
}
#endif
