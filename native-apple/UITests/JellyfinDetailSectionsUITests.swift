#if os(iOS)
import XCTest

final class JellyfinDetailSectionsUITests: XCTestCase {
    @MainActor
    func testStockJellyfinLocalIssueUsesExactMovieAndEpisodeAuthorityWithOneOwnedReceipt() async throws {
        let env = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_JELLYFIN_LOCAL_ISSUE_"
        guard let address = env[prefix + "URL"], let origin = URL(string: address), origin.host == "127.0.0.1",
              let username = env[prefix + "USER"], let password = env[prefix + "PASSWORD"],
              let key = env[prefix + "KEY"], let stockData = env[prefix + "STOCK"]?.data(using: .utf8) else {
            throw XCTSkip("Run the stock Jellyfin and explicit Seerr local Details issue fixture.")
        }
        struct Stock: Decodable { let movies, shows, movie, pending, series, season, episode: String }
        struct Trace: Decodable {
            let reads: [String]
            let reports: [[String: String]]
            let wrongViewer: Int
            let transport, writes: [String]
        }
        let stock = try JSONDecoder().decode(Stock.self, from: stockData)
        let app = XCUIApplication()
        continueAfterFailure = false
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        defer { app.terminate() }

        let report = app.buttons["detail.jellyfin.report-issue"]
        let form = app.navigationBars["Report an Issue"]
        let send = app.buttons["seerr.issue.reportSend"]
        let message = app.descendants(matching: .any)["seerr.issue.reportMessage"].firstMatch
        func card(_ id: String) -> XCUIElement { app.buttons["catalog.item.\(id)"].firstMatch }
        func currentTitle(_ name: String) -> XCUIElement {
            app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "detail.style.", name))
                .firstMatch
        }
        func tap(_ element: XCUIElement) {
            for _ in 0..<7 where !element.isHittable { app.swipeUp() }
            for _ in 0..<7 where !element.isHittable { app.swipeDown() }
            XCTAssertTrue(element.isHittable, app.debugDescription)
            element.tap()
        }
        func tabLibraries() {
            let target = app.tabBars.buttons["Libraries"].firstMatch
            let collapsed = app.tabBars.buttons.matching(NSPredicate(format: "value CONTAINS %@", "Collapsed")).firstMatch
            for _ in 0..<5 where !target.isHittable {
                if collapsed.exists, collapsed.isHittable { collapsed.tap() }
                else { app.swipeDown() }
            }
            tap(target)
        }
        func openLibrary(_ id: String, _ name: String) {
            tap(app.descendants(matching: .any)["catalog.library.\(id)"].firstMatch)
            XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 8), app.debugDescription)
        }
        func back() { tap(app.navigationBars.buttons["BackButton"].firstMatch) }
        func readTrace(_ action: String = "state", waitFor condition: (Trace) -> Bool = { _ in true }) async throws -> Trace {
            var request = URLRequest(url: origin.appending(path: "fixture/local-issue/\(action)"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            if action != "state" { request.httpMethod = "POST" }
            for _ in 0..<32 {
                let (bytes, response) = try await URLSession.shared.data(for: request)
                XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
                let trace = try JSONDecoder().decode(Trace.self, from: bytes)
                if condition(trace) { return trace }
                try await Task.sleep(for: .milliseconds(250))
            }
            throw NSError(domain: "Local Jellyfin issue fixture", code: 1)
        }
        func openForm() {
            XCTAssertTrue(report.waitForExistence(timeout: 8), app.debugDescription)
            tap(report)
            XCTAssertTrue(form.waitForExistence(timeout: 8), app.debugDescription)
        }
        func cancelForm() {
            tap(form.buttons["Cancel"].firstMatch)
            XCTAssertTrue(form.waitForNonExistence(timeout: 5), app.debugDescription)
        }
        func picker(_ id: String, includes value: String) {
            let target = app.descendants(matching: .any)[id].firstMatch
            XCTAssertTrue(target.waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertTrue([target.label, target.value as? String ?? ""].joined(separator: " ").contains(value), app.debugDescription)
        }

        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], username),
                               (app.secureTextFields["login.password"], password)] {
            tap(field)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"])
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)
        let prompt = app.sheets["Save Password?"].firstMatch
        let notNow = prompt.buttons["Not Now"].firstMatch
        if notNow.waitForExistence(timeout: 3) {
            notNow.tap()
            if !prompt.waitForNonExistence(timeout: 2), notNow.isHittable {
                notNow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            XCTAssertTrue(prompt.waitForNonExistence(timeout: 5), app.debugDescription)
        }

        tabLibraries()
        openLibrary(stock.movies, "Harbor Films")
        tap(card(stock.movie))
        XCTAssertTrue(currentTitle("Harbor Lantern").waitForExistence(timeout: 8), app.debugDescription)
        openForm()
        XCTAssertTrue(app.staticTexts["Harbor Lantern"].exists)
        XCTAssertFalse(app.buttons["seerr.issue.season"].exists)
        cancelForm()
        XCTAssertTrue(currentTitle("Harbor Lantern").exists)
        let movieCancel = try await readTrace()
        XCTAssertTrue(movieCancel.reports.isEmpty)
        back()

        tap(card(stock.pending))
        XCTAssertTrue(currentTitle("Harbor Neighbor").waitForExistence(timeout: 8), app.debugDescription)
        _ = try await readTrace(waitFor: { $0.reads.contains("/movie/841013") })
        XCTAssertFalse(report.exists)
        back()
        back()

        openLibrary(stock.shows, "Harbor Shows")
        tap(card(stock.series))
        XCTAssertTrue(currentTitle("Harbor Series").waitForExistence(timeout: 8), app.debugDescription)
        openForm()
        picker("seerr.issue.season", includes: "All Seasons")
        cancelForm()
        tap(card(stock.season))
        XCTAssertTrue(currentTitle("Season 2").waitForExistence(timeout: 8), app.debugDescription)
        openForm()
        picker("seerr.issue.season", includes: "Season 2")
        picker("seerr.issue.episode", includes: "All Episodes")
        cancelForm()
        tap(card(stock.episode))
        XCTAssertTrue(currentTitle("Third Harbor Episode").waitForExistence(timeout: 8), app.debugDescription)

        openForm()
        picker("seerr.issue.season", includes: "Season 2")
        picker("seerr.issue.episode", includes: "Episode 3")
        tap(message)
        message.typeText("  Picture skips on this episode.  ")
        _ = try await readTrace("revoke")
        tap(send)
        XCTAssertTrue(app.staticTexts["Issue Reporting Unavailable"].waitForExistence(timeout: 8), app.debugDescription)
        let refused = try await readTrace()
        XCTAssertTrue(refused.reports.isEmpty)
        _ = try await readTrace("restore")
        tap(send)
        XCTAssertTrue(form.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["detail.jellyfin.issue-reported"].firstMatch.waitForExistence(timeout: 8),
                      app.debugDescription)
        back()
        XCTAssertTrue(currentTitle("Season 2").waitForExistence(timeout: 8), app.debugDescription)

        let final = try await readTrace()
        XCTAssertEqual(final.reports, [["mediaId": "881012", "issueType": "1", "message": "Picture skips on this episode.",
                                       "problemSeason": "2", "problemEpisode": "3"]])
        XCTAssertTrue(final.reads.contains("/issue/131"))
        XCTAssertEqual(final.wrongViewer, 0)
        XCTAssertTrue(final.writes.isEmpty && final.transport.isEmpty)
    }

    @MainActor
    func testStockJellyfinLocalWatchlistChangesOnlyExactTitlesAndVerifiesAnUncertainWrite() async throws {
        let env = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_JELLYFIN_LOCAL_WATCHLIST_"
        guard let address = env[prefix + "URL"], let origin = URL(string: address), origin.host == "127.0.0.1",
              let username = env[prefix + "USER"], let password = env[prefix + "PASSWORD"],
              let key = env[prefix + "KEY"], let stockData = env[prefix + "STOCK"]?.data(using: .utf8) else {
            throw XCTSkip("Run the stock Jellyfin and explicit Seerr Watchlist fixture.")
        }
        struct Stock: Decodable {
            struct MediaIDs: Decodable { let movie, series: Int }
            let movies, shows, movie, pending, series, season, episode: String
            let tmdb: MediaIDs
        }
        struct Trace: Decodable {
            let reads, watchlistMutations, watchlistMembership, transport, writes: [String]
            let refusedReadbacks, wrongViewer: Int
        }
        let stock = try JSONDecoder().decode(Stock.self, from: stockData)
        let app = XCUIApplication()
        continueAfterFailure = false
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        defer { app.terminate() }

        let watchlist = app.buttons["detail.jellyfin.seerr-watchlist"].firstMatch
        let verify = app.buttons["detail.jellyfin.seerr-watchlist.verify"].firstMatch
        let report = app.buttons["detail.jellyfin.report-issue"].firstMatch
        func card(_ id: String) -> XCUIElement { app.buttons["catalog.item.\(id)"].firstMatch }
        func title(_ value: String) -> XCUIElement {
            app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
                                                 "detail.style.", value)).firstMatch
        }
        func tap(_ element: XCUIElement) {
            for _ in 0..<7 where !element.isHittable { app.swipeUp() }
            for _ in 0..<7 where !element.isHittable { app.swipeDown() }
            XCTAssertTrue(element.isHittable, app.debugDescription)
            element.tap()
        }
        func expectAction(_ label: String) {
            let exact = app.buttons.matching(identifier: "detail.jellyfin.seerr-watchlist")
                .matching(NSPredicate(format: "label == %@", label)).firstMatch
            XCTAssertTrue(exact.waitForExistence(timeout: 10), app.debugDescription)
        }
        func openLibrary(_ id: String, _ name: String) {
            tap(app.descendants(matching: .any)["catalog.library.\(id)"].firstMatch)
            XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 8), app.debugDescription)
        }
        func back() { tap(app.navigationBars.buttons["BackButton"].firstMatch) }
        func readTrace() async throws -> Trace {
            var request = URLRequest(url: origin.appending(path: "fixture/local-issue/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (bytes, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Trace.self, from: bytes)
        }

        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], username),
                               (app.secureTextFields["login.password"], password)] {
            tap(field)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"])
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)
        let notNow = app.sheets["Save Password?"].firstMatch.buttons["Not Now"].firstMatch
        if notNow.waitForExistence(timeout: 3) { tap(notNow) }
        let libraries = app.tabBars.buttons["Libraries"].firstMatch
        let collapsed = app.tabBars.buttons.matching(NSPredicate(format: "value CONTAINS %@", "Collapsed")).firstMatch
        if !libraries.isHittable, collapsed.isHittable { collapsed.tap() }
        tap(libraries)

        openLibrary(stock.movies, "Harbor Films")
        tap(card(stock.movie))
        XCTAssertTrue(title("Harbor Lantern").waitForExistence(timeout: 8))
        expectAction("Add to Watchlist")
        XCTAssertFalse(report.exists, "The viewer can use their Watchlist without issue permission.")
        tap(watchlist)
        expectAction("Remove from Watchlist")
        tap(watchlist)
        expectAction("Add to Watchlist")
        back()
        XCTAssertTrue(app.navigationBars["Harbor Films"].exists)

        tap(card(stock.pending))
        XCTAssertTrue(title("Harbor Neighbor").waitForExistence(timeout: 8))
        for _ in 0..<32 {
            if try await readTrace().reads.contains("/movie/841013") { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        let refused = try await readTrace()
        XCTAssertTrue(refused.reads.contains("/movie/841013"))
        XCTAssertFalse(watchlist.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertEqual(refused.watchlistMutations, ["POST movie/\(stock.tmdb.movie)", "DELETE movie/\(stock.tmdb.movie)"])
        back()
        back()

        openLibrary(stock.shows, "Harbor Shows")
        tap(card(stock.series))
        XCTAssertTrue(title("Harbor Series").waitForExistence(timeout: 8))
        expectAction("Add to Watchlist")
        tap(card(stock.season))
        XCTAssertTrue(title("Season 2").waitForExistence(timeout: 8))
        expectAction("Add to Watchlist")
        tap(card(stock.episode))
        XCTAssertTrue(title("Third Harbor Episode").waitForExistence(timeout: 8))
        expectAction("Add to Watchlist")
        tap(watchlist)
        XCTAssertTrue(verify.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<40 {
            if verify.isEnabled { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(verify.isEnabled, app.debugDescription)
        XCTAssertFalse(watchlist.exists)
        let uncertain = try await readTrace()
        XCTAssertEqual(uncertain.refusedReadbacks, 1)
        XCTAssertEqual(uncertain.watchlistMembership, ["tv/\(stock.tmdb.series)"])
        tap(verify)
        expectAction("Remove from Watchlist")
        XCTAssertFalse(verify.exists)
        back()
        XCTAssertTrue(title("Season 2").waitForExistence(timeout: 8))
        expectAction("Remove from Watchlist")
        back()
        XCTAssertTrue(title("Harbor Series").waitForExistence(timeout: 8))
        expectAction("Remove from Watchlist")

        let observed = try await readTrace()
        XCTAssertEqual(observed.watchlistMutations, ["POST movie/\(stock.tmdb.movie)", "DELETE movie/\(stock.tmdb.movie)",
                                                "POST tv/\(stock.tmdb.series)"])
        XCTAssertEqual(observed.watchlistMembership, ["tv/\(stock.tmdb.series)"])
        XCTAssertEqual(observed.wrongViewer, 0)
        XCTAssertTrue(observed.transport.isEmpty && observed.writes.isEmpty)
    }

    @MainActor
    func testStockJellyfinLocalSeriesRequestsOnlyTheChosenUncoveredSeasonAndVerifiesOnce() async throws {
        let env = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_JELLYFIN_LOCAL_SERIES_REQUEST_"
        guard let address = env[prefix + "URL"], let origin = URL(string: address), origin.host == "127.0.0.1",
              let username = env[prefix + "USER"], let password = env[prefix + "PASSWORD"],
              let key = env[prefix + "KEY"], let stockData = env[prefix + "STOCK"]?.data(using: .utf8) else {
            throw XCTSkip("Run the stock Jellyfin and explicit Seerr Series Request fixture.")
        }
        struct Stock: Decodable {
            struct MediaIDs: Decodable { let series: Int }
            let shows, series: String
            let tmdb: MediaIDs
        }
        struct Trace: Decodable {
            struct Request: Decodable, Equatable {
                let mediaId: Int; let mediaType: String; let is4k: Bool; let seasons: [Int]
            }
            let seriesWrites: [Request]
            let quotaReads: [Int]
            let seriesReadbacks: [Int]
            let refusedSeriesReadbacks, wrongViewer: Int
            let transport, writes: [String]
        }
        let stock = try JSONDecoder().decode(Stock.self, from: stockData)
        let app = XCUIApplication()
        continueAfterFailure = false
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        defer { app.terminate() }

        func tap(_ element: XCUIElement) {
            for _ in 0..<7 where !element.isHittable { app.swipeUp() }
            for _ in 0..<7 where !element.isHittable { app.swipeDown() }
            XCTAssertTrue(element.isHittable, app.debugDescription)
            element.tap()
        }
        func trace(_ action: String = "state") async throws -> Trace {
            var request = URLRequest(url: origin.appending(path: "fixture/local-issue/" + action))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            if action != "state" { request.httpMethod = "POST" }
            let (bytes, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Trace.self, from: bytes)
        }
        let hd = app.buttons["detail.jellyfin.series-request.hd"].firstMatch
        let ultra = app.buttons["detail.jellyfin.series-request.4k"].firstMatch
        let all = app.switches["seerr.request.all"].firstMatch
        let send = app.buttons["seerr.request.send"].firstMatch
        let verify = app.buttons["seerr.request.verify"].firstMatch
        let sent = app.descendants(matching: .any)["detail.jellyfin.series-request.sent"].firstMatch
        let form = app.navigationBars["Request HD"].firstMatch
        let quota = app.staticTexts["This request exceeds the remaining quota."].firstMatch
        func season(_ i: Int) -> XCUIElement { app.switches["seerr.request.season.\(i)"].firstMatch }
        func change(_ toggle: XCUIElement, value: String) {
            if toggle.value as? String != value { tap(toggle) }
            if toggle.value as? String != value {
                toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5)).tap()
            }
            XCTAssertEqual(toggle.value as? String, value, app.debugDescription)
        }
        func openSelectedStandardSeason() {
            tap(hd)
            XCTAssertTrue(form.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(quota.waitForExistence(timeout: 8))
            XCTAssertFalse(send.isEnabled)
            change(all, value: "0")
            XCTAssertFalse(season(1).exists)
            XCTAssertFalse(season(2).exists)
            XCTAssertTrue(season(3).exists && season(4).exists)
            change(season(3), value: "1")
            XCTAssertTrue(send.isEnabled)
        }

        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], username),
                               (app.secureTextFields["login.password"], password)] {
            tap(field)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"])
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)
        let notNow = app.sheets["Save Password?"].firstMatch.buttons["Not Now"].firstMatch
        if notNow.waitForExistence(timeout: 3) { tap(notNow) }
        let libraries = app.tabBars.buttons["Libraries"].firstMatch
        let collapsed = app.tabBars.buttons.matching(NSPredicate(format: "value CONTAINS %@", "Collapsed")).firstMatch
        if !libraries.isHittable, collapsed.isHittable { collapsed.tap() }
        tap(libraries)
        tap(app.descendants(matching: .any)["catalog.library.\(stock.shows)"].firstMatch)
        XCTAssertTrue(app.navigationBars["Harbor Shows"].waitForExistence(timeout: 8))
        tap(app.buttons["catalog.item.\(stock.series)"].firstMatch)
        XCTAssertTrue(hd.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(ultra.exists, "4K eligibility is independent.")
        tap(ultra)
        let ultraForm = app.navigationBars["Request 4K"].firstMatch
        XCTAssertTrue(ultraForm.waitForExistence(timeout: 8))
        change(all, value: "0")
        XCTAssertFalse(season(1).exists)
        XCTAssertTrue(season(2).exists && season(3).exists && season(4).exists)
        tap(ultraForm.buttons["Cancel"].firstMatch)
        XCTAssertTrue(ultraForm.waitForNonExistence(timeout: 6))
        let cancelled = try await trace()
        XCTAssertTrue(cancelled.seriesWrites.isEmpty)

        openSelectedStandardSeason()
        _ = try await trace("exhaust-series-quota")
        tap(send)
        XCTAssertTrue(quota.waitForExistence(timeout: 8), app.debugDescription)
        let refused = try await trace()
        XCTAssertEqual(refused.quotaReads.last, 0)
        XCTAssertTrue(refused.seriesWrites.isEmpty)
        tap(form.buttons["Cancel"].firstMatch)
        XCTAssertTrue(form.waitForNonExistence(timeout: 6))
        _ = try await trace("restore-series-quota")

        openSelectedStandardSeason()
        tap(send)
        XCTAssertTrue(verify.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<40 {
            if verify.isEnabled { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(verify.isEnabled)
        XCTAssertFalse(send.exists)
        let pending = try await trace()
        XCTAssertEqual(pending.refusedSeriesReadbacks, 1)
        XCTAssertEqual(pending.seriesWrites.count, 1)
        tap(verify)
        XCTAssertTrue(form.waitForNonExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(sent.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Harbor Series"].exists)
        tap(app.navigationBars.buttons["BackButton"].firstMatch)
        XCTAssertTrue(app.navigationBars["Harbor Shows"].waitForExistence(timeout: 8))

        let observed = try await trace()
        XCTAssertEqual(observed.seriesWrites, [.init(mediaId: stock.tmdb.series, mediaType: "tv", is4k: false, seasons: [3])])
        XCTAssertEqual(observed.seriesReadbacks, [91])
        XCTAssertEqual(observed.wrongViewer, 0)
        XCTAssertTrue(observed.transport.isEmpty && observed.writes.isEmpty)
    }

    @MainActor
    func testStockJellyfinLocalDetailsCancelsOnlyStillPendingOwnedSeerrRequests() async throws {
        let env = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_JELLYFIN_LOCAL_CANCELLATION_"
        guard let address = env[prefix + "URL"], let origin = URL(string: address), origin.host == "127.0.0.1",
              let username = env[prefix + "USER"], let password = env[prefix + "PASSWORD"],
              let key = env[prefix + "KEY"], let stockData = env[prefix + "STOCK"]?.data(using: .utf8) else {
            throw XCTSkip("Run the stock Jellyfin and explicit Seerr cancellation fixture.")
        }
        struct Stock: Decodable { let movies, shows, movie, series: String }
        struct Trace: Decodable {
            struct Check: Decodable { let id, status: Int }
            let cancellationChecks: [Check]
            let cancellationDeletes, remainingRequests: [Int]
            let refusedCancellationReadbacks, wrongViewer: Int
            let transport, writes: [String]
        }
        let stock = try JSONDecoder().decode(Stock.self, from: stockData)
        let app = XCUIApplication()
        continueAfterFailure = false
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        defer { app.terminate() }

        func tap(_ element: XCUIElement) {
            for _ in 0..<7 where !element.isHittable { app.swipeUp() }
            for _ in 0..<7 where !element.isHittable { app.swipeDown() }
            XCTAssertTrue(element.isHittable, app.debugDescription)
            element.tap()
        }
        func trace(_ action: String = "state") async throws -> Trace {
            var request = URLRequest(url: origin.appending(path: "fixture/local-issue/" + action))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            if action != "state" { request.httpMethod = "POST" }
            let (bytes, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Trace.self, from: bytes)
        }
        func card(_ id: String) -> XCUIElement { app.buttons["catalog.item.\(id)"].firstMatch }
        func cancel(_ id: Int) -> XCUIElement { app.buttons["detail.jellyfin.cancel-request.\(id)"].firstMatch }
        func title(_ label: String) -> XCUIElement { app.staticTexts[label].firstMatch }
        func back() { tap(app.navigationBars.buttons["BackButton"].firstMatch) }
        func openLibrary(_ id: String, _ label: String) {
            tap(app.descendants(matching: .any)["catalog.library.\(id)"].firstMatch)
            XCTAssertTrue(app.navigationBars[label].waitForExistence(timeout: 8), app.debugDescription)
        }
        func openConfirmation(_ id: Int, title: String) -> XCUIElement {
            let button = cancel(id)
            XCTAssertTrue(button.waitForExistence(timeout: 10), app.debugDescription)
            tap(button)
            let alert = app.alerts[title].firstMatch
            XCTAssertTrue(alert.waitForExistence(timeout: 8), app.debugDescription)
            return alert
        }

        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], username),
                               (app.secureTextFields["login.password"], password)] {
            tap(field)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"])
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)
        let notNow = app.sheets["Save Password?"].firstMatch.buttons["Not Now"].firstMatch
        if notNow.waitForExistence(timeout: 3) { tap(notNow) }
        let libraries = app.tabBars.buttons["Libraries"].firstMatch
        let collapsed = app.tabBars.buttons.matching(NSPredicate(format: "value CONTAINS %@", "Collapsed")).firstMatch
        if !libraries.isHittable, collapsed.isHittable { collapsed.tap() }
        tap(libraries)

        openLibrary(stock.movies, "Harbor Films")
        tap(card(stock.movie))
        XCTAssertTrue(title("Harbor Lantern").waitForExistence(timeout: 8))
        var dialog = openConfirmation(142, title: "Cancel 4K Request")
        let reviewed = try await trace()
        XCTAssertEqual(reviewed.cancellationChecks.map(\.id), [142])
        XCTAssertEqual(reviewed.cancellationChecks.map(\.status), [1])
        XCTAssertFalse(cancel(144).exists)
        tap(dialog.buttons["Keep Request"].firstMatch)
        XCTAssertTrue(dialog.waitForNonExistence(timeout: 5))
        let kept = try await trace()
        XCTAssertTrue(kept.cancellationDeletes.isEmpty)

        dialog = openConfirmation(142, title: "Cancel 4K Request")
        tap(dialog.buttons["Cancel 4K Request"].firstMatch)
        let verify = app.buttons["detail.jellyfin.cancel-request.verify"].firstMatch
        XCTAssertTrue(verify.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<40 {
            if verify.isEnabled { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(verify.isEnabled, app.debugDescription)
        let uncertain = try await trace()
        XCTAssertEqual(uncertain.cancellationDeletes, [142])
        XCTAssertEqual(uncertain.refusedCancellationReadbacks, 1)
        back()
        XCTAssertTrue(app.navigationBars["Harbor Films"].waitForExistence(timeout: 8))
        tap(card(stock.movie))
        XCTAssertTrue(title("Harbor Lantern").waitForExistence(timeout: 8))
        XCTAssertTrue(verify.waitForExistence(timeout: 10), "An uncertain cancellation is retained across Details visits.")
        XCTAssertFalse(cancel(142).exists)
        tap(verify)
        XCTAssertTrue(verify.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(title("Harbor Lantern").exists)
        back()
        back()

        openLibrary(stock.shows, "Harbor Shows")
        tap(card(stock.series))
        XCTAssertTrue(title("Harbor Series").waitForExistence(timeout: 8))
        XCTAssertTrue(cancel(141).waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["detail.jellyfin.series-request.hd"].exists,
                       "Revoked new-request permission does not hide cancellation.")
        XCTAssertFalse(cancel(145).exists)

        dialog = openConfirmation(141, title: "Cancel Request")
        XCTAssertTrue(dialog.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "2")).firstMatch.exists)
        _ = try await trace("approve-local-request")
        tap(dialog.buttons["Cancel Request"].firstMatch)
        let unavailable = app.staticTexts["detail.jellyfin.cancel-request.unavailable"].firstMatch
        XCTAssertTrue(unavailable.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(cancel(141).waitForNonExistence(timeout: 8))
        let stale = try await trace()
        XCTAssertEqual(stale.cancellationChecks.filter { $0.id == 141 }.map(\.status), [1, 2])
        XCTAssertEqual(stale.cancellationDeletes, [142])

        dialog = openConfirmation(143, title: "Cancel Request")
        tap(dialog.buttons["Cancel Request"].firstMatch)
        XCTAssertTrue(cancel(143).waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(verify.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(title("Harbor Series").exists)
        back()
        XCTAssertTrue(app.navigationBars["Harbor Shows"].waitForExistence(timeout: 8))

        let final = try await trace()
        XCTAssertEqual(final.cancellationDeletes, [142, 143])
        XCTAssertEqual(final.remainingRequests, [141, 144, 145])
        XCTAssertEqual(final.wrongViewer, 0)
        XCTAssertTrue(final.transport.isEmpty && final.writes.isEmpty)
    }

    @MainActor
    func testStockJellyfinHidesExactDetailsSectionsAndReviewRequests() async throws {
        let env = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_JELLYFIN_DETAIL_SECTIONS_"
        guard let address = env[prefix + "URL"], let origin = URL(string: address), origin.host == "127.0.0.1",
              let username = env[prefix + "USER"], let password = env[prefix + "PASSWORD"],
              let peer = env[prefix + "PEER"], let peerPassword = env[prefix + "PEER_PASSWORD"],
              let key = env[prefix + "KEY"], let stockData = env[prefix + "STOCK"]?.data(using: .utf8) else {
            throw XCTSkip("Run the stock Jellyfin Details Sections fixture.")
        }
        struct Stock: Decodable {
            let movies, shows, movie, similar, withoutID, series, actor, director, extra: String
            let movieTmdb, seriesTmdb: Int
        }
        struct Trace: Decodable {
            struct Review: Decodable { let viewer: String; let supported: Bool; let query: String }
            let reviews: [Review]
            let transport, writes: [String]
        }
        let stock = try JSONDecoder().decode(Stock.self, from: stockData)
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        defer { app.terminate() }

        func node(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        func card(_ id: String) -> XCUIElement { app.buttons["catalog.item.\(id)"].firstMatch }
        func tap(_ element: XCUIElement) {
            for _ in 0..<8 where !element.isHittable { app.swipeUp() }
            XCTAssertTrue(element.waitForExistence(timeout: 8), app.debugDescription)
            element.tap()
        }
        func tab(_ name: String) {
            let target = app.tabBars.buttons[name].firstMatch
            let collapsed = app.tabBars.buttons.matching(NSPredicate(format: "value CONTAINS %@", "Collapsed")).firstMatch
            for _ in 0..<5 where !target.isHittable {
                if collapsed.exists, collapsed.isHittable { collapsed.tap() }
                else { app.swipeDown() }
            }
            XCTAssertTrue(target.isHittable, app.debugDescription)
            target.tap()
        }
        func signIn(_ user: String, password: String) {
            for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], user),
                                   (app.secureTextFields["login.password"], password)] {
                tap(field)
                field.typeText(value)
            }
            tap(app.buttons["login.signIn"])
            XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)
            let prompt = app.sheets["Save Password?"].firstMatch
            let notNow = prompt.buttons["Not Now"].firstMatch
            if notNow.waitForExistence(timeout: 3) {
                notNow.tap()
                if !prompt.waitForNonExistence(timeout: 2), notNow.isHittable {
                    notNow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                }
                XCTAssertTrue(prompt.waitForNonExistence(timeout: 5), app.debugDescription)
            }
        }
        func openLibrary(_ id: String, name: String) {
            tab("Libraries")
            if !app.navigationBars[name].exists {
                if !app.navigationBars["Libraries"].exists { tap(app.navigationBars.buttons["BackButton"].firstMatch) }
                tap(node("catalog.library.\(id)"))
            }
            XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 8), app.debugDescription)
        }
        func openMovie(_ id: String) { openLibrary(stock.movies, name: "Harbor Films"); tap(card(id)) }
        func back() { tap(app.navigationBars.buttons["BackButton"].firstMatch) }
        func findSetting(_ text: String, _ id: String) {
            tab("Settings")
            let search = app.searchFields.firstMatch
            tap(search)
            search.typeText(text)
            tap(app.buttons["settings.search.result.\(id)"])
        }
        func settings() {
            findSetting("details sections", "detail-sections")
            XCTAssertTrue(app.navigationBars["Details Sections"].waitForExistence(timeout: 8), app.debugDescription)
        }
        func setting(_ key: String) -> XCUIElement { app.switches["settings.details-sections.\(key)"].firstMatch }
        func change(_ key: String, to enabled: Bool) {
            let row = setting(key)
            for _ in 0..<4 where !row.isHittable { app.swipeUp() }
            XCTAssertTrue(row.exists, app.debugDescription)
            XCTAssertEqual(row.value as? String, enabled ? "0" : "1")
            let control = row.switches.firstMatch
            (control.exists ? control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                            : row.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5))).tap()
            let wait = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                row.value as? String == (enabled ? "1" : "0")
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [wait], timeout: 5), .completed, app.debugDescription)
        }
        func fixture(_ action: String = "state") async throws -> Trace? {
            var request = URLRequest(url: origin.appending(path: "fixture/detail-sections/" + action))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            if action != "state" { request.httpMethod = "POST" }
            let (bytes, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, action == "state" ? 200 : 204)
            return action == "state" ? try JSONDecoder().decode(Trace.self, from: bytes) : nil
        }

        func readFixture() async throws -> Trace {
            let trace = try await fixture()
            return try XCTUnwrap(trace)
        }

        signIn(username, password: password)
        openMovie(stock.movie)
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 8))
        let review = app.buttons["detail.review.0"].firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 10), app.debugDescription)
        for title in [stock.actor,stock.director,stock.extra,stock.similar] { XCTAssertTrue(card(title).exists, app.debugDescription) }
        XCTAssertTrue(app.buttons["Harbor Studio"].firstMatch.exists)
        tap(review)
        XCTAssertTrue(app.staticTexts["Ordinary Review Author"].firstMatch.waitForExistence(timeout: 8))
        tap(app.buttons["Done"].firstMatch)
        let defaultReads = try await readFixture().reviews
        XCTAssertFalse(defaultReads.isEmpty)
        XCTAssertTrue(defaultReads.allSatisfy { $0.viewer == username && $0.supported && $0.query.contains("tmdbId=\(stock.movieTmdb)") && $0.query.contains("type=movie") })
        back()

        settings()
        XCTAssertEqual(setting("crew").value as? String, "1")
        for key in ["cast","studios","extras","moreLikeThis","reviews"] { change(key, to: false) }
        back()
        openMovie(stock.movie)
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 8))
        XCTAssertTrue(card(stock.director).waitForExistence(timeout: 8))
        XCTAssertFalse(card(stock.actor).exists || card(stock.extra).exists || card(stock.similar).exists || review.exists)
        XCTAssertFalse(app.buttons["Harbor Studio"].exists)
        let hiddenReads = try await readFixture().reviews
        XCTAssertEqual(hiddenReads.count, defaultReads.count)
        back()

        settings()
        change("crew", to: false)
        change("reviews", to: true)
        back()
        findSetting("detail style", "detail-style")
        tap(node("settings.detailStyle.style.modern"))
        back()
        _ = try await fixture("unsupported")
        openMovie(stock.movie)
        XCTAssertTrue(node("detail.style.modern").waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["detail.play"].exists)
        for key in ["cast","studios","extras","related","reviews"] { XCTAssertFalse(node("detail.tabs.\(key)").exists) }
        let unsupportedReads = try await readFixture().reviews
        XCTAssertEqual(unsupportedReads.count, hiddenReads.count)
        back()

        _ = try await fixture("supported")
        openMovie(stock.withoutID)
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 8))
        XCTAssertFalse(node("detail.tabs.reviews").exists)
        let noIdentityReads = try await readFixture().reviews
        XCTAssertEqual(noIdentityReads.count, hiddenReads.count)
        back()
        openLibrary(stock.shows, name: "Harbor Shows")
        tap(card(stock.series))
        XCTAssertTrue(node("detail.tabs.seasons").waitForExistence(timeout: 8))
        XCTAssertTrue(node("detail.tabs.reviews").waitForExistence(timeout: 8))
        let seriesReads = try await readFixture().reviews
        XCTAssertTrue(seriesReads.contains { $0.viewer == username && $0.query.contains("tmdbId=\(stock.seriesTmdb)") && $0.query.contains("type=tv") })
        back()

        tab("Settings")
        tap(app.buttons["Switch or Add Account"].firstMatch)
        if app.buttons["Add Account"].firstMatch.waitForExistence(timeout: 2) { app.buttons["Add Account"].firstMatch.tap() }
        signIn(peer, password: peerPassword)
        settings()
        for key in ["cast","crew","studios","extras","moreLikeThis","reviews"] {
            XCTAssertEqual(setting(key).value as? String, "1", key)
        }
        let final = try await readFixture()
        XCTAssertTrue(final.transport.isEmpty && final.writes.isEmpty)
    }
}
#endif

