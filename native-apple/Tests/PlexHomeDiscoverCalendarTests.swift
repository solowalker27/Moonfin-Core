import Foundation
import XCTest
@testable import MoonfinNative

final class PlexHomeDiscoverCalendarTests: XCTestCase {
    // Flutter CalendarRepository uses the active library's series favorite and playback state.
    func testPlexSeriesProgressUsesViewedAndTotalEpisodeCounts() throws {
        let data = Data("""
            {"MediaContainer":{"Metadata":[
             {"ratingKey":"501","title":"In Progress","type":"show","leafCount":12,"viewedLeafCount":3,"userRating":10},
             {"ratingKey":"502","title":"New Series","type":"show","leafCount":4,"viewedLeafCount":0},
             {"ratingKey":"503","title":"Finished","type":"show","leafCount":4,"viewedLeafCount":4},
             {"ratingKey":"504","title":"Previously Started","type":"show","leafCount":2,"lastViewedAt":1700000000},
             {"ratingKey":"505","title":"Film","type":"movie","leafCount":1,"viewedLeafCount":1},
             {"ratingKey":"invalid","title":"Invalid","type":"show","leafCount":5,"viewedLeafCount":2}
            ]}}
            """.utf8)
        let progress = try PlexCatalog.decodeCalendarSeriesProgress(data)
        XCTAssertEqual(Set(progress.keys), ["501", "502", "503", "504"])
        XCTAssertTrue(progress["501"]?.favorite == true)
        XCTAssertTrue(progress["501"]?.behind == true)
        XCTAssertEqual(progress["501"]?.unplayed, 9)
        XCTAssertEqual(progress["502"]?.started, false)
        XCTAssertEqual(progress["503"]?.behind, false)
        XCTAssertTrue(progress["504"]?.started == true)
    }

    @MainActor
    func testPlexHomeUsesCompanionShelvesAndPMSProgressThenClearsRestrictedDiscover() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let pms = environment["MOONFIN_PLEX_DISCOVER_PMS"], let pmsURL = URL(string: pms),
              let moonbase = environment["MOONFIN_PLEX_DISCOVER_COMPANION"],
              pmsURL.host == "127.0.0.1", URL(string: moonbase)?.host == "127.0.0.1" else {
            throw XCTSkip("Run with the two loopback endpoints of the Plex Discover fixture.")
        }
        let endpoint = try PlexMoonbaseEndpoint(moonbase)
        let session = ServerSession(baseURL: pmsURL, serverName: "Fixture Plex", kind: .plex,
                                    userID: "viewer", userName: "Fixture Viewer", token: "fixture-home-pms",
                                    deviceID: "phone", plexHome: PlexHomeCredential(cloudToken: "fixture-home-cloud",
                                                                                     serverIdentifier: "fixture"))
        let mediaServer = MediaServer(session: session)
        let home = SeerrManagedHome()
        let discover = SeerrClient(server: mediaServer, companion: endpoint)
        async let libraryStatus = discover.establishAccount()
        await home.load(server: mediaServer, companion: endpoint, allowed: true)
        let status = try await libraryStatus
        XCTAssertTrue(status.authenticated == true)
        XCTAssertEqual(home.shelves.map(\.title), ["Companion Picks"])
        XCTAssertEqual(home.navigation?.client.companion, endpoint)
        await home.load(server: mediaServer, companion: endpoint, allowed: false)
        XCTAssertTrue(home.shelves.isEmpty)
        XCTAssertNil(home.navigation)

        let calendar = ReleaseCalendarClient(server: mediaServer, companion: endpoint)
        let entry = ReleaseCalendarEntry(id: "fixture", title: "In Progress", date: .now, hasTime: true,
                                        release: .airing, season: 2, episode: 2, itemID: "501")
        let progress = await calendar.seriesProgress(for: [entry])
        XCTAssertTrue(progress["501"]?.behind == true)
        XCTAssertEqual(progress["501"]?.unplayed, 9)
    }
}

