#if os(tvOS) && targetEnvironment(simulator)
import Foundation
import XCTest
@testable import MoonfinNative

final class JellyfinTVNextUpFixtureTests: XCTestCase {
    @MainActor
    func testSeedAppleTVJellyfinPlaylistViewer() async throws {
        guard let value = ProcessInfo.processInfo.environment["MOONFIN_TV_JELLYFIN_PLAYLIST_FIXTURE"],
              let address = URL(string: value), address.host == "127.0.0.1" else {
            throw XCTSkip("Seed only the disposable Apple TV Jellyfin playlist fixture.")
        }
        let defaults = UserDefaults.standard
        let accounts = Accounts(demo: false, defaults: defaults)
        let viewer = try await MediaServer.signIn(baseURL: address.appending(path: "scope"), kind: .jellyfin,
                                                  username: "fixture-viewer", password: "", deviceID: accounts.deviceID)
        XCTAssertEqual(viewer.userID, "fixture")
        try seedAccount(viewer)
    }

    @MainActor
    func testSeedAppleTVJellyfinNextUpAccount() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_JELLYFIN_TV_NEXT_UP_SEED"] == "1",
              let address = environment["MOONFIN_JELLYFIN_TV_NEXT_UP_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let port = address.port else {
            throw XCTSkip("Seed only the disposable Apple TV Jellyfin Next Up fixture.")
        }
        try seedAccount(address, name: "Jellyfin Next Up Fixture \(port)")
    }

    @MainActor
    func testSeedAppleTVJellyfinStillWatchingAccount() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_JELLYFIN_TV_STILL_WATCHING_SEED"] == "1",
              let address = environment["MOONFIN_JELLYFIN_TV_STILL_WATCHING_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let port = address.port else {
            throw XCTSkip("Seed only the disposable Apple TV Jellyfin Still Watching fixture.")
        }
        try seedAccount(address, name: "Jellyfin Still Watching Fixture \(port)")
    }

    @MainActor
    func testSeedAppleTVJellyfinTimelineAccount() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_JELLYFIN_TV_TIMELINE_SEED"] == "1",
              let address = environment["MOONFIN_JELLYFIN_TV_TIMELINE_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let port = address.port else {
            throw XCTSkip("Seed only the disposable Apple TV Jellyfin Timeline fixture.")
        }
        try seedAccount(address, name: "Jellyfin Timeline Fixture \(port)")
    }

    @MainActor
    func testSeedAppleTVJellyfinCaptionsAccount() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_JELLYFIN_TV_CAPTIONS_SEED"] == "1",
              let address = environment["MOONFIN_JELLYFIN_TV_CAPTIONS_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let port = address.port else {
            throw XCTSkip("Seed only the disposable Apple TV Jellyfin captions fixture.")
        }
        try seedAccount(address, name: "Jellyfin Captions Fixture \(port)")
    }

    @MainActor
    func testSeedAppleTVJellyfinCaptionPreferencesAccount() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_JELLYFIN_TV_CAPTION_PREFERENCES_SEED"] == "1",
              let address = environment["MOONFIN_JELLYFIN_TV_CAPTION_PREFERENCES_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let port = address.port else {
            throw XCTSkip("Seed only the disposable Apple TV Jellyfin caption preferences fixture.")
        }
        try seedAccount(address, name: "Jellyfin Caption Preferences Fixture \(port)")
    }

    @MainActor
    func testSeedAppleTVJellyfinClickpadIntervalAccount() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_JELLYFIN_TV_CLICKPAD_SEED"] == "1",
              let address = environment["MOONFIN_JELLYFIN_TV_CLICKPAD_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let port = address.port else {
            throw XCTSkip("Seed only the disposable Apple TV Jellyfin clickpad fixture.")
        }
        try seedAccount(address, name: "Jellyfin Clickpad Fixture \(port)")
    }

    @MainActor
    func testSeedAppleTVJellyfinCaptionRestoreAccounts() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_JELLYFIN_TV_CAPTION_RESTORE_SEED"] == "1",
              let address = environment["MOONFIN_JELLYFIN_TV_CAPTION_RESTORE_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let port = address.port else {
            throw XCTSkip("Seed only the disposable Apple TV Jellyfin caption restore fixture.")
        }
        let name = "Jellyfin Caption Restore Fixture \(port)"
        try seedAccount(address, name: name, userID: "other-viewer", userName: "Other Viewer", token: "scope-other-viewer-token")
        try seedAccount(address, name: name)
    }

    @MainActor
    func testSeedAppleTVJellyfinActiveRecordingAccount() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_ACTIVE_DVR_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", address.port != nil,
              let userID = environment["MOONFIN_ACTIVE_DVR_USER_ID"],
              let token = environment["MOONFIN_ACTIVE_DVR_TOKEN"] else {
            throw XCTSkip("Seed only the disposable Apple TV Jellyfin recording fixture.")
        }
        let server = ServerSession(baseURL: address, serverName: "Jellyfin DVR Fixture", kind: .jellyfin,
                                   userID: userID, userName: "dvr-viewer", token: token, deviceID: "active-dvr-tv")
        try seedAccount(server)
    }

    @MainActor
    private func seedAccount(_ address: URL, name: String, userID: String = "fixture", userName: String = "Viewer",
                             token: String = "scope-fixture-token") throws {
        let server = ServerSession(baseURL: address.appending(path: "scope"), serverName: name,
                                   kind: .jellyfin, userID: userID, userName: userName, token: token,
                                   deviceID: "fixture-next-up-tv")
        try seedAccount(server)
    }

    @MainActor
    private func seedAccount(_ server: ServerSession) throws {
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
