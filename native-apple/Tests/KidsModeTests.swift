import Foundation
import Security
import XCTest
@testable import MoonfinNative

final class KidsModeTests: XCTestCase {
    // Translates the allow lists in kids_mode_test.dart and bottom_nav_tabs_test.dart.
    func testRestrictedRoutesAndDetailActionsUseAnAllowList() {
        let restricted = KidsModePolicy(enabled: true)
        XCTAssertEqual(KidsModePolicy.Destination.allCases.filter(restricted.allows), [.home, .search, .settings])
        XCTAssertEqual(KidsModePolicy.DetailAction.allCases.filter(restricted.allows), [.play, .restart, .shuffle, .favorite, .read])
        XCTAssertEqual(KidsModePolicy.Destination.allCases.filter(KidsModePolicy(enabled: false).allows),
                       KidsModePolicy.Destination.allCases)
    }

    func testHomePreservesLibraryAccessAndMergesSafeContinueWatchingItems() {
        let restricted = KidsModePolicy(enabled: true)
        let movies = MediaItem(id: "movies", name: "Movies", type: "CollectionFolder", collectionType: "movies")
        let live = MediaItem(id: "live", name: "TV Guide", type: "CollectionFolder", collectionType: "LiVeTV")
        let episode = MediaItem(id: "episode", name: "Episode", type: "Episode")
        let next = MediaItem(id: "next", name: "Next", type: "Episode")
        let station = MediaItem(id: "station", name: "Station", type: "TVChannel")
        let rows = ["external:requests", HomeLayout.featured, HomeLayout.latest, HomeLayout.nextUp, HomeLayout.resume,
                    HomeLayout.latestInLibrary(live.id), HomeLayout.latestInLibrary(movies.id)]

        XCTAssertEqual(restricted.homeRows(rows, libraries: [movies, live]),
                       [KidsModePolicy.myMediaRow, HomeLayout.latest, HomeLayout.resume, HomeLayout.latestInLibrary(movies.id)])
        XCTAssertEqual(restricted.continuing(resume: [episode], nextUp: [episode, station, next]).map(\.id), ["episode", "next"])
        XCTAssertEqual(restricted.visibleItems([movies, live, station]).map(\.id), ["movies"])
        XCTAssertEqual(KidsModePolicy(enabled: false).visibleItems([movies, live, station]).count, 3)
    }

    func testCatalogAndReadPolicyKeepServerMediaAndRejectLiveTVAndTrailers() {
        let restricted = KidsModePolicy(enabled: true)
        let book = MediaItem(id: "book", name: "Book", type: "Book")
        let film = MediaItem(id: "film", name: "Film", type: "Movie")
        let program = MediaItem(id: "broadcast", name: "Broadcast", type: "Program")
        let recording = MediaItem(id: "recording", name: "Recording", type: "Recording")
        let trailer = MediaItem(id: "trailer", name: "Trailer", type: "Trailer")
        XCTAssertEqual(restricted.visibleItems([book, film, program, recording, trailer]).map(\.id), ["book", "film"])
        XCTAssertFalse(restricted.allows(.systemPreview))
        XCTAssertFalse(restricted.allows(.editLibrary))
        XCTAssertTrue(restricted.allows(.read))
    }

    // Translates the separate PIN, wrong-guess lockout and removal tests in kids_mode_test.dart.
    @MainActor
    func testLockSurvivesRelaunchCannotBeReplacedAndRequiresTheSeparateExitPIN() throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let viewer = try fixture.account("viewer")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(try fixture.profilePins.update("1111", for: viewer), .accepted)
        let mode = fixture.mode()
        XCTAssertFalse(mode.isEnabled)
        try mode.enable(for: viewer.accountID, pin: "2222")
        let reopened = fixture.mode()
        XCTAssertEqual(reopened.lockedAccountID, viewer.accountID)
        XCTAssertThrowsError(try reopened.enable(for: viewer.accountID, pin: "3333"))

