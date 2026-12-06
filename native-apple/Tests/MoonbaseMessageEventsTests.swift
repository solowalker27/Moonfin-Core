import Foundation
import XCTest
@testable import MoonfinNative

final class MoonbaseMessageEventsTests: XCTestCase {
    // Mirrors Moonbase plugin sync's settings-stream dispatch for the server inbox.
    func testOnlyMessageEventsTriggerARefresh() {
        XCTAssertTrue(MoonbaseMessageEvents.refreshesInbox(Data(#"data: {"type":"messagesChanged"}"#.utf8)))
        XCTAssertTrue(MoonbaseMessageEvents.refreshesInbox(Data(#"data: {"Type":"adminMessage"}"#.utf8)))
        XCTAssertFalse(MoonbaseMessageEvents.refreshesInbox(Data(#"data: {"type":"seerrNotification"}"#.utf8)))
        XCTAssertFalse(MoonbaseMessageEvents.refreshesInbox(Data(#": heartbeat"#.utf8)))
        XCTAssertFalse(MoonbaseMessageEvents.refreshesInbox(Data(#"data: incomplete"#.utf8)))
        XCTAssertFalse(MoonbaseMessageEvents.refreshesInbox(Data(repeating: 123, count: 8193)))
    }

    func testJellyfinStreamUsesTheProxyPrefixAndAuthenticatesThroughHeaders() throws {
        let session = ServerSession(baseURL: URL(string: "https://server.example/jellyfin")!, serverName: "Fixture",
                                    kind: .jellyfin, userID: "viewer", userName: "Viewer", token: "secret", deviceID: "phone")
        let request = try MoonbaseMessageEvents.request(for: MediaServer(session: session))
        XCTAssertEqual(request.url?.path, "/jellyfin/Moonfin/Settings/Stream")
        XCTAssertNil(request.url?.query)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/event-stream")
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("secret") == true)
    }
}

final class SeerrNotificationTests: XCTestCase {
    // plugin_settings_stream_test.dart delivers both normal links and route-less summaries.
    func testDispatchesNotificationEventsWithoutRefreshingTheServerInbox() throws {
        let linked = Data(#"data: {"type":"seerrNotification","title":"New request","body":"Ada requested Heat","route":"/seerr/media/15?mediaType=movie"}"#.utf8)
        guard case let .seerr(event) = MoonbaseMessageEvents.event(linked) else {
            XCTFail("Expected a Seerr notification.")
            return
        }
        XCTAssertEqual(event.title, "New request")
        XCTAssertEqual(event.body, "Ada requested Heat")
        XCTAssertEqual(event.route, .media(kind: .movie, id: 15))
        XCTAssertFalse(MoonbaseMessageEvents.refreshesInbox(linked))

        let summary = Data(#"data: {"Type":"seerrNotification","Title":"Library update","Body":"Several titles were added","Route":""}"#.utf8)
        guard case let .seerr(summaryEvent) = MoonbaseMessageEvents.event(summary) else {
            XCTFail("Expected the route-less summary to arrive.")
            return
        }
        XCTAssertEqual(summaryEvent.title, "Library update")
        XCTAssertNil(summaryEvent.route)
        XCTAssertNil(MoonbaseMessageEvents.event(Data(#"data: {"type":"seerrNotification"}"#.utf8)))
        XCTAssertNil(MoonbaseMessageEvents.event(Data(repeating: 65, count: 8_193)))
    }

    func testOnlyKnownInternalRoutesCanOpenForTheSignedInProfile() {
        XCTAssertEqual(SeerrNotificationRoute("/seerr/requests"), .requests)
        XCTAssertEqual(SeerrNotificationRoute("/seerr/media/19?mediaType=tv"), .media(kind: .tv, id: 19))
        XCTAssertEqual(SeerrNotificationRoute("/seerr/media/19"), .media(kind: .movie, id: 19))
        for candidate in ["https://evil.example/seerr/requests", "//evil.example/seerr/requests",
                          "/item/19", "/seerr/requests/approve", "/seerr/media/0", "/seerr/media/19/extra",
                          "/seerr/media/19?mediaType=malformed", "/seerr/media/19?mediaType=movie&mediaType=tv"] {
            XCTAssertNil(SeerrNotificationRoute(candidate), candidate)
        }
    }

    // plugin_sync_service.dart fetches first and explicitly POSTs all four current fields.
    func testPreferenceRequestsKeepTheirProxyPathAndRejectOtherProviders() throws {
        let jellyfin = SeerrNotificationClient(server: server(.jellyfin))
        let read = try jellyfin.preferencesRequest()
        XCTAssertEqual(read.httpMethod, "GET")
        XCTAssertEqual(read.url?.path, "/proxy/Moonfin/Notifications/Prefs")
        XCTAssertTrue(read.value(forHTTPHeaderField: "Authorization")?.contains(#"Token="fixture-token""#) == true)
        let preferences = SeerrNotificationPreferences(notifyOnNewRequests: false, notifyOnLibraryAdded: true,
                                                         notifyOnIssues: true, notifyOnNewMedia: false)
        let save = try jellyfin.preferencesRequest(saving: preferences)
        XCTAssertEqual(save.httpMethod, "POST")
        XCTAssertEqual(save.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let body = try JSONDecoder().decode([String: Bool].self, from: XCTUnwrap(save.httpBody))
        XCTAssertEqual(body, ["notifyOnNewRequests": false, "notifyOnLibraryAdded": true,
                              "notifyOnIssues": true, "notifyOnNewMedia": false])

        for kind in [ServerKind.emby, .plex] {
            XCTAssertThrowsError(try SeerrNotificationClient(server: server(kind)).preferencesRequest())
        }
    }

    func testCapabilityRequiresAnEnabledPluginAndSeerr() throws {
        func supports(_ text: String) throws -> Bool {
            try JSONDecoder().decode(SeerrNotificationCapability.self, from: Data(text.utf8)).isAvailable
        }
        XCTAssertTrue(try supports(#"{"installed":true,"settingsSyncEnabled":true,"seerrEnabled":true}"#))
        XCTAssertTrue(try supports(#"{"Installed":true,"SettingsSyncEnabled":true,"SeerrEnabled":true}"#))
        XCTAssertFalse(try supports(#"{"installed":true,"settingsSyncEnabled":false,"seerrEnabled":true}"#))
        XCTAssertFalse(try supports(#"{"installed":false,"settingsSyncEnabled":true,"seerrEnabled":true}"#))
        XCTAssertFalse(try supports(#"{"installed":true,"settingsSyncEnabled":true,"seerrEnabled":false}"#))
    }

    private func server(_ kind: ServerKind) -> MediaServer {
        MediaServer(session: ServerSession(baseURL: URL(string: "https://media.example/proxy")!, serverName: "Fixture",
                                           kind: kind, userID: "viewer", userName: "Viewer", token: "fixture-token", deviceID: "phone"))
    }
}
