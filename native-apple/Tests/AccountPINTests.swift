import Foundation
import Security
import XCTest
@testable import MoonfinNative

final class AccountPINTests: XCTestCase {
    // Translates the device-only path in test/data/services/pin_guard_test.dart.
    func testKeepsFiveFreeGuessesAndPersistsLockoutAcrossLaunches() throws {
        let service = "org.moonfin.native.test.pin.\(UUID().uuidString)"
        let viewer = try profile()
        let pins = try testKeychain(service: service, account: viewer)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(try pins.update("4821", for: viewer), .accepted)
        defer { _ = try? pins.update(nil, currentPIN: "4821", for: viewer, now: now.addingTimeInterval(1_000)) }

        for _ in 0..<5 {
            XCTAssertEqual(try pins.verify("0000", for: viewer, now: now), .rejected)
        }
        let firstDeadline = now.addingTimeInterval(30)
        XCTAssertEqual(try pins.verify("0000", for: viewer, now: now), .locked(until: firstDeadline))

        let restoredPins = AccountPINKeychain(service: service)
        XCTAssertEqual(try restoredPins.verify("4821", for: viewer, now: now), .locked(until: firstDeadline))
        let secondDeadline = firstDeadline.addingTimeInterval(60)
        XCTAssertEqual(try restoredPins.verify("0000", for: viewer, now: firstDeadline), .locked(until: secondDeadline))
        XCTAssertEqual(try restoredPins.verify("4821", for: viewer, now: secondDeadline), .accepted)
        XCTAssertEqual(try restoredPins.verify("0000", for: viewer, now: secondDeadline), .rejected)
    }

    func testChangesAndRemovesOnlyTheSelectedAccountsPINAfterVerification() throws {
        let bedroom = try profile(server: "https://bedroom.example.com")
        let livingRoom = try profile(server: "https://living-room.example.com")
        let pins = try testKeychain(service: "org.moonfin.native.test.pin.\(UUID().uuidString)", account: bedroom)
        XCTAssertEqual(try pins.update("4821", for: bedroom), .accepted)
        defer { _ = try? pins.update(nil, currentPIN: "3182", for: bedroom) }

        XCTAssertTrue(try pins.hasPIN(for: bedroom))
        XCTAssertFalse(try pins.hasPIN(for: livingRoom))
        XCTAssertEqual(try pins.update("3182", for: bedroom), .required)
        XCTAssertEqual(try pins.update(nil, currentPIN: "1234", for: bedroom), .rejected)
        XCTAssertEqual(try pins.update("３１８２", currentPIN: "4821", for: bedroom), .invalidFormat)
        XCTAssertEqual(try pins.update("3182", currentPIN: "4821", for: bedroom), .accepted)
        XCTAssertEqual(try pins.verify("4821", for: bedroom), .rejected)
        XCTAssertEqual(try pins.update(nil, currentPIN: "3182", for: bedroom), .accepted)
        XCTAssertFalse(try pins.hasPIN(for: bedroom))
    }

    @MainActor
    func testProtectedSavedAccountNeedsPINAtLaunchAndWhenSwitchingBack() async throws {
        let testDomain = "org.moonfin.native.test.accounts.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDomain))
        let saved = AccountKeychain(service: testDomain)
        let protected = try profile()
        let unprotected = try profile(userID: "unlocked")
        let pins = try testKeychain(service: testDomain + ".pins", account: protected)
        try saved.save([protected, unprotected])
        XCTAssertEqual(try pins.update("4821", for: protected), .accepted)
        defaults.set(protected.accountID, forKey: "activeAccount")
        defer {
            _ = try? pins.update(nil, currentPIN: "4821", for: protected)
            try? saved.save([])
            defaults.removePersistentDomain(forName: testDomain)
        }

        let offline: MoonbasePINClient.Transport = { _ in throw URLError(.notConnectedToInternet) }
        let accounts = Accounts(demo: false, keychain: saved, pins: pins, defaults: defaults, pinTransport: offline)
        XCTAssertEqual(accounts.saved, [protected, unprotected])
        XCTAssertNil(accounts.active)
        let requiredAtLaunch = try await accounts.unlockSaved(protected)
        let incorrect = try await accounts.unlockSaved(protected, pin: "1234")
        XCTAssertEqual(requiredAtLaunch, .required)
        XCTAssertEqual(incorrect, .rejected)
        XCTAssertNil(accounts.active)
        let correct = try await accounts.unlockSaved(protected, pin: "4821")
        XCTAssertEqual(correct, .accepted)
        XCTAssertEqual(accounts.active, protected)
        let direct = try await accounts.unlockSaved(unprotected)
        let requiredOnSwitch = try await accounts.unlockSaved(protected)
        XCTAssertEqual(direct, .accepted)
        XCTAssertEqual(requiredOnSwitch, .required)
        XCTAssertEqual(accounts.active, unprotected)
        let reopened = Accounts(demo: false, keychain: saved, pins: pins, defaults: defaults, pinTransport: offline)
        await reopened.restoreStartupAccount()
        XCTAssertEqual(reopened.active, unprotected)

        let renewed = ServerSession(baseURL: protected.baseURL, serverName: protected.serverName, kind: protected.kind,
                                    userID: protected.userID, userName: protected.userName, token: "new-token",
                                    deviceID: protected.deviceID)
        let requiredAfterSignIn = try await accounts.addPasswordlessSession(renewed)
        XCTAssertEqual(requiredAfterSignIn, .required)
        XCTAssertEqual(accounts.active, unprotected)
        let unlockedRenewed = try await accounts.unlockSaved(protected, pin: "4821")
        XCTAssertEqual(unlockedRenewed, .accepted)
        XCTAssertEqual(accounts.active?.token, "new-token")
    }

    private func testKeychain(service: String, account: ServerSession) throws -> AccountPINKeychain {
        let pins = AccountPINKeychain(service: service)
        #if targetEnvironment(simulator)
        do {
            _ = try pins.hasPIN(for: account)
        } catch ConnectionError.keychain(errSecMissingEntitlement) {
            throw XCTSkip("Run the simulator tests with ad hoc signing to enable Keychain access.")
        }
        #endif
        return pins
    }

    private func profile(server: String = "https://media.example.com", userID: String = "viewer") throws -> ServerSession {
        ServerSession(baseURL: try ServerAddress.parse(server), serverName: "Home", kind: .jellyfin,
                      userID: userID, userName: "Viewer", token: "fixture", deviceID: "device")
    }
}