        for _ in 0..<5 { XCTAssertEqual(try reopened.exit(pin: "1111", now: now), .rejected) }
        XCTAssertEqual(try reopened.exit(pin: "1111", now: now), .locked(until: now.addingTimeInterval(30)))
        let relaunched = fixture.mode()
        XCTAssertEqual(try relaunched.exit(pin: "2222", now: now), .locked(until: now.addingTimeInterval(30)))
        XCTAssertEqual(try relaunched.exit(pin: "2222", now: now.addingTimeInterval(30)), .accepted)
        XCTAssertFalse(fixture.mode().isEnabled)
        XCTAssertEqual(try fixture.profilePins.verify("1111", for: viewer), .accepted)
    }

    @MainActor
    func testStartupAndStoredAccountSwitchingCannotEscapeTheLockedProfile() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let adult = try fixture.account("adult")
        let child = try fixture.account("child")
        let initial = fixture.accounts()
        try initial.add(adult)
        initial.setStartupBehavior(.useThisProfile)
        try initial.add(child)
        try initial.kidsMode.enable(for: child.accountID, pin: "2222")
        let reopened = fixture.accounts()
        await reopened.restoreStartupAccount()
        XCTAssertEqual(reopened.active, child)
        do {
            _ = try await reopened.unlockSaved(adult)
            XCTFail("A saved adult profile cannot bypass Kids Mode")
        } catch ConnectionError.kidsModeLocked {}
        XCTAssertThrowsError(try reopened.add(adult))
        reopened.remove(child)
        XCTAssertEqual(reopened.saved, [adult, child])
        XCTAssertEqual(reopened.active, child)

        XCTAssertEqual(try reopened.kidsMode.exit(pin: "2222"), .accepted)
        let result = try await reopened.unlockSaved(adult)
        XCTAssertEqual(result, .accepted)
        XCTAssertEqual(reopened.active, adult)
    }

    @MainActor
    func testLockedProfileStillRequiresItsOwnSignInPINAfterRelaunch() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let child = try fixture.account("child")
        let initial = fixture.accounts()
        try initial.add(child)
        initial.setStartupBehavior(.chooseEveryTime)
        XCTAssertEqual(try fixture.profilePins.update("1111", for: child), .accepted)
        try initial.kidsMode.enable(for: child.accountID, pin: "2222")

        let reopened = fixture.accounts()
        await reopened.restoreStartupAccount()
        XCTAssertTrue(reopened.kidsMode.isEnabled)
        XCTAssertNil(reopened.active)
        let outcome = try await reopened.unlockSaved(child, pin: "1111")
        XCTAssertEqual(outcome, .accepted)
        XCTAssertEqual(reopened.active, child)
        XCTAssertTrue(reopened.kidsMode.isEnabled)
        XCTAssertEqual(try reopened.kidsMode.exit(pin: "2222"), .accepted)
    }

    private struct Fixture {
        let domain = "org.moonfin.native.test.kids.\(UUID().uuidString)"
        let defaults: UserDefaults
        let accountStore: AccountKeychain
        let profilePins: AccountPINKeychain
        let kidsPins: AccountPINKeychain

        init() throws {
            defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
            accountStore = AccountKeychain(service: domain)
            profilePins = AccountPINKeychain(service: domain + ".profile")
            kidsPins = AccountPINKeychain(service: domain + ".kids")
            #if targetEnvironment(simulator)
            do {
                _ = try accountStore.load()
            } catch ConnectionError.keychain(errSecMissingEntitlement) {
                throw XCTSkip("Run the simulator tests with ad hoc signing to enable Keychain access.")
            }
            #endif
        }

        @MainActor func mode() -> KidsMode { KidsMode(keychain: kidsPins) }

        @MainActor func accounts() -> Accounts {
            Accounts(demo: false, keychain: accountStore, pins: profilePins, defaults: defaults,
                     pinTransport: { _ in throw URLError(.notConnectedToInternet) }, kidsMode: mode())
        }

        func account(_ id: String) throws -> ServerSession {
            ServerSession(baseURL: try ServerAddress.parse("https://media.example.com"), serverName: "Home", kind: .jellyfin,
                          userID: id, userName: id, token: "fixture", deviceID: "device")
        }

        func clean() {
            for account in (try? accountStore.load()) ?? [] { try? profilePins.clear(for: account) }
            if let viewer = try? account("viewer") { try? profilePins.clear(for: viewer) }
            try? kidsPins.clearKidsLock()
            try? accountStore.save([])
            defaults.removePersistentDomain(forName: domain)
        }
    }
}
