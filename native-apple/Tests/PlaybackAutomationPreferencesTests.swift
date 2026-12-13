import Foundation
import Security
import XCTest
@testable import MoonfinNative

@MainActor
final class PlaybackAutomationPreferencesTests: XCTestCase {
    // UserPreferences._adoptNewlyScopedPreferences adopts the bare keys once,
    // while keeping each value the authenticated server/user already owns.
    func testLegacyKeysFillOnlyMissingValuesForTheFirstAuthenticatedProfile() throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let first = try fixture.profile("first")
        let second = try fixture.profile("second")
        var seeded = PlaybackAutomationPreferences(data: nil)
        seeded.set(.display(.extended), for: first.accountID)
        fixture.defaults.set(try XCTUnwrap(seeded.data), forKey: PlaybackAutomationPreferences.storageKey)
        fixture.defaults.set(false, forKey: "autoplayNextEpisode")
        fixture.defaults.set("minimal", forKey: "playback.nextUpDisplay")
        fixture.defaults.set(0, forKey: "playback.nextUpTimeout")
        fixture.defaults.set(3, forKey: "stillWatchingBehavior")

        let demo = fixture.accounts(demo: true)
        XCTAssertEqual(demo.playbackAutomation(for: PlaybackAutomationPreferences.demoScope), PlaybackAutomationOptions())
        XCTAssertNotNil(fixture.defaults.object(forKey: "playback.nextUpTimeout"))
        let accounts = fixture.accounts()
        try accounts.add(first)
        let firstChoices = accounts.playbackAutomation(for: first.accountID)
        XCTAssertEqual(firstChoices, PlaybackAutomationOptions(autoplay: false, display: .extended,
                                                             timeout: .off, stillWatching: .afterThree))
        for key in ["autoplayNextEpisode", "playback.nextUpDisplay", "playback.nextUpTimeout", "stillWatchingBehavior"] {
            XCTAssertNil(fixture.defaults.object(forKey: key))
        }
        try accounts.add(second)
        XCTAssertEqual(accounts.playbackAutomation(for: second.accountID), PlaybackAutomationOptions())
        XCTAssertEqual(accounts.playbackAutomation(for: first.accountID), firstChoices)
        let reopened = fixture.accounts()
        XCTAssertEqual(reopened.playbackAutomation(for: first.accountID), firstChoices)
        XCTAssertEqual(reopened.playbackAutomation(for: second.accountID), PlaybackAutomationOptions())
    }

    func testLockedProfileCannotClaimTheOldPreferencesBeforeAValidSignIn() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let locked = try fixture.profile("locked")
        let available = try fixture.profile("available")
        try fixture.keychain.save([locked, available])
        XCTAssertEqual(try fixture.pins.update("4821", for: locked), .accepted)
        fixture.defaults.set(15_000, forKey: "playback.nextUpTimeout")
        let accounts = fixture.accounts()
        let required = try await accounts.unlockSaved(locked)
        let rejected = try await accounts.unlockSaved(locked, pin: "1234")
        XCTAssertEqual(required, .required)
        XCTAssertEqual(rejected, .rejected)
        XCTAssertNil(accounts.active)
        XCTAssertEqual(fixture.defaults.integer(forKey: "playback.nextUpTimeout"), 15_000)
        let accepted = try await accounts.unlockSaved(available)
        XCTAssertEqual(accepted, .accepted)
        XCTAssertEqual(accounts.playbackAutomation(for: available.accountID).timeout.rawValue, 15_000)
        XCTAssertEqual(accounts.playbackAutomation(for: locked.accountID).timeout, .sevenSeconds)
    }

    func testProfileSelectionRevokesOldSettingsAndHeldNextUpEvenAfterReturningToTheSameAccount() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let first = try fixture.profile("first")
        let second = try fixture.profile("second")
        let accounts = fixture.accounts()
        try accounts.add(first)
        let selected = try XCTUnwrap(accounts.playbackAutomationSelection(for: first))
        let stop = AsyncStream<Bool>.makeStream()
        let waiting = AsyncStream<Void>.makeStream()
        let oldStop = Task { await stop.stream.first(where: { _ in true }) ?? false }
        let advancing = Task {
            await PlaybackAutomationSelection.permitsTransition(after: oldStop) {
                waiting.continuation.yield(())
                return accounts.isCurrentPlaybackAutomation(selected)
            }
        }
        for await _ in waiting.stream { break }
        try accounts.add(second)
        accounts.setPlaybackAutomation(.display(.minimal), selection: selected)
        XCTAssertEqual(accounts.playbackAutomation(for: first.accountID).display, .extended)
        XCTAssertEqual(accounts.playbackAutomation(for: second.accountID).display, .extended)
        try accounts.add(first)
        let reopened = try XCTUnwrap(accounts.playbackAutomationSelection(for: first))
        XCTAssertTrue(accounts.isCurrentPlaybackAutomation(reopened))
        XCTAssertFalse(accounts.isCurrentPlaybackAutomation(selected))
        stop.continuation.yield(true)
        stop.continuation.finish()
        waiting.continuation.finish()
        let permitted = await advancing.value
        XCTAssertFalse(permitted)
    }

    func testPreviewAutoplayCanRequireASuccessfulStopWithoutChangingOtherTransitions() async {
        let rejected = Task { false }
        let accepted = Task { true }
        let regular = await PlaybackAutomationSelection.permitsTransition(after: rejected, ifCurrent: { true })
        let declined = await PlaybackAutomationSelection.permitsTransition(
            after: rejected, requiresSuccessfulStop: true, ifCurrent: { true }
        )
        let confirmed = await PlaybackAutomationSelection.permitsTransition(
            after: accepted, requiresSuccessfulStop: true, ifCurrent: { true }
        )
        XCTAssertTrue(regular)
        XCTAssertFalse(declined)
        XCTAssertTrue(confirmed)
    }

    func testAuthenticatedSiloProfileRetainsItsMigratedAutoplayChoice() throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        fixture.defaults.set(false, forKey: "autoplayNextEpisode")
        let server = try XCTUnwrap(URL(string: "https://silo.example.invalid"))
        let first = SiloHomeRows.scope(baseURL: server, accountID: "account", profileID: "first")
        let second = SiloHomeRows.scope(baseURL: server, accountID: "account", profileID: "second")
        let accounts = fixture.accounts()
        accounts.adoptPlaybackAutomation(for: first)
        XCTAssertNil(fixture.defaults.object(forKey: "autoplayNextEpisode"))
        XCTAssertFalse(accounts.playbackAutomation(for: first).autoplay)
        accounts.adoptPlaybackAutomation(for: second)
        XCTAssertTrue(accounts.playbackAutomation(for: second).autoplay)
        XCTAssertFalse(fixture.accounts().playbackAutomation(for: first).autoplay)
    }

    func testSiloExplicitChoicePreservesMigratedTimeoutAndOtherProfiles() throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let server = try XCTUnwrap(URL(string: "https://silo.example.invalid"))
        let first = SiloHomeRows.scope(baseURL: server, accountID: "account", profileID: "first")
        let second = SiloHomeRows.scope(baseURL: server, accountID: "account", profileID: "second")
        fixture.defaults.set(15_000, forKey: PlaybackNextUpTimeout.storageKey)
        let accounts = fixture.accounts()
        accounts.adoptPlaybackAutomation(for: first)
        XCTAssertFalse(accounts.playbackAutomation(for: first).waitsForSiloNextEpisode)
        accounts.setSiloWaitForPlayNext(true, for: first)
        XCTAssertTrue(fixture.accounts().playbackAutomation(for: first).waitsForSiloNextEpisode)
        XCTAssertFalse(accounts.playbackAutomation(for: second).waitsForSiloNextEpisode)
        XCTAssertEqual(accounts.playbackAutomation(for: first).timeout.rawValue, 15_000)
        accounts.setSiloWaitForPlayNext(false, for: first)
        XCTAssertFalse(fixture.accounts().playbackAutomation(for: first).waitsForSiloNextEpisode)
        XCTAssertEqual(accounts.playbackAutomation(for: first).timeout.rawValue, 15_000)

        var migrated = PlaybackAutomationPreferences(data: nil)
        migrated.set(.timeout(.off), for: first)
        XCTAssertTrue(migrated.options(for: first).waitsForSiloNextEpisode)
        migrated.set(.display(.disabled), for: first)
        XCTAssertFalse(migrated.options(for: first).waitsForSiloNextEpisode)
    }

    func testSiloCountdownIsProfileScopedAndPreservesManualDisabledAndLegacyChoices() throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let server = try XCTUnwrap(URL(string: "https://silo.example.invalid"))
        let first = SiloHomeRows.scope(baseURL: server, accountID: "account", profileID: "first")
        let second = SiloHomeRows.scope(baseURL: server, accountID: "account", profileID: "second")
        let selected = try XCTUnwrap(PlaybackNextUpTimeout(rawValue: 6_000))
        fixture.defaults.set(15_000, forKey: PlaybackNextUpTimeout.storageKey)
        let accounts = fixture.accounts()
        accounts.adoptPlaybackAutomation(for: first)
        XCTAssertNil(accounts.playbackAutomation(for: first).siloNextUpTimeout)
        accounts.setSiloNextUpCountdown(selected, for: first)
        XCTAssertEqual(fixture.accounts().playbackAutomation(for: first).siloNextUpTimeout, selected)
        XCTAssertNil(accounts.playbackAutomation(for: second).siloNextUpTimeout)
        XCTAssertEqual(accounts.playbackAutomation(for: first).timeout.rawValue, 15_000)

        accounts.setSiloWaitForPlayNext(true, for: first)
        XCTAssertEqual(accounts.playbackAutomation(for: first).siloNextUpTimeout, .off)
        accounts.setSiloWaitForPlayNext(false, for: first)
        XCTAssertEqual(accounts.playbackAutomation(for: first).siloNextUpTimeout, selected)

        var migrated = PlaybackAutomationPreferences(data: nil)
        migrated.set(.timeout(.off), for: first)
        XCTAssertEqual(migrated.options(for: first).siloNextUpTimeout, .off)
        migrated.set(.siloNextUpCountdown(selected), for: first)
        migrated.set(.display(.disabled), for: first)
        XCTAssertNil(migrated.options(for: first).siloNextUpTimeout)
        XCTAssertEqual(migrated.options(for: first).siloNextUpCountdown, selected)
        accounts.setSiloNextUpCountdown(nil, for: first)
        XCTAssertNil(fixture.accounts().playbackAutomation(for: first).siloNextUpTimeout)
        XCTAssertEqual(fixture.accounts().playbackAutomation(for: first).timeout.rawValue, 15_000)
    }

    private struct Fixture {
        let domain = "org.moonfin.native.test.playback-automation.\(UUID().uuidString)"
        let defaults: UserDefaults
        let keychain: AccountKeychain
        let pins: AccountPINKeychain

        init() throws {
            defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
            keychain = AccountKeychain(service: domain)
            pins = AccountPINKeychain(service: domain + ".pin")
            #if targetEnvironment(simulator)
            do { _ = try keychain.load() }
            catch ConnectionError.keychain(errSecMissingEntitlement) {
                throw XCTSkip("Run the simulator tests with ad hoc signing to enable Keychain access.")
            }
            #endif
        }

        @MainActor
        func accounts(demo: Bool = false) -> Accounts {
            Accounts(demo: demo, keychain: keychain, pins: pins, defaults: defaults,
                     pinTransport: { _ in throw URLError(.notConnectedToInternet) })
        }

        func profile(_ name: String) throws -> ServerSession {
            ServerSession(baseURL: try XCTUnwrap(URL(string: "https://media.example.invalid")), serverName: "Fixture", kind: .jellyfin,
                          userID: name, userName: name, token: "synthetic-\(name)", deviceID: "fixture-device")
        }

        func clean() {
            for account in (try? keychain.load()) ?? [] { try? pins.clear(for: account) }
            try? keychain.save([])
            defaults.removePersistentDomain(forName: domain)
        }
    }
}
