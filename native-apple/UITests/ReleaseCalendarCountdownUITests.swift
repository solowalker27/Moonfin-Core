import XCTest

#if os(iOS)
final class ReleaseCalendarCountdownUITests: XCTestCase {
    @MainActor
    func testCountdownFeaturedMovieOpensExactAuthorizedLocalOrUnlinkedSeerrDetails() async throws {
        let env = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_COUNTDOWN_MOVIE_"
        guard UIDevice.current.userInterfaceIdiom == .phone,
              let address = env[prefix + "URL"], let origin = URL(string: address), origin.host == "127.0.0.1",
              let username = env[prefix + "USER"], let password = env[prefix + "PASSWORD"],
              let key = env[prefix + "KEY"], let stockData = env[prefix + "STOCK"]?.data(using: .utf8) else {
            throw XCTSkip("Run the signed stock Jellyfin Countdown Movie fixture.")
        }
        struct Stock: Decodable {
            struct IDs: Decodable { let movie: Int }
            let movie, series, missing: String
            let tmdb: IDs
        }
        struct Receipt: Decodable {
            struct Read: Decodable { let phase, id: String; let status: Int }
            let localReads: [Read]
            let seerrReads: [String]
            let windows: [String: [String]]
            let writes, transport, unscopedReads: Int
        }
        let stock = try JSONDecoder().decode(Stock.self, from: stockData)
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO",
                               "-calendarDisplay", "countdown", "-calendarScope", "everything",
                               "-calendarSpoilerSafe", "NO"]
        app.launch()
        defer { app.terminate() }

