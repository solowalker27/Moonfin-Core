import XCTest

#if os(iOS)
final class SeerrDiscoveryPreferencesUITests: XCTestCase {
    @MainActor
    func testAdultVisibilityDefaultsOnAndOptOutIsConfinedToTheSignedInProfile() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_SEERR_DISCOVERY_PREFERENCES_URL"],
              URL(string: address)?.host == "127.0.0.1" else {
            throw XCTSkip("Run with the loopback Seerr Discover preferences fixture.")
        }
        continueAfterFailure = false
        let first = openDiscover(address: address, username: "alpha")
        assertHidden(on: first)

        let shelves = first.buttons["seerr.shelves"]
        XCTAssertTrue(shelves.waitForExistence(timeout: 8), first.debugDescription)
        shelves.tap()
        let picks = first.buttons["seerr.shelf.8"]
        XCTAssertTrue(picks.waitForExistence(timeout: 8), first.debugDescription)
        picks.tap()
        XCTAssertTrue(first.buttons["seerr.related.item.movie:41"].waitForExistence(timeout: 8), first.debugDescription)
        XCTAssertFalse(first.buttons["seerr.related.item.movie:42"].exists)
        XCTAssertFalse(first.buttons["seerr.related.item.movie:43"].exists)
        first.navigationBars["Fixture Picks"].buttons.firstMatch.tap()
        first.navigationBars["Server Shelves"].buttons.firstMatch.tap()

        let filter = preferenceToggle(in: first)
        XCTAssertEqual(filter.value as? String, "1")
        filter.tap()
        XCTAssertEqual(filter.value as? String, "0")
        first.navigationBars["Discover Settings"].buttons.firstMatch.tap()
        XCTAssertTrue(first.buttons["seerr.discovery.item.movie:42"].waitForExistence(timeout: 8), first.debugDescription)
        XCTAssertTrue(first.buttons["seerr.discovery.item.movie:43"].exists)
        XCTAssertFalse(first.buttons["seerr.discovery.item.movie:44"].exists)
        first.terminate()

