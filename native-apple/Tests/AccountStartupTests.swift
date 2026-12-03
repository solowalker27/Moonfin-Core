import Foundation
import Security
import XCTest
@testable import MoonfinNative

@MainActor
final class AccountStartupTests: XCTestCase {
    // Translates the default and target selection in SessionRepository.restoreSession.
    func testDefaultRestoresLastUsedAndChooseEveryTimeDoesNotProbeTheServer() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let first = try fixture.profile("First")
        let last = try fixture.profile("Last")
        let initial = fixture.accounts()
        try initial.add(first)
        try initial.add(last)

        let restored = fixture.accounts()
        XCTAssertEqual(restored.startupBehavior, .lastUsed)
        XCTAssertNil(restored.active)
        await restored.restoreStartupAccount()
        XCTAssertEqual(restored.active, last)

        restored.setStartupBehavior(.chooseEveryTime)
        let chooser = fixture.accounts { _ in
            XCTFail("Choosing a profile manually should not make a startup request")
            throw URLError(.badURL)
        }
        XCTAssertFalse(chooser.isRestoring)
        await chooser.restoreStartupAccount()
        XCTAssertNil(chooser.active)
        XCTAssertEqual(chooser.saved, [first, last])
    }

    func testSelectedProfileIsTheOneActiveWhenPreferenceWasSet() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let selected = try fixture.profile("Selected")
        let latest = try fixture.profile("Latest")
        let initial = fixture.accounts()
        try initial.add(selected)
        initial.setStartupBehavior(.useThisProfile)
        try initial.add(latest)

        let restored = fixture.accounts()
        XCTAssertEqual(restored.startupProfileName, "Selected")
        await restored.restoreStartupAccount()
        XCTAssertEqual(restored.active, selected)
        restored.remove(selected)

        let unavailable = fixture.accounts()
        await unavailable.restoreStartupAccount()
        XCTAssertNil(unavailable.active)
        XCTAssertEqual(unavailable.saved, [latest])
    }

    func testStartupDoesNotOpenAPinProtectedProfileBeforeLocalOrServerVerification() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let profile = try fixture.profile("Family")
        try fixture.accounts().add(profile)

        let serverProtected = fixture.accounts { request in
            XCTAssertEqual(request.url?.path, "/Moonfin/Pin")
            let url = try XCTUnwrap(request.url)
            return (Data(#"{"enabled":true}"#.utf8), try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200,
                                                                                  httpVersion: nil, headerFields: nil)))
        }
        XCTAssertTrue(serverProtected.isRestoring)
        XCTAssertNil(serverProtected.active)
        await serverProtected.restoreStartupAccount()
        XCTAssertFalse(serverProtected.isRestoring)
        XCTAssertNil(serverProtected.active)
        XCTAssertTrue(try fixture.pins.hasPIN(for: profile))

        let offline = fixture.accounts()
        await offline.restoreStartupAccount()
        XCTAssertNil(offline.active)
        try fixture.pins.clear(for: profile)
        XCTAssertEqual(try fixture.pins.update("4821", for: profile), .accepted)

        let locallyProtected = fixture.accounts()
        await locallyProtected.restoreStartupAccount()
        XCTAssertNil(locallyProtected.active)
    }

    private struct Fixture {
        let domain = "org.moonfin.native.test.startup.\(UUID().uuidString)"
        let defaults: UserDefaults
        let keychain: AccountKeychain
        let pins: AccountPINKeychain

        init() throws {
            defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
            keychain = AccountKeychain(service: domain)
            pins = AccountPINKeychain(service: domain + ".pins")
            #if targetEnvironment(simulator)
            do {
                _ = try keychain.load()
            } catch ConnectionError.keychain(errSecMissingEntitlement) {
                throw XCTSkip("Run the simulator tests with ad hoc signing to enable Keychain access.")
            }
            #endif
        }

        @MainActor
        func accounts(transport: @escaping MoonbasePINClient.Transport = { _ in throw URLError(.notConnectedToInternet) }) -> Accounts {
            Accounts(demo: false, keychain: keychain, pins: pins, defaults: defaults, pinTransport: transport)
        }

        func profile(_ name: String) throws -> ServerSession {
            ServerSession(baseURL: try ServerAddress.parse("https://media.example.com"), serverName: "Home", kind: .jellyfin,
                          userID: name, userName: name, token: "fixture", deviceID: "device")
        }

        func clean() {
            for account in (try? keychain.load()) ?? [] { try? pins.clear(for: account) }
            try? keychain.save([])
            defaults.removePersistentDomain(forName: domain)
        }
    }
}
