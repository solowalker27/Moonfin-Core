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

    // Flutter forwards only MoonfinEvent frames to the companion dispatcher.
    func testEmbySessionFramesKeepTheirEnvelopeSeparateFromRemoteCommands() throws {
        let linked = Data(#"{"MessageType":"MoonfinEvent","Data":{"Type":"seerrNotification","Title":"Emby issue","Body":"A user reported Heat","Route":"/seerr/media/15?mediaType=movie"}}"#.utf8)
        guard case let .seerr(event) = MoonbaseMessageEvents.embyEvent(linked) else {
            XCTFail("Expected the Emby companion relay frame.")
            return
        }
        XCTAssertEqual(event.title, "Emby issue")
        XCTAssertEqual(event.route, .media(kind: .movie, id: 15))
        XCTAssertNil(MoonbaseMessageEvents.event(linked))
        XCTAssertNil(RemoteReceiverEvent.decode(linked))

        let summary = Data(#"{"MessageType":"MoonfinEvent","Data":{"type":"seerrNotification","body":"Several titles were added"}}"#.utf8)
        guard case let .seerr(summaryEvent) = MoonbaseMessageEvents.embyEvent(summary) else {
            XCTFail("Expected the route-less Emby summary.")
            return
        }
        XCTAssertNil(summaryEvent.route)
        XCTAssertEqual(summaryEvent.body, "Several titles were added")
        guard case .inboxChanged = MoonbaseMessageEvents.embyEvent(Data(#"{"MessageType":"MoonfinEvent","Data":{"type":"messagesChanged"}}"#.utf8)) else {
            XCTFail("Expected the Emby inbox refresh.")
            return
        }

        for frame in [
            #"{"type":"seerrNotification","title":"Missing envelope"}"#,
            #"{"MessageType":"GeneralCommand","Data":{"type":"seerrNotification","title":"Wrong envelope"}}"#,
            #"{"MessageType":"MoonfinEvent","Data":"seerrNotification"}"#,
            #"{"MessageType":"moonfinevent","Data":{"type":"seerrNotification","title":"Wrong message type casing"}}"#,
        ] {
            XCTAssertNil(MoonbaseMessageEvents.embyEvent(Data(frame.utf8)), frame)
        }
        XCTAssertNil(MoonbaseMessageEvents.embyEvent(Data(repeating: 65, count: 8_193)))
    }

    func testEmbyKeepAliveUsesHalfTheServerInterval() {
        func interval(_ frame: String) -> Duration? {
            RemoteReceiverClient.embyKeepAliveInterval(Data(frame.utf8))
        }
        XCTAssertEqual(interval(#"{"MessageType":"ForceKeepAlive","Data":2}"#), .seconds(1))
        XCTAssertEqual(interval(#"{"MessageType":"ForceKeepAlive","Data":60}"#), .seconds(30))
        XCTAssertEqual(interval(#"{"MessageType":"ForceKeepAlive"}"#), .seconds(30))
        XCTAssertNil(interval(#"{"MessageType":"MoonfinEvent","Data":2}"#))
    }

    func testOnlyKnownInternalRoutesCanOpenForTheSignedInProfile() {
        XCTAssertEqual(SeerrNotificationRoute("/seerr/requests"), .requests)
        XCTAssertEqual(SeerrNotificationRoute("/seerr/media/19?mediaType=tv"), .media(kind: .tv, id: 19))
        XCTAssertEqual(SeerrNotificationRoute("/seerr/media/19"), .media(kind: .movie, id: 19))
        for candidate in ["https://evil.example/seerr/requests", "//evil.example/seerr/requests",
                          "/seerr/requests/approve", "/seerr/media/0", "/seerr/media/19/extra",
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

        let emby = SeerrNotificationClient(server: server(.emby))
        XCTAssertThrowsError(try MoonbaseMessageEvents.request(for: emby.server))
        let embyRead = try emby.preferencesRequest()
        XCTAssertEqual(embyRead.httpMethod, "GET")
        XCTAssertEqual(embyRead.url?.path, "/proxy/Moonfin/Notifications/Prefs")
        XCTAssertTrue(embyRead.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Emby ") == true)
        let embyWrite = try emby.preferencesRequest(saving: preferences)
        XCTAssertEqual(embyWrite.httpMethod, "POST")
        XCTAssertEqual(try JSONDecoder().decode([String: Bool].self, from: XCTUnwrap(embyWrite.httpBody)), body)
        XCTAssertThrowsError(try SeerrNotificationClient(server: server(.plex)).preferencesRequest())
    }

    func testPlexNotificationRequestsForwardOnlyTheResourceTokenToTheCompanion() throws {
        let endpoint = try PlexMoonbaseEndpoint("https://moonbase.example.test/gateway")
        let account = ServerSession(baseURL: URL(string: "https://media.example.test")!, serverName: "Plex", kind: .plex,
                                    userID: "viewer", userName: "Viewer", token: "fixture-resource",
                                    deviceID: "fixture-phone",
                                    plexHome: PlexHomeCredential(cloudToken: "fixture-cloud",
                                                                 serverIdentifier: "fixture-server"))
        let server = MediaServer(session: account)
        let client = SeerrNotificationClient(server: server, companion: endpoint)
        let read = try client.preferencesRequest()
        let write = try client.preferencesRequest(saving: SeerrNotificationPreferences(notifyOnNewRequests: true,
                                                                                         notifyOnLibraryAdded: false,
                                                                                         notifyOnIssues: true,
                                                                                         notifyOnNewMedia: false))
        let stream = try MoonbaseMessageEvents.request(for: server, companion: endpoint)
        for request in [read, write, stream] {
            XCTAssertEqual(request.url?.host, "moonbase.example.test")
            XCTAssertNil(request.url?.query)
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Emby-Token"))
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "fixture-resource")
        }
        XCTAssertEqual(read.url?.path, "/gateway/Moonfin/Notifications/Prefs")
        XCTAssertEqual(write.url?.path, read.url?.path)
        XCTAssertEqual(write.httpMethod, "POST")
        XCTAssertEqual(stream.url?.path, "/gateway/Moonfin/Settings/Stream")
        XCTAssertEqual(stream.value(forHTTPHeaderField: "Accept"), "text/event-stream")
        XCTAssertThrowsError(try SeerrNotificationClient(server: server).preferencesRequest())
        XCTAssertThrowsError(try MoonbaseMessageEvents.request(for: server))
    }

    func testLibraryItemNotificationRoutesRequireSafeProviderIDsAndExactVisibleResponses() throws {
        let jellyfinID = "a19882409de0491d8ad7208314100001"
        let jellyfin = try XCTUnwrap(SeerrNotificationRoute("/item/\(jellyfinID)"))
        let emby = try XCTUnwrap(SeerrNotificationRoute("/item/82364"))
        let plex = try XCTUnwrap(SeerrNotificationRoute("/item/777"))
        XCTAssertEqual(jellyfin.itemID(for: .jellyfin), jellyfinID)
        XCTAssertEqual(emby.itemID(for: .emby), "82364")
        XCTAssertEqual(plex.itemID(for: .plex), "777")
        XCTAssertNil(jellyfin.itemID(for: .plex))
        XCTAssertNil(SeerrNotificationRoute("/item/0")?.itemID(for: .plex))
        XCTAssertEqual(SeerrNotificationRoute("/item/show-55_2")?.itemID(for: .emby), "show-55_2")

        for path in ["/item/", "/item/777/", "/item/../777", "/item/777/list",
                     "/item/%2F777", "/item/%2E%2E", "/item/%3777", "/item/\u{202e}777",
                     "/item/777#open", "/item/777?serverId=other", "/item/777?autoPlay=true",
                     "https://example.test/item/777", "//example.test/item/777",
                     "/item/\(String(repeating: "7", count: 129))"] {
            XCTAssertNil(SeerrNotificationRoute(path), path)
        }

        func item(_ id: String, _ type: String, missing: Bool = false) throws -> MediaItem {
            let json: [String: Any] = ["Id": id, "Name": "Fixture Title", "Type": type, "IsMissing": missing]
            return try JSONDecoder().decode(MediaItem.self, from: JSONSerialization.data(withJSONObject: json))
        }
        XCTAssertTrue(jellyfin.acceptsItem(try item(jellyfinID, "Movie"), for: .jellyfin))
        XCTAssertTrue(emby.acceptsItem(try item("82364", "Episode"), for: .emby))
        XCTAssertTrue(plex.acceptsItem(try item("777", "Series"), for: .plex))
        XCTAssertFalse(jellyfin.acceptsItem(try item("different", "Movie"), for: .jellyfin))
        XCTAssertFalse(emby.acceptsItem(try item("82364", "FutureType"), for: .emby))
        XCTAssertFalse(plex.acceptsItem(try item("777", "Episode", missing: true), for: .plex))
        XCTAssertFalse(SeerrNotificationRoute.requests.acceptsItem(try item(jellyfinID, "Movie"), for: .jellyfin))
    }

    func testLibraryLinkNeedsSeparateMetadataBeforeItCanBecomeARequestAction() throws {
        let summary = try XCTUnwrap(SeerrNotificationEvent(["kind": "request", "title": "Library request", "route": "/item/777"]))
        XCTAssertEqual(summary.route?.itemID(for: .plex), "777")
        XCTAssertNil(summary.requestID)
        let issue = try XCTUnwrap(SeerrNotificationEvent(["kind": "issue", "title": "Library issue",
                                                         "route": "/item/777", "requestId": "27"]))
        XCTAssertEqual(issue.route?.itemID(for: .plex), "777")
        XCTAssertNil(issue.requestID)
        let manager = try XCTUnwrap(SeerrNotificationEvent(["kind": "request", "title": "Library request",
                                                           "route": "/item/777", "requestId": "27"]))
        XCTAssertEqual(manager.requestID, 27)
    }

    func testLibraryItemLookupsUseTheActiveMediaProviderInsteadOfItsCompanion() throws {
        let jellyfin = server(.jellyfin)
        let emby = server(.emby)
        let plex = server(.plex)
        let movie = "a19882409de0491d8ad7208314100001"
        let jellyfinRequest = try jellyfin.request(for: .detail(movie))
        let embyRequest = try emby.request(for: .detail("82364"))
        let plexRequest = try plex.request(for: .detail("777"))
        XCTAssertEqual(jellyfinRequest.url?.path, "/proxy/Users/viewer/Items/" + movie)
        XCTAssertEqual(embyRequest.url?.path, "/proxy/Users/viewer/Items/82364")
        XCTAssertEqual(plexRequest.url?.path, "/proxy/library/metadata/777")
        XCTAssertTrue(jellyfinRequest.value(forHTTPHeaderField: "Authorization")?.hasPrefix("MediaBrowser ") == true)
        XCTAssertTrue(embyRequest.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Emby ") == true)
        XCTAssertEqual(plexRequest.value(forHTTPHeaderField: "X-Plex-Token"), "fixture-token")
        XCTAssertNil(plexRequest.value(forHTTPHeaderField: "Authorization"))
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

#if os(iOS)
import UserNotifications

final class SeerrSystemNotificationTests: XCTestCase {
    private let scope = SeerrSystemNotificationScope(accountID: "server/profile", seerrUserID: 17)

    // Moonbase delivers a scoped Issues list destination and uses the individual issue ID only for server dedupe.
    func testIssueNotificationKeepsTheExactTabAndCannotBecomeARequestAction() throws {
        let path = "/seerr/requests?tab=issues"
        let event = try XCTUnwrap(SeerrNotificationEvent(["title": "Issue comment", "route": path,
                                                          "kind": "request", "requestId": "27"]))
        XCTAssertEqual(event.route, .issues)
        XCTAssertNil(event.requestID)
        let notification = SeerrSystemNotificationPayload.request(for: event, scope: scope, allowRequestActions: true)
        XCTAssertEqual(notification.content.userInfo["route"] as? String, path)
        XCTAssertTrue(notification.content.categoryIdentifier.isEmpty)
        let decoded = try XCTUnwrap(SeerrSystemNotificationPayload(request: notification))
        XCTAssertEqual(decoded.route(authorizedFor: scope), .issues)
        XCTAssertNil(decoded.route(authorizedFor: .init(accountID: scope.accountID, seerrUserID: 23)))
        XCTAssertNil(decoded.route(authorizedFor: .init(accountID: "different/profile", seerrUserID: scope.seerrUserID)))
        XCTAssertNil(decoded.route(authorizedFor: .init(accountID: scope.accountID, seerrUserID: scope.seerrUserID,
                                                        authorizationID: UUID())))
        XCTAssertNil(decoded.decision("approve", authorizedFor: scope))
        for route in ["/seerr/requests?tab=issues&issueId=73", "/seerr/requests?tab=issues&tab=issues",
                      "/seerr/requests?tab=other", "/seerr/requests?tab=issues#redirect",
                      "/seerr/issue/73", "https://foreign.example/seerr/requests?tab=issues"] {
            XCTAssertNil(SeerrNotificationRoute(route), route)
        }
    }

    func testBuildsAnImmediateLocalNotificationWithAScopedTypedDefaultRoute() throws {
        let event = try XCTUnwrap(SeerrNotificationEvent(["title": "New issue", "body": "A user reported Heat",
                                                          "route": "/seerr/media/19?mediaType=movie"]))
        let request = SeerrSystemNotificationPayload.request(for: event, scope: scope)
        XCTAssertNil(request.trigger)
        XCTAssertTrue(request.identifier.hasPrefix(SeerrSystemNotificationPayload.identifierPrefix))
        XCTAssertEqual(request.content.title, event.title)
        XCTAssertEqual(request.content.body, event.body)
        XCTAssertNotNil(request.content.sound)
        let payload = try XCTUnwrap(SeerrSystemNotificationPayload(request: request))
        XCTAssertEqual(payload.route, .media(kind: .movie, id: 19))
        XCTAssertEqual(payload.route(authorizedFor: scope), .media(kind: .movie, id: 19))
        XCTAssertNil(payload.route(authorizedFor: .init(accountID: "server/another", seerrUserID: 17)))
        XCTAssertNil(payload.route(authorizedFor: .init(accountID: scope.accountID, seerrUserID: 23)))
    }

    func testRequestActionsRequireValidEventMetadataAndTheSameAuthorizedScope() throws {
        let event = try XCTUnwrap(SeerrNotificationEvent(["Title": "Request received", "Route": "/seerr/requests",
                                                          "Kind": "request", "RequestId": " 27 "]))
        XCTAssertEqual(event.requestID, 27)

        let request = SeerrSystemNotificationPayload.request(for: event, scope: scope, allowRequestActions: true)
        XCTAssertEqual(request.content.categoryIdentifier, "seerr_request")
        let payload = try XCTUnwrap(SeerrSystemNotificationPayload(request: request))
        XCTAssertEqual(payload.requestID, 27)
        XCTAssertEqual(payload.decision("approve", authorizedFor: scope), .approve)
        XCTAssertEqual(payload.decision("decline", authorizedFor: scope), .decline)
        XCTAssertNil(payload.decision("retry", authorizedFor: scope))
        XCTAssertNil(payload.decision("approve", authorizedFor: .init(accountID: scope.accountID, seerrUserID: 99)))
        XCTAssertNil(payload.decision("approve", authorizedFor: .init(accountID: "older/profile", seerrUserID: 17)))

        let unauthorized = SeerrSystemNotificationPayload.request(for: event, scope: scope)
        XCTAssertTrue(unauthorized.content.categoryIdentifier.isEmpty)
        XCTAssertNil(try XCTUnwrap(SeerrSystemNotificationPayload(request: unauthorized)).requestID)
    }

    func testIssueAndMalformedRequestIDsCannotAddActionButtons() throws {
        for fields in [
            ["kind": "issue", "requestId": "27", "route": "/seerr/requests"],
            ["kind": "request", "requestId": "-2", "route": "/seerr/requests"],
            ["kind": "request", "requestId": "0", "route": "/seerr/requests"],
            ["kind": "request", "requestId": "27/approve", "route": "/seerr/requests"],
            ["kind": "request", "requestId": "27", "route": "https://wrong.test/seerr/requests"],
        ] {
            let event = try XCTUnwrap(SeerrNotificationEvent(fields.merging(["title": "Request"]) { first, _ in first }))
            let request = SeerrSystemNotificationPayload.request(for: event, scope: scope, allowRequestActions: true)
            XCTAssertTrue(request.content.categoryIdentifier.isEmpty, String(describing: fields))
            XCTAssertNil(try XCTUnwrap(SeerrSystemNotificationPayload(request: request)).requestID)
        }
    }

    func testChangingCompanionsInvalidatesPlexRoutesAndActionsEvenWhenBothUserIDsMatch() throws {
        let original = try PlexMoonbaseEndpoint("https://primary.example.test/gateway")
        let replacement = try PlexMoonbaseEndpoint("https://replacement.example.test/gateway")
        let originalScope = SeerrSystemNotificationScope(accountID: "plex|server|viewer", seerrUserID: 83,
                                                        companionURL: original.baseURL)
        let replacementScope = SeerrSystemNotificationScope(accountID: originalScope.accountID, seerrUserID: 83,
                                                           companionURL: replacement.baseURL)
        let event = try XCTUnwrap(SeerrNotificationEvent(["kind": "request", "requestId": "77",
                                                         "route": "/seerr/requests", "title": "Fixture request"]))
        let request = SeerrSystemNotificationPayload.request(for: event, scope: originalScope, allowRequestActions: true)
        let payload = try XCTUnwrap(SeerrSystemNotificationPayload(request: request))
        XCTAssertEqual(payload.route(authorizedFor: originalScope), .requests)
        XCTAssertEqual(payload.decision("approve", authorizedFor: originalScope), .approve)
        XCTAssertNil(payload.route(authorizedFor: replacementScope))
        XCTAssertNil(payload.decision("approve", authorizedFor: replacementScope))
    }

    func testLibraryItemNotificationDefaultRouteSurvivesOnlyWithinItsCurrentProfileAndCompanion() throws {
        let endpoint = try PlexMoonbaseEndpoint("https://companion.example.test/gateway")
        let source = SeerrSystemNotificationScope(accountID: "plex|pms|viewer", seerrUserID: 83,
                                                  companionURL: endpoint.baseURL)
        let replacement = SeerrSystemNotificationScope(accountID: source.accountID, seerrUserID: 83,
                                                       companionURL: URL(string: "https://replacement.example.test"))
        let otherProfile = SeerrSystemNotificationScope(accountID: "plex|pms|other-viewer", seerrUserID: 83,
                                                        companionURL: endpoint.baseURL)
        let event = try XCTUnwrap(SeerrNotificationEvent(["kind": "request", "title": "Library request",
                                                         "route": "/item/777"]))
        let request = SeerrSystemNotificationPayload.request(for: event, scope: source, allowRequestActions: true)
        let payload = try XCTUnwrap(SeerrSystemNotificationPayload(request: request))
        XCTAssertEqual(payload.route(authorizedFor: source)?.itemID(for: .plex), "777")
        XCTAssertNil(payload.decision("approve", authorizedFor: source))
        XCTAssertNil(payload.route(authorizedFor: otherProfile))
        XCTAssertNil(payload.route(authorizedFor: replacement))
    }

    func testExplicitSignOutGenerationPreventsOldSystemActionsAfterSigningBackIn() throws {
        let prior = SeerrSystemNotificationScope(accountID: "jellyfin|fixture|manager", seerrUserID: 31)
        let current = SeerrSystemNotificationScope(accountID: prior.accountID, seerrUserID: prior.seerrUserID,
                                                   authorizationID: UUID())
        let event = try XCTUnwrap(SeerrNotificationEvent(["kind": "request", "requestId": "27",
                                                         "title": "Previous request", "route": "/seerr/requests"]))
        let oldRequest = SeerrSystemNotificationPayload.request(for: event, scope: prior, allowRequestActions: true)
        let newRequest = SeerrSystemNotificationPayload.request(for: event, scope: current, allowRequestActions: true)
        let oldPayload = try XCTUnwrap(SeerrSystemNotificationPayload(request: oldRequest))
        let newPayload = try XCTUnwrap(SeerrSystemNotificationPayload(request: newRequest))
        XCTAssertNil(oldPayload.route(authorizedFor: current))
        XCTAssertNil(oldPayload.decision("approve", authorizedFor: current))
        XCTAssertEqual(newPayload.decision("approve", authorizedFor: current), .approve)
    }

    func testRouteLessSummaryStillDeliversAndExternalPayloadCannotOpen() throws {
        let event = try XCTUnwrap(SeerrNotificationEvent(["title": "Library update", "body": "Several titles were added"]))
        let request = SeerrSystemNotificationPayload.request(for: event, scope: scope)
        XCTAssertEqual(request.content.title, event.title)
        XCTAssertNil(try XCTUnwrap(SeerrSystemNotificationPayload(request: request)).route(authorizedFor: scope))

        let content = UNMutableNotificationContent()
        content.userInfo = ["accountID": scope.accountID, "seerrUserID": scope.seerrUserID,
                            "route": "https://example.test/seerr/requests"]
        let invalid = UNNotificationRequest(identifier: request.identifier, content: content, trigger: nil)
        XCTAssertNil(SeerrSystemNotificationPayload(request: invalid))
        content.userInfo["route"] = "/seerr/requests"
        let unrelated = UNNotificationRequest(identifier: "some.other.notification", content: content, trigger: nil)
        XCTAssertNil(SeerrSystemNotificationPayload(request: unrelated))
    }
}
#endif
