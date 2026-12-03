import Foundation
import XCTest
@testable import MoonfinNative

final class PlexDiscoverCalendarTests: XCTestCase {
    // Flutter moonbase_endpoint.dart and SeerrRepository._proxyConfig sign the separate companion with the PMS token.
    func testPlexDiscoveryUsesSelectedCompanionAndKeepsPMSCredentialsOutOfTheURL() throws {
        let client = SeerrClient(server: server(.plex), companion: try companion())
        for endpoint in [SeerrClient.Endpoint.status, .discover(page: 2), .issueUser, .watchlist(page: 1)] {
            let request = try client.request(endpoint)
            XCTAssertEqual(request.url?.host, "companion.example.test")
            XCTAssertEqual(request.url?.port, 32500)
            XCTAssertTrue(request.url?.path.hasPrefix("/gateway/Moonfin/Seerr/") == true)
            XCTAssertFalse(request.url?.absoluteString.contains("pms-token") ?? true)
            XCTAssertFalse(request.url?.absoluteString.contains("cloud-token") ?? true)
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "pms-token")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertNil(request.httpBody)
        }
        XCTAssertEqual(client.server.session.baseURL.host, "media.example.test")
        XCTAssertThrowsError(try SeerrClient(server: server(.plex)).request(.status))
        XCTAssertThrowsError(try SeerrClient(server: server(.plex, token: "cloud-token"), companion: companion()).request(.status))
    }

    func testPlexSSOUsesCloudTokenOnlyOnEnabledUnauthenticatedStatus() throws {
        let client = SeerrClient(server: server(.plex), companion: try companion())
        let inactive = SeerrAccountStatus(enabled: false, authenticated: false, displayName: nil, seerrUserId: nil)
        let existing = SeerrAccountStatus(enabled: true, authenticated: true, displayName: "Viewer", seerrUserId: 31)
        let unsigned = SeerrAccountStatus(enabled: true, authenticated: false, displayName: nil, seerrUserId: nil)
        XCTAssertNil(try client.plexSignInRequest(ifNeeded: inactive))
        XCTAssertNil(try client.plexSignInRequest(ifNeeded: existing))
        XCTAssertNil(try SeerrClient(server: server(.jellyfin)).plexSignInRequest(ifNeeded: unsigned))

        let request = try XCTUnwrap(client.plexSignInRequest(ifNeeded: unsigned))
        XCTAssertEqual(request.url?.path, "/gateway/Moonfin/Seerr/Login")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "pms-token")
        let payload = try JSONDecoder().decode([String: String].self, from: XCTUnwrap(request.httpBody))
        XCTAssertEqual(payload, ["authType": "plex", "authToken": "cloud-token"])
    }

    // Flutter CalendarRepository sends an authenticated Ping and its source routes through the same companion.
    func testPlexCalendarIsIndependentlyProbedOnCompanionWithItsOwnWindowAndReminders() throws {
        let client = ReleaseCalendarClient(server: server(.plex), companion: try companion())
        let ping = try client.request(.availability)
        XCTAssertEqual(ping.url?.path, "/gateway/Moonfin/Ping")
        XCTAssertEqual(ping.value(forHTTPHeaderField: "X-Plex-Token"), "pms-token")
        let availability = try JSONDecoder().decode(ReleaseCalendarAvailability.self, from: Data(
            #"{"installed":true,"seerrEnabled":false,"calendarAvailable":true,"calendarDaysBack":7,"calendarDaysAhead":21,"calendarReminders":false}"#.utf8
        ))
        XCTAssertTrue(availability.isAvailable)
        XCTAssertFalse(availability.supportsReminders)
        XCTAssertEqual(availability.countdown.daysBack, 7)
        XCTAssertEqual(availability.countdown.daysAhead, 21)

        let window = ReleaseCalendarWindow(monthContaining: Date(timeIntervalSince1970: 1_800_000_000))
        let radarr = try client.request(.calendar(source: .radarr, window: window, includeUnmonitored: true))
        let sonarr = try client.request(.calendar(source: .sonarr, window: window, includeUnmonitored: false))
        XCTAssertEqual(radarr.url?.path, "/gateway/Moonfin/Seerr/Radarr/Calendar")
        XCTAssertEqual(sonarr.url?.path, "/gateway/Moonfin/Seerr/Sonarr/Calendar")
        XCTAssertEqual(radarr.value(forHTTPHeaderField: "X-Plex-Token"), "pms-token")
        XCTAssertTrue(radarr.url?.query?.contains("unmonitored=true") == true)
        XCTAssertEqual(try client.request(.reminders).url?.path, "/gateway/Moonfin/Calendar/Reminders")
        XCTAssertThrowsError(try ReleaseCalendarClient(server: server(.plex)).request(.availability))
    }

    func testConfiguredCompanionCannotRedirectJellyfinOrEmbyRequests() throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let native = server(kind)
            let seerr = try SeerrClient(server: native, companion: companion()).request(.status)
            let calendar = try ReleaseCalendarClient(server: native, companion: companion()).request(.availability)
            for request in [seerr, calendar] {
                XCTAssertEqual(request.url?.host, "media.example.test")
                XCTAssertNil(request.value(forHTTPHeaderField: "X-Plex-Token"))
                XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"pms-token\"") == true)
            }
        }
    }

    private func companion() throws -> PlexMoonbaseEndpoint {
        try PlexMoonbaseEndpoint("https://companion.example.test:32500/gateway")
    }

    private func server(_ kind: ServerKind, token: String = "pms-token") -> MediaServer {
        let cloud = kind == .plex ? PlexHomeCredential(cloudToken: "cloud-token", serverIdentifier: "Plex Home") : nil
        return MediaServer(session: ServerSession(
            baseURL: URL(string: "https://media.example.test/media")!, serverName: "Fixture", kind: kind,
            userID: "viewer", userName: "Fixture Viewer", token: token, deviceID: "phone", plexHome: cloud
        ))
    }
}
