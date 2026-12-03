import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class SiloStartupTests: XCTestCase {
    // Translates SessionRepository.restoreSession's Last User, Current User, and Disabled choices.
    func testSiloSharesTheLastUsedAndPreferredAccountStartupPolicy() throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let initial = fixture.accounts()
        try initial.recordSiloProfile(fixture.protected, on: fixture.saved)

        let last = try XCTUnwrap(fixture.accounts().siloStartup)
        XCTAssertEqual(last.account, fixture.saved)
        XCTAssertEqual(last.reference.profileID, fixture.protected.id)
        XCTAssertEqual(last.selection(from: [fixture.open, fixture.protected]), .unlock(fixture.protected))

        try initial.setSiloStartupBehavior(.useThisProfile, profile: fixture.protected, on: fixture.saved)
        try initial.recordSiloProfile(fixture.open, on: fixture.saved)
        let pinned = fixture.accounts()
        XCTAssertEqual(pinned.startupProfileName, fixture.protected.name)
        XCTAssertEqual(pinned.siloStartup?.reference.profileID, fixture.protected.id)
        pinned.dismissSiloStartup()
        XCTAssertNil(pinned.siloStartup)

        initial.setStartupBehavior(.lastUsed)
        let reopened = try XCTUnwrap(fixture.accounts().siloStartup)
        XCTAssertEqual(reopened.selection(from: [fixture.open]), .open(fixture.open))
        XCTAssertEqual(reopened.selection(from: [fixture.protected]), .chooseProfile)

        initial.setStartupBehavior(.chooseEveryTime)
        XCTAssertNil(fixture.accounts().siloStartup)
    }

    func testFreshCredentialsAndKidsModeCannotBeBypassedBySiloStartup() throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let initial = fixture.accounts()
        try initial.recordSiloProfile(fixture.protected, on: fixture.saved)
        initial.setAlwaysAuthenticate(true)
        let fresh = fixture.accounts()
        XCTAssertTrue(fresh.requiresFreshAuthentication(for: fixture.saved))
        XCTAssertTrue(fresh.siloStartup?.requiresFreshAuthentication == true)

        let lock = KidsMode(keychain: fixture.pinStore)
        try lock.enable(for: "jellyfin|some-locked-profile", pin: "1234")
        let locked = fixture.accounts(kidsMode: lock)
        XCTAssertNil(locked.siloStartup)
        XCTAssertFalse(locked.allowsPersistentSiloAccounts)
        XCTAssertThrowsError(try locked.recordSiloProfile(fixture.open, on: fixture.saved))
        XCTAssertThrowsError(try locked.setSiloStartupBehavior(.useThisProfile, profile: fixture.open, on: fixture.saved))
    }

    func testDeletedSiloCredentialsNeverFallBackToAnotherHouseholdOrServer() throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let initial = fixture.accounts()
        try initial.recordSiloProfile(fixture.protected, on: fixture.saved)
        try fixture.store.remove(fixture.saved)
        XCTAssertNil(fixture.accounts().siloStartup)
    }

    @MainActor private struct Fixture {
        let name = "org.moonfin.tests.silo-startup.\(UUID().uuidString)"
        let defaults: UserDefaults
        let saved = SiloSavedAccount(baseURL: URL(string: "https://silo.example")!, accountID: "house", username: "viewer")
        let protected = SiloProfile(id: "pin", name: "PIN Profile", hasPIN: true, isPrimary: false, isChild: false)
        let open = SiloProfile(id: "open", name: "Open Profile", hasPIN: false, isPrimary: true, isChild: false)

        var store: SiloCredentialStore { SiloCredentialStore(service: name + ".silo") }
        var pinStore: AccountPINKeychain { AccountPINKeychain(service: name + ".pins") }

        init() throws {
            defaults = try XCTUnwrap(UserDefaults(suiteName: name))
            try store.save(saved, credentials: SiloCredentials(access: "access", refresh: "refresh", refreshAfter: .distantFuture))
        }

        func accounts(kidsMode: KidsMode? = nil) -> Accounts {
            Accounts(demo: false, keychain: AccountKeychain(service: name), pins: pinStore,
                     defaults: defaults, kidsMode: kidsMode ?? KidsMode(keychain: pinStore), siloStore: store)
        }

        func clean() {
            try? store.remove(saved)
            _ = try? KidsMode(keychain: pinStore).exit(pin: "1234")
            defaults.removePersistentDomain(forName: name)
        }
    }
}