        func tap(_ element: XCUIElement) {
            for _ in 0..<6 where !element.isHittable { app.swipeUp() }
            XCTAssertTrue(element.isHittable, app.debugDescription)
            element.tap()
        }
        func back(_ bar: XCUIElement) { tap(bar.buttons.firstMatch) }
        func release(_ id: Int) -> XCUIElement { app.buttons["calendar.release.radarr:\(id):digital"].firstMatch }
        func receipt(_ phase: String = "state") async throws -> Receipt {
            let url = origin.appending(path: "fixture/countdown-movie/" + phase)
            var request = URLRequest(url: url)
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            if phase != "state" { request.httpMethod = "POST" }
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], username),
                               (app.secureTextFields["login.password"], password)] {
            tap(field)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"])
        let libraries = app.tabBars.buttons["Libraries"].firstMatch
        XCTAssertTrue(libraries.waitForExistence(timeout: 12), app.debugDescription)
        let savePassword = app.sheets["Save Password?"].firstMatch
        let notNow = savePassword.buttons["Not Now"].firstMatch
        if notNow.waitForExistence(timeout: 4) {
            tap(notNow)
            if !savePassword.waitForNonExistence(timeout: 2), notNow.isHittable {
                notNow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            XCTAssertTrue(savePassword.waitForNonExistence(timeout: 5), app.debugDescription)
        }
        chooseCountdownInSettings(app)
        selectCalendarTab("Libraries", in: app)
        let calendar = app.buttons["Release Calendar"].firstMatch
        XCTAssertTrue(calendar.waitForExistence(timeout: 12), app.debugDescription)
        tap(calendar)

        let countdown = app.navigationBars["Release Calendar"].firstMatch
        let action = app.buttons["calendar.countdown.movie-details"].firstMatch
        let refusal = app.staticTexts["calendar.countdown.movie.unavailable"].firstMatch
        let localDetails = app.navigationBars["Details"].firstMatch
        XCTAssertTrue(release(stock.tmdb.movie).waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(action.waitForExistence(timeout: 8))
        let first = try await receipt()
        XCTAssertFalse(first.seerrReads.contains { $0.contains(":/movie/") })
        XCTAssertTrue(first.localReads.isEmpty)
        tap(action)
        XCTAssertTrue(localDetails.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Exact details for Harbor Lantern."].waitForExistence(timeout: 8), app.debugDescription)
        back(localDetails)
        XCTAssertTrue(release(stock.tmdb.movie).waitForExistence(timeout: 8))
        XCTAssertTrue(action.exists)

        tap(release(stock.tmdb.movie))
        let ordinaryRelease = app.navigationBars["Local Calendar Premiere"].firstMatch
        XCTAssertTrue(ordinaryRelease.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Authored Radarr release synopsis"].exists)
        back(ordinaryRelease)
        XCTAssertTrue(action.waitForExistence(timeout: 8))

        func changeFeed(_ phase: String, id: Int) async throws {
            _ = try await receipt(phase)
            tap(app.buttons["calendar.options"].firstMatch)
            tap(app.buttons["Include Unmonitored"].firstMatch)
            XCTAssertTrue(release(id).waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(action.waitForExistence(timeout: 8), app.debugDescription)
        }
        for (phase, id, item, status) in [("wrong-kind", 841021, stock.series, 200),
                                          ("denied", 841022, stock.missing, 404),
                                          ("conflict", 841023, stock.movie, 200)] {
            try await changeFeed(phase, id: id)
            tap(action)
            XCTAssertTrue(refusal.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(countdown.exists && release(id).exists)
            XCTAssertFalse(localDetails.exists)
            let trace = try await receipt()
            XCTAssertEqual(trace.localReads.filter { $0.phase == phase }.map(\.id), [item])
            XCTAssertEqual(trace.localReads.filter { $0.phase == phase }.map(\.status), [status])
            XCTAssertFalse(trace.seerrReads.contains { $0.hasPrefix(phase + ":/movie/") },
                           "A declared local title must never fall through to Seerr.")
        }

        try await changeFeed("seerr", id: 841024)
        tap(action)
        let external = app.navigationBars["Authorized Remote Calendar Film"].firstMatch
        XCTAssertTrue(external.waitForExistence(timeout: 10), app.debugDescription)
        back(external)
        XCTAssertTrue(release(841024).waitForExistence(timeout: 8))
        XCTAssertTrue(action.exists)
        XCTAssertFalse(refusal.exists)

        try await changeFeed("other-viewer", id: 841025)
        tap(action)
        XCTAssertTrue(refusal.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(countdown.exists && release(841025).exists)
        let final = try await receipt()
        XCTAssertTrue(final.seerrReads.contains("seerr:/movie/841024"))
        XCTAssertTrue(final.seerrReads.contains("other-viewer:/auth/me"))
        XCTAssertFalse(final.seerrReads.contains("other-viewer:/movie/841025"))
        XCTAssertEqual(final.windows, first.windows)
        XCTAssertEqual(final.unscopedReads, 0)
        XCTAssertEqual(final.writes, 0)
        XCTAssertEqual(final.transport, 0)
    }

    // Pinned mobile Countdown offers Go to Series from the featured Episode separately from its release Details.
    @MainActor
    func testCountdownFeaturedEpisodeOpensOnlyTheExactAuthorizedSeries() async throws {
        let env = ProcessInfo.processInfo.environment
        guard UIDevice.current.userInterfaceIdiom == .phone,
              let origin = env["MOONFIN_CALENDAR_COUNTDOWN_SERIES_FIXTURE_URL"].flatMap(URL.init(string:)),
              origin.host == "127.0.0.1" else {
            throw XCTSkip("Run the signed iPhone Jellyfin Countdown Series fixture.")
        }
        struct Receipt: Decodable {
            struct Read: Decodable {
                let id: String
                let status: Int
                let authorized: Bool
            }

            let parents: [Read]
            let windows: [String: Int]
            let bounds: [String: [String]]
            let unmonitored: [String: Int]
            let unscopedReads: Int
            let writes: Int
            let playback: Int
        }
        func fixture(_ phase: String? = nil) async throws -> Receipt {
            let url = phase.map { origin.appending(path: "fixture/countdown-series/" + $0) }
                ?? origin.appending(path: "fixture/countdown-series/state")
            var request = URLRequest(url: url)
            request.setValue("countdown-series-contract", forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            if phase != nil { request.httpMethod = "POST" }
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO",
                               "-calendarDisplay", "countdown", "-calendarScope", "everything",
                               "-calendarSpoilerSafe", "NO"]
        app.launch()
        defer { app.terminate() }

        func tap(_ element: XCUIElement) {
            for _ in 0..<5 where !element.isHittable { app.swipeUp() }
            XCTAssertTrue(element.isHittable, app.debugDescription)
            element.tap()
        }
        func release(_ id: String) -> XCUIElement { app.buttons["calendar.release." + id].firstMatch }

        for (field, value) in [(app.textFields["login.address"], origin.absoluteString),
                               (app.textFields["login.username"], "viewer")] {
            tap(field)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"])
        let libraries = app.tabBars.buttons["Libraries"]
        XCTAssertTrue(libraries.waitForExistence(timeout: 12), app.debugDescription)
        let savePassword = app.sheets["Save Password?"].buttons["Not Now"]
        if savePassword.waitForExistence(timeout: 3) { savePassword.tap() }
        if UIDevice.current.userInterfaceIdiom == .phone {
            chooseCountdownInSettings(app)
            selectCalendarTab("Libraries", in: app)
        } else {
            libraries.tap()
        }
        let calendar = app.buttons["Release Calendar"]
        XCTAssertTrue(calendar.waitForExistence(timeout: 12), app.debugDescription)
        calendar.tap()

        let countdown = app.navigationBars["Release Calendar"].firstMatch
        let hero = release("sonarr:81")
        let action = app.buttons["calendar.countdown.go-to-series"].firstMatch
        let refusal = app.staticTexts["calendar.countdown.series.unavailable"].firstMatch
        let series = app.navigationBars["Details"].firstMatch
        XCTAssertTrue(hero.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(action.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["calendar.countdown.timer"].exists, app.debugDescription)
        XCTAssertTrue(release("sonarr:84").exists, app.debugDescription)
        let initial = try await fixture()
        XCTAssertTrue(initial.parents.isEmpty)
        XCTAssertEqual(initial.windows, ["sonarr": 1, "radarr": 1])
        XCTAssertEqual(initial.bounds["sonarr"]?.count, 1)
        XCTAssertEqual(initial.bounds["sonarr"], initial.bounds["radarr"])

        tap(action)
        XCTAssertTrue(series.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Exact authorized Countdown Series synopsis"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.navigationBars["Upcoming Countdown Episode"].exists)
        let opened = try await fixture()
        XCTAssertFalse(opened.parents.isEmpty)
        XCTAssertTrue(opened.parents.allSatisfy { $0.id == "countdown-series" && $0.status == 200 && $0.authorized })
        tap(series.buttons.firstMatch)
        XCTAssertTrue(hero.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(action.exists)
        XCTAssertFalse(refusal.exists)
        let returned = try await fixture()
        XCTAssertEqual(returned.bounds, initial.bounds)

        tap(hero)
        let releaseDetails = app.navigationBars["Upcoming Countdown Episode"]
        XCTAssertTrue(releaseDetails.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Calendar release synopsis for the exact upcoming episode"].exists)
        tap(releaseDetails.buttons.firstMatch)
        XCTAssertTrue(hero.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(action.exists)

        func changeFeed(_ phase: String, expecting entry: XCUIElement) async throws {
            _ = try await fixture(phase)
            tap(app.buttons["calendar.options"])
            tap(app.buttons["Include Unmonitored"])
            XCTAssertTrue(entry.waitForExistence(timeout: 10), app.debugDescription)
        }
        for (phase, entry, parent, response) in [
            ("denied", "sonarr:82", "countdown-denied", 403),
            ("wrong-kind", "sonarr:83", "countdown-wrong-kind", 200),
        ] {
            try await changeFeed(phase, expecting: release(entry))
            XCTAssertTrue(action.waitForExistence(timeout: 8), app.debugDescription)
            tap(action)
            XCTAssertTrue(refusal.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(countdown.exists)
            XCTAssertFalse(series.exists)
            XCTAssertTrue(release(entry).exists)
            XCTAssertFalse(app.staticTexts["Wrong Countdown parent decoy"].exists)
            let refused = try await fixture()
            XCTAssertEqual(refused.parents.filter { $0.id == parent }.map(\.status), [response])
            XCTAssertTrue(refused.parents.last?.authorized == true)
        }

        try await changeFeed("movie", expecting: release("radarr:85:digital"))
        XCTAssertFalse(action.exists)
        XCTAssertFalse(refusal.exists)
        XCTAssertTrue(countdown.exists)
        let final = try await fixture()
        XCTAssertEqual(final.parents.suffix(2).map(\.id), ["countdown-denied", "countdown-wrong-kind"])
        XCTAssertEqual(final.bounds, initial.bounds)
        XCTAssertGreaterThanOrEqual(final.windows["sonarr"] ?? 0, 4)
        XCTAssertEqual(final.windows["sonarr"], final.windows["radarr"])
        XCTAssertEqual(final.unmonitored, ["sonarr": 2, "radarr": 2])
        XCTAssertEqual(final.unscopedReads, 0)
        XCTAssertEqual(final.writes, 0)
        XCTAssertEqual(final.playback, 0)
    }

    @MainActor
    private func selectCalendarTab(_ name: String, in app: XCUIApplication) {
        let target = app.tabBars.buttons[name].firstMatch
        let collapsed = app.tabBars.buttons.matching(NSPredicate(format: "value CONTAINS %@", "Collapsed")).firstMatch
        for _ in 0..<5 {
            if target.isHittable { break }
            if collapsed.exists && collapsed.isHittable { collapsed.tap() }
            else { app.swipeDown() }
        }
        XCTAssertTrue(target.isHittable, app.debugDescription)
        target.tap()
    }

    @MainActor
    private func chooseCountdownInSettings(_ app: XCUIApplication) {
        selectCalendarTab("Settings", in: app)
        let calendar = app.buttons["settings.release-calendar"].firstMatch
        for _ in 0..<6 where !calendar.isHittable { app.swipeUp() }
        XCTAssertTrue(calendar.isHittable, app.debugDescription)
        calendar.tap()
        let layout = app.buttons["calendar.preferences.preferred-layout"].firstMatch
        XCTAssertTrue(layout.waitForExistence(timeout: 8), app.debugDescription)
        layout.tap()
        app.buttons["Countdown"].firstMatch.tap()
        app.navigationBars["Calendar Settings"].buttons["BackButton"].firstMatch.tap()
    }

    @MainActor
    func testCountdownShowsTheNextReleaseThisWeekAndReadyToWatch() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_CALENDAR_COUNTDOWN_FIXTURE_URL"],
              URL(string: address)?.host == "127.0.0.1" else { throw XCTSkip("Run with the loopback calendar countdown fixture.") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO",
                               "-calendarScope", "everything", "-calendarSpoilerSafe", "NO"]
        app.launch()

        func tap(_ element: XCUIElement) {
            for _ in 0..<5 where !element.isHittable { app.swipeUp() }
            XCTAssertTrue(element.isHittable, app.debugDescription)
            element.tap()
        }

        for (field, value) in [(app.textFields["login.address"], address),
                               (app.textFields["login.username"], "viewer")] {
            tap(field)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"])
        let libraries = app.tabBars.buttons["Libraries"]
        XCTAssertTrue(libraries.waitForExistence(timeout: 12), app.debugDescription)
        libraries.tap()

        let calendar = app.buttons["Release Calendar"]
        XCTAssertTrue(calendar.waitForExistence(timeout: 12), app.debugDescription)
        calendar.tap()

        let options = app.buttons["calendar.options"]
        XCTAssertTrue(options.waitForExistence(timeout: 8), app.debugDescription)
        options.tap()
        app.buttons["Calendar Layout"].tap()
        app.buttons["Countdown"].tap()

        let hero = app.buttons["calendar.release.sonarr:31"]
        XCTAssertTrue(hero.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(app.staticTexts["calendar.countdown.timer"].exists)
        XCTAssertTrue(app.staticTexts["Coming Up This Week"].exists)
        XCTAssertTrue(app.buttons["calendar.release.sonarr:32"].exists)
        XCTAssertTrue(app.staticTexts["Ready to Watch"].exists)
        XCTAssertTrue(app.buttons["calendar.release.sonarr:33"].exists)
        hero.tap()
        XCTAssertTrue(app.navigationBars["Tomorrow Series"].waitForExistence(timeout: 8), app.debugDescription)
        app.navigationBars["Tomorrow Series"].buttons.firstMatch.tap()

        options.tap()
        app.buttons["Calendar Layout"].tap()
        app.buttons["Agenda"].tap()
        XCTAssertTrue(app.staticTexts["calendar.countdown.timer"].waitForNonExistence(timeout: 8))
    }

    @MainActor
    func testAgendaKeepsOneAuthorizedWindowForUpcomingAndRecentlyAired() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_CALENDAR_AGENDA_FIXTURE_URL"],
              URL(string: address)?.host == "127.0.0.1" else { throw XCTSkip("Run with the loopback calendar agenda fixture.") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO",
                               "-calendarDisplay", "agenda", "-calendarScope", "everything",
                               "-calendarSpoilerSafe", "NO", "-calendarIncludeUnmonitored", "NO"]
        app.launch()

        func tap(_ element: XCUIElement) {
            for _ in 0..<5 where !element.isHittable { app.swipeUp() }
            XCTAssertTrue(element.isHittable, app.debugDescription)
            element.tap()
        }

        for (field, value) in [(app.textFields["login.address"], address),
                               (app.textFields["login.username"], "viewer")] {
            tap(field)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"])
        let libraries = app.tabBars.buttons["Libraries"]
        XCTAssertTrue(libraries.waitForExistence(timeout: 12), app.debugDescription)
        let savePassword = app.sheets["Save Password?"].buttons["Not Now"]
        if savePassword.waitForExistence(timeout: 3) { savePassword.tap() }
        libraries.tap()

        let calendar = app.buttons["Release Calendar"]
        XCTAssertTrue(calendar.waitForExistence(timeout: 12), app.debugDescription)
        calendar.tap()

        let recentlyAired = app.buttons["Recently aired"]
        let upcoming = app.buttons["Upcoming"]
        func release(_ id: String) -> XCUIElement { app.buttons["calendar.release.\(id)"] }
        let today = release("sonarr:71")
        let future = release("radarr:72:digital")
        let recent = release("sonarr:73")
        let older = release("sonarr:74")
        let special = release("sonarr:77")
        XCTAssertTrue(today.waitForExistence(timeout: 14), app.debugDescription)
        XCTAssertTrue(upcoming.isSelected, app.debugDescription)
        XCTAssertTrue(future.exists, "Upcoming crosses the current month using the provider's advertised window.")
        XCTAssertLessThan(today.frame.minY, future.frame.minY)
        XCTAssertFalse(recent.exists)
        XCTAssertFalse(older.exists)
        XCTAssertFalse(release("sonarr:75").exists)
        XCTAssertFalse(special.exists)
        tap(app.buttons["calendar.options"])
        tap(app.buttons["Include Specials"])
        XCTAssertTrue(special.waitForExistence(timeout: 8), app.debugDescription)

        tap(recentlyAired)
        XCTAssertTrue(recent.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(recentlyAired.isSelected, app.debugDescription)
        XCTAssertTrue(older.exists, "Recently Aired crosses the current month.")
        XCTAssertLessThan(recent.frame.minY, older.frame.minY)
        XCTAssertFalse(today.exists)
        XCTAssertFalse(future.exists)
        XCTAssertFalse(release("sonarr:76").exists)

        tap(older)
        let details = app.navigationBars["Earlier Agenda Series"]
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Earlier Agenda Episode"].exists)
        details.buttons.firstMatch.tap()
        XCTAssertTrue(older.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(recentlyAired.isSelected, app.debugDescription)

        tap(upcoming)
        XCTAssertTrue(future.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(older.exists)
        XCTAssertTrue(special.exists, "The active release filter survives one Details round trip.")
    }

    @MainActor
    func testFeaturedIPhoneCountdownPlaysReadyAndOpensOnlyAuthorizedSeerrRequests() async throws {
        let env = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_COUNTDOWN_ACTIONS_"
        guard UIDevice.current.userInterfaceIdiom == .phone,
              let address = env[prefix + "URL"], let origin = URL(string: address), origin.host == "127.0.0.1",
              let user = env[prefix + "USER"], let password = env[prefix + "PASSWORD"],
              let key = env[prefix + "KEY"] else {
            throw XCTSkip("Run with the signed exact featured Countdown actions fixture.")
        }
        struct Receipt: Decodable {
            let held, heldReturned: Bool
            let transport: [Transport]
            let requests: [String]
            let writes, unscoped: Int

            struct Transport: Decodable {
                let event, phase: String
                let status: Int
            }
        }
        let app = XCUIApplication()
        continueAfterFailure = false
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        defer { app.terminate() }

        func tap(_ target: XCUIElement, towardsTop: Bool = false) {
            for attempt in 0..<8 where !target.isHittable {
                if (attempt < 4) == towardsTop { app.swipeDown() }
                else { app.swipeUp() }
            }
            XCTAssertTrue(target.isHittable, app.debugDescription)
            target.tap()
        }

        func fixture(_ action: String = "state") async throws -> Receipt {
            let url = origin.appending(path: "fixture/countdown-actions/" + action)
            var request = URLRequest(url: url)
            if action != "state" { request.httpMethod = "POST" }
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func waitForFixture(_ matches: (Receipt) -> Bool) async throws -> Receipt {
            for _ in 0..<30 {
                let current = try await fixture()
                if matches(current) { return current }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTFail("The expected verified Countdown fixture event did not arrive.")
            return try await fixture()
        }

        let calendar = app.navigationBars["Release Calendar"]
        let timer = app.staticTexts["calendar.countdown.timer"].firstMatch
        let play = app.buttons["calendar.countdown.play"].firstMatch
        let request = app.buttons["calendar.countdown.request"].firstMatch
        let refusal = app.staticTexts["calendar.countdown.request.unavailable"].firstMatch
        let options = app.buttons["calendar.options"].firstMatch

        func close(_ bar: XCUIElement) { tap(bar.buttons["BackButton"].firstMatch, towardsTop: true) }
        func row(_ id: String) -> XCUIElement { app.buttons["calendar.release." + id].firstMatch }

        func phase(_ name: String, release: String) async throws {
            _ = try await fixture(name)
            tap(options, towardsTop: true)
            tap(app.buttons["Include Unmonitored"].firstMatch)
            XCTAssertTrue(row(release).waitForExistence(timeout: 8), app.debugDescription)
        }

        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], user),
                               (app.secureTextFields["login.password"], password)] {
            tap(field)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"])
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)
        let passwordPrompt = app.sheets["Save Password?"].firstMatch
        let notNow = passwordPrompt.buttons["Not Now"].firstMatch
        if notNow.waitForExistence(timeout: 4) {
            tap(notNow)
            if !passwordPrompt.waitForNonExistence(timeout: 2), notNow.isHittable {
                notNow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            XCTAssertTrue(passwordPrompt.waitForNonExistence(timeout: 5), app.debugDescription)
        }
        chooseCountdownInSettings(app)
        selectCalendarTab("Home", in: app)
        tap(app.buttons["home.release-calendar"].firstMatch, towardsTop: true)

        XCTAssertTrue(row("radarr:1701:digital").waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(timer.exists)
        XCTAssertFalse(play.exists || request.exists)

        try await phase("ready", release: "radarr:841011:digital")
        XCTAssertFalse(timer.exists)
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(request.exists)
        tap(row("radarr:841011:digital"))
        let ordinary = app.navigationBars["Ready Exact Film"]
        XCTAssertTrue(ordinary.waitForExistence(timeout: 8), app.debugDescription)
        let before = try await fixture()
        XCTAssertTrue(before.transport.isEmpty, "Ordinary featured Details did not autoplay.")
        close(ordinary)
        tap(play)
        _ = try await waitForFixture { trace in
            trace.transport.contains { $0.event == "asset" } && trace.transport.contains { $0.event == "start" }
        }
        let playerClose = app.revealPlayerCloseControl()
        XCTAssertTrue(playerClose.waitForExistence(timeout: 8), app.debugDescription)
        playerClose.tap()
        _ = try await waitForFixture { $0.transport.contains { $0.event == "stop" } }
        XCTAssertTrue(calendar.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(row("radarr:841011:digital").exists)

        try await phase("stale-episode", release: "sonarr:1703")
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        _ = try await fixture("hold")
        tap(play)
        _ = try await waitForFixture(\.held)
        try await phase("seerr-film", release: "radarr:1704:digital")
        _ = try await fixture("release")
        _ = try await waitForFixture(\.heldReturned)
        XCTAssertFalse(play.exists)
        XCTAssertTrue(request.wait(for: \.isEnabled, toEqual: true, timeout: 8), app.debugDescription)
        tap(request)
        let film = app.navigationBars["Exact Seerr Countdown Film"]
        XCTAssertTrue(film.waitForExistence(timeout: 8), app.debugDescription)
        close(film)
        XCTAssertTrue(row("radarr:1704:digital").exists)

        try await phase("seerr-series", release: "sonarr:1705")
        tap(request)
        let series = app.navigationBars["Exact Seerr Countdown Series"]
        XCTAssertTrue(series.waitForExistence(timeout: 8), app.debugDescription)
        close(series)
        XCTAssertTrue(row("sonarr:1705").exists)

        try await phase("foreign", release: "sonarr:1706")
        tap(request)
        XCTAssertTrue(refusal.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(calendar.exists && row("sonarr:1706").exists)

        tap(options, towardsTop: true)
        tap(app.buttons["Calendar Settings"].firstMatch)
        let settings = app.navigationBars["Calendar Settings"]
        let requestPreference = app.switches["calendar.preferences.requests"].firstMatch
        for _ in 0..<5 where !requestPreference.isHittable { app.swipeUp() }
        XCTAssertEqual(requestPreference.value as? String, "1")
        let toggle = requestPreference.switches.firstMatch
        tap(toggle.exists ? toggle : requestPreference)
        XCTAssertEqual(requestPreference.value as? String, "0")
        tap(settings.buttons["Done"].firstMatch, towardsTop: true)
        try await phase("disabled", release: "sonarr:1707")
        XCTAssertFalse(request.exists || play.exists)
        let final = try await fixture()
        XCTAssertEqual(final.transport.filter { $0.event != "asset" }.map(\.event), ["negotiate", "start", "stop"])
        XCTAssertTrue(final.transport.allSatisfy { $0.phase == "ready" && (200..<300).contains($0.status) })
        XCTAssertTrue(final.requests.contains("seerr-film:/movie/1704"))
        XCTAssertTrue(final.requests.contains("seerr-series:/tv/2705"))
        XCTAssertTrue(final.requests.contains("foreign:/auth/me"))
        XCTAssertFalse(final.requests.contains("foreign:/tv/2706") || final.requests.contains("disabled:/tv/2707"))
        XCTAssertEqual(final.writes + final.unscoped, 0)
    }

    @MainActor
    func testFeaturedIPhoneCountdownSchedulesAndRemovesOnlyTheCurrentReleaseReminder() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard UIDevice.current.userInterfaceIdiom == .phone,
              let address = environment["MOONFIN_COUNTDOWN_REMINDERS_URL"],
              let origin = URL(string: address), origin.host == "127.0.0.1",
              let key = environment["MOONFIN_COUNTDOWN_REMINDERS_KEY"] else {
            throw XCTSkip("Run with the authorized iPhone Countdown reminder fixture.")
        }
        struct Receipt: Decodable {
            let held, heldReturned: Bool
            let viewer, peer: [String]
            let mutations, reminderReads: [Event]
            let playback, unexpected, unscoped: Int

            struct Event: Decodable {
                let owner: String
                let method: String?
                let key: String?
                let status: Int?
            }
        }
        let app = XCUIApplication()
        continueAfterFailure = false
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        defer { app.terminate() }

        func tap(_ element: XCUIElement) {
            for _ in 0..<6 where !element.isHittable { app.swipeUp() }
            XCTAssertTrue(element.isHittable, app.debugDescription)
            element.tap()
        }

        func fixture(_ action: String = "state") async throws -> Receipt {
            let endpoint = origin.appending(path: "fixture/countdown-reminders/" + action)
            var request = URLRequest(url: endpoint)
            if action != "state" { request.httpMethod = "POST" }
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func waitForFixture(_ matches: (Receipt) -> Bool) async throws {
            for _ in 0..<16 {
                if try await matches(fixture()) { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTFail("The expected companion request was not observed.")
        }

        func release(_ id: String) -> XCUIElement { app.buttons["calendar.release." + id].firstMatch }
        func bell(_ id: String) -> XCUIElement { app.buttons["calendar.countdown.reminder." + id].firstMatch }
        let calendar = app.navigationBars["Release Calendar"]
        let options = app.buttons["calendar.options"].firstMatch
        let timer = app.staticTexts["calendar.countdown.timer"].firstMatch

        func expectLabel(_ label: String, on control: XCUIElement) {
            let waiting = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == YES AND label == %@", label),
                                                    object: control)
            XCTAssertEqual(XCTWaiter.wait(for: [waiting], timeout: 8), .completed, app.debugDescription)
        }

        func changeFeed(_ phase: String, id: String) async throws {
            _ = try await fixture(phase)
            tap(options)
            tap(app.buttons["Include Unmonitored"].firstMatch)
            XCTAssertTrue(release(id).waitForExistence(timeout: 8), app.debugDescription)
        }

        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], "viewer")] {
            tap(field)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"])
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)
        chooseCountdownInSettings(app)
        selectCalendarTab("Home", in: app)
        tap(app.buttons["home.release-calendar"].firstMatch)
        XCTAssertTrue(calendar.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(timer.waitForExistence(timeout: 8))

        let movie = bell("radarr:701:digital")
        expectLabel("Remind me", on: movie)
        tap(movie)
        expectLabel("Remove Reminder", on: movie)
        XCTAssertFalse(app.alerts["Release Reminder"].exists, "Readback confirmed the accepted Movie reminder.")
        XCTAssertTrue(calendar.exists && release("radarr:701:digital").exists)
        tap(movie)
        expectLabel("Remind me", on: movie)

        try await changeFeed("episode", id: "sonarr:702")
        XCTAssertFalse(movie.exists)
        let episode = bell("sonarr:702")
        expectLabel("Remind me", on: episode)
        tap(episode)
        expectLabel("Remove Reminder", on: episode)
        tap(episode)
        expectLabel("Remind me", on: episode)
        XCTAssertTrue(calendar.exists && timer.exists)

        _ = try await fixture("hold")
        tap(episode)
        try await waitForFixture(\.held)
        try await changeFeed("ready", id: "radarr:704:digital")
        XCTAssertFalse(timer.exists)
        XCTAssertFalse(bell("radarr:704:digital").exists)
        _ = try await fixture("release")
        try await waitForFixture(\.heldReturned)
        XCTAssertFalse(episode.exists)
        XCTAssertFalse(app.alerts["Release Reminder"].exists)

        try await changeFeed("unkeyed", id: "sonarr:705")
        XCTAssertTrue(timer.waitForExistence(timeout: 8))
        XCTAssertFalse(bell("sonarr:705").exists)

        tap(options)
        tap(app.buttons["Calendar Settings"].firstMatch)
        let reminders = app.switches["calendar.preferences.reminders"].firstMatch
        for _ in 0..<5 where !reminders.isHittable { app.swipeUp() }
        XCTAssertEqual(reminders.value as? String, "1")
        let toggle = reminders.switches.firstMatch
        tap(toggle.exists ? toggle : reminders)
        XCTAssertEqual(reminders.value as? String, "0")
        tap(app.navigationBars["Calendar Settings"].buttons["Done"].firstMatch)
        let before = try await fixture()
        try await changeFeed("movie", id: "radarr:701:digital")
        XCTAssertTrue(timer.exists)
        XCTAssertFalse(movie.exists)

        let after = try await fixture()
        XCTAssertEqual(after.mutations.compactMap(\.method), ["POST", "DELETE", "POST", "DELETE"])
        XCTAssertEqual(after.mutations.compactMap(\.key), ["movie:701", "movie:701", "episode:702:2:3", "episode:702:2:3"])
        XCTAssertEqual(after.mutations.compactMap(\.status), [503, 204, 200, 204])
        XCTAssertTrue(after.mutations.allSatisfy { $0.owner == "viewer" })
        XCTAssertEqual(after.reminderReads.count, before.reminderReads.count)
        XCTAssertEqual(after.viewer, ["movie:703"])
        XCTAssertEqual(after.peer, ["episode:702:2:3"])
        XCTAssertEqual(after.playback + after.unexpected + after.unscoped, 0)
    }

    @MainActor
    func testAgendaBellsConfirmExactMovieAndEpisodeRemindersWithoutOpeningDetails() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_CALENDAR_AGENDA_REMINDERS_URL"],
              URL(string: address)?.host == "127.0.0.1" else {
            throw XCTSkip("Run with the loopback Jellyfin Calendar Agenda reminders fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO",
                               "-calendarDisplay", "agenda", "-calendarScope", "everything",
                               "-calendarSpoilerSafe", "NO", "-calendarIncludeUnmonitored", "NO"]
        app.launch()

        func tap(_ element: XCUIElement) {
            for _ in 0..<5 where !element.isHittable { app.swipeUp() }
            XCTAssertTrue(element.isHittable, app.debugDescription)
            element.tap()
        }
        func expectLabel(_ label: String, on button: XCUIElement) {
            let result = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == YES AND label == %@", label),
                                                   object: button)
            XCTAssertEqual(XCTWaiter.wait(for: [result], timeout: 8), .completed, app.debugDescription)
        }

        for (field, value) in [(app.textFields["login.address"], address),
                               (app.textFields["login.username"], "viewer")] {
            tap(field)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"])
        let libraries = app.tabBars.buttons["Libraries"]
        XCTAssertTrue(libraries.waitForExistence(timeout: 12), app.debugDescription)
        let savePassword = app.sheets["Save Password?"].buttons["Not Now"]
        if savePassword.waitForExistence(timeout: 3) { savePassword.tap() }
        libraries.tap()
        let calendar = app.buttons["Release Calendar"]
        XCTAssertTrue(calendar.waitForExistence(timeout: 12), app.debugDescription)
        calendar.tap()

        func bell(_ id: String) -> XCUIElement { app.buttons["calendar.agenda.reminder.\(id)"].firstMatch }
        func row(_ id: String) -> XCUIElement { app.buttons["calendar.release.\(id)"].firstMatch }
        let episode = bell("sonarr:71")
        let movie = bell("radarr:72:digital")
        let recent = bell("sonarr:73")
        expectLabel("Remind me", on: episode)
        expectLabel("Remove Reminder", on: movie)
        XCTAssertTrue(row("sonarr:78").exists && row("sonarr:79").exists, app.debugDescription)
        XCTAssertFalse(bell("sonarr:78").exists, "An episode already playable in Jellyfin has no inline reminder.")
        XCTAssertFalse(bell("sonarr:79").exists, "An episode missing its exact reminder key has no inline reminder.")

        tap(episode)
        expectLabel("Remove Reminder", on: episode)
        XCTAssertTrue(app.navigationBars["Release Calendar"].exists)
        XCTAssertFalse(app.alerts["Release Reminder"].exists, "The accepted Episode state was confirmed after the interrupted response.")
        expectLabel("Remove Reminder", on: movie)

        tap(row("sonarr:71"))
        let detail = app.navigationBars["Agenda Reminder Episode"]
        XCTAssertTrue(detail.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["Remove Reminder"].waitForExistence(timeout: 8), app.debugDescription)
        detail.buttons.firstMatch.tap()
        expectLabel("Remove Reminder", on: episode)

        tap(movie)
        expectLabel("Remind me", on: movie)
        XCTAssertTrue(app.navigationBars["Release Calendar"].exists)
        expectLabel("Remove Reminder", on: episode)

        tap(app.buttons["Recently aired"])
        expectLabel("Remind me", on: recent)
        tap(recent)
        let failure = app.alerts["Release Reminder"]
        XCTAssertTrue(failure.waitForExistence(timeout: 8), app.debugDescription)
        failure.buttons["OK"].tap()
        expectLabel("Remind me", on: recent)

        tap(app.buttons["calendar.options"])
        tap(app.buttons["Calendar Settings"])
        let settings = app.navigationBars["Calendar Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8), app.debugDescription)
        let toggle = app.switches["calendar.preferences.reminders"].firstMatch
        for _ in 0..<5 where !toggle.isHittable { app.swipeUp() }
        XCTAssertTrue(toggle.isHittable, app.debugDescription)
        XCTAssertEqual(toggle.value as? String, "1")
        let control = toggle.switches.firstMatch
        tap(control.exists ? control : toggle)
        XCTAssertEqual(toggle.value as? String, "0")
        settings.buttons["Done"].tap()
        XCTAssertTrue(row("sonarr:73").waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(recent.waitForNonExistence(timeout: 8))
    }

}
#elseif os(tvOS)
final class ReleaseCalendarCountdownUITests: XCTestCase {
    // The Flutter TV header keeps both periods and the full calendar on the same remote row.
    @MainActor
    func testSiriRemoteAgendaPeriodsReturnToTheExactReleaseAndKeepMonthGridSeparate() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_CALENDAR_AGENDA_FIXTURE_URL"],
              URL(string: address)?.host == "127.0.0.1" else { throw XCTSkip("Run with the TV Agenda fixture and seed.") }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-calendarScope", "everything", "-calendarSpoilerSafe", "NO",
                               "-calendarIncludeUnmonitored", "NO"]
        app.launch()
        defer { app.terminate() }

        func focused(_ element: XCUIElement) -> Bool {
            guard element.exists, element.frame.intersects(app.frame) else { return false }
            if element.hasFocus || element.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus) {
                return true
            }
            let cell = app.cells.containing(element.elementType, identifier: element.identifier).firstMatch
            return cell.exists && (cell.hasFocus || cell.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func expectFocus(_ element: XCUIElement) {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(element) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 6), .completed, app.debugDescription)
        }
        func move(_ direction: XCUIRemote.Button, toward element: XCUIElement, limit: Int = 7) {
            for _ in 0..<limit where !focused(element) { remote.press(direction) }
            expectFocus(element)
        }

        let tabs = app.tabBars.buttons
        let libraries = tabs["Libraries"].firstMatch
        XCTAssertTrue(libraries.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<8 where !tabs.allElementsBoundByIndex.contains(where: focused) { remote.press(.up) }
        move(.right, toward: libraries)
        let calendarRoute = app.buttons["catalog.release-calendar"].firstMatch
        if !calendarRoute.waitForExistence(timeout: 2) { remote.press(.select) }
        XCTAssertTrue(calendarRoute.waitForExistence(timeout: 12), app.debugDescription)
        move(.down, toward: app.cells["Release Calendar"].firstMatch, limit: 12)
        remote.press(.select)

        let upcoming = app.buttons["Upcoming"].firstMatch
        let recent = app.buttons["Recently aired"].firstMatch
        let fullCalendar = app.buttons["calendar.agenda.full"].firstMatch
        func release(_ id: String) -> XCUIElement { app.buttons["calendar.release.\(id)"].firstMatch }
        let today = release("sonarr:71")
        let future = release("radarr:72:digital")
        let yesterday = release("sonarr:73")
        let older = release("sonarr:74")
        let weekday = app.staticTexts["calendar.weekday.0"].firstMatch

        XCTAssertTrue(today.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(upcoming.exists && recent.exists && fullCalendar.exists, app.debugDescription)
        XCTAssertTrue(future.exists, "Upcoming includes an authorized release from a later month.")
        XCTAssertLessThan(today.frame.minY, future.frame.minY)
        XCTAssertFalse(older.exists)
        XCTAssertFalse(weekday.exists)
        move(.up, toward: upcoming)
        move(.right, toward: recent, limit: 1)
        remote.press(.select)
        XCTAssertTrue(yesterday.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(older.exists, "Recently aired includes an authorized episode from an earlier month.")
        XCTAssertLessThan(yesterday.frame.minY, older.frame.minY)
        XCTAssertFalse(today.exists)
        XCTAssertFalse(future.exists)

        move(.down, toward: older)
        remote.press(.select)
        XCTAssertTrue(app.navigationBars["Earlier Agenda Series"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Earlier Agenda Episode"].exists)
        expectFocus(app.buttons["calendar.agenda.details.back"].firstMatch)
        remote.press(.menu)
        XCTAssertTrue(older.waitForExistence(timeout: 8), app.debugDescription)
        expectFocus(older)
        XCTAssertFalse(today.exists)
        remote.press(.up)
        expectFocus(yesterday)

        move(.up, toward: recent)
        move(.right, toward: fullCalendar, limit: 2)
        remote.press(.select)
        XCTAssertTrue(weekday.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(recent.exists)
        XCTAssertFalse(older.exists)
        XCTAssertTrue(today.exists, "The separate grid opens with the local current day selected.")
        remote.press(.menu)
        XCTAssertTrue(older.waitForExistence(timeout: 8), app.debugDescription)
        expectFocus(fullCalendar)
        XCTAssertFalse(weekday.exists)
        move(.left, toward: upcoming, limit: 2)
        remote.press(.select)
        XCTAssertTrue(future.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(older.exists)
    }

    // The pinned Calendar Settings retains the viewer’s selected libraries across every layout.
    @MainActor
    func testSiriRemoteCalendarLibrariesPersistAcrossLayoutsAndReopening() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_TV_CALENDAR_LIBRARIES"] == "1",
              let address = environment["MOONFIN_CALENDAR_AGENDA_FIXTURE_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1" else { throw XCTSkip("Run with the signed TV Calendar library fixture and seed.") }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let arguments = ["-calendarScope", "everything", "-calendarSpoilerSafe", "NO", "-calendarIncludeUnmonitored", "NO"]
        app.launchArguments = arguments
        app.launch()
        defer { app.terminate() }

        func focused(_ element: XCUIElement) -> Bool {
            guard element.exists, element.frame.intersects(app.frame) else { return false }
            if element.hasFocus || element.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus) {
                return true
            }
            let cell = app.cells.containing(element.elementType, identifier: element.identifier).firstMatch
            return cell.exists && (cell.hasFocus || cell.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func expectFocus(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(element) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 6), .completed, app.debugDescription, file: file, line: line)
        }
        func move(_ direction: XCUIRemote.Button, toward element: XCUIElement, limit: Int = 12) {
            for _ in 0..<limit where !focused(element) { remote.press(direction) }
            expectFocus(element)
        }
        let tabs = app.tabBars.buttons
        func selectTab(_ name: String, direction: XCUIRemote.Button, opened: XCUIElement) {
            let tab = tabs[name].firstMatch
            XCTAssertTrue(tab.waitForExistence(timeout: 12), app.debugDescription)
            for _ in 0..<12 where !tabs.allElementsBoundByIndex.contains(where: focused) { remote.press(.up) }
            move(direction, toward: tab)
            if !opened.waitForExistence(timeout: 2) { remote.press(.select) }
            XCTAssertTrue(opened.waitForExistence(timeout: 12), app.debugDescription)
        }
        func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        func release(_ id: String) -> XCUIElement { app.buttons["calendar.release.\(id)"].firstMatch }
        let route = app.buttons["catalog.release-calendar"].firstMatch
        let settingsRoute = element("settings.release-calendar")
        let settingsPicker = element("calendar.preferences.libraries")
        let shows = element("calendar.preferences.library.shows")
        let all = app.buttons["All Libraries"].firstMatch
        let episode = release("sonarr:603")
        let film = release("radarr:601:digital")
        let unassigned = release("radarr:602:digital")
        let fullCalendar = app.buttons["calendar.agenda.full"].firstMatch
        let weekday = app.staticTexts["calendar.weekday.0"].firstMatch
        let timer = app.staticTexts["calendar.countdown.timer"].firstMatch

        func reopenHome(countdown: Bool = false) {
            app.terminate()
            app.launchArguments = arguments + (countdown ? ["-calendarDisplay", "countdown"] : [])
            app.launch()
        }
        func openCalendar() {
            selectTab("Libraries", direction: .right, opened: route)
            move(.down, toward: app.cells["Release Calendar"].firstMatch)
            remote.press(.select)
            XCTAssertTrue(app.navigationBars["Release Calendar"].waitForExistence(timeout: 8), app.debugDescription)
        }
        func openLibrarySettings() {
            selectTab("Settings", direction: .right, opened: settingsRoute)
            move(.down, toward: settingsRoute)
            remote.press(.select)
            XCTAssertTrue(settingsPicker.waitForExistence(timeout: 8), app.debugDescription)
            move(.down, toward: settingsPicker)
            remote.press(.select)
            XCTAssertTrue(shows.waitForExistence(timeout: 8), app.debugDescription)
        }
        func expectShowsOnly() {
            XCTAssertTrue(episode.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(film.exists || unassigned.exists, app.debugDescription)
        }
        func expectAll() {
            XCTAssertTrue(episode.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(film.exists && unassigned.exists, app.debugDescription)
        }

        if environment["MOONFIN_TV_CALENDAR_LIBRARIES_RESUME"] != "1" {
            openCalendar()
            expectAll()
            remote.press(.menu)
            XCTAssertTrue(route.waitForExistence(timeout: 8), app.debugDescription)
            openLibrarySettings()
            XCTAssertTrue(all.exists && element("calendar.preferences.library.films").exists
                          && element("calendar.preferences.library.mixed").exists
                          && element("calendar.preferences.library.archive").exists)
            XCTAssertFalse(element("calendar.preferences.library.music").exists)
            XCTAssertFalse(element("calendar.preferences.library.denied").exists)
            move(.down, toward: shows)
            remote.press(.select)
            remote.press(.menu)
            XCTAssertTrue(settingsPicker.waitForExistence(timeout: 8), app.debugDescription)
            remote.press(.menu)
            XCTAssertTrue(settingsRoute.waitForExistence(timeout: 8), app.debugDescription)

            reopenHome()
            openCalendar()
            expectShowsOnly()
            move(.down, toward: episode)
            remote.press(.select)
            XCTAssertTrue(app.navigationBars["Authorized Calendar Series"].waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(app.staticTexts["Exact Series Episode"].exists)
            remote.press(.menu)
            expectFocus(episode)
            move(.up, toward: app.buttons["Upcoming"].firstMatch)
            move(.right, toward: fullCalendar, limit: 2)
            remote.press(.select)
            XCTAssertTrue(weekday.waitForExistence(timeout: 8), app.debugDescription)
            expectShowsOnly()
            remote.press(.menu)
            expectFocus(fullCalendar)
        }

        reopenHome(countdown: true)
        openCalendar()
        XCTAssertTrue(timer.waitForExistence(timeout: 8), app.debugDescription)
        expectShowsOnly()
        remote.press(.menu)
        XCTAssertTrue(route.waitForExistence(timeout: 8), app.debugDescription)

        reopenHome()
        openLibrarySettings()
        move(.down, toward: app.cells["All Libraries"].firstMatch)
        remote.press(.select)
        remote.press(.menu)
        XCTAssertTrue(settingsPicker.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        reopenHome(countdown: true)
        openCalendar()
        XCTAssertTrue(timer.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(film.waitForExistence(timeout: 8) && unassigned.exists, app.debugDescription)
    }

    @MainActor
    func testSiriRemoteAgendaGoToSeriesUsesOnlyTheAuthorizedParentAndRestoresItsRelease() async throws {
        struct ParentRead: Decodable {
            let item: String
            let status: Int
            let authorized: Bool
        }
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_TV_CALENDAR_AGENDA_SERIES"] == "1",
              let origin = environment["MOONFIN_CALENDAR_AGENDA_FIXTURE_URL"].flatMap(URL.init(string:)),
              origin.host == "127.0.0.1" else {
            throw XCTSkip("Run with the signed TV Calendar Agenda Series fixture and seed.")
        }

        func parentReads() async throws -> [ParentRead] {
            var request = URLRequest(url: origin.appending(path: "fixture/agenda-series"))
            request.setValue("calendar-agenda-series-proof", forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode([ParentRead].self, from: data)
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-calendarScope", "everything", "-calendarSpoilerSafe", "NO"]
        app.launch()
        defer { app.terminate() }

        func focused(_ element: XCUIElement) -> Bool {
            guard element.exists, element.frame.intersects(app.frame) else { return false }
            if element.hasFocus || element.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus) {
                return true
            }
            let cell = app.cells.containing(element.elementType, identifier: element.identifier).firstMatch
            return cell.exists && (cell.hasFocus || cell.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func expectFocus(_ element: XCUIElement) {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(element) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 6), .completed, app.debugDescription)
        }
        func move(_ direction: XCUIRemote.Button, toward element: XCUIElement, limit: Int = 7) {
            for _ in 0..<limit where !focused(element) { remote.press(direction) }
            expectFocus(element)
        }

        let tabs = app.tabBars.buttons
        let libraries = tabs["Libraries"].firstMatch
        XCTAssertTrue(libraries.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<8 where !tabs.allElementsBoundByIndex.contains(where: focused) { remote.press(.up) }
        move(.right, toward: libraries)
        let calendarRoute = app.buttons["catalog.release-calendar"].firstMatch
        if !calendarRoute.waitForExistence(timeout: 2) { remote.press(.select) }
        XCTAssertTrue(calendarRoute.waitForExistence(timeout: 12), app.debugDescription)
        move(.down, toward: app.cells["Release Calendar"].firstMatch, limit: 12)
        remote.press(.select)

        let episode = app.buttons["calendar.release.sonarr:81"].firstMatch
        let denied = app.buttons["calendar.release.sonarr:82"].firstMatch
        let mistyped = app.buttons["calendar.release.sonarr:83"].firstMatch
        let action = app.descendants(matching: .any)["Go to Series"].firstMatch
        let choice = app.cells.containing(NSPredicate(format: "label == %@", "Go to Series")).firstMatch
        func openMenu(on row: XCUIElement) {
            expectFocus(row)
            remote.press(.select, forDuration: 1)
            XCTAssertTrue(action.waitForExistence(timeout: 8), app.debugDescription)
            move(.down, toward: choice)
        }

        XCTAssertTrue(episode.waitForExistence(timeout: 12), app.debugDescription)
        move(.down, toward: episode)
        openMenu(on: episode)
        let menuReads = try await parentReads()
        XCTAssertTrue(menuReads.isEmpty)
        remote.press(.menu)
        XCTAssertTrue(action.waitForNonExistence(timeout: 8), app.debugDescription)
        expectFocus(episode)
        let dismissedReads = try await parentReads()
        XCTAssertTrue(dismissedReads.isEmpty)

        openMenu(on: episode)
        remote.press(.select)
        let synopsis = app.staticTexts["Exact authorized Agenda Series synopsis"].firstMatch
        XCTAssertTrue(synopsis.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(app.navigationBars["A Agenda Episode Release"].exists)
        let selectedReads = try await parentReads()
        XCTAssertFalse(selectedReads.isEmpty)
        XCTAssertTrue(selectedReads.allSatisfy { $0.item == "agenda-series" && $0.status == 200 && $0.authorized })
        remote.press(.menu)
        XCTAssertTrue(episode.waitForExistence(timeout: 8), app.debugDescription)
        expectFocus(episode)

        remote.press(.select)
        XCTAssertTrue(app.navigationBars["A Agenda Episode Release"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Exact release episode summary"].exists)
        remote.press(.menu)
        XCTAssertTrue(episode.waitForExistence(timeout: 8), app.debugDescription)
        expectFocus(episode)

        for (row, parent, status) in [(denied, "agenda-denied", 403), (mistyped, "agenda-wrong-kind", 200)] {
            move(.down, toward: row)
            openMenu(on: row)
            remote.press(.select)
            let failure = row.staticTexts["calendar.agenda.series.unavailable"].firstMatch
            XCTAssertTrue(failure.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(failure.label, "Series not found")
            let reads = try await parentReads()
            XCTAssertEqual(reads.filter { $0.item == parent }.count, 1)
            XCTAssertEqual(reads.last?.item, parent)
            XCTAssertEqual(reads.last?.status, status)
            XCTAssertTrue(reads.last?.authorized == true)
            XCTAssertFalse(app.staticTexts["Wrong response type decoy"].exists)
            expectFocus(row)
        }
    }
}
#endif