#if targetEnvironment(simulator)
final class PlexCompanionNotificationIntegrationTests: XCTestCase {
    func testStreamAndPreferenceAuthorityStayWithTheExactPlexCompanion() async throws {
        let environment = ProcessInfo.processInfo.environment
        func address(_ key: String) throws -> URL {
            guard let raw = environment[key], let url = URL(string: raw), url.host == "127.0.0.1" else {
                throw XCTSkip("Run with the three Plex notification loopback origins.")
            }
            return url
        }
        let media = try address("MOONFIN_PLEX_SEERR_PMS")
        let primary = try address("MOONFIN_PLEX_SEERR_COMPANION")
        let replacement = try address("MOONFIN_PLEX_SEERR_REPLACEMENT")
        let primaryEndpoint = try PlexMoonbaseEndpoint(primary.absoluteString)
        let replacementEndpoint = try PlexMoonbaseEndpoint(replacement.absoluteString)
        let account = plexNotificationProfile(at: media)
        let server = MediaServer(session: account)
        let firstClient = SeerrNotificationClient(server: server, companion: primaryEndpoint)
        let nextClient = SeerrNotificationClient(server: server, companion: replacementEndpoint)
        let firstAccess = await firstClient.access()
        let nextAccess = await nextClient.access()
        let original = try XCTUnwrap(firstAccess)
        let next = try XCTUnwrap(nextAccess)
        XCTAssertEqual(original.user.id, next.user.id)
        XCTAssertEqual(original.client.server.session.accountID, next.client.server.session.accountID)
        XCTAssertNotEqual(original.preferenceStorageScope, next.preferenceStorageScope)
        XCTAssertEqual(original.seerr.companion, primaryEndpoint)
        XCTAssertEqual(next.seerr.companion, replacementEndpoint)

        let arrived = expectation(description: "Authenticated companion SSE event")
        let listening = Task {
            await MoonbaseMessageEvents.listen(server: server, companion: primaryEndpoint) { event in
                guard case let .seerr(notification) = event else { return }
                XCTAssertEqual(notification.title, "Primary fixture request")
                XCTAssertEqual(notification.route, .media(kind: .movie, id: 101))
                arrived.fulfill()
            }
        }
        defer { listening.cancel() }
        for _ in 0..<30 {
            let status = try await receipt(at: primary)
            if status.openStreams == 1 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        try await post(["type": "seerrNotification", "kind": "request", "requestId": "77",
                        "title": "Primary fixture request", "route": "/seerr/media/101?mediaType=movie"],
                       to: primary, path: "/fixture/event")
        await fulfillment(of: [arrived], timeout: 8)

        let oldPreferences = try await firstClient.preferences()
        var changedPreferences = oldPreferences
        changedPreferences.notifyOnIssues = true
        try await firstClient.save(changedPreferences)
        let nextPreferences = try await nextClient.preferences()
        let restoredPreferences = try await firstClient.preferences()
        XCTAssertEqual(nextPreferences, oldPreferences)
        XCTAssertEqual(restoredPreferences, changedPreferences)
        let title = try await original.seerr.send(.detail(kind: .movie, id: 101), as: SeerrTitle.self)
        XCTAssertEqual(title.overview, "Typed route opened on primary companion.")

        let libraryRoute = try XCTUnwrap(SeerrNotificationRoute("/item/777"))
        let libraryTitle = try await original.libraryItem(for: libraryRoute)
        XCTAssertEqual(libraryTitle.id, "777")
        XCTAssertEqual(libraryTitle.name, "Provider Plex Notification Film")

        let event = try XCTUnwrap(SeerrNotificationEvent(["kind": "request", "requestId": "77",
                                                         "route": "/seerr/requests", "title": "Primary fixture request"]))
        let delivered = SeerrSystemNotificationPayload.request(for: event, scope: original.systemNotificationScope,
                                                               allowRequestActions: true)
        let callback = try XCTUnwrap(SeerrSystemNotificationPayload(request: delivered))
        XCTAssertNil(callback.route(authorizedFor: next.systemNotificationScope))
        XCTAssertNil(callback.decision("approve", authorizedFor: next.systemNotificationScope))
        XCTAssertEqual(callback.decision("approve", authorizedFor: original.systemNotificationScope), .approve)

        try await post(["enabled": false], to: replacement, path: "/fixture/entitlement")
        let disabled = await nextClient.access()
        XCTAssertNil(disabled)
        let primaryTraffic = try await receipt(at: primary)
        let replacementTraffic = try await receipt(at: replacement)
        XCTAssertEqual(primaryTraffic.invalidAuth, [])
        XCTAssertEqual(replacementTraffic.invalidAuth, [])
        XCTAssertEqual(primaryTraffic.writes.count, 1)
        XCTAssertEqual(replacementTraffic.writes.count, 0)
        XCTAssertEqual(replacementTraffic.openStreams, 0)
        let (mediaTraffic, _) = try await URLSession.shared.data(from: controlURL(media, path: "/fixture/receipt"))
        let mediaReceipt = try JSONDecoder().decode(MediaReceipt.self, from: mediaTraffic)
        XCTAssertEqual(mediaReceipt.moonbaseRequests, [])
        XCTAssertEqual(mediaReceipt.itemReads, ["/library/metadata/777"])
    }

    func testExplicitPlexSignOutPreventsAutomaticRelinkAndKeepsOtherCompanionSignedIn() async throws {
        let environment = ProcessInfo.processInfo.environment
        func fixtureAddress(_ key: String) throws -> URL {
            guard let raw = environment[key], let url = URL(string: raw), url.host == "127.0.0.1" else {
                throw XCTSkip("Run with three signed synthetic Plex fixture origins.")
            }
            return url
        }
        let media = try fixtureAddress("MOONFIN_PLEX_SEERR_PMS")
        let first = try fixtureAddress("MOONFIN_PLEX_SEERR_COMPANION")
        let other = try fixtureAddress("MOONFIN_PLEX_SEERR_REPLACEMENT")
        let server = MediaServer(session: plexNotificationProfile(at: media))
        let primary = SeerrClient(server: server, companion: try PlexMoonbaseEndpoint(first.absoluteString))
        let replacement = SeerrClient(server: server, companion: try PlexMoonbaseEndpoint(other.absoluteString))
        let primaryBefore = try await primary.establishAccount()
        let replacementBefore = try await replacement.establishAccount()
        XCTAssertTrue(primaryBefore.authenticated == true)
        XCTAssertTrue(replacementBefore.authenticated == true)
        XCTAssertEqual(primaryBefore.seerrUserId, replacementBefore.seerrUserId)

        try await primary.signOut(authorized: { true })
        for _ in 0..<3 {
            let status = try await primary.establishAccount()
            XCTAssertTrue(status.enabled == true)
            XCTAssertTrue(status.authenticated == false)
        }
        let replacementAfter = try await replacement.establishAccount()
        XCTAssertTrue(replacementAfter.authenticated == true)
        let signedOut = try await receipt(at: first)
        XCTAssertEqual(signedOut.loginCount, 1)
        XCTAssertEqual(signedOut.logoutCount, 1)

        let explicit = try await primary.signInWithPlex()
        XCTAssertTrue(explicit.authenticated == true)
        let primaryAfter = try await receipt(at: first)
        let otherAfter = try await receipt(at: other)
        XCTAssertEqual(primaryAfter.loginCount, 2)
        XCTAssertEqual(primaryAfter.logoutCount, 1)
        XCTAssertEqual(otherAfter.loginCount, 1)
        XCTAssertEqual(otherAfter.logoutCount, 0)
        XCTAssertEqual(primaryAfter.invalidAuth, [])
        XCTAssertEqual(otherAfter.invalidAuth, [])
    }

    private struct Receipt: Decodable {
        let openStreams: Int
        let loginCount: Int
        let logoutCount: Int
        let invalidAuth: [[String]]
        let writes: [[String: Bool]]
    }

    private struct MediaReceipt: Decodable {
        let moonbaseRequests: [String]
        let itemReads: [String]
    }

    private func controlURL(_ address: URL, path: String) throws -> URL {
        var components = try XCTUnwrap(URLComponents(url: address, resolvingAgainstBaseURL: false))
        components.path = path
        return try XCTUnwrap(components.url)
    }

    private func receipt(at address: URL) async throws -> Receipt {
        let (data, _) = try await URLSession.shared.data(from: controlURL(address, path: "/fixture/receipt"))
        return try JSONDecoder().decode(Receipt.self, from: data)
    }

    private func post<T: Encodable>(_ fields: T, to address: URL, path: String) async throws {
        var request = URLRequest(url: try controlURL(address, path: path))
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(fields)
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    }
}

private func plexNotificationProfile(at media: URL) -> ServerSession {
    ServerSession(baseURL: media, serverName: "Plex Notification Fixture", kind: .plex,
                  userID: "plex-notification-viewer", userName: "Plex Notification Viewer",
                  token: "fixture-plex-notification-resource", deviceID: "plex-notification-phone",
                  plexHome: PlexHomeCredential(cloudToken: "fixture-plex-notification-cloud",
                                               serverIdentifier: "plex-notification-server"))
}
#endif
