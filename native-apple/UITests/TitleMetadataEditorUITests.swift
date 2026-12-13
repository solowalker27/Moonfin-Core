import Foundation
import XCTest

#if os(iOS)
final class TitleMetadataEditorUITests: XCTestCase {
    @MainActor
    func testPlexOwnerPreviewsAndAppliesOnlyTheFreshArtworkKey() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_PLEX_ARTWORK"] == "1",
              let input = ProcessInfo.processInfo.environment["MOONFIN_PLEX_HOME_ACTIVITY_URL"],
              let fixture = URL(string: input), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the seeded Plex artwork owner fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let seededProfile = "plex|\(fixture.absoluteString)|plex-activity-viewer"
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", seededProfile, "-alwaysAuthenticateSavedProfiles", "NO",
                               "-mergeOpenServerLibraries", "NO"]
        app.launch()
        let movie = app.buttons["catalog.item.41"].firstMatch
        XCTAssertTrue(movie.waitForExistence(timeout: 14), app.debugDescription)
        tap(movie)
        tap(app.buttons["detail.moreActions"])
        let edit = app.buttons["Edit Artwork"]
        XCTAssertTrue(edit.waitForExistence(timeout: 8), "A confirmed Plex owner needs an artwork editor for this title.")
        XCTAssertFalse(app.buttons["Edit Metadata"].exists)
        tap(edit)
        tap(app.buttons["artwork.remote.browse"])
        tap(app.buttons["artwork.remote.category"])
        XCTAssertFalse(app.buttons["Banner"].exists)
        tap(app.buttons["Backdrop"])

        struct Receipt: Decodable {
            struct Choice: Decodable, Equatable {
                let category: String
                let url: String
            }
            let expectedURL: String
            let applied: [Choice]
            let publicPreviews: [String]
            let credentialed: [String]
            let localPreviews: [String]
            let unexpectedWrites: [String]
        }
        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: fixture.appendingPathComponent("fixture/plex-artwork"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func changeFixture(_ path: String) async throws {
            _ = try await URLSession.shared.data(from: fixture.appendingPathComponent("fixture/\(path)"))
        }

        tap(remoteOption("Local Store", in: app))
        XCTAssertTrue(app.images["artwork.remote.preview"].waitForExistence(timeout: 10), app.debugDescription)
        tap(app.buttons["artwork.remote.cancel"])

        tap(remoteOption("Old Provider", in: app))
        XCTAssertTrue(app.images["artwork.remote.preview"].waitForExistence(timeout: 10), app.debugDescription)
        try await changeFixture("replace-artwork")
        tap(app.buttons["artwork.remote.apply"])
        XCTAssertTrue(app.staticTexts["The artwork changed on the server. Refresh the list and review the image again."].waitForExistence(timeout: 10))
        let stale = try await receipt()
        XCTAssertTrue(stale.applied.isEmpty)
        tap(app.alerts.buttons["OK"])
        tap(app.buttons["artwork.remote.cancel"])
        tap(app.buttons["artwork.remote.refresh"])

        tap(remoteOption("New Provider", in: app))
        XCTAssertTrue(app.images["artwork.remote.preview"].waitForExistence(timeout: 10), app.debugDescription)
        try await changeFixture("deny-artwork-owner")
        tap(app.buttons["artwork.remote.apply"])
        XCTAssertTrue(app.alerts["Couldn’t Apply Artwork"].waitForExistence(timeout: 10))
        let denied = try await receipt()
        XCTAssertTrue(denied.applied.isEmpty)
        tap(app.alerts.buttons["OK"])
        try await changeFixture("restore-artwork-owner")
        tap(app.buttons["artwork.remote.apply"])
        XCTAssertTrue(app.navigationBars["Edit Artwork"].waitForExistence(timeout: 10))

        let applied = try await receipt()
        XCTAssertEqual(applied.applied, [.init(category: "Backdrop", url: applied.expectedURL)])
        XCTAssertTrue(applied.publicPreviews.contains("/old.png"))
        XCTAssertTrue(applied.publicPreviews.contains("/new.png"))
        XCTAssertTrue(applied.localPreviews.contains("/library/metadata/41/file?url=metadata://art/fixture-local"))
        XCTAssertTrue(applied.credentialed.isEmpty)
        XCTAssertTrue(applied.unexpectedWrites.isEmpty)
    }

    @MainActor
    func testJellyfinRemoteArtworkRejectsAStaleChoiceAndAppliesTheExactNewImage() async throws {
        let fixture = try remoteFixture(provider: "Jellyfin")
        let app = openArtworkFixture(fixture, provider: "Jellyfin")
        let browse = app.buttons["artwork.remote.browse"]
        XCTAssertTrue(browse.waitForExistence(timeout: 12), "Artwork editing needs native remote provider browsing.")
        tap(browse)
        tap(app.buttons["artwork.remote.category"])
        tap(app.buttons["Backdrop"])
        tap(app.buttons["artwork.remote.provider"])
        tap(app.buttons["Fixture Gallery"])

        let old = remoteOption("1280 × 720", in: app)
        let replacement = remoteOption("1366 × 768", in: app)
        tap(old)
        XCTAssertTrue(app.images["artwork.remote.preview"].waitForExistence(timeout: 10), app.debugDescription)
        tap(app.buttons["artwork.remote.cancel"])
        let cancellation = try await remoteReceipt(fixture)
        XCTAssertTrue(cancellation.applied.isEmpty)
        XCTAssertEqual(cancellation.publicPreviews.filter { $0 == "/poster-old.png" }.count, 1)
        XCTAssertTrue(cancellation.credentialedPreviews.isEmpty)

        tap(old)
        _ = try await URLSession.shared.data(from: fixture.appendingPathComponent("replace-remote-artwork"))
        tap(app.buttons["artwork.remote.apply"])
        XCTAssertTrue(app.staticTexts["The artwork changed on the server. Refresh the list and review the image again."].waitForExistence(timeout: 10))
        let stale = try await remoteReceipt(fixture)
        XCTAssertTrue(stale.applied.isEmpty)
        tap(app.alerts.buttons["OK"])
        tap(app.buttons["artwork.remote.cancel"])
        tap(app.buttons["artwork.remote.refresh"])
        XCTAssertTrue(replacement.waitForExistence(timeout: 10))
        XCTAssertFalse(old.exists)
        tap(replacement)
        XCTAssertTrue(app.images["artwork.remote.preview"].waitForExistence(timeout: 10))
        tap(app.buttons["artwork.remote.apply"])
        XCTAssertTrue(app.navigationBars["Edit Artwork"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["\(1366.formatted()) × \(768.formatted())"].waitForExistence(timeout: 12))
        let final = try await remoteReceipt(fixture)
        XCTAssertEqual(final.applied, [.init(category: "Backdrop", url: final.expectedURL)])
        XCTAssertEqual(final.publicPreviews.filter { $0 == "/poster-new.png" }.count, 1)
        XCTAssertTrue(final.credentialedPreviews.isEmpty)
        XCTAssertTrue(final.unexpectedWrites.isEmpty)
    }

    @MainActor
    func testEmbyAppliesAnExactRemoteArtworkSelectionWithoutSendingCredentialsToItsProvider() async throws {
        let fixture = try remoteFixture(provider: "Emby")
        let app = openArtworkFixture(fixture, provider: "Emby")
        tap(app.buttons["artwork.remote.browse"])
        let option = remoteOption("1366 × 768", in: app)
        tap(option)
        XCTAssertTrue(app.images["artwork.remote.preview"].waitForExistence(timeout: 10), app.debugDescription)
        tap(app.buttons["artwork.remote.apply"])
        XCTAssertTrue(app.navigationBars["Edit Artwork"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["\(1366.formatted()) × \(768.formatted())"].waitForExistence(timeout: 12))
        let final = try await remoteReceipt(fixture)
        XCTAssertEqual(final.applied, [.init(category: "Primary", url: final.expectedURL)])
        XCTAssertEqual(final.publicPreviews.filter { $0 == "/poster-new.png" }.count, 1)
        XCTAssertTrue(final.credentialedPreviews.isEmpty)
        XCTAssertTrue(final.unexpectedWrites.isEmpty)
    }

    @MainActor
    func testAdministratorEditsTitleAndRefetchesItsDetailWithoutRevertingAnotherEdit() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_METADATA_FIXTURE_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run this opt-in test with the local title metadata fixture.")
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()
        signIn(to: url, in: app)
        tap(shellTab("Search", symbol: "magnifyingglass", in: app))

        let search = app.searchFields.firstMatch
        tap(search)
        search.typeText("Alien")
        tap(app.buttons["Alien"])
        tap(app.buttons["detail.moreActions"])
        tap(app.buttons["Edit Metadata"])

        let title = app.textFields["metadata.field.Name"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.value as? String, "Alien")
        title.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        title.typeText(" Restored")
        XCTAssertEqual(title.value as? String, "Alien Restored")
        _ = try await URLSession.shared.data(from: url.appendingPathComponent("concurrent-edit"))
        tap(app.buttons["metadata.save"])

        XCTAssertTrue(app.staticTexts["Alien Restored"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["Another administrator updated this overview."].exists)
        XCTAssertFalse(app.buttons["metadata.save"].exists)
    }

    @MainActor
    func testAdministratorRemovesTheSelectedArtwork() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_METADATA_FIXTURE_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run this opt-in test with the local title metadata fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()
        signIn(to: url, in: app, password: "")
        tap(shellTab("Search", symbol: "magnifyingglass", in: app))
        let search = app.searchFields.firstMatch
        tap(search)
        search.typeText("Alien")
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Alien")).firstMatch)
        tap(app.buttons["detail.moreActions"])
        tap(app.buttons["Edit Artwork"])
        tap(app.buttons["Remove Backdrop Artwork"])
        tap(app.alerts.buttons["Remove"])
        XCTAssertTrue(app.staticTexts["No Artwork"].waitForExistence(timeout: 12))
    }

    private struct RemoteArtworkReceipt: Decodable {
        struct Applied: Decodable, Equatable {
            let category: String
            let url: String
        }

        let expectedURL: String
        let applied: [Applied]
        let publicPreviews: [String]
        let credentialedPreviews: [String]
        let unexpectedWrites: [String]
    }

    private func remoteFixture(provider: String) throws -> URL {
        let variables = ProcessInfo.processInfo.environment
        guard variables["MOONFIN_REMOTE_ARTWORK_PROVIDER"] == provider,
              let url = variables["MOONFIN_REMOTE_ARTWORK_FIXTURE_URL"].flatMap(URL.init(string:)), url.host == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated \(provider) remote artwork fixture.")
        }
        return url
    }

    private func remoteReceipt(_ fixture: URL) async throws -> RemoteArtworkReceipt {
        let (data, _) = try await URLSession.shared.data(from: fixture.appendingPathComponent("artwork-fixture-state"))
        return try JSONDecoder().decode(RemoteArtworkReceipt.self, from: data)
    }

    @MainActor
    private func openArtworkFixture(_ fixture: URL, provider: String) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()
        if provider == "Emby" {
            let picker = app.buttons["login.type"]
            scroll(to: picker, in: app)
            tap(picker)
            tap(app.buttons["Emby"].firstMatch)
        }
        signIn(to: fixture, in: app, password: "")
        tap(shellTab("Search", symbol: "magnifyingglass", in: app))
        let search = app.searchFields.firstMatch
        tap(search)
        search.typeText("Alien")
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Alien")).firstMatch)
        tap(app.buttons["detail.moreActions"])
        tap(app.buttons["Edit Artwork"])
        return app
    }

    @MainActor
    private func remoteOption(_ dimensions: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "artwork.remote.option", dimensions)).firstMatch
    }

    @MainActor
    private func signIn(to url: URL, in app: XCUIApplication, password value: String = "fixture-password") {
        let address = app.textFields["login.address"]
        let username = app.textFields["login.username"]
        let password = app.secureTextFields["login.password"]
        let fields = [(address, url.absoluteString), (username, "editor"), (password, value)]
        for (field, value) in fields where !value.isEmpty {
            scroll(to: field, in: app)
            tap(field)
            field.typeText(value)
        }
        let signIn = app.buttons["login.signIn"]
        scroll(to: signIn, in: app)
        tap(signIn)
        XCTAssertTrue(address.waitForNonExistence(timeout: 12))
        let postponePasswordSave = app.sheets["Save Password?"].buttons["Not Now"]
        if postponePasswordSave.waitForExistence(timeout: 3) { postponePasswordSave.tap() }
        XCTAssertTrue(shellTab("Home", symbol: "house", in: app).waitForExistence(timeout: 12), app.debugDescription)
    }

    private func shellTab(_ title: String, symbol: String, in app: XCUIApplication) -> XCUIElement {
        let bottomTab = app.tabBars.buttons[title].firstMatch
        if bottomTab.exists { return bottomTab }
        return app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", symbol, title)).firstMatch
    }

    @MainActor
    private func scroll(to element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<36 where !element.exists { app.swipeUp(velocity: .fast) }
        let form = app.collectionViews.firstMatch
        let upper = form.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.26))
        let lower = form.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.51))
        let navigation = app.navigationBars.firstMatch
        let navigationBottom = navigation.exists ? navigation.frame.maxY : app.frame.minY
        let keyboard = app.keyboards.firstMatch
        for _ in 0..<8 {
            let midpoint = element.frame.midY
            let keyboardTop = keyboard.exists ? keyboard.frame.minY : app.frame.maxY
            let fieldBottom = keyboardTop > navigationBottom ? min(keyboardTop, app.frame.maxY) : app.frame.maxY
            if element.isHittable, midpoint > navigationBottom + 24, midpoint < fieldBottom - 24 { return }
            if midpoint <= navigationBottom + 24 {
                upper.press(forDuration: 0.05, thenDragTo: lower)
            } else {
                lower.press(forDuration: 0.05, thenDragTo: upper)
            }
        }
    }

    @MainActor
    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), "Expected \(element)")
        element.tap()
    }
}
#endif
