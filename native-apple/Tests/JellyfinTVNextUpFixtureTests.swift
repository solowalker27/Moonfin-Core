#if os(tvOS) && targetEnvironment(simulator)
import Foundation
import XCTest
@testable import MoonfinNative

final class JellyfinTVNextUpFixtureTests: XCTestCase {
    @MainActor
    func testSeedAppleTVJellyfinNextUpAccount() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_JELLYFIN_TV_NEXT_UP_SEED"] == "1",
              let address = environment["MOONFIN_JELLYFIN_TV_NEXT_UP_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let port = address.port else {
            throw XCTSkip("Seed only the disposable Apple TV Jellyfin Next Up fixture.")
        }
        let server = ServerSession(baseURL: address.appending(path: "scope"), serverName: "Jellyfin Next Up Fixture \(port)",
                                   kind: .jellyfin, userID: "fixture", userName: "Viewer", token: "scope-fixture-token",
                                   deviceID: "fixture-next-up-tv")
        let defaults = UserDefaults.standard
        defaults.set("useThisProfile", forKey: "startupAccountBehavior")
        defaults.set(server.accountID, forKey: "preferredStartupAccount")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(true, forKey: "finishedWelcome")
        let accounts = Accounts(demo: false, defaults: defaults)
        try accounts.add(server)
        XCTAssertEqual(accounts.active, server)
    }
}
#endif
