import Foundation
import XCTest
@testable import MoonfinNative

final class MoonbaseWatchPartyProviderTests: XCTestCase {
    func testMediaBrowserProvidersUseProviderIssuedPlaybackSessions() {
        XCTAssertTrue(client(.jellyfin).supportsPlayback)
        XCTAssertTrue(client(.emby).supportsPlayback)
    }

    func testPlexPlaybackRequiresAnExplicitCompanionAndServerScopedToken() throws {
        let companion = try PlexMoonbaseEndpoint("https://companion.example/moonbase")
        let home = PlexHomeCredential(cloudToken: "cloud-fixture", serverIdentifier: "fixture")
        XCTAssertFalse(client(.plex, home: home).supportsPlayback)
        XCTAssertFalse(client(.plex, companion: companion).supportsPlayback)
        XCTAssertFalse(client(.plex, companion: companion, home: home, token: "").supportsPlayback)
        XCTAssertFalse(client(.plex, companion: companion, home: home, token: home.cloudToken).supportsPlayback)
        XCTAssertTrue(client(.plex, companion: companion, home: home).supportsPlayback)
    }

    private func client(_ kind: ServerKind, companion: PlexMoonbaseEndpoint? = nil,
                        home: PlexHomeCredential? = nil, token: String = "server-fixture") -> MoonbaseWatchPartyClient {
        let session = ServerSession(baseURL: URL(string: "https://server.example/media")!,
                                    serverName: "Fixture", kind: kind, userID: "viewer",
                                    userName: "Viewer", token: token, deviceID: "app-test", plexHome: home)
        return MoonbaseWatchPartyClient(server: MediaServer(session: session), companion: companion)
    }
}