#if os(tvOS)
import XCTest

final class JellyfinDetailSectionsUITests: XCTestCase {
    // Pinned Details sections follow the active viewer and leave ordinary native Details navigation intact.
    @MainActor
    func testStockAppleTVJellyfinDetailsSectionsHideAndRestoreForExactViewer() throws {
        struct Stock: Decodable {
            let movies, shows, movie, series, actor, director: String
        }
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_JELLYFIN_DETAIL_SECTIONS_"
        guard let bytes = environment[prefix + "STOCK"].map({ Data($0.utf8) }),
              let username = environment[prefix + "USER"], let peer = environment[prefix + "PEER"] else {
            throw XCTSkip("Use the isolated Apple TV stock Jellyfin Details Sections fixture.")
        }
        let stock = try JSONDecoder().decode(Stock.self, from: bytes)
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        let preferences = ["cast", "crew", "studios", "extras", "moreLikeThis"]
        let sections = ["cast", "studios", "extras", "related"]

        func node(_ identifier: String) -> XCUIElement { app.descendants(matching: .any)[identifier].firstMatch }
        func card(_ identifier: String) -> XCUIElement { app.buttons["catalog.item." + identifier].firstMatch }
        func focused(_ target: XCUIElement) -> Bool {
            target.exists && (target.hasFocus ||
                target.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus) ||
                app.cells.containing(target.elementType, identifier: target.identifier)
                    .allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func waitForFocus(_ target: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            let event = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(target) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [event], timeout: 5), .completed, app.debugDescription, file: file, line: line)
        }
        func move(_ direction: XCUIRemote.Button, to target: XCUIElement, attempts: Int = 10,
                  file: StaticString = #filePath, line: UInt = #line) {
            for _ in 0..<attempts where !focused(target) { remote.press(direction) }
            waitForFocus(target, file: file, line: line)
        }
        func tab(_ name: String) {
            let bar = app.tabBars.firstMatch
            let target = bar.buttons[name].firstMatch
            func focusedTab() -> XCUIElement? { bar.buttons.allElementsBoundByIndex.first(where: \.hasFocus) }
            for _ in 0..<28 where focusedTab() == nil { remote.press(.up) }
            for _ in 0..<8 where !focused(target) {
                guard let current = focusedTab() else { break }
                remote.press(current.frame.midX < target.frame.midX ? .right : .left)
            }
            waitForFocus(target)
        }
        func openPreferences() {
            tab("Settings")
            let link = app.buttons["settings.details-sections"].firstMatch
            let row = app.cells.containing(.button, identifier: "settings.details-sections").firstMatch
            for _ in 0..<26 where !row.hasFocus && !link.hasFocus { remote.press(.down) }
            waitForFocus(link)
            remote.press(.select)
            XCTAssertTrue(setting("cast").waitForExistence(timeout: 8), app.debugDescription)
            for separate in ["reviews", "collections", "missingCollectionMovies"] {
                XCTAssertFalse(setting(separate).exists)
            }
        }
        func closePreferences() {
            remote.press(.menu)
            waitForFocus(node("settings.details-sections"))
            XCTAssertFalse(setting("cast").exists)
            // Reopen from Home to verify the scoped preference survived app termination.
            app.terminate()
            app.launch()
            XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10), app.debugDescription)
        }
        func setting(_ key: String) -> XCUIElement { node("settings.details-sections." + key) }
        func expectValue(_ key: String, enabled: Bool) {
            let target = setting(key)
            let value = enabled ? "1" : "0"
            let event = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in target.value as? String == value }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [event], timeout: 5), .completed, key + " " + app.debugDescription)
        }
        func set(_ key: String, enabled: Bool) {
            let row = setting(key)
            let orderedRows = preferences.map(setting)
            for _ in 0..<8 where !focused(row) {
                if let current = orderedRows.first(where: focused) {
                    remote.press(current.frame.midY < row.frame.midY ? .down : .up)
                } else {
                    remote.press(.down)
                }
            }
            waitForFocus(row)
            expectValue(key, enabled: !enabled)
            remote.press(.select)
            expectValue(key, enabled: enabled)
            waitForFocus(row)
        }
        func titleTab(_ key: String) -> XCUIElement { app.buttons["detail.tabs." + key].firstMatch }
        func selectCast() {
            let cast = titleTab("cast")
            XCTAssertTrue(cast.waitForExistence(timeout: 8), app.debugDescription)
            if cast.isSelected { return }
            let tabs = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "detail.tabs."))
            for _ in 0..<8 where !focused(cast) {
                if let tab = tabs.allElementsBoundByIndex.first(where: \.hasFocus) {
                    remote.press(tab.frame.midX < cast.frame.midX ? .right : .left)
                } else {
                    remote.press(.down)
                }
            }
            waitForFocus(cast)
            remote.press(.select)
            XCTAssertTrue(cast.isSelected, app.debugDescription)
        }
        func openTitle(isSeries: Bool) -> XCUIElement {
            tab("Libraries")
            let library = node("catalog.library." + (isSeries ? stock.shows : stock.movies))
            move(.down, to: library, attempts: 10)
            remote.press(.select)
            let title = card(isSeries ? stock.series : stock.movie)
            XCTAssertTrue(title.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<6 where !focused(title) {
                let other = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "catalog.item."))
                    .allElementsBoundByIndex.first(where: \.hasFocus)
                if let other, abs(other.frame.midY - title.frame.midY) < 25 {
                    remote.press(other.frame.midX < title.frame.midX ? .right : .left)
                } else {
                    remote.press(.down)
                }
            }
            waitForFocus(title)
            remote.press(.select)
            XCTAssertTrue(node("detail.style.modern").waitForExistence(timeout: 8), app.debugDescription)
            let primary = isSeries ? titleTab("seasons") : app.buttons["detail.play"].firstMatch
            XCTAssertTrue(primary.waitForExistence(timeout: 8), app.debugDescription)
            return title
        }
        func backFromTitle(_ tile: XCUIElement) {
            remote.press(.menu)
            XCTAssertTrue(node("detail.style.modern").waitForNonExistence(timeout: 8))
            waitForFocus(tile)
            remote.press(.menu)
            XCTAssertTrue(node("catalog.library." + stock.movies).waitForExistence(timeout: 8))
        }
        func movieSections(visible: Bool) {
            for key in sections {
                let target = titleTab(key)
                XCTAssertTrue(visible ? target.waitForExistence(timeout: 8) : target.waitForNonExistence(timeout: 8),
                              key + " " + app.debugDescription)
            }
        }
        func switchAccount(_ username: String) {
            tab("Home")
            let account = app.navigationBars["Home"].buttons["Switch or Add Account"].firstMatch
            let together = app.navigationBars["Home"].buttons["Watch Together"].firstMatch
            for _ in 0..<8 where !focused(account) {
                if focused(together) { remote.press(.left) }
                else if focused(app.tabBars.buttons["Home"].firstMatch) { remote.press(.down) }
                else { remote.press(.up) }
            }
            waitForFocus(account)
            remote.press(.select)
            let chooser = app.navigationBars["Connect to a Server"].firstMatch
            XCTAssertTrue(chooser.waitForExistence(timeout: 8), app.debugDescription)
            let saved = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", username + ",")).firstMatch
            XCTAssertTrue(saved.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<12 where !saved.hasFocus { remote.press(.up) }
            for _ in 0..<5 where !saved.hasFocus { remote.press(.down) }
            waitForFocus(saved)
            remote.press(.select)
            XCTAssertTrue(chooser.waitForNonExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10), app.debugDescription)
        }

        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)
        var title = openTitle(isSeries: false)
        movieSections(visible: true)
        selectCast()
        XCTAssertTrue(card(stock.actor).waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(card(stock.director).exists)
        backFromTitle(title)
        title = openTitle(isSeries: true)
        XCTAssertTrue(titleTab("seasons").waitForExistence(timeout: 8))
        XCTAssertTrue(titleTab("cast").waitForExistence(timeout: 8), app.debugDescription)
        backFromTitle(title)

        openPreferences()
        for key in preferences { expectValue(key, enabled: true) }
        for key in ["cast", "studios", "extras", "moreLikeThis"] { set(key, enabled: false) }
        closePreferences()
        title = openTitle(isSeries: false)
        selectCast()
        XCTAssertTrue(card(stock.director).waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(card(stock.actor).exists)
        for key in ["studios", "extras", "related"] { XCTAssertFalse(titleTab(key).exists, key) }
        backFromTitle(title)

        openPreferences()
        set("crew", enabled: false)
        closePreferences()
        title = openTitle(isSeries: false)
        movieSections(visible: false)
        backFromTitle(title)
        title = openTitle(isSeries: true)
        XCTAssertTrue(titleTab("seasons").waitForExistence(timeout: 8))
        XCTAssertFalse(titleTab("cast").exists)
        backFromTitle(title)

        switchAccount(peer)
        openPreferences()
        for key in preferences { expectValue(key, enabled: true) }
        closePreferences()
        title = openTitle(isSeries: false)
        movieSections(visible: true)
        backFromTitle(title)

        switchAccount(username)
        openPreferences()
        for key in preferences { set(key, enabled: true) }
        closePreferences()
        title = openTitle(isSeries: false)
        movieSections(visible: true)
        selectCast()
        XCTAssertTrue(card(stock.actor).waitForExistence(timeout: 8))
        XCTAssertTrue(card(stock.director).exists)
        backFromTitle(title)
        title = openTitle(isSeries: true)
        XCTAssertTrue(titleTab("seasons").waitForExistence(timeout: 8))
        XCTAssertTrue(titleTab("cast").waitForExistence(timeout: 8))
        backFromTitle(title)
    }
}
#endif
