#if os(iOS)
import XCTest

final class AdministrationBackupsUITests: XCTestCase {
    private static let currentPath = #"C:\Moonfin backups\jellyfin + October.zip"#
    private static let olderPath = "/config/data/backups/older.zip"
    private static let undatedPath = "/config/data/backups/undated.zip"

    @MainActor
    func testBackupsLoadsTheExactSelectedManifestAndDistinguishesMissingResponses() async throws {
        let fixture = try fixtureURL()
        let app = launch()
        connect("admin", fixture: fixture, in: app)
        openBackups(in: app)

        let current = row(Self.currentPath, in: app)
        let older = row(Self.olderPath, in: app)
        let undated = row(Self.undatedPath, in: app)
        XCTAssertTrue(current.waitForExistence(timeout: 10))
        XCTAssertTrue(older.exists)
        XCTAssertTrue(undated.exists)
        XCTAssertTrue(undated.label.contains("Unknown date"))
        XCTAssertLessThan(current.frame.minY, older.frame.minY)
        XCTAssertLessThan(older.frame.minY, undated.frame.minY)
        let list = try await receipt(fixture) { $0.reads.count == 1 }
        XCTAssertEqual(list.reads, [.init(profile: "admin", path: "/Backup", query: [:])])
        XCTAssertTrue(list.writes.isEmpty)

        tap(current, in: app)
        let manifest = element("admin.backups.manifest", in: app)
        XCTAssertTrue(manifest.waitForExistence(timeout: 10))
        XCTAssertTrue(manifest.label.contains("moonfin-fixture-database"))
        XCTAssertTrue(app.navigationBars["Manifest"].exists)
        tap(app.navigationBars["Manifest"].buttons["BackButton"].firstMatch, in: app)

        tap(older, in: app)
        XCTAssertTrue(app.staticTexts["No manifest found"].waitForExistence(timeout: 10))
        tap(app.navigationBars["Manifest"].buttons["BackButton"].firstMatch, in: app)

        tap(undated, in: app)
        XCTAssertTrue(app.staticTexts["The server could not find this backup archive."].waitForExistence(timeout: 10))
        tap(app.navigationBars["Manifest"].buttons["BackButton"].firstMatch, in: app)

        try await control("disable-list", fixture: fixture)
        tap(app.buttons["Refresh"].firstMatch, in: app)
        XCTAssertTrue(app.staticTexts["Backups are not available on this server build."].waitForExistence(timeout: 10))
        XCTAssertFalse(current.exists)
        let final = try await receipt(fixture) { $0.reads.count == 5 }
        XCTAssertEqual(final.reads, list.reads + [
            .init(profile: "admin", path: "/Backup/Manifest", query: ["path": [Self.currentPath]]),
            .init(profile: "admin", path: "/Backup/Manifest", query: ["path": [Self.olderPath]]),
            .init(profile: "admin", path: "/Backup/Manifest", query: ["path": [Self.undatedPath]]),
            .init(profile: "admin", path: "/Backup", query: [:]),
        ])
        XCTAssertTrue(final.writes.isEmpty)
    }

    @MainActor
    func testHeldBackupManifestDoesNotFollowTheViewerProfile() async throws {
        let fixture = try fixtureURL()
        let app = launch()
        connect("admin", fixture: fixture, in: app)
        openBackups(in: app)
        try await control("hold-manifest", fixture: fixture)
        tap(row(Self.currentPath, in: app), in: app)
        _ = try await receipt(fixture) { $0.held }
        tap(app.navigationBars["Manifest"].buttons["BackButton"].firstMatch, in: app)
        tap(app.navigationBars["Backups"].buttons["BackButton"].firstMatch, in: app)
        tap(app.navigationBars["Server Administration"].buttons["BackButton"].firstMatch, in: app)
        tap(app.buttons["Switch or Add Account"], in: app)
        connect("viewer", fixture: fixture, in: app)
        openSettings(in: app)
        try await control("release-manifest", fixture: fixture)
        let final = try await receipt(fixture) { $0.finished }
        XCTAssertFalse(app.buttons["Server Administration"].waitForExistence(timeout: 3))
        XCTAssertFalse(element("admin.backups.manifest", in: app).exists)
        XCTAssertEqual(final.reads, [
            .init(profile: "admin", path: "/Backup", query: [:]),
            .init(profile: "admin", path: "/Backup/Manifest", query: ["path": [Self.currentPath]]),
        ])
        XCTAssertTrue(final.writes.isEmpty)
    }

    private struct Receipt: Decodable {
        struct Read: Decodable, Equatable {
            let profile: String
            let path: String
            let query: [String: [String]]
        }

        let reads: [Read]
        let writes: [String]
        let held: Bool
        let finished: Bool
    }

    private func fixtureURL() throws -> URL {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_BACKUPS_FIXTURE_URL"],
              let fixture = URL(string: address), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated administrator Backups fixture.")
        }
        return fixture
    }

    private func control(_ operation: String, fixture: URL) async throws {
        let (_, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("backup-fixture/\(operation)"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    }

    private func receipt(_ fixture: URL, until condition: (Receipt) -> Bool) async throws -> Receipt {
        let url = fixture.appendingPathComponent("backup-fixture/state")
        for _ in 0..<40 {
            let (data, response) = try await URLSession.shared.data(from: url)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let state = try JSONDecoder().decode(Receipt.self, from: data)
            if condition(state) { return state }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw NSError(domain: "Backup inventory fixture", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "Expected read-only backup traffic never arrived."])
    }

    @MainActor
    private func launch() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        return app
    }

    @MainActor
    private func connect(_ username: String, fixture: URL, in app: XCUIApplication) {
        for (field, value) in [(app.textFields["login.address"], fixture.absoluteString),
                               (app.textFields["login.username"], username)] {
            tap(field, in: app)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"], in: app)
    }

    @MainActor
    private func openSettings(in app: XCUIApplication) {
        let gear = app.buttons["gearshape"].firstMatch
        let sidebar = app.buttons["Show Sidebar"].firstMatch
        if !gear.exists, sidebar.exists && sidebar.isHittable { sidebar.tap() }
        tap(gear, in: app)
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 12))
    }

    @MainActor
    private func openBackups(in app: XCUIApplication) {
        openSettings(in: app)
        tap(app.buttons["Server Administration"], in: app)
        XCTAssertTrue(app.navigationBars["Server Administration"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Operations"].waitForExistence(timeout: 10))
        let backups = app.buttons["Backups"].firstMatch
        XCTAssertTrue(backups.waitForExistence(timeout: 5), "The Jellyfin administration dashboard needs a Backups destination.")
        tap(backups, in: app)
        XCTAssertTrue(app.navigationBars["Backups"].waitForExistence(timeout: 10))
    }

    @MainActor
    private func row(_ path: String, in app: XCUIApplication) -> XCUIElement {
        element("admin.backups.archive.\(path)", in: app)
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    @MainActor
    private func tap(_ target: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<7 {
            if target.exists && target.isHittable {
                target.tap()
                return
            }
            app.swipeUp()
        }
        for _ in 0..<7 {
            if target.exists && target.isHittable {
                target.tap()
                return
            }
            app.swipeDown()
        }
        XCTAssertTrue(target.waitForExistence(timeout: 10) && target.isHittable, app.debugDescription)
        target.tap()
    }
}
#endif
