#if os(tvOS) && targetEnvironment(simulator)
import Foundation
import XCTest
@testable import MoonfinNative

final class SiloTVChapterFixtureTests: XCTestCase {
    @MainActor
    func testSeedAppleTVSiloChapterAccount() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_SILO_TV_CHAPTER_SEED"] == "1",
              let endpoint = (environment["MOONFIN_SILO_TV_CHAPTER_FIXTURE_URL"]
                  ?? environment["MOONFIN_SILO_TV_REANCHOR_FIXTURE_URL"]).flatMap(URL.init(string:)),
              endpoint.host == "127.0.0.1" else {
            throw XCTSkip("Seed only the disposable Apple TV Silo chapter fixture.")
        }
        let defaults = UserDefaults.standard
        let accounts = Accounts(demo: false, defaults: defaults)
        let saved = SiloSavedAccount(baseURL: endpoint, accountID: "fixture-viewer", username: "viewer")
        let profile = SiloProfile(id: "fixture-family", name: "Family", hasPIN: false, isPrimary: true, isChild: false)
        try accounts.siloStore.save(saved, credentials: SiloCredentials(access: "fixture-access", refresh: "fixture-refresh",
                                                                          refreshAfter: .now.addingTimeInterval(3_600)))
        try accounts.setSiloStartupBehavior(.useThisProfile, profile: profile, on: saved)
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(true, forKey: "finishedWelcome")
        XCTAssertTrue(accounts.isSiloStartupProfile(profile, on: saved))
    }
}
#endif
