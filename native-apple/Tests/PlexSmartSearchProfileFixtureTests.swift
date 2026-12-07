#if targetEnvironment(simulator)
import Foundation
import XCTest
@testable import MoonfinNative

final class PlexSmartSearchProfileFixtureTests: XCTestCase {
    @MainActor
    func testInstallsTheSyntheticPlexProfileForSignedUI() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_PLEX_SMART_SEED_DEVICE"] == "1",
              let media = environment["MOONFIN_PLEX_SMART_PMS"].flatMap(URL.init(string:)),
              let endpoint = environment["MOONFIN_PLEX_SMART_COMPANION"],
              media.host == "127.0.0.1", URL(string: endpoint)?.host == "127.0.0.1" else {
            throw XCTSkip("Seed only a disposable signed simulator with the Plex Smart Search loopback fixture.")
        }

        let session = plexSmartFixtureProfile(at: media)
        let defaults = UserDefaults.standard
        defaults.set("useThisProfile", forKey: "startupAccountBehavior")
        defaults.set(session.accountID, forKey: "preferredStartupAccount")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(true, forKey: "finishedWelcome")
        let accounts = Accounts(demo: false, defaults: defaults)
        try accounts.add(session)
        let companion = try PlexMoonbaseEndpoint(endpoint)
        try accounts.setPlexMoonbaseEndpoint(companion, for: session)
        XCTAssertEqual(accounts.active, session)
        XCTAssertEqual(accounts.plexFeatureMoonbaseEndpoint(for: session), companion)
    }
}
#endif
