import Foundation
import XCTest
@testable import MoonfinNative

final class MoonbaseWatchPartyProviderTests: XCTestCase {
    func testOnlyProvidersWithAProviderIssuedPlaybackInfoSessionEnableSharedPlayback() {
        XCTAssertTrue(client(.jellyfin).supportsPlayback)
        XCTAssertTrue(client(.emby).supportsPlayback)
        XCTAssertFalse(client(.plex).supportsPlayback)
    }

    private func client(_ kind: ServerKind) -> MoonbaseWatchPartyClient {
        let session = ServerSession(baseURL: URL(string: "https://server.example/media")!,
                                    serverName: "Fixture", kind: kind, userID: "viewer",
                                    userName: "Viewer", token: "fixture", deviceID: "app-test")
        return MoonbaseWatchPartyClient(server: MediaServer(session: session))
    }
}
