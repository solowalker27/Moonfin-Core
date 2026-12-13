#if os(iOS)
import XCTest

final class AdministrationBackupsUITests: XCTestCase {
    private static let currentPath = #"C:\Moonfin backups\jellyfin + October.zip"#
    private static let olderPath = "/config/data/backups/older.zip"
    private static let undatedPath = "/config/data/backups/undated.zip"
    private static let createdPath = "/config/data/backups/created-by-moonfin.zip"

    // Flutter admin_emby_backups_screen_test.dart covers the full backup,
    // named database archives, the optional plugin, and the Retry action.
    @MainActor
    func testEmbyListsFullAndDatabaseBackupsAndHandlesPluginRemovalAndRetry() async throws {
        let fixture = try embyFixtureURL()
        let app = launch()
        connect("admin", fixture: fixture, in: app, provider: "Emby")
        openSettings(in: app)
        tap(app.buttons["Server Administration"], in: app)
        let backups = app.buttons["admin.emby.backups"].firstMatch
        XCTAssertTrue(backups.waitForExistence(timeout: 10), "Emby administration needs a native Backups destination.")
        tap(backups, in: app)
        let full = element("admin.emby.backups.full", in: app)
        XCTAssertTrue(full.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(full.label.contains("4.10.1.0"))
        let first = app.staticTexts["library.db-20261201"]
        let second = app.staticTexts["library.db-20261123"]
        XCTAssertTrue(first.exists)
        XCTAssertTrue(second.exists)
        XCTAssertLessThan(first.frame.minY, second.frame.minY)
        XCTAssertFalse(app.buttons["Create Backup"].exists)
        XCTAssertFalse(app.buttons["Restore Backup"].exists)

        try await control("plugin-absent", fixture: fixture)
        tap(app.buttons["Refresh"].firstMatch, in: app)
        XCTAssertTrue(app.staticTexts["Backup & Restore Plugin Unavailable"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(element("admin.emby.backups.plugins", in: app).exists)
        XCTAssertFalse(full.exists)

        try await control("inventory-failure", fixture: fixture)
        tap(app.buttons["Refresh"].firstMatch, in: app)
        XCTAssertTrue(app.staticTexts["Failed to Load Backups"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Backup & Restore Plugin Unavailable"].exists)

        try await control("empty-inventory", fixture: fixture)
        tap(app.buttons["Retry"].firstMatch, in: app)
        XCTAssertTrue(app.staticTexts["No backups found"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(first.exists)
        let result = try await embyReceipt(fixture) { $0.reads.count == 4 }
        XCTAssertEqual(result.reads, [200, 404, 503, 200].map { .init(profile: "admin", status: $0) })
        XCTAssertTrue(result.writes.isEmpty)
    }

    @MainActor
    func testEmbyConfirmsOneBackupTaskAndReportsThePluginResult() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_EMBY_BACKUP_CREATE"] == "1" else {
            throw XCTSkip("Run with the isolated Emby backup creation fixture.")
        }
        let fixture = try embyFixtureURL()
        let app = launch()
        connect("admin", fixture: fixture, in: app, provider: "Emby")
        openSettings(in: app)
        tap(app.buttons["Server Administration"], in: app)
        tap(app.buttons["admin.emby.backups"].firstMatch, in: app)
        let backup = app.buttons["admin.emby.backups.create"].firstMatch
        XCTAssertTrue(backup.waitForExistence(timeout: 10), "Emby needs a native action for the plugin’s scheduled backup task.")
        let confirmation = app.alerts["Create Emby Backup?"]
        tap(backup, in: app)
        XCTAssertTrue(confirmation.waitForExistence(timeout: 8), app.debugDescription)
        tap(confirmation.buttons["Cancel"], in: app)
        let cancelled = try await embyReceipt(fixture) { _ in true }
        XCTAssertEqual(cancelled.backupStarts, [])
        XCTAssertEqual(cancelled.taskDiscoveryProfiles, ["admin"])

        tap(backup, in: app)
        tap(confirmation.buttons["Back Up Now"], in: app)
        let running = app.staticTexts["Backing Up…"]
        XCTAssertTrue(running.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(backup.isEnabled)
        let start = try await embyReceipt(fixture) { ($0.runningObservations ?? 0) > 0 }
        let expectedStart = EmbyReceipt.BackupStart(profile: "admin", id: "emby-backup + α", bodyLength: 0, status: 204)
        XCTAssertEqual(start.backupStarts, [expectedStart])
        XCTAssertTrue(start.writes.isEmpty)

        try await control("fail-backup", fixture: fixture)
        let failure = app.staticTexts["Emby Premiere is required for this backup."]
        XCTAssertTrue(failure.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(backup.isEnabled)
        tap(backup, in: app)
        tap(confirmation.buttons["Back Up Now"], in: app)
        _ = try await embyReceipt(fixture) { ($0.backupStarts?.count ?? 0) == 2 && ($0.runningObservations ?? 0) > 0 }
        try await control("complete-backup", fixture: fixture)
        XCTAssertTrue(app.staticTexts["library.db-20261203"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(failure.exists)
        let completed = try await embyReceipt(fixture) { $0.reads.count == 3 }
        XCTAssertEqual(completed.backupStarts, [expectedStart, expectedStart])
        XCTAssertEqual(completed.reads, Array(repeating: .init(profile: "admin", status: 200), count: 3))
        XCTAssertTrue(completed.writes.isEmpty)
    }

    @MainActor
    func testEmbyConfirmsTheExactDatabaseRestoreAndShowsTheRestartAcknowledgement() async throws {
        let fixture = try embyRestoreFixtureURL()
        let app = launch()
        openEmbyRestoreBackups(fixture: fixture, in: app)
        let name = "library.db + 中文"
        let restore = app.buttons["admin.emby.backups.restore.database.\(name)"].firstMatch
        XCTAssertTrue(restore.waitForExistence(timeout: 12), "An eligible named Emby archive needs a native restore action.")
        let serverID = app.switches["admin.emby.backups.restore.serverID"].firstMatch
        let confirm = app.buttons["admin.emby.backups.restore.confirm"].firstMatch
        let cancel = app.buttons["admin.emby.backups.restore.cancel"].firstMatch
        tap(restore, in: app)
        XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(serverID.value as? String, "1")
        turnOffEmbyRestoreServerID(serverID, in: app)
        tap(cancel, in: app)
        let cancelled = try await embyReceipt(fixture) { _ in true }
        XCTAssertEqual(cancelled.restoreAttempts, [])

        try await control("refuse-restore", fixture: fixture)
        tap(restore, in: app)
        XCTAssertEqual(serverID.value as? String, "1")
        turnOffEmbyRestoreServerID(serverID, in: app)
        tap(confirm, in: app)
        XCTAssertTrue(app.staticTexts["Emby Premiere is required to restore this backup."].waitForExistence(timeout: 12))
        let refused = try await embyReceipt(fixture) { $0.restoreAttempts?.count == 1 }
        XCTAssertEqual(refused.restoreAttempts, [.init(profile: "admin", restoreServerID: false, useFiles: name, status: 500)])
        XCTAssertTrue(refused.writes.isEmpty)
        tap(app.buttons["admin.emby.backups.restore.done"].firstMatch, in: app)

        try await control("allow-restore", fixture: fixture)
        tap(restore, in: app)
        turnOffEmbyRestoreServerID(serverID, in: app)
        tap(confirm, in: app)
        let accepted = app.staticTexts["Emby accepted the restore"]
        XCTAssertTrue(accepted.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Reconnect after Emby restarts")).firstMatch.exists)
        XCTAssertFalse(confirm.exists)
        let completed = try await embyReceipt(fixture) { $0.restoreAttempts?.count == 2 }
        XCTAssertEqual(completed.restoreAttempts, [
            .init(profile: "admin", restoreServerID: false, useFiles: name, status: 500),
            .init(profile: "admin", restoreServerID: false, useFiles: name, status: 204),
        ])
        XCTAssertEqual(completed.restoreProbes, 0)
        XCTAssertTrue(completed.writes.isEmpty)
    }

    @MainActor
    func testEmbyFullRestoreRejectsAChangedCurrentArchiveAndSendsANullSelector() async throws {
        let fixture = try embyRestoreFixtureURL()
        let app = launch()
        openEmbyRestoreBackups(fixture: fixture, in: app)
        let restore = app.buttons["admin.emby.backups.restore.full"].firstMatch
        XCTAssertTrue(restore.waitForExistence(timeout: 12), "The eligible current Emby full backup needs a native restore action.")
        let confirm = app.buttons["admin.emby.backups.restore.confirm"].firstMatch
        tap(restore, in: app)
        XCTAssertTrue(app.staticTexts["Current Full Backup"].waitForExistence(timeout: 8))
        try await control("replace-full-backup", fixture: fixture)
        tap(confirm, in: app)
        XCTAssertTrue(app.staticTexts["The available Emby backups changed. Refresh Backups and review the archive again."].waitForExistence(timeout: 12))
        let stale = try await embyReceipt(fixture) { $0.reads.count == 2 }
        XCTAssertEqual(stale.restoreAttempts, [])
        tap(app.buttons["admin.emby.backups.restore.done"].firstMatch, in: app)
        tap(app.buttons["Refresh"].firstMatch, in: app)
        _ = try await embyReceipt(fixture) { $0.reads.count == 3 }
        tap(restore, in: app)
        XCTAssertEqual(app.switches["admin.emby.backups.restore.serverID"].firstMatch.value as? String, "1")
        tap(confirm, in: app)
        XCTAssertTrue(app.staticTexts["Emby accepted the restore"].waitForExistence(timeout: 12), app.debugDescription)
        let completed = try await embyReceipt(fixture) { $0.restoreAttempts?.count == 1 }
        XCTAssertEqual(completed.restoreAttempts, [.init(profile: "admin", restoreServerID: true, useFiles: nil, status: 204)])
        XCTAssertEqual(completed.restoreProbes, 0)
        XCTAssertTrue(completed.writes.isEmpty)
    }

    @MainActor
    func testHeldEmbyBackupInventoryDoesNotFollowTheViewerProfile() async throws {
        let fixture = try embyFixtureURL()
        let app = launch()
        connect("admin", fixture: fixture, in: app, provider: "Emby")
        openSettings(in: app)
        tap(app.buttons["Server Administration"], in: app)
        try await control("hold-inventory", fixture: fixture)
        tap(app.buttons["admin.emby.backups"].firstMatch, in: app)
        _ = try await embyReceipt(fixture) { $0.held }
        tap(app.navigationBars["Backups"].buttons["BackButton"].firstMatch, in: app)
        tap(app.navigationBars["Server Administration"].buttons["BackButton"].firstMatch, in: app)
        tap(app.buttons["Switch or Add Account"], in: app)
        connect("viewer", fixture: fixture, in: app, provider: "Emby")
        openSettings(in: app)
        let beforeRelease = try await embyReceipt(fixture) { $0.held }
        XCTAssertFalse(beforeRelease.finished, "Keep the administrator response pending until the viewer is active.")
        try await control("release-inventory", fixture: fixture)
        let state = try await embyReceipt(fixture) { $0.finished }
        XCTAssertFalse(app.buttons["Server Administration"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["library.db-20261201"].exists)
        XCTAssertEqual(state.reads, [.init(profile: "admin", status: 200)])
        XCTAssertTrue(state.writes.isEmpty)
    }

    // Flutter admin_backups_screen_test.dart checks the selected archive, 404,
    // and waiting for the server to answer after the accepted restore.
    @MainActor
    func testRestoreConfirmsTheExactArchiveAndWaitsForJellyfinWithoutRestartingIt() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_ADMIN_BACKUP_RESTORE"] == "1" else {
            throw XCTSkip("Run with the isolated synthetic backup restore fixture.")
        }
        let fixture = try fixtureURL()
        let app = launch()
        connect("admin", fixture: fixture, in: app)
        openBackups(in: app)
        tap(row(Self.currentPath, in: app), in: app)
        XCTAssertTrue(element("admin.backups.manifest", in: app).waitForExistence(timeout: 10))
        let restore = app.buttons["admin.backups.restore"].firstMatch
        XCTAssertTrue(restore.waitForExistence(timeout: 8), "A listed backup needs a Restore Backup action.")
        tap(restore, in: app)
        XCTAssertTrue(app.staticTexts["jellyfin + October.zip"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "replace the current Jellyfin data")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "restart automatically")).firstMatch.exists)
        let cancel = app.buttons["admin.backups.restore.cancel"].firstMatch
        let confirm = app.buttons["admin.backups.restore.confirm"].firstMatch
        tap(cancel, in: app)
        let canceled = try await receipt(fixture) { _ in true }
        XCTAssertEqual(canceled.restoreAttempts ?? [], [])
        XCTAssertEqual(canceled.restoreProbes ?? [], [])
        XCTAssertTrue(canceled.writes.isEmpty)

        try await control("missing-restore", fixture: fixture)
        tap(restore, in: app)
        tap(confirm, in: app)
        let error = app.alerts["Couldn’t Restore Backup"]
        XCTAssertTrue(error.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(error.staticTexts["The server could not find this backup archive."].exists)
        let missing = try await receipt(fixture) { $0.restoreAttempts?.count == 1 }
        XCTAssertEqual(missing.restoreAttempts, [.init(profile: "admin", path: Self.currentPath, status: 404)])
        XCTAssertEqual(missing.restoreProbes ?? [], [])
        XCTAssertTrue(missing.writes.isEmpty)
        tap(error.buttons["OK"], in: app)

        tap(confirm, in: app)
        let waiting = app.staticTexts["Waiting for Jellyfin to restart…"]
        let returned = app.staticTexts["Jellyfin is responding again"]
        XCTAssertTrue(waiting.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(confirm.exists)
        let restarting = try await receipt(fixture) { $0.restoreProbes?.contains(503) == true }
        XCTAssertEqual(restarting.restoreAttempts, [
            .init(profile: "admin", path: Self.currentPath, status: 404),
            .init(profile: "admin", path: Self.currentPath, status: 204),
        ])
        XCTAssertFalse(returned.exists)
        XCTAssertTrue(restarting.writes.isEmpty)

        try await control("restore-ready", fixture: fixture)
        XCTAssertTrue(returned.waitForExistence(timeout: 15), app.debugDescription)
        let recovered = try await receipt(fixture) { $0.restoreProbes?.last == 200 }
        XCTAssertEqual(recovered.restoreAttempts, restarting.restoreAttempts)
        XCTAssertTrue(recovered.writes.isEmpty)
        tap(app.buttons["admin.backups.restore.done"].firstMatch, in: app)
        XCTAssertTrue(row(Self.currentPath, in: app).waitForExistence(timeout: 10), app.debugDescription)
    }

    // Flutter admin_backups_screen_test.dart exercises an always-on database, optional
    // contents, and a second confirmation when scheduled tasks are still busy.
    @MainActor
    func testCreateBackupConfirmsTheExactContentsAndRefreshesAfterAnExplicitRetry() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_ADMIN_BACKUP_CREATE"] == "1" else {
            throw XCTSkip("Run with the isolated administrator backup creation fixture.")
        }
        let fixture = try fixtureURL()
        let app = launch()
        connect("admin", fixture: fixture, in: app)
        openBackups(in: app)
        XCTAssertTrue(row(Self.currentPath, in: app).waitForExistence(timeout: 10))
        let create = app.buttons["admin.backups.create"].firstMatch
        XCTAssertTrue(create.waitForExistence(timeout: 8), "The stock Jellyfin Backups view needs a Create Backup action.")
        tap(create, in: app)

        let database = element("admin.backups.create.database", in: app)
        let metadata = app.switches["admin.backups.create.metadata"]
        let subtitles = app.switches["admin.backups.create.subtitles"]
        let trickplay = app.switches["admin.backups.create.trickplay"]
        XCTAssertTrue(database.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(database.value as? String, "Always included")
        for option in [metadata, subtitles, trickplay] {
            XCTAssertEqual(option.value as? String, "0")
        }
        tap(app.buttons["admin.backups.create.cancel"].firstMatch, in: app)
        let canceled = try await receipt(fixture) { _ in true }
        XCTAssertEqual(canceled.attempts ?? [], [])

        try await control("running-tasks", fixture: fixture)
        let submit = app.buttons["admin.backups.create.submit"].firstMatch
        let warning = app.alerts["Scheduled Tasks Are Running"]
        tap(create, in: app)
        tap(submit, in: app)
        XCTAssertTrue(warning.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(warning.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Scan Media Library")).firstMatch.exists)
        XCTAssertFalse(warning.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Clean Cache Directory")).firstMatch.exists)
        tap(warning.buttons["Cancel"], in: app)
        let declined = try await receipt(fixture) { _ in true }
        XCTAssertEqual(declined.attempts ?? [], [])

        let inner = subtitles.switches.firstMatch
        if inner.exists {
            tap(inner, in: app)
        } else {
            subtitles.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        }
        XCTAssertEqual(subtitles.value as? String, "1")
        try await control("fail-create", fixture: fixture)
        tap(submit, in: app)
        tap(warning.buttons["Create Backup"], in: app)
        let failed = app.alerts["Couldn’t Create Backup"]
        XCTAssertTrue(failed.waitForExistence(timeout: 12), app.debugDescription)
        let attempt = try await receipt(fixture) { $0.attempts?.count == 1 }
        let options = ["Database": true, "Metadata": false, "Subtitles": true, "Trickplay": false]
        XCTAssertEqual(attempt.attempts, [Receipt.Attempt(profile: "admin", options: options, status: 503)])
        XCTAssertTrue(attempt.writes.isEmpty)
        tap(failed.buttons["OK"], in: app)
        XCTAssertEqual(subtitles.value as? String, "1")

        try await control("idle-tasks", fixture: fixture)
        try await control("hold-create", fixture: fixture)
        tap(submit, in: app)
        let progress = app.staticTexts["Creating Backup…"]
        XCTAssertTrue(progress.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(submit.isEnabled)
        _ = try await receipt(fixture) { $0.attempts?.count == 2 }
        let created = row(Self.createdPath, in: app)
        XCTAssertFalse(created.exists)
        XCTAssertTrue(created.waitForExistence(timeout: 42), app.debugDescription)
        XCTAssertLessThan(created.frame.minY, row(Self.currentPath, in: app).frame.minY)
        let final = try await receipt(fixture) { $0.attempts?.count == 2 && $0.reads.count == 2 }
        XCTAssertEqual(final.attempts, [
            .init(profile: "admin", options: options, status: 503),
            .init(profile: "admin", options: options, status: 200),
        ])
        XCTAssertTrue(final.writes.isEmpty)
    }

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
        struct Attempt: Decodable, Equatable {
            let profile: String
            let options: [String: Bool]
            let status: Int
        }
        struct RestoreAttempt: Decodable, Equatable {
            let profile: String
            let path: String
            let status: Int
        }

        let reads: [Read]
        let writes: [String]
        let held: Bool
        let finished: Bool
        let attempts: [Attempt]?
        let restoreAttempts: [RestoreAttempt]?
        let restoreProbes: [Int]?
    }

    private struct EmbyReceipt: Decodable {
        struct Read: Decodable, Equatable {
            let profile: String
            let status: Int
        }
        struct BackupStart: Decodable, Equatable {
            let profile: String
            let id: String
            let bodyLength: Int
            let status: Int
        }
        struct RestoreAttempt: Decodable, Equatable {
            let profile: String
            let restoreServerID: Bool
            let useFiles: String?
            let status: Int
        }

        let reads: [Read]
        let writes: [String]
        let held: Bool
        let finished: Bool
        let backupStarts: [BackupStart]?
        let taskDiscoveryProfiles: [String]?
        let runningObservations: Int?
        let restoreAttempts: [RestoreAttempt]?
        let restoreProbes: Int?
    }

    private func embyRestoreFixtureURL() throws -> URL {
        guard ProcessInfo.processInfo.environment["MOONFIN_EMBY_BACKUP_RESTORE"] == "1" else {
            throw XCTSkip("Run with the isolated Emby backup restore fixture.")
        }
        return try embyFixtureURL()
    }

    @MainActor
    private func openEmbyRestoreBackups(fixture: URL, in app: XCUIApplication) {
        connect("admin", fixture: fixture, in: app, provider: "Emby")
        openSettings(in: app)
        tap(app.buttons["Server Administration"], in: app)
        tap(app.buttons["admin.emby.backups"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Backups"].waitForExistence(timeout: 12))
    }

    @MainActor
    private func turnOffEmbyRestoreServerID(_ row: XCUIElement, in app: XCUIApplication) {
        let toggle = row.switches.firstMatch
        if toggle.exists {
            tap(toggle, in: app)
        } else {
            row.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        }
        XCTAssertEqual(row.value as? String, "0", app.debugDescription)
    }

    private func embyFixtureURL() throws -> URL {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_EMBY_BACKUPS_FIXTURE_URL"],
              let fixture = URL(string: address), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated Emby Backups fixture.")
        }
        return fixture
    }

    private func embyReceipt(_ fixture: URL, until matches: (EmbyReceipt) -> Bool) async throws -> EmbyReceipt {
        for _ in 0..<40 {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("backup-fixture/state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let state = try JSONDecoder().decode(EmbyReceipt.self, from: data)
            if matches(state) { return state }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw NSError(domain: "Emby backup inventory fixture", code: 1)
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
        for _ in 0..<60 {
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
    private func connect(_ username: String, fixture: URL, in app: XCUIApplication, provider: String? = nil) {
        if let provider {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons[provider].firstMatch, in: app)
        }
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