        let second = openDiscover(address: address, username: "beta")
        assertHidden(on: second)
        XCTAssertEqual(preferenceToggle(in: second).value as? String, "1")
    }

    @MainActor
    private func assertHidden(on app: XCUIApplication) {
        XCTAssertTrue(app.buttons["seerr.discovery.item.movie:41"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["seerr.discovery.item.movie:42"].exists)
        XCTAssertFalse(app.buttons["seerr.discovery.item.movie:43"].exists)
        XCTAssertFalse(app.buttons["seerr.discovery.item.movie:44"].exists)
    }

    @MainActor
    private func preferenceToggle(in app: XCUIApplication) -> XCUIElement {
        let settings = app.buttons["seerr.discovery.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8), app.debugDescription)
        settings.tap()
        let toggle = app.switches["seerr.discovery.hideAdult"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 8), app.debugDescription)
        return toggle.switches.firstMatch.exists ? toggle.switches.firstMatch : toggle
    }

    @MainActor
    private func openDiscover(address: String, username: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()

        func tap(_ element: XCUIElement) {
            for _ in 0..<8 where !element.isHittable { app.swipeUp() }
            XCTAssertTrue(element.isHittable, app.debugDescription)
            element.tap()
        }

        for (field, value) in [(app.textFields["login.address"], address),
                               (app.textFields["login.username"], username)] {
            tap(field)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"])
        let libraries = app.tabBars.buttons["Libraries"]
        XCTAssertTrue(libraries.waitForExistence(timeout: 12), app.debugDescription)
        libraries.tap()
        let discover = app.buttons["catalog.seerr"]
        XCTAssertTrue(discover.waitForExistence(timeout: 12), app.debugDescription)
        discover.tap()
        return app
    }
}

final class SeerrNotificationsUITests: XCTestCase {
    // Flutter asks on an enabled notification switch, and a default system tap opens the same typed route as the banner.
    @MainActor
    func testFirstEnabledSeerrPreferenceDeliversAndOpensASystemNotification() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SEERR_NOTIFICATIONS_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated loopback fixture and a fresh notification permission state.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.alerts.buttons["Allow"].firstMatch
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        XCTAssertFalse(allow.exists, "Launch should leave notification permission unchanged.")
        connect(.manager, address: input, in: app)
        openDiscoverSettings(in: app)
        tap(app.buttons["seerr.notifications.settings"], in: app)
        let issues = toggle("issues", in: app)
        XCTAssertEqual(issues.value as? String, "0")
        XCTAssertFalse(allow.exists, "Reading the profile's preferences should leave permission unchanged.")
        let beforePermission = try await receiveReceipt(from: address) { $0.openStreams == 1 }
        issues.tap()

        XCTAssertTrue(allow.waitForExistence(timeout: 8), springboard.debugDescription)
        allow.tap()
        // Reenter the foreground so the fixture publishes to the stream that will receive the event.
        XCUIDevice.shared.press(.home)
        _ = try await receiveReceipt(from: address) { $0.openStreams == 0 }
        app.activate()
        let streamCall = "manager GET /Moonfin/Settings/Stream"
        let previousStreamCount = beforePermission.calls.filter { $0 == streamCall }.count
        let saved = try await receiveReceipt(from: address) {
            $0.posts.last?["notifyOnIssues"] == true && $0.openStreams == 1
                && $0.calls.filter { $0 == streamCall }.count > previousStreamCount
        }
        XCTAssertEqual(saved.posts.last?["notifyOnIssues"], true)

        let title = "System issue for Fixture Signal"
        try await publish(["title": title, "body": "Open the reported title from Notification Center.",
                           "route": "/seerr/media/101?mediaType=movie", "kind": "issue"], at: address)
        XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 8))
        let fromTop = app.coordinate(withNormalizedOffset: CGVector(dx: 0.22, dy: 0.002))
        let halfwayDown = app.coordinate(withNormalizedOffset: CGVector(dx: 0.22, dy: 0.68))
        fromTop.press(forDuration: 0.1, thenDragTo: halfwayDown)
        let delivered = springboard.staticTexts[title].firstMatch
        XCTAssertTrue(delivered.waitForExistence(timeout: 10), springboard.debugDescription)
        delivered.tap()
        if delivered.exists {
            // Cover Sheet can reveal the default Open action on an already foreground app.
            let y = delivered.frame.midY / springboard.frame.height
            let leading = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: y))
            let trailing = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: y))
            leading.press(forDuration: 0.1, thenDragTo: trailing)
            let open = springboard.buttons["Open"].firstMatch
            if open.waitForExistence(timeout: 2) { open.tap() }
        }

        XCTAssertTrue(app.staticTexts["Exactly the title identified by the notification route."].waitForExistence(timeout: 12),
                      app.debugDescription)
        tap(app.buttons["seerr.notification.route.close"], in: app)
    }

    @MainActor
    func testIssueNotificationOpensOnlyTheCurrentReportersAuthorizedIssues() async throws {
        guard UIDevice.current.userInterfaceIdiom == .phone,
              let address = ProcessInfo.processInfo.environment["MOONFIN_SEERR_ISSUE_NOTIFICATION_URL"],
              let origin = URL(string: address), origin.host == "127.0.0.1" else {
            throw XCTSkip("Run the signed iPhone Jellyfin Seerr issue notification fixture.")
        }
        struct IssueReceipt: Decodable {
            struct Identity: Decodable, Equatable { let phase: String; let userID: Int; let permitted: Bool }
            struct Read: Decodable, Equatable { let account: String; let userID: Int; let path: String }
            let openStreams: Int
            let identities: [Identity]
            let issueReads: [Read]
            let unexpectedReads: [String]
            let mutations: Int
            let playback: Int
        }
        func receipt(_ phase: String? = nil) async throws -> IssueReceipt {
            let suffix = phase ?? "state"
            var request = URLRequest(url: origin.appending(path: "fixture/issue-notification/" + suffix))
            request.setValue("seerr-issues-activity-contract", forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            if phase != nil { request.httpMethod = "POST" }
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(IssueReceipt.self, from: data)
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        defer { app.terminate() }
        connect(.manager, address: address, in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)
        _ = try await receiveReceipt(from: origin) { $0.openStreams == 1 }

        let open = app.buttons["seerr.notification.open"].firstMatch
        let dismiss = app.buttons["seerr.notification.dismiss"].firstMatch
        let close = app.buttons["seerr.notification.route.close"].firstMatch
        let issues = app.navigationBars["Issues"].firstMatch
        let owned = app.buttons["seerr.issue.73"].firstMatch
        let foreign = app.buttons["seerr.issue.88"].firstMatch
        let unavailable = app.staticTexts["Issues Unavailable"].firstMatch
        let body = "A comment arrived on the reporter's issue."
        let exactPath = "/seerr/requests?tab=issues"

        try await publish(["title": "Malformed issue destination", "body": body,
                           "route": exactPath + "&issueId=88"], at: origin)
        XCTAssertTrue(app.staticTexts["Malformed issue destination"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(open.exists)
        tap(dismiss, in: app)
        let beforeOpen = try await receipt()
        XCTAssertTrue(beforeOpen.issueReads.isEmpty)

        try await publish(["title": "Reply to an owned issue", "body": body, "route": exactPath], at: origin)
        XCTAssertTrue(app.staticTexts["Reply to an owned issue"].waitForExistence(timeout: 10), app.debugDescription)
        tap(open, in: app)
        XCTAssertTrue(issues.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(owned.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(foreign.exists)
        XCTAssertFalse(app.navigationBars["Requests"].exists)
        let current = try await receipt()
        XCTAssertEqual(current.identities.last, .init(phase: "viewer", userID: 31, permitted: true))
        XCTAssertGreaterThan(current.identities.count, beforeOpen.identities.count)
        XCTAssertEqual(current.issueReads, [.init(account: "manager", userID: 31, path: "/issue")])

        tap(owned, in: app)
        let thread = app.navigationBars["Issue"].firstMatch
        XCTAssertTrue(thread.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Exact owned issue conversation."].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Foreign issue conversation."].exists)
        tap(thread.buttons["Done"], in: app)
        tap(close, in: app)
        let accepted = try await receipt()
        XCTAssertEqual(accepted.issueReads, [
            .init(account: "manager", userID: 31, path: "/issue"),
            .init(account: "manager", userID: 31, path: "/issue/73"),
        ])

        for state in [
            IssueReceipt.Identity(phase: "foreign", userID: 88, permitted: true),
            IssueReceipt.Identity(phase: "revoked", userID: 31, permitted: false),
        ] {
            let title = "Changed issue authorization " + state.phase
            try await publish(["title": title, "body": body, "route": exactPath], at: origin)
            XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 10), app.debugDescription)
            _ = try await receipt(state.phase)
            tap(open, in: app)
            XCTAssertTrue(unavailable.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(owned.exists || foreign.exists)
            let refused = try await receipt()
            XCTAssertEqual(refused.identities.last, state)
            XCTAssertEqual(refused.issueReads, accepted.issueReads)
            tap(close, in: app)
        }

        let final = try await receipt()
        XCTAssertTrue(final.unexpectedReads.isEmpty)
        XCTAssertEqual(final.mutations, 0)
        XCTAssertEqual(final.playback, 0)
    }

    @MainActor
    func testSavesActiveProfileNotificationsAndOpensOnlyAuthorizedForegroundRoutes() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SEERR_NOTIFICATIONS_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated loopback Seerr notifications fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        connect(.manager, address: input, in: app)

        openDiscoverSettings(in: app)
        tap(app.buttons["seerr.notifications.settings"], in: app)
        let requests = toggle("requests", in: app)
        let issues = toggle("issues", in: app)
        let library = toggle("libraryAdded", in: app)
        let newMedia = toggle("newMedia", in: app)
        XCTAssertEqual(requests.value as? String, "0")
        XCTAssertEqual(issues.value as? String, "0")
        XCTAssertEqual(library.value as? String, "1")
        XCTAssertEqual(newMedia.value as? String, "1")
        requests.tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let decline = springboard.alerts.buttons.matching(NSPredicate(format: "label MATCHES[c] %@", "Don.?t Allow")).firstMatch
        if decline.waitForExistence(timeout: 4) { decline.tap() }
        issues.tap()

        let enabled = ["notifyOnNewRequests": true, "notifyOnIssues": true,
                       "notifyOnLibraryAdded": true, "notifyOnNewMedia": true]
        let saved = try await receiveReceipt(from: address) { $0.posts.last == enabled && $0.openStreams == 1 }
        XCTAssertEqual(saved.posts.last, enabled)
        XCTAssertTrue(saved.calls.contains("manager GET /Moonfin/Notifications/Prefs"))
        XCTAssertEqual(saved.rejectedNotifications, 0)
        tap(app.navigationBars["Notification Settings"].buttons.firstMatch, in: app)
        tap(app.navigationBars["Discover Settings"].buttons.firstMatch, in: app)

        let open = app.buttons["seerr.notification.open"]
        let close = app.buttons["seerr.notification.route.close"]
        try await publish(["title": "New request for Fixture Signal", "body": "A viewer requested a movie.",
                           "route": "/seerr/requests", "kind": "request", "requestId": "27"], at: address)
        XCTAssertTrue(app.staticTexts["New request for Fixture Signal"].waitForExistence(timeout: 10))
        tap(open, in: app)
        XCTAssertTrue(app.buttons["seerr.requests.row.27"].waitForExistence(timeout: 10), app.debugDescription)
        tap(close, in: app)

        try await publish(["title": "New issue for Fixture Signal", "body": "The reported title has an issue.",
                           "route": "/seerr/media/101?mediaType=movie", "kind": "issue"], at: address)
        XCTAssertTrue(app.staticTexts["New issue for Fixture Signal"].waitForExistence(timeout: 10))
        tap(open, in: app)
        XCTAssertTrue(app.staticTexts["Exactly the title identified by the notification route."].waitForExistence(timeout: 10),
                      app.debugDescription)
        tap(close, in: app)

        try await publish(["title": "Library activity summary", "body": "Several titles were added.",
                           "route": "https://untrusted.example/seerr/requests"], at: address)
        XCTAssertTrue(app.staticTexts["Library activity summary"].waitForExistence(timeout: 10))
        XCTAssertFalse(open.exists)
        tap(app.buttons["seerr.notification.dismiss"], in: app)

        openTab("Settings", symbol: "gearshape", in: app)
        tap(app.buttons["Switch or Add Account"], in: app)
        connect(.disabled, address: input, in: app)
        openDiscoverSettings(in: app)
        XCTAssertFalse(app.buttons["seerr.notifications.settings"].exists)
        try await publish(["title": "Old profile issue", "body": "This belongs to the prior profile only.",
                           "route": "/seerr/requests", "kind": "issue"], at: address)
        let switched = try await receiveReceipt(from: address) { $0.openStreams == 0 }
        XCTAssertEqual(switched.openStreams, 0)
        XCTAssertFalse(app.staticTexts["Old profile issue"].exists)
        XCTAssertEqual(switched.rejectedNotifications, 0)
        XCTAssertEqual(switched.posts.last, enabled)
    }

    @MainActor
    func testEmbyRelaysSeerrEventsWithoutOptingIntoRemoteControl() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_EMBY_SEERR_NOTIFICATIONS_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated loopback Emby companion fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        connect(.manager, address: input, in: app, provider: "Emby")
        openDiscoverSettings(in: app)
        tap(app.buttons["seerr.notifications.settings"], in: app)
        let issues = toggle("issues", in: app)
        XCTAssertEqual(issues.value as? String, "0")
        issues.tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let decline = springboard.alerts.buttons.matching(NSPredicate(format: "label MATCHES[c] %@", "Don.?t Allow")).firstMatch
        if decline.waitForExistence(timeout: 4) { decline.tap() }

        let initial = try await receiveEmbyReceipt(from: address) {
            $0.posts.last?["notifyOnIssues"] == true && $0.socketProfiles == ["manager"] && $0.keepAlives > 0
        }
        XCTAssertEqual(initial.sseRequests, 0)
        XCTAssertEqual(initial.remoteCapabilities, [])
        XCTAssertEqual(initial.rejectedNotifications, 0)

        try await sendEmbyFixture(["MessageType": "GeneralCommand", "Data": [
            "Name": "DisplayMessage", "Arguments": ["Header": "Ignored remote command", "Text": "This is not a Seerr event."]
        ]], action: "frame", at: address)
        try await sendEmbyFixture(["MessageType": "MoonfinEvent", "Data": [
            "Type": "seerrNotification", "Title": "Emby fixture issue", "Body": "The Emby relay reported a title.",
            "Route": "/seerr/media/101?mediaType=movie"
        ]], action: "frame", at: address)
        XCTAssertTrue(app.staticTexts["Emby fixture issue"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.alerts["Ignored remote command"].exists)
        tap(app.buttons["seerr.notification.open"], in: app)
        XCTAssertTrue(app.staticTexts["Exactly the title identified by the notification route."].waitForExistence(timeout: 10))
        tap(app.buttons["seerr.notification.route.close"], in: app)

        try await sendEmbyFixture(nil, action: "disconnect", at: address)
        let reconnected = try await receiveEmbyReceipt(from: address, timeout: 25) {
            $0.connections > initial.connections && $0.socketProfiles == ["manager"]
        }
        XCTAssertEqual(reconnected.remoteCapabilities, [])
        try await sendEmbyFixture(["MessageType": "MoonfinEvent", "Data": [
            "type": "seerrNotification", "title": "Emby relay reconnected", "body": "There is no page to open."
        ]], action: "frame", at: address)
        XCTAssertTrue(app.staticTexts["Emby relay reconnected"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["seerr.notification.open"].exists)
        tap(app.buttons["seerr.notification.dismiss"], in: app)

        openTab("Settings", symbol: "gearshape", in: app)
        let remote = app.switches["settings.receiveRemoteControl"]
        for _ in 0..<6 where !remote.isHittable { app.swipeUp() }
        XCTAssertTrue(remote.waitForExistence(timeout: 10), app.debugDescription)
        let remoteSwitch = remote.switches.firstMatch.exists ? remote.switches.firstMatch : remote
        XCTAssertEqual(remoteSwitch.value as? String, "0")
        remoteSwitch.tap()
        XCTAssertEqual(remoteSwitch.value as? String, "1")
        let combined = try await receiveEmbyReceipt(from: address) {
            $0.remoteCapabilities == [true] && $0.socketProfiles == ["manager"]
        }
        XCTAssertEqual(combined.sseRequests, 0)
        try await sendEmbyFixture(["MessageType": "GeneralCommand", "Data": [
            "Name": "DisplayMessage", "Arguments": ["Header": "Allowed remote command", "Text": "The same connection receives remote commands."]
        ]], action: "frame", at: address)
        let remoteNotice = app.alerts["Allowed remote command"]
        XCTAssertTrue(remoteNotice.waitForExistence(timeout: 10))
        tap(remoteNotice.buttons["OK"], in: app)
        try await sendEmbyFixture(["MessageType": "MoonfinEvent", "Data": [
            "type": "seerrNotification", "title": "Emby relay with remote enabled", "body": "One connection handles both."
        ]], action: "frame", at: address)
        XCTAssertTrue(app.staticTexts["Emby relay with remote enabled"].waitForExistence(timeout: 10))
        tap(app.buttons["seerr.notification.dismiss"], in: app)

        remoteSwitch.tap()
        XCTAssertEqual(remoteSwitch.value as? String, "0")
        let stoppedRemote = try await receiveEmbyReceipt(from: address) {
            $0.remoteCapabilities == [true, false] && $0.socketProfiles == ["manager"]
        }
        XCTAssertEqual(stoppedRemote.sseRequests, 0)
        let switchAccount = app.buttons["Switch or Add Account"]
        for _ in 0..<6 where !switchAccount.isHittable { app.swipeDown() }
        tap(switchAccount, in: app)
        connect(.disabled, address: input, in: app, provider: "Emby")
        openDiscoverSettings(in: app)
        XCTAssertFalse(app.buttons["seerr.notifications.settings"].exists)
        try await sendEmbyFixture(["MessageType": "MoonfinEvent", "Data": [
            "type": "seerrNotification", "title": "Previous Emby profile only", "route": "/seerr/requests"
        ]], action: "frame", at: address)
        let switched = try await receiveEmbyReceipt(from: address) { $0.socketProfiles.isEmpty }
        XCTAssertFalse(app.staticTexts["Previous Emby profile only"].exists)
        XCTAssertEqual(switched.sseRequests, 0)
        XCTAssertEqual(switched.remoteCapabilities, [true, false])
        XCTAssertEqual(switched.rejectedNotifications, 0)
        XCTAssertTrue(switched.calls.allSatisfy { !$0.hasPrefix("disabled ") })
    }

    private struct EmbyReceipt: Decodable {
        let posts: [[String: Bool]]
        let calls: [String]
        let socketProfiles: [String]
        let connections: Int
        let keepAlives: Int
        let remoteCapabilities: [Bool]
        let sseRequests: Int
        let rejectedNotifications: Int
    }

    private func receiveEmbyReceipt(from address: URL, timeout: Int = 12,
                                    matching: (EmbyReceipt) -> Bool) async throws -> EmbyReceipt {
        var lastReceipt: EmbyReceipt?
        for _ in 0..<(timeout * 4) {
            let (data, _) = try await URLSession.shared.data(from: address.appending(path: "fixture/receipt"))
            let receipt = try JSONDecoder().decode(EmbyReceipt.self, from: data)
            if matching(receipt) { return receipt }
            lastReceipt = receipt
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTFail("The Emby fixture did not reach the expected state. \(String(describing: lastReceipt))")
        throw ReceiptError.timeout
    }

    private func sendEmbyFixture(_ fields: [String: Any]?, action: String, at address: URL) async throws {
        var request = URLRequest(url: address.appending(path: "fixture/" + action))
        request.httpMethod = "POST"
        if let fields { request.httpBody = try JSONSerialization.data(withJSONObject: fields) }
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
    }

    @MainActor
    func testSeerrAccountSignOutKeepsMediaProfilesAndRequiresExplicitSignIn() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_SEERR_SIGN_OUT_FIXTURE_URL"],
              let address = URL(string: raw), address.host == "127.0.0.1" else {
            throw XCTSkip("Run with the signed loopback Seerr account fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        connect(.disabled, address: raw, in: app)
        openTab("Settings", symbol: "gearshape", in: app)
        tap(app.buttons["Switch or Add Account"], in: app)
        connect(.manager, address: raw, in: app)
        openDiscoverSettings(in: app)

        let signOut = app.buttons["seerr.account.signout"]
        let identity = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Signed In Seerr Viewer")).firstMatch
        XCTAssertTrue(identity.waitForExistence(timeout: 10), app.debugDescription)
        tap(signOut, in: app)
        tap(app.buttons["seerr.account.signout.confirm"].firstMatch, in: app)
        let denied = try await waitForSignOutReceipt(at: address) { $0.attempts.count == 1 }
        XCTAssertEqual(denied.attempts, [.init(profile: "manager", status: 403)])
        XCTAssertTrue(app.staticTexts["Couldn’t sign out of Seerr."].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(denied.authenticated, ["manager": true, "disabled": true])

        tap(app.buttons["seerr.notifications.settings"], in: app)
        let issues = toggle("issues", in: app)
        if issues.value as? String == "0" { issues.tap() }
        let allow = springboard.alerts.buttons["Allow"].firstMatch
        if allow.waitForExistence(timeout: 10) { allow.tap() }
        _ = try await waitForSignOutReceipt(at: address) { $0.posts.last?["notifyOnIssues"] == true }
        XCUIDevice.shared.press(.home)
        _ = try await waitForSignOutReceipt(at: address) { $0.openStreams == 0 }
        app.activate()
        _ = try await waitForSignOutReceipt(at: address) { $0.openStreams == 1 }
        tap(app.navigationBars["Notification Settings"].buttons.firstMatch, in: app)
        tap(app.navigationBars["Discover Settings"].buttons.firstMatch, in: app)
        let oldTitle = "Previous Seerr account title"
        try await publish(["title": oldTitle, "body": "This event is for the Seerr account before signing out.",
                           "kind": "issue", "route": "/seerr/media/101?mediaType=movie"], at: address)
        XCTAssertTrue(app.staticTexts[oldTitle].waitForExistence(timeout: 10))
        revealNotificationCenter(in: app)
        XCTAssertTrue(springboard.staticTexts[oldTitle].firstMatch.waitForExistence(timeout: 17), springboard.debugDescription)
        app.activate()
        tap(app.buttons["seerr.discovery.settings"], in: app)
        tap(signOut, in: app)
        tap(app.buttons["seerr.account.signout.confirm"].firstMatch, in: app)
        let signedOut = try await waitForSignOutReceipt(at: address) { $0.attempts.count == 2 && $0.openStreams == 0 }
        XCTAssertEqual(signedOut.attempts, [.init(profile: "manager", status: 403), .init(profile: "manager", status: 204)])
        XCTAssertEqual(signedOut.authenticated, ["manager": false, "disabled": true])

        let signIn = app.buttons["Sign In"].firstMatch
        XCTAssertTrue(signIn.waitForExistence(timeout: 15), app.debugDescription)
        revealNotificationCenter(in: app)
        let delivered = springboard.staticTexts[oldTitle].firstMatch
        if delivered.waitForExistence(timeout: 3) {
            delivered.tap()
            if delivered.exists {
                let center = delivered.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                let left = center.withOffset(CGVector(dx: -135, dy: 0))
                let right = center.withOffset(CGVector(dx: 145, dy: 0))
                left.press(forDuration: 0.1, thenDragTo: right)
                let defaultOpen = springboard.buttons["Open"].firstMatch
                if defaultOpen.waitForExistence(timeout: 2) { defaultOpen.tap() }
            }
        }
        app.activate()
        XCTAssertTrue(signIn.waitForExistence(timeout: 10), app.debugDescription)
        let afterStaleTap = try await signOutReceipt(at: address)
        XCTAssertEqual(afterStaleTap.itemReads, [])
        XCTAssertEqual(afterStaleTap.logins, [])

        let email = app.textFields["Email"].firstMatch
        tap(email, in: app)
        email.typeText("test@example.com")
        let password = app.secureTextFields["Password"].firstMatch
        tap(password, in: app)
        password.typeText("fixture-password")
        tap(signIn, in: app)
        let signedBackIn = try await waitForSignOutReceipt(at: address) { $0.logins == ["manager"] && $0.openStreams == 1 }
        XCTAssertEqual(signedBackIn.authenticated, ["manager": true, "disabled": true])
        XCTAssertEqual(signedBackIn.attempts.count, 2)
    }

    private struct SignOutReceipt: Decodable {
        struct Attempt: Decodable, Equatable {
            let profile: String
            let status: Int
        }

        let authenticated: [String: Bool]
        let attempts: [Attempt]
        let logins: [String]
        let itemReads: [String]
        let posts: [[String: Bool]]
        let openStreams: Int
    }

    private func signOutReceipt(at address: URL) async throws -> SignOutReceipt {
        let (data, _) = try await URLSession.shared.data(from: address.appending(path: "fixture/receipt"))
        return try JSONDecoder().decode(SignOutReceipt.self, from: data)
    }

    private func waitForSignOutReceipt(at address: URL,
                                      matching: (SignOutReceipt) -> Bool) async throws -> SignOutReceipt {
        for _ in 0..<60 {
            let receipt = try await signOutReceipt(at: address)
            if matching(receipt) { return receipt }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw ReceiptError.timeout
    }

    // Flutter hands /item/:itemId to the active server's library details route.
    @MainActor
    func testLibraryItemNotificationsOpenOnlyVisibleTitlesInAppAndFromNotificationCenter() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_SEERR_LIBRARY_ITEM_FIXTURE_URL"],
              let address = URL(string: raw), address.host == "127.0.0.1" else {
            throw XCTSkip("Run with the signed loopback library-item notification fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        connect(.manager, address: raw, in: app)
        openDiscoverSettings(in: app)
        tap(app.buttons["seerr.notifications.settings"], in: app)
        let beforePermission = try await waitForItemNotificationReceipt(at: address) { $0.openStreams == 1 }
        let issues = toggle("issues", in: app)
        issues.tap()
        let allow = springboard.alerts.buttons["Allow"].firstMatch
        if allow.waitForExistence(timeout: 10) { allow.tap() }
        _ = try await waitForItemNotificationReceipt(at: address) { $0.posts.last?["notifyOnIssues"] == true }
        XCUIDevice.shared.press(.home)
        _ = try await waitForItemNotificationReceipt(at: address) { $0.openStreams == 0 }
        app.activate()
        _ = try await waitForItemNotificationReceipt(at: address) {
            $0.openStreams == 1 && $0.connections > beforePermission.connections
        }
        tap(app.navigationBars["Notification Settings"].buttons.firstMatch, in: app)
        tap(app.navigationBars["Discover Settings"].buttons.firstMatch, in: app)

        let itemPrefix = "a19882409de0491d8ad720831410"
        let open = app.buttons["seerr.notification.open"]
        let dismiss = app.buttons["seerr.notification.dismiss"]
        let foregroundTitle = "Provider library issue • \(address.port ?? 0)"
        try await publish(["title": foregroundTitle, "body": "A synthetic library title was reported.",
                           "kind": "issue", "route": "/item/\(itemPrefix)0001"], at: address)
        XCTAssertTrue(app.staticTexts[foregroundTitle].waitForExistence(timeout: 12), app.debugDescription)
        tap(open, in: app)
        XCTAssertTrue(app.staticTexts["Loaded from the active Jellyfin library."].waitForExistence(timeout: 12),
                      app.debugDescription)
        tap(app.navigationBars.buttons["BackButton"].firstMatch, in: app)

        let beforeUnsafeRoute = try await itemNotificationReceipt(at: address)
        try await publish(["title": "Unsafe library link", "body": "This event must stay a summary.", "kind": "issue",
                           "route": "/item/\(itemPrefix)0001?serverId=disabled&autoPlay=true"], at: address)
        XCTAssertTrue(app.staticTexts["Unsafe library link"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(open.exists)
        tap(dismiss, in: app)
        let afterUnsafeRoute = try await itemNotificationReceipt(at: address)
        XCTAssertEqual(afterUnsafeRoute.itemReads, beforeUnsafeRoute.itemReads)

        let unavailableItems = [("Missing", "0003"), ("Mismatched", "0004"), ("Unsupported", "0005"), ("Forbidden", "0006")]
        for (title, key) in unavailableItems {
            let notification = "\(title) library item"
            try await publish(["title": notification, "body": "This lookup must never open a different title.",
                               "route": "/item/\(itemPrefix)\(key)"], at: address)
            XCTAssertTrue(app.staticTexts[notification].waitForExistence(timeout: 10), app.debugDescription)
            tap(open, in: app)
            let unavailable = app.alerts["Title Unavailable"]
            XCTAssertTrue(unavailable.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertFalse(app.staticTexts["Wrong Title Must Stay Hidden"].exists)
            XCTAssertFalse(app.staticTexts["Unknown Title Must Stay Hidden"].exists)
            tap(unavailable.buttons["OK"], in: app)
        }

        let systemTitle = "Provider library request • \(address.port ?? 0)"
        try await publish(["title": systemTitle, "body": "Open the library item from Notification Center.",
                           "kind": "request", "route": "/item/\(itemPrefix)0002"], at: address)
        XCTAssertTrue(app.staticTexts[systemTitle].waitForExistence(timeout: 10), app.debugDescription)
        revealNotificationCenter(in: app)
        let delivered = springboard.staticTexts[systemTitle].firstMatch
        XCTAssertTrue(delivered.waitForExistence(timeout: 17), springboard.debugDescription)
        delivered.tap()
        if delivered.exists {
            let y = delivered.frame.midY / springboard.frame.height
            let left = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: y))
            let right = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: y))
            left.press(forDuration: 0.1, thenDragTo: right)
            let defaultOpen = springboard.buttons["Open"].firstMatch
            if defaultOpen.waitForExistence(timeout: 2) { defaultOpen.tap() }
        }
        XCTAssertTrue(app.staticTexts["Opened from the warm system notification."].waitForExistence(timeout: 14),
                      app.debugDescription)
        let validated = try await itemNotificationReceipt(at: address)
        XCTAssertEqual(Set(validated.itemReads.map(\.id)),
                       Set((["0001", "0002"] + unavailableItems.map { $0.1 }).map { itemPrefix + $0 }))
        XCTAssertTrue(validated.itemReads.allSatisfy { $0.profile == "manager" && $0.user == "manager" })
    }

    private struct ItemNotificationReceipt: Decodable {
        struct Read: Decodable, Equatable {
            let profile: String
            let user: String
            let id: String
        }

        let openStreams: Int
        let posts: [[String: Bool]]
        let calls: [String]
        let itemReads: [Read]

        var connections: Int { calls.filter { $0 == "manager GET /Moonfin/Settings/Stream" }.count }
    }

    private func itemNotificationReceipt(at address: URL) async throws -> ItemNotificationReceipt {
        let (data, _) = try await URLSession.shared.data(from: address.appending(path: "fixture/receipt"))
        return try JSONDecoder().decode(ItemNotificationReceipt.self, from: data)
    }

    private func waitForItemNotificationReceipt(at address: URL,
                                                matching: (ItemNotificationReceipt) -> Bool) async throws -> ItemNotificationReceipt {
        for _ in 0..<60 {
            let status = try await itemNotificationReceipt(at: address)
            if matching(status) { return status }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw ReceiptError.timeout
    }

    @MainActor
    func testNotificationCenterDecidesOnlyCurrentAuthorizedPendingRequests() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SEERR_REQUEST_ACTION_NOTIFICATIONS_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run with the synthetic loopback request-actions fixture and fresh notification permission.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        connect(.manager, address: input, in: app)
        openDiscoverSettings(in: app)
        tap(app.buttons["seerr.notifications.settings"], in: app)
        let beforePermission = try await waitForActionReceipt(from: address) { $0.openStreams == 1 }
        toggle("requests", in: app).tap()
        let allow = springboard.alerts.buttons["Allow"].firstMatch
        let askedForPermission = allow.waitForExistence(timeout: 5)
        if askedForPermission {
            allow.tap()
            XCUIDevice.shared.press(.home)
            _ = try await waitForActionReceipt(from: address) { $0.openStreams == 0 }
            app.activate()
        }
        _ = try await waitForActionReceipt(from: address) {
            $0.posts.last?["notifyOnNewRequests"] == true && $0.openStreams == 1
                && (!askedForPermission || $0.openedStreams > beforePermission.openedStreams)
        }

        func fixtureTitle(_ title: String) -> String { "\(title) • \(address.port ?? 0)" }

        let expected = [
            RequestDecision(profile: "manager", requestID: 27, action: "approve"),
            RequestDecision(profile: "manager", requestID: 28, action: "decline"),
        ]
        for decision in expected {
            app.activate()
            _ = try await waitForActionReceipt(from: address) { $0.openStreams == 1 }
            let title = fixtureTitle("System request \(decision.requestID)")
            try await publishActionRequest(decision.requestID, title: title, at: address, in: app)
            openSystemActionMenu(title: title, in: app, springboard: springboard)
            let label = decision.action == "approve" ? "Approve" : "Decline"
            tap(springboard.buttons[label].firstMatch, in: springboard)
            _ = try await waitForActionReceipt(from: address) { $0.decisions.contains(decision) }
        }
        let firstDecisions = try await actionReceipt(from: address)
        XCTAssertEqual(firstDecisions.attempts, expected)
        XCTAssertEqual(firstDecisions.requestReads, [27, 28])

        for (id, description) in [(27, "Already decided request"), (33, "Wrong request record")] {
            let title = fixtureTitle(description)
            app.activate()
            _ = try await waitForActionReceipt(from: address) { $0.openStreams == 1 }
            let before = try await actionReceipt(from: address)
            try await publishActionRequest(id, title: title, at: address, in: app)
            openSystemActionMenu(title: title, in: app, springboard: springboard)
            tap(springboard.buttons["Approve"].firstMatch, in: springboard)
            let reread = try await waitForActionReceipt(from: address) { $0.requestReads.count > before.requestReads.count }
            XCTAssertEqual(reread.requestReads.last, id)
            XCTAssertEqual(reread.attempts, expected)
        }

        app.activate()
        _ = try await waitForActionReceipt(from: address) { $0.openStreams == 1 }
        let denied = RequestDecision(profile: "manager", requestID: 29, action: "approve")
        let deniedTitle = fixtureTitle("Provider denied request")
        try await publishActionRequest(denied.requestID, title: deniedTitle, at: address, in: app)
        openSystemActionMenu(title: deniedTitle, in: app, springboard: springboard)
        tap(springboard.buttons["Approve"].firstMatch, in: springboard)
        let rejection = try await waitForActionReceipt(from: address) { $0.attempts.contains(denied) }
        XCTAssertEqual(rejection.decisions, expected)
        app.activate()
        revealNotificationCenter(in: app)
        XCTAssertTrue(springboard.staticTexts["Couldn’t approve request"].firstMatch.waitForExistence(timeout: 10),
                      springboard.debugDescription)

        let authorizationChanges = [
            (30, "Request for previous Seerr user", "differentSeerrUser", true),
            (31, "Request after losing manager access", "manager", false),
        ]
        for (id, description, setting, invalidValue) in authorizationChanges {
            app.activate()
            _ = try await waitForActionReceipt(from: address) { $0.openStreams == 1 }
            let title = fixtureTitle(description)
            try await publishActionRequest(id, title: title, at: address, in: app)
            openSystemActionMenu(title: title, in: app, springboard: springboard)
            try await setActionFixtureState([setting: invalidValue], at: address)
            let beforeDecision = try await actionReceipt(from: address)
            tap(springboard.buttons["Decline"].firstMatch, in: springboard)
            let rechecked = try await waitForActionReceipt(from: address) {
                $0.providerCalls.filter { $0 == "manager auth" }.count
                    > beforeDecision.providerCalls.filter { $0 == "manager auth" }.count
            }
            XCTAssertEqual(rechecked.requestReads, beforeDecision.requestReads)
            XCTAssertEqual(rechecked.attempts, expected + [denied])
            try await setActionFixtureState([setting: !invalidValue], at: address)
        }

        app.activate()
        _ = try await waitForActionReceipt(from: address) { $0.openStreams == 1 }
        let oldTitle = fixtureTitle("Request from previous profile")
        try await publishActionRequest(32, title: oldTitle, at: address, in: app)
        openTab("Settings", symbol: "gearshape", in: app)
        tap(app.buttons["Switch or Add Account"], in: app)
        connect(.disabled, address: input, in: app)
        _ = try await waitForActionReceipt(from: address) { $0.openStreams == 0 }
        openSystemActionMenu(title: oldTitle, in: app, springboard: springboard)
        let beforeSwitch = try await actionReceipt(from: address)
        tap(springboard.buttons["Decline"].firstMatch, in: springboard)
        try await Task.sleep(for: .seconds(2))
        let afterSwitch = try await actionReceipt(from: address)
        XCTAssertEqual(afterSwitch.providerCalls, beforeSwitch.providerCalls)
        XCTAssertEqual(afterSwitch.attempts, expected + [denied])
        XCTAssertEqual(afterSwitch.decisions, expected)
    }

    private struct RequestDecision: Decodable, Equatable {
        let profile: String
        let requestID: Int
        let action: String
    }

    private struct ActionReceipt: Decodable {
        let posts: [[String: Bool]]
        let openStreams: Int
        let openedStreams: Int
        let requestReads: [Int]
        let attempts: [RequestDecision]
        let decisions: [RequestDecision]
        let providerCalls: [String]
    }

    private func actionReceipt(from address: URL) async throws -> ActionReceipt {
        let (data, _) = try await URLSession.shared.data(from: address.appending(path: "fixture/receipt"))
        return try JSONDecoder().decode(ActionReceipt.self, from: data)
    }

    private func waitForActionReceipt(from address: URL, matching: (ActionReceipt) -> Bool) async throws -> ActionReceipt {
        for _ in 0..<55 {
            let receipt = try await actionReceipt(from: address)
            if matching(receipt) { return receipt }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw ReceiptError.timeout
    }

    private func setActionFixtureState(_ fields: [String: Bool], at address: URL) async throws {
        var request = URLRequest(url: address.appending(path: "fixture/request-state"))
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(fields)
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
    }

    @MainActor
    private func publishActionRequest(_ id: Int, title: String, at address: URL, in app: XCUIApplication) async throws {
        try await publish(["title": title, "body": "A synthetic request is ready for review.", "kind": "request",
                           "requestId": String(id), "route": "/seerr/requests"], at: address)
        XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 8), app.debugDescription)
    }

    @MainActor
    private func revealNotificationCenter(in app: XCUIApplication) {
        let fromTop = app.coordinate(withNormalizedOffset: CGVector(dx: 0.22, dy: 0.002))
        let halfwayDown = app.coordinate(withNormalizedOffset: CGVector(dx: 0.22, dy: 0.68))
        fromTop.press(forDuration: 0.1, thenDragTo: halfwayDown)
    }

    @MainActor
    private func openSystemActionMenu(title: String, in app: XCUIApplication, springboard: XCUIApplication) {
        revealNotificationCenter(in: app)
        let delivered = springboard.staticTexts[title].firstMatch
        XCTAssertTrue(delivered.waitForExistence(timeout: 10), springboard.debugDescription)
        let view = springboard.buttons["View"].firstMatch
        for _ in 0..<2 {
            // Anchor the swipe to the notification while the list settles.
            let center = delivered.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let right = center.withOffset(CGVector(dx: 120, dy: 0))
            let left = center.withOffset(CGVector(dx: -60, dy: 0))
            right.press(forDuration: 0.1, thenDragTo: left)
            if view.waitForExistence(timeout: 2) { break }
        }
        tap(view, in: springboard)
        XCTAssertTrue(springboard.buttons["Approve"].firstMatch.waitForExistence(timeout: 5), springboard.debugDescription)
        XCTAssertTrue(springboard.buttons["Decline"].firstMatch.exists, springboard.debugDescription)
    }

    private enum Profile: String { case manager, disabled }

    private struct Receipt: Decodable {
        let posts: [[String: Bool]]
        let calls: [String]
        let openStreams: Int
        let rejectedNotifications: Int
    }

    private func publish(_ event: [String: String], at address: URL) async throws {
        var payload = event
        payload["type"] = "seerrNotification"
        var request = URLRequest(url: address.appending(path: "fixture/publish/manager"))
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(payload)
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
    }

    private func receiveReceipt(from address: URL, matching: (Receipt) -> Bool) async throws -> Receipt {
        for _ in 0..<55 {
            let (data, _) = try await URLSession.shared.data(from: address.appending(path: "fixture/receipt"))
            let receipt = try JSONDecoder().decode(Receipt.self, from: data)
            if matching(receipt) { return receipt }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw ReceiptError.timeout
    }

    private enum ReceiptError: LocalizedError {
        case timeout
        var errorDescription: String? { "The authenticated fixture did not receive the expected notification activity." }
    }

    @MainActor
    private func connect(_ profile: Profile, address: String, in app: XCUIApplication, provider: String? = nil) {
        if let provider {
            tap(app.buttons["login.type"], in: app, scroll: true)
            tap(app.buttons[provider], in: app)
        }
        let server = app.textFields["login.address"]
        for _ in 0..<35 {
            if server.exists { break }
            app.swipeUp(velocity: .fast)
        }
        tap(server, in: app, scroll: true)
        server.typeText(address)
        let username = app.textFields["login.username"]
        tap(username, in: app, scroll: true)
        username.typeText(profile.rawValue)
        tap(app.buttons["login.signIn"], in: app, scroll: true)
    }

    @MainActor
    private func openDiscoverSettings(in app: XCUIApplication) {
        openTab("Libraries", symbol: "rectangle.stack", in: app)
        tap(app.buttons["catalog.seerr"], in: app)
        tap(app.buttons["seerr.discovery.settings"], in: app, scroll: true)
    }

    @MainActor
    private func openTab(_ name: String, symbol: String, in app: XCUIApplication) {
        let named = app.tabBars.buttons[name].firstMatch
        if named.waitForExistence(timeout: 5) { tap(named, in: app) }
        else { tap(app.buttons[symbol].firstMatch, in: app) }
    }

    @MainActor
    private func toggle(_ key: String, in app: XCUIApplication) -> XCUIElement {
        let toggle = app.switches["seerr.notifications." + key]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), app.debugDescription)
        return toggle.switches.firstMatch.exists ? toggle.switches.firstMatch : toggle
    }

    @MainActor
    private func tap(_ element: XCUIElement, in app: XCUIApplication, scroll: Bool = false) {
        if scroll { for _ in 0..<6 where !element.isHittable { app.swipeUp() } }
        XCTAssertTrue(element.waitForExistence(timeout: 10), app.debugDescription)
        element.tap()
    }
}
#endif
