import XCTest

#if os(iOS)
import UIKit

final class ReleaseCalendarPreferencesUITests: XCTestCase {
    @MainActor
    func testSignedIPhoneTransfersUpcomingHomeRowsWithoutChangingCalendarOrInheritedLayout() async throws {
        let env = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_UPCOMING_ROWS_"
        guard let address = env[prefix + "URL"], let origin = URL(string: address), origin.host == "127.0.0.1",
              let user = env[prefix + "USER"], let password = env[prefix + "PASSWORD"],
              let key = env[prefix + "KEY"] else {
            throw XCTSkip("Run with the installed Moonbase Upcoming Home row fixture.")
        }
        struct Receipt: Decodable {
            let attempts, accepted, wrongViewer, mediaRequests, unexpectedWrites, appWrites: Int
            let peerUnchanged, unrelatedPreserved, globalAndTVPreserved, lostAcknowledgement: Bool
            let exactMobileValues, exactResolvedValues: Bool
            let readsAfterLoss: [String]
        }
        let app = XCUIApplication()
        continueAfterFailure = false
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        defer { app.terminate() }

        func tap(_ control: XCUIElement, towardsTop: Bool = false) {
            for attempt in 0..<10 {
                if control.isHittable { break }
                if (attempt < 5) == towardsTop { app.swipeDown() }
                else { app.swipeUp() }
            }
            XCTAssertTrue(control.isHittable, app.debugDescription)
            control.tap()
        }

        func tab(_ name: String) {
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

        let settings = app.navigationBars["Calendar Settings"]
        let calendar = app.navigationBars["Release Calendar"]
        let movie = app.buttons["home.calendar.release.radarr:871:digital"].firstMatch
        let episode = app.buttons["home.calendar.release.sonarr:872"].firstMatch
        let rowsMenu = app.buttons["calendar.preferences.upcoming-home-rows-sync"].firstMatch
        let importRows = app.buttons["calendar.preferences.import-home-rows"].firstMatch
        let reviewRows = app.buttons["calendar.preferences.publish-home-rows"].firstMatch

        func close(_ bar: XCUIElement) { tap(bar.buttons["BackButton"].firstMatch, towardsTop: true) }

        func openSettings(revealTransfer: Bool = true) {
            tab("Settings")
            tap(app.buttons["settings.release-calendar"].firstMatch)
            XCTAssertTrue(settings.waitForExistence(timeout: 8), app.debugDescription)
            if revealTransfer { tap(rowsMenu) }
        }

        func status(_ title: String) {
            let notice = app.staticTexts.matching(NSPredicate(format: "identifier == %@ AND label == %@",
                "calendar.preferences.import-status", title)).firstMatch
            for attempt in 0..<8 {
                if notice.waitForExistence(timeout: 2) { break }
                if attempt < 4 { app.swipeDown() } else { app.swipeUp() }
            }
            XCTAssertTrue(notice.exists, app.debugDescription)
        }

        func fixture(_ phase: String = "state") async throws -> Receipt {
            let url = origin.appending(path: "fixture/upcoming-home-rows/" + phase)
            var request = URLRequest(url: url)
            if phase != "state" { request.httpMethod = "POST" }
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], user),
                               (app.secureTextFields["login.password"], password)] {
            tap(field)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"])
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)
        let prompt = app.sheets["Save Password?"].firstMatch
        let notNow = prompt.buttons["Not Now"].firstMatch
        if notNow.waitForExistence(timeout: 4) {
            notNow.tap()
            if !prompt.waitForNonExistence(timeout: 2), notNow.isHittable {
                notNow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            XCTAssertTrue(prompt.waitForNonExistence(timeout: 5), app.debugDescription)
        }

        XCTAssertFalse(movie.exists || episode.exists)
        openSettings()
        tap(importRows)
        status("Upcoming Home Rows Imported")
        close(settings)
        tab("Home")
        XCTAssertTrue(movie.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(episode.exists)
        XCTAssertFalse(app.staticTexts["Upcoming Releases"].exists, "The remote merge setting was not imported with visibility.")
        tap(app.buttons["home.release-calendar"].firstMatch, towardsTop: true)
        XCTAssertTrue(app.buttons["calendar.release.radarr:871:digital"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["calendar.release.sonarr:872"].exists)
        close(calendar)

        _ = try await fixture("inherited-layout")
        openSettings()
        tap(importRows)
        status("Upcoming Home Rows Imported")
        close(settings)
        tab("Home")
        XCTAssertTrue(episode.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(movie.exists, "The inherited Home layout takes precedence over its conflicting scalar flags.")
        tap(episode)
        let details = app.navigationBars["Fixture Upcoming Series"]
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        close(details)
        XCTAssertTrue(episode.exists)

        tap(app.buttons["home.options"].firstMatch, towardsTop: true)
        tap(app.buttons["Edit Home"].firstMatch)
        let moviesSwitch = app.switches["home.row.calendar:movies"].firstMatch
        for _ in 0..<5 where !moviesSwitch.isHittable { app.swipeUp() }
        XCTAssertEqual(moviesSwitch.value as? String, "0")
        let toggle = moviesSwitch.switches.firstMatch
        tap(toggle.exists ? toggle : moviesSwitch)
        XCTAssertEqual(moviesSwitch.value as? String, "1")
        tap(app.buttons["Done"].firstMatch, towardsTop: true)

        openSettings()
        tap(reviewRows)
        status("Upcoming Home Rows Could Not Be Published")
        let refused = try await fixture()
        XCTAssertEqual(refused.attempts, 0)

        _ = try await fixture("owned-layout")
        tap(rowsMenu, towardsTop: true)
        tap(reviewRows)
        let review = app.navigationBars["Publish Upcoming Home Rows"]
        XCTAssertTrue(review.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["calendar.publish.review.home-rows.movies"].firstMatch.exists)
        XCTAssertFalse(app.descendants(matching: .any)["calendar.publish.review.home-rows.shows"].firstMatch.exists)
        tap(review.buttons["Publish"].firstMatch)
        status("Calendar Publish Needs Verification")
        close(settings)
        openSettings(revealTransfer: false)
        tap(app.buttons["calendar.preferences.verify-publish"].firstMatch)
        status("Upcoming Home Rows Published")

        let verified = try await fixture()
        XCTAssertEqual(verified.attempts, 1)
        XCTAssertEqual(verified.accepted, 1)
        XCTAssertTrue(verified.lostAcknowledgement)
        XCTAssertTrue(verified.exactMobileValues && verified.exactResolvedValues)
        XCTAssertTrue(verified.peerUnchanged && verified.unrelatedPreserved && verified.globalAndTVPreserved)
        XCTAssertTrue(verified.readsAfterLoss.contains("/Moonfin/Settings/Resolved/mobile"))
        XCTAssertEqual(verified.wrongViewer + verified.mediaRequests + verified.unexpectedWrites + verified.appWrites, 0)
        close(settings)
        tab("Home")
        XCTAssertTrue(movie.waitForExistence(timeout: 8))
        XCTAssertTrue(episode.exists)
    }

    @MainActor
    func testSignedIPhoneCalendarViewsMigrateOnlyByChoiceAndTransferForTheExactViewer() async throws {
        let env = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_CALENDAR_VIEWS_"
        guard let address = env[prefix + "URL"], let origin = URL(string: address), origin.host == "127.0.0.1",
              let user = env[prefix + "USER"], let password = env[prefix + "PASSWORD"],
              let peer = env[prefix + "PEER"], let peerPassword = env[prefix + "PEER_PASSWORD"],
              let key = env[prefix + "KEY"] else { throw XCTSkip("Run with the installed Moonbase Calendar views fixture.") }
        struct Receipt: Decodable {
            let attempts, accepted, unexpectedWrites, wrongViewer, appWrites: Int
            let exactMobileValues, peerProfilesUnchanged, peerUnchangedAfterOwnerWrite: Bool
            let globalAndTVPreserved, unrelatedPreserved: Bool
            let readsAfterLoss: [String]
            let ownerHomeUnmonitored, ownerCalendarUnmonitored, peerCalendarMonitored, ownerProgress: Bool
        }
        let app = XCUIApplication()
        continueAfterFailure = false
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        defer { app.terminate() }

        func focus(_ control: XCUIElement, towardsTop: Bool = false) {
            for attempt in 0..<10 {
                if control.isHittable { return }
                if (attempt < 5) == towardsTop { app.swipeDown() }
                else { app.swipeUp() }
            }
            XCTFail("Could not reach \(control.identifier). \(app.debugDescription)")
        }

        func tap(_ control: XCUIElement, towardsTop: Bool = false) {
            focus(control, towardsTop: towardsTop)
            control.tap()
        }

        func tab(_ name: String) {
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

        func login(_ name: String, password: String) {
            for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], name),
                                   (app.secureTextFields["login.password"], password)] {
                tap(field)
                field.typeText(value)
            }
            tap(app.buttons["login.signIn"])
            XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)
            let prompt = app.sheets["Save Password?"].firstMatch
            let notNow = prompt.buttons["Not Now"].firstMatch
            if notNow.waitForExistence(timeout: 4) {
                notNow.tap()
                if !prompt.waitForNonExistence(timeout: 2), notNow.isHittable {
                    notNow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                }
                XCTAssertTrue(prompt.waitForNonExistence(timeout: 5), app.debugDescription)
            }
        }

        func receipt() async throws -> Receipt {
            var request = URLRequest(url: origin.appending(path: "fixture/calendar-views/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        let settings = app.navigationBars["Calendar Settings"]
        let calendar = app.navigationBars["Release Calendar"]
        let normalCalendar = app.buttons["home.release-calendar"].firstMatch
        let adopt = app.buttons["calendar.preferences.adopt-legacy-views"].firstMatch
        let options = app.buttons["calendar.options"].firstMatch
        let countdown = app.staticTexts["calendar.countdown.timer"].firstMatch
        let weekday = app.staticTexts["calendar.weekday.0"].firstMatch
        let followed = app.buttons["calendar.release.sonarr:901"].firstMatch
        let unfollowed = app.buttons["calendar.release.sonarr:902"].firstMatch
        let spoiler = app.staticTexts["Fixture episode plot twist"].firstMatch
        let homeFollowed = app.buttons["home.calendar.release.sonarr:901"].firstMatch
        let homeUnmonitored = app.buttons["home.calendar.release.sonarr:903"].firstMatch
        let switcher = app.buttons["Switch or Add Account"].firstMatch
        let verify = app.buttons["calendar.preferences.verify-publish"].firstMatch

        func showSettings() {
            tab("Settings")
            tap(app.buttons["settings.release-calendar"].firstMatch)
            XCTAssertTrue(settings.waitForExistence(timeout: 8), app.debugDescription)
        }
        func close(_ bar: XCUIElement) { tap(bar.buttons["BackButton"].firstMatch, towardsTop: true) }
        func showCalendar() {
            tab("Home")
            tap(normalCalendar, towardsTop: true)
            XCTAssertTrue(calendar.waitForExistence(timeout: 8), app.debugDescription)
        }
        func layout(_ title: String) {
            tap(options, towardsTop: true)
            tap(app.buttons["Calendar Layout"].firstMatch)
            tap(app.buttons[title].firstMatch)
        }
        func homeReleaseRail() -> XCUIElement {
            let rails = app.scrollViews.containing(.button, identifier: homeFollowed.identifier)
            return rails.allElementsBoundByIndex.min { $0.frame.height < $1.frame.height } ?? rails.firstMatch
        }
        func status(_ title: String) {
            let notice = app.staticTexts.matching(NSPredicate(format: "identifier == %@ AND label == %@",
                "calendar.preferences.import-status", title)).firstMatch
            for attempt in 0..<8 {
                if notice.waitForExistence(timeout: 2) { break }
                if attempt < 4 { app.swipeDown() } else { app.swipeUp() }
            }
            XCTAssertTrue(notice.exists, app.debugDescription)
        }

        login(user, password: password)
        showCalendar()
        XCTAssertTrue(followed.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(unfollowed.exists && spoiler.exists)
        XCTAssertFalse(countdown.exists)
        close(calendar)
        showSettings()
        tap(adopt)
        XCTAssertFalse(adopt.exists)
        close(settings)
        showCalendar()
        XCTAssertTrue(countdown.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(spoiler.exists)
        close(calendar)

        tab("Home")
        tap(app.buttons["home.options"].firstMatch, towardsTop: true)
        tap(app.buttons["Edit Home"].firstMatch)
        let upcoming = app.switches["home.row.calendar:shows"].firstMatch
        focus(upcoming)
        tap(upcoming.switches.firstMatch)
        tap(app.buttons["Done"].firstMatch)
        focus(homeFollowed)
        let releaseRow = homeReleaseRail()
        if !homeUnmonitored.exists && releaseRow.exists {
            releaseRow.swipeLeft()
            XCTAssertTrue(homeUnmonitored.exists, app.debugDescription)
            releaseRow.swipeRight()
        } else {
            XCTAssertTrue(homeUnmonitored.exists, app.debugDescription)
        }
        tap(homeFollowed)
        let details = app.navigationBars["Fixture Followed Series"].firstMatch
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Private authored overview"].exists)
        close(details)
        let seeAll = app.buttons["home.calendar.all.calendar:shows"].firstMatch
        let row = homeReleaseRail()
        XCTAssertTrue(row.exists, app.debugDescription)
        func seeAllIsVisible() -> Bool {
            guard seeAll.exists else { return false }
            let frame = seeAll.frame
            return !frame.isEmpty && row.frame.contains(CGPoint(x: frame.midX, y: frame.midY))
        }
        for _ in 0..<5 where !seeAllIsVisible() { row.swipeLeft() }
        XCTAssertTrue(seeAllIsVisible(), app.debugDescription)
        seeAll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(weekday.waitForExistence(timeout: 8), app.debugDescription)
        layout("Agenda")
        XCTAssertTrue(followed.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(unfollowed.exists || spoiler.exists)
        close(calendar)
        showCalendar()
        XCTAssertTrue(countdown.waitForExistence(timeout: 8), app.debugDescription)
        close(calendar)

        tab("Settings")
        tap(switcher, towardsTop: true)
        if app.buttons["Add Account"].firstMatch.waitForExistence(timeout: 2) { app.buttons["Add Account"].firstMatch.tap() }
        login(peer, password: peerPassword)
        showCalendar()
        XCTAssertTrue(unfollowed.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(spoiler.exists)
        XCTAssertFalse(countdown.exists)
        close(calendar)
        tab("Settings")
        tap(switcher, towardsTop: true)
        let prior = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", user)).firstMatch
        tap(prior)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)
        showCalendar()
        XCTAssertTrue(countdown.waitForExistence(timeout: 8), app.debugDescription)
        close(calendar)

        showSettings()
        tap(app.buttons["calendar.preferences.calendar-views-sync"].firstMatch)
        tap(app.buttons["Import Calendar View Settings from Moonbase"].firstMatch)
        status("Calendar View Settings Imported")
        close(settings)
        showCalendar()
        layout("Month Grid")
        XCTAssertTrue(weekday.waitForExistence(timeout: 8), app.debugDescription)
        tap(options, towardsTop: true)
        tap(app.buttons["Spoiler Safe"].firstMatch)
        close(calendar)
        showSettings()
        tap(app.buttons["calendar.preferences.calendar-views-sync"].firstMatch)
        tap(app.buttons["Review and Publish Calendar View Settings"].firstMatch)
        let review = app.navigationBars["Publish Calendar View Settings"].firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["calendar.publish.review.views.spoilers"].firstMatch.exists)
        XCTAssertTrue(app.descendants(matching: .any)["calendar.publish.review.views.unmonitored"].firstMatch.exists)
        XCTAssertFalse(app.descendants(matching: .any)["calendar.publish.review.views.style"].firstMatch.exists)
        tap(review.buttons["Publish"].firstMatch)
        status("Calendar Publish Needs Verification")
        close(settings)
        showSettings()
        tap(verify)
        status("Calendar View Settings Published")
        let verified = try await receipt()
        XCTAssertEqual(verified.attempts, 1)
        XCTAssertEqual(verified.accepted, 1)
        XCTAssertTrue(verified.exactMobileValues, "The exact two reviewed fields were saved.")
        XCTAssertTrue(verified.peerProfilesUnchanged, "The peer’s saved profiles are unchanged throughout the workflow.")
        XCTAssertTrue(verified.peerUnchangedAfterOwnerWrite, "The exact peer response is unchanged by the owner’s save.")
        XCTAssertTrue(verified.globalAndTVPreserved, "Global, Desktop, and TV profiles are unchanged.")
        XCTAssertTrue(verified.unrelatedPreserved, "Every other saved Mobile setting is unchanged.")
        XCTAssertTrue(verified.ownerHomeUnmonitored && verified.ownerCalendarUnmonitored && verified.peerCalendarMonitored && verified.ownerProgress)
        XCTAssertTrue(verified.readsAfterLoss.contains("/Moonfin/Settings/Resolved/mobile"))
        XCTAssertEqual(verified.unexpectedWrites + verified.wrongViewer + verified.appWrites, 0)
        close(settings)
        showCalendar()
        XCTAssertTrue(weekday.waitForExistence(timeout: 8), app.debugDescription)
    }

    @MainActor
    func testSignedIPhoneUpcomingMergeRequiresBothRowsAndPublishesOnlyTheMergeFlag() async throws {
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_UPCOMING_MERGE_"
        guard let address = environment[prefix + "URL"], let origin = URL(string: address), origin.host == "127.0.0.1",
              let username = environment[prefix + "USER"], let password = environment[prefix + "PASSWORD"],
              let key = environment[prefix + "KEY"] else { throw XCTSkip("Run with the installed Moonbase Upcoming Releases Merge fixture.") }
        struct Receipt: Decodable {
            let attempts, accepted, wrongViewer, unexpectedWrites, appWrites: Int
            let revised, lostAcknowledgement, exactMobileValues, exactResolvedValues, peerUnchanged: Bool
            let unrelatedPreserved, globalAndTVPreserved: Bool
            let readsAfterLoss: [String]
        }
        let app = XCUIApplication()
        continueAfterFailure = false
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        defer { app.terminate() }

        func tap(_ target: XCUIElement) {
            for _ in 0..<8 {
                if target.isHittable { break }
                app.swipeUp()
            }
            XCTAssertTrue(target.isHittable, app.debugDescription)
            target.tap()
        }

        func openSettings() {
            let target = app.tabBars.buttons["Settings"].firstMatch
            let collapsed = app.tabBars.buttons.matching(NSPredicate(format: "value CONTAINS %@", "Collapsed")).firstMatch
            for _ in 0..<5 {
                if target.isHittable { break }
                if collapsed.exists, collapsed.isHittable { collapsed.tap() }
                else { app.swipeDown() }
            }
            XCTAssertTrue(target.isHittable, app.debugDescription)
            target.tap()
            tap(app.buttons["settings.release-calendar"].firstMatch)
            XCTAssertTrue(app.navigationBars["Calendar Settings"].waitForExistence(timeout: 8), app.debugDescription)
        }

        func status(_ expected: String) {
            let notice = app.staticTexts.matching(NSPredicate(format: "identifier == %@ AND label == %@",
                "calendar.preferences.import-status", expected)).firstMatch
            for attempt in 0..<8 {
                if notice.waitForExistence(timeout: 2) { break }
                if attempt < 4 { app.swipeDown() }
                else { app.swipeUp() }
            }
            XCTAssertTrue(notice.exists, app.debugDescription)
        }

        func receipt(_ phase: String = "state") async throws -> Receipt {
            var request = URLRequest(url: origin.appending(path: "fixture/upcoming-merge/" + phase))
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
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)
        let prompt = app.sheets["Save Password?"].firstMatch
        let notNow = prompt.buttons["Not Now"].firstMatch
        if notNow.waitForExistence(timeout: 4) {
            notNow.tap()
            if !prompt.waitForNonExistence(timeout: 2), notNow.isHittable {
                notNow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            XCTAssertTrue(prompt.waitForNonExistence(timeout: 5), app.debugDescription)
        }

        func selectHome() {
            let target = app.tabBars.buttons["Home"].firstMatch
            for _ in 0..<5 {
                if target.isHittable { break }
                app.swipeDown()
            }
            XCTAssertTrue(target.isHittable, app.debugDescription)
            target.tap()
        }

        func reveal(_ target: XCUIElement, towardsTop: Bool = false) {
            for attempt in 0..<10 {
                if target.isHittable { return }
                let top = attempt < 5 ? towardsTop : !towardsTop
                if top { app.swipeDown() }
                else { app.swipeUp() }
            }
            XCTFail("Could not reach \(target.identifier). \(app.debugDescription)")
        }

        func toggle(_ id: String, to value: String) {
            let control = app.switches[id].firstMatch
            reveal(control)
            let bar = app.navigationBars["Edit Home"].firstMatch
            if bar.exists && control.frame.midY < bar.frame.maxY + 65 {
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.28))
                start.press(forDuration: 0.08, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.52)))
                reveal(control)
            }
            let child = control.switches.firstMatch
            if child.exists { child.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
            else { control.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap() }
            let change = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in control.value as? String == value }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [change], timeout: 5), .completed, app.debugDescription)
        }

        let settingsBar = app.navigationBars["Calendar Settings"]
        let homeOptions = app.buttons["home.options"].firstMatch
        let homeMerge = app.switches["home.calendar.merge"].firstMatch
        let film = app.buttons["home.calendar.release.radarr:811:digital"].firstMatch
        let episode = app.buttons["home.calendar.release.sonarr:812"].firstMatch
        let merged = app.staticTexts["Upcoming Releases"].firstMatch
        let movies = app.staticTexts["Upcoming Movies"].firstMatch
        let shows = app.staticTexts["Upcoming TV Shows"].firstMatch
        let mergeSettings = app.buttons["calendar.preferences.upcoming-merge"].firstMatch
        let ownedImport = app.buttons["calendar.preferences.import-merge"].firstMatch
        let ownedReview = app.buttons["calendar.preferences.publish-merge"].firstMatch
        let mergeSetting = app.switches["calendar.preferences.release-merge"].firstMatch
        let verification = app.buttons["calendar.preferences.verify-publish"].firstMatch

        func editHome() {
            reveal(homeOptions, towardsTop: true)
            homeOptions.tap()
            tap(app.buttons["Edit Home"].firstMatch)
        }
        func doneEditing() {
            tap(app.buttons["Done"].firstMatch)
        }
        func openMergeSettings() {
            openSettings()
            reveal(mergeSettings)
            XCTAssertTrue(mergeSettings.isHittable, app.debugDescription)
            mergeSettings.coordinate(withNormalizedOffset: CGVector(dx: 0.28, dy: 0.5)).tap()
            for _ in 0..<4 where !mergeSetting.exists { app.swipeUp() }
            XCTAssertTrue(mergeSetting.exists, app.debugDescription)
        }

        selectHome()
        editHome()
        for _ in 0..<6 where !homeMerge.exists { app.swipeUp() }
        XCTAssertTrue(homeMerge.exists)
        XCTAssertFalse(homeMerge.isEnabled)
        doneEditing()
        editHome()
        toggle("home.row.calendar:movies", to: "1")
        toggle("home.row.calendar:shows", to: "1")
        toggle("home.calendar.merge", to: "1")
        doneEditing()

        reveal(film)
        XCTAssertTrue(merged.exists)
        XCTAssertTrue(episode.exists)

        editHome()
        toggle("home.row.calendar:shows", to: "0")
        doneEditing()
        reveal(film)
        XCTAssertTrue(merged.exists, app.debugDescription)
        XCTAssertTrue(episode.exists, "A previously merged Home keeps its legacy presentation until the dedicated settings control opens.")

        openMergeSettings()
        for _ in 0..<5 where !mergeSetting.exists { app.swipeUp() }
        XCTAssertTrue(mergeSetting.exists)
        XCTAssertFalse(mergeSetting.isEnabled)
        XCTAssertEqual(mergeSetting.value as? String, "0")
        for _ in 0..<5 where !ownedReview.exists { app.swipeUp() }
        XCTAssertTrue(ownedImport.exists && ownedReview.exists)
        XCTAssertFalse(ownedImport.isEnabled)
        XCTAssertFalse(ownedReview.isEnabled)
        let refused = try await receipt()
        XCTAssertEqual(refused.attempts, 0)
        tap(settingsBar.buttons["BackButton"].firstMatch)

        selectHome()
        reveal(film)
        XCTAssertTrue(movies.exists)
        XCTAssertFalse(merged.exists)
        XCTAssertFalse(episode.exists)

        editHome()
        toggle("home.row.calendar:shows", to: "1")
        doneEditing()
        openMergeSettings()
        reveal(ownedImport)
        ownedImport.tap()
        status("Upcoming Releases Merge Imported")
        tap(settingsBar.buttons["BackButton"].firstMatch)

        selectHome()
        reveal(film)
        XCTAssertTrue(merged.exists)
        XCTAssertTrue(episode.exists)
        film.tap()
        let details = app.navigationBars["Fixture Merge Film"].firstMatch
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        tap(details.buttons["BackButton"].firstMatch)
        reveal(film)
        XCTAssertTrue(merged.exists)
        XCTAssertTrue(episode.exists)

        openMergeSettings()
        toggle("calendar.preferences.release-merge", to: "0")
        reveal(ownedReview)
        ownedReview.tap()
        let review = app.navigationBars["Publish Upcoming Releases Merge"].firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["calendar.publish.review.merge"].firstMatch.exists)
        XCTAssertFalse(app.descendants(matching: .any)["calendar.publish.review.upcoming.radarrCalendarShowCinema"].firstMatch.exists)
        tap(review.buttons["Publish"].firstMatch)
        status("Calendar Publish Needs Verification")
        let accepted = try await receipt()
        XCTAssertEqual(accepted.attempts, 1)
        XCTAssertTrue(accepted.accepted == 1 && accepted.exactMobileValues && accepted.exactResolvedValues)

        tap(settingsBar.buttons["BackButton"].firstMatch)
        tap(app.buttons["settings.release-calendar"].firstMatch)
        tap(verification)
        status("Upcoming Releases Merge Published")
        let verified = try await receipt()
        XCTAssertEqual(verified.attempts, 1)
        XCTAssertTrue(verified.lostAcknowledgement && verified.peerUnchanged && verified.unrelatedPreserved && verified.globalAndTVPreserved)
        XCTAssertTrue(verified.readsAfterLoss.contains("/Moonfin/Settings/Resolved/mobile"))
        XCTAssertEqual(verified.wrongViewer + verified.unexpectedWrites + verified.appWrites, 0)

        selectHome()
        reveal(film)
        XCTAssertTrue(movies.exists)
        reveal(episode)
        XCTAssertTrue(shows.exists)
        XCTAssertFalse(merged.exists)
    }

    @MainActor
    func testSignedIPhoneTransfersUpcomingReleaseSettingsAcrossHomeAndCalendar() async throws {
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_UPCOMING_RELEASES_SYNC_"
        guard let address = environment[prefix + "URL"], let origin = URL(string: address), origin.host == "127.0.0.1",
              let username = environment[prefix + "USER"], let password = environment[prefix + "PASSWORD"],
              let key = environment[prefix + "KEY"] else { throw XCTSkip("Run with the installed Moonbase Upcoming Releases fixture.") }
        struct Receipt: Decodable {
            let attempts, accepted, wrongViewer, unexpectedWrites, appWrites: Int
            let revised, lostAcknowledgement, exactMobileValues, exactResolvedValues, peerUnchanged: Bool
            let unrelatedPreserved, globalAndTVPreserved: Bool
            let readsAfterLoss: [String]
        }
        let app = XCUIApplication()
        continueAfterFailure = false
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        defer { app.terminate() }

        func tap(_ target: XCUIElement) {
            for _ in 0..<8 {
                if target.isHittable { break }
                app.swipeUp()
            }
            XCTAssertTrue(target.isHittable, app.debugDescription)
            target.tap()
        }

        func openSettings() {
            let target = app.tabBars.buttons["Settings"].firstMatch
            let collapsed = app.tabBars.buttons.matching(NSPredicate(format: "value CONTAINS %@", "Collapsed")).firstMatch
            for _ in 0..<5 {
                if target.isHittable { break }
                if collapsed.exists, collapsed.isHittable { collapsed.tap() }
                else { app.swipeDown() }
            }
            XCTAssertTrue(target.isHittable, app.debugDescription)
            target.tap()
            tap(app.buttons["settings.release-calendar"].firstMatch)
            XCTAssertTrue(app.navigationBars["Calendar Settings"].waitForExistence(timeout: 8), app.debugDescription)
        }

        func status(_ expected: String) {
            let notice = app.staticTexts.matching(NSPredicate(format: "identifier == %@ AND label == %@",
                "calendar.preferences.import-status", expected)).firstMatch
            for _ in 0..<4 {
                if notice.waitForExistence(timeout: 2) { break }
                app.swipeUp()
            }
            XCTAssertTrue(notice.exists, app.debugDescription)
        }

        func receipt(_ phase: String = "state") async throws -> Receipt {
            var request = URLRequest(url: origin.appending(path: "fixture/upcoming-releases-sync/" + phase))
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
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)
        let prompt = app.sheets["Save Password?"].firstMatch
        let notNow = prompt.buttons["Not Now"].firstMatch
        if notNow.waitForExistence(timeout: 4) {
            notNow.tap()
            if !prompt.waitForNonExistence(timeout: 2), notNow.isHittable {
                notNow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            XCTAssertTrue(prompt.waitForNonExistence(timeout: 5), app.debugDescription)
        }

        func selectHome() {
            let target = app.tabBars.buttons["Home"].firstMatch
            for _ in 0..<5 {
                if target.isHittable { break }
                app.swipeDown()
            }
            XCTAssertTrue(target.isHittable, app.debugDescription)
            target.tap()
        }

        func reveal(_ target: XCUIElement, towardsTop: Bool = false) {
            for attempt in 0..<10 {
                if target.isHittable { return }
                let top = attempt < 5 ? towardsTop : !towardsTop
                if top { app.swipeDown() }
                else { app.swipeUp() }
            }
            XCTFail("Could not reach \(target.identifier). \(app.debugDescription)")
        }

        func toggle(_ id: String, to value: String) {
            let control = app.switches[id].firstMatch
            reveal(control)
            let child = control.switches.firstMatch
            if child.exists { child.tap() }
            else { control.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap() }
            let change = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in control.value as? String == value }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [change], timeout: 5), .completed, app.debugDescription)
        }

        let settingsBar = app.navigationBars["Calendar Settings"]
        let homeOptions = app.buttons["home.options"].firstMatch
        let homeCalendar = app.buttons["home.release-calendar"].firstMatch
        let menu = app.buttons["calendar.preferences.upcoming-sync"].firstMatch
        let review = app.navigationBars["Publish Upcoming Releases Settings"]
        let verification = app.buttons["calendar.preferences.verify-publish"].firstMatch
        let homeFilm = app.buttons["home.calendar.release.radarr:801:cinema"].firstMatch
        let homeDigital = app.buttons["home.calendar.release.radarr:802:digital"].firstMatch
        let calendarFilm = app.buttons["calendar.release.radarr:801:cinema"].firstMatch
        let calendarDigital = app.buttons["calendar.release.radarr:802:digital"].firstMatch
        let calendarBar = app.navigationBars["Release Calendar"]

        func menuAction(_ title: String) {
            reveal(menu)
            menu.tap()
            let action = app.buttons[title].firstMatch
            XCTAssertTrue(action.waitForExistence(timeout: 5), app.debugDescription)
            action.tap()
        }

        func startReview() {
            menuAction("Review and Publish Upcoming Releases Settings")
            XCTAssertTrue(review.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(app.descendants(matching: .any)["calendar.publish.review.upcoming.radarrCalendarShowCinema"].firstMatch.exists)
            XCTAssertFalse(app.descendants(matching: .any)["calendar.publish.review.upcoming.calendarRowSeeAll"].firstMatch.exists)
            XCTAssertFalse(app.descendants(matching: .any)["calendar.publish.review.movies"].firstMatch.exists)
        }

        selectHome()
        XCTAssertTrue(homeCalendar.waitForExistence(timeout: 12), app.debugDescription)
        tap(homeOptions)
        tap(app.buttons["Edit Home"].firstMatch)
        toggle("Upcoming Movies", to: "1")
        tap(app.buttons["Done"].firstMatch)
        reveal(homeFilm)
        XCTAssertTrue(homeFilm.exists, app.debugDescription)

        openSettings()
        menuAction("Import Upcoming Releases Settings from Moonbase")
        status("Upcoming Releases Settings Imported")
        let imported = try await receipt()
        XCTAssertEqual(imported.attempts, 0)
        tap(settingsBar.buttons["BackButton"].firstMatch)

        selectHome()
        reveal(homeDigital)
        XCTAssertFalse(homeFilm.exists)
        XCTAssertFalse(app.buttons["home.calendar.all.calendar:movies"].exists)
        reveal(homeCalendar, towardsTop: true)
        homeCalendar.tap()
        XCTAssertTrue(calendarBar.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(calendarDigital.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(calendarFilm.exists)
        tap(calendarBar.buttons["BackButton"].firstMatch)

        openSettings()
        toggle("calendar.preferences.release.cinema", to: "1")
        startReview()
        tap(review.buttons["Cancel"].firstMatch)
        let cancelled = try await receipt()
        XCTAssertEqual(cancelled.attempts, 0)

        startReview()
        let changed = try await receipt("revise")
        XCTAssertTrue(changed.revised)
        tap(review.buttons["Publish"].firstMatch)
        status("Upcoming Releases Settings Could Not Be Published")
        let refused = try await receipt()
        XCTAssertEqual(refused.attempts, 0)

        startReview()
        tap(review.buttons["Publish"].firstMatch)
        status("Calendar Publish Needs Verification")
        let accepted = try await receipt()
        XCTAssertEqual(accepted.attempts, 1)
        XCTAssertEqual(accepted.accepted, 1)
        XCTAssertTrue(accepted.lostAcknowledgement && accepted.exactMobileValues && accepted.exactResolvedValues)

        tap(settingsBar.buttons["BackButton"].firstMatch)
        tap(app.buttons["settings.release-calendar"].firstMatch)
        tap(verification)
        status("Upcoming Releases Settings Published")
        let verified = try await receipt()
        XCTAssertEqual(verified.attempts, 1)
        XCTAssertTrue(verified.readsAfterLoss.contains("/Moonfin/Settings"))
        XCTAssertTrue(verified.readsAfterLoss.contains("/Moonfin/Settings/Resolved/mobile"))
        XCTAssertTrue(verified.peerUnchanged && verified.unrelatedPreserved && verified.globalAndTVPreserved)
        XCTAssertEqual(verified.wrongViewer + verified.unexpectedWrites + verified.appWrites, 0)

        selectHome()
        reveal(homeFilm)
        XCTAssertTrue(homeFilm.exists)
        XCTAssertFalse(app.buttons["home.calendar.all.calendar:movies"].exists)
    }

    @MainActor
    func testSignedIPhoneTransfersOnlyReviewedMobileCalendarAppearanceAndActions() async throws {
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_CALENDAR_PRESENTATION_"
        guard let address = environment[prefix + "URL"], let origin = URL(string: address), origin.host == "127.0.0.1",
              let username = environment[prefix + "USER"], let password = environment[prefix + "PASSWORD"],
              let key = environment[prefix + "KEY"] else { throw XCTSkip("Run with the installed Moonbase Calendar appearance and actions fixture.") }
        struct Receipt: Decodable {
            let attempts, accepted, wrongViewer, unexpectedWrites, appWrites: Int
            let revised, lostAcknowledgement, exactMobileValues, exactResolvedValues, peerUnchanged: Bool
            let unrelatedPreserved, globalAndTVPreserved, invalidRead: Bool
            let readsAfterLoss: [String]
        }
        let app = XCUIApplication()
        continueAfterFailure = false
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        defer { app.terminate() }

        func tap(_ target: XCUIElement) {
            for _ in 0..<8 {
                if target.isHittable { break }
                app.swipeUp()
            }
            XCTAssertTrue(target.isHittable, app.debugDescription)
            target.tap()
        }

        func openSettings() {
            let target = app.tabBars.buttons["Settings"].firstMatch
            let collapsed = app.tabBars.buttons.matching(NSPredicate(format: "value CONTAINS %@", "Collapsed")).firstMatch
            for _ in 0..<5 {
                if target.isHittable { break }
                if collapsed.exists, collapsed.isHittable { collapsed.tap() }
                else { app.swipeDown() }
            }
            XCTAssertTrue(target.isHittable, app.debugDescription)
            target.tap()
            tap(app.buttons["settings.release-calendar"].firstMatch)
            XCTAssertTrue(app.navigationBars["Calendar Settings"].waitForExistence(timeout: 8), app.debugDescription)
        }

        func status(_ expected: String) {
            let notice = app.staticTexts.matching(NSPredicate(format: "identifier == %@ AND label == %@",
                "calendar.preferences.import-status", expected)).firstMatch
            for _ in 0..<4 {
                if notice.waitForExistence(timeout: 2) { break }
                app.swipeUp()
            }
            XCTAssertTrue(notice.exists, app.debugDescription)
        }

        func receipt(_ phase: String = "state") async throws -> Receipt {
            var request = URLRequest(url: origin.appending(path: "fixture/calendar-presentation/" + phase))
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
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)
        let prompt = app.sheets["Save Password?"].firstMatch
        let notNow = prompt.buttons["Not Now"].firstMatch
        if notNow.waitForExistence(timeout: 4) {
            notNow.tap()
            if !prompt.waitForNonExistence(timeout: 2), notNow.isHittable {
                notNow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            XCTAssertTrue(prompt.waitForNonExistence(timeout: 5), app.debugDescription)
        }

        let reviewAction = app.buttons["calendar.preferences.publish-presentation"].firstMatch
        let importAction = app.buttons["calendar.preferences.import-presentation"].firstMatch
        let verification = app.buttons["calendar.preferences.verify-publish"].firstMatch
        let review = app.navigationBars["Publish Calendar Appearance and Actions"]
        let settingsBar = app.navigationBars["Calendar Settings"]
        let badges = app.switches["calendar.preferences.badges"].firstMatch
        let reminders = app.switches["calendar.preferences.reminders"].firstMatch
        let week = app.descendants(matching: .any)["calendar.preferences.week"].firstMatch
        let color = app.descendants(matching: .any)["calendar.preferences.color"].firstMatch
        let selection = app.descendants(matching: .any)["calendar.preferences.selection"].firstMatch
        let episodes = app.switches["calendar.preferences.episodes"].firstMatch

        func find(_ target: XCUIElement, towardsTop: Bool = false) {
            for attempt in 0..<10 {
                if target.isHittable { return }
                let scrollTowardsTop = attempt < 5 ? towardsTop : !towardsTop
                if scrollTowardsTop { app.swipeDown() }
                else { app.swipeUp() }
            }
            XCTFail("Could not reach \(target.identifier). \(app.debugDescription)")
        }

        func toggle(_ control: XCUIElement, to value: String) {
            find(control)
            let child = control.switches.firstMatch
            if child.exists { child.tap() }
            else { control.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap() }
            let change = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in control.value as? String == value }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [change], timeout: 5), .completed, app.debugDescription)
        }

        func startReview() {
            find(reviewAction)
            reviewAction.tap()
            XCTAssertTrue(review.waitForExistence(timeout: 8), app.debugDescription)
            let reviewedWeek = app.descendants(matching: .any)["calendar.publish.review.week"].firstMatch
            XCTAssertTrue(reviewedWeek.exists, app.debugDescription)
            XCTAssertTrue(app.descendants(matching: .any)["calendar.publish.review.badges"].firstMatch.exists)
            XCTAssertTrue(app.descendants(matching: .any)["calendar.publish.review.reminders"].firstMatch.exists)
            XCTAssertFalse(app.descendants(matching: .any)["calendar.publish.review.episodes"].firstMatch.exists)
            XCTAssertFalse(app.descendants(matching: .any)["calendar.publish.review.libraries"].firstMatch.exists)
        }

        openSettings()
        find(reminders)
        XCTAssertEqual(reminders.value as? String, "1")
        toggle(reminders, to: "0")

        find(importAction, towardsTop: true)
        importAction.tap()
        status("Calendar Appearance and Actions Imported")
        find(badges, towardsTop: true)
        XCTAssertEqual(badges.value as? String, "0")
        XCTAssertTrue(week.label.contains("Monday") || (week.value as? String) == "Monday", app.debugDescription)
        XCTAssertTrue(color.label.contains("Status") || (color.value as? String) == "Status", app.debugDescription)
        find(selection)
        XCTAssertTrue(selection.label.contains("Play") || (selection.value as? String) == "Play", app.debugDescription)
        XCTAssertEqual(reminders.value as? String, "0")
        find(episodes, towardsTop: true)
        XCTAssertEqual(episodes.value as? String, "1")
        let imported = try await receipt()
        XCTAssertEqual(imported.attempts, 0)

        let malformed = try await receipt("invalid")
        XCTAssertTrue(malformed.invalidRead)
        find(importAction)
        importAction.tap()
        status("Calendar Appearance and Actions Could Not Be Imported")
        find(badges, towardsTop: true)
        XCTAssertEqual(badges.value as? String, "0")

        tap(week)
        tap(app.buttons["Sunday"].firstMatch)
        toggle(badges, to: "1")
        startReview()
        tap(review.buttons["Cancel"].firstMatch)
        let cancelled = try await receipt()
        XCTAssertEqual(cancelled.attempts, 0)

        startReview()
        let changed = try await receipt("revise")
        XCTAssertTrue(changed.revised)
        tap(review.buttons["Publish"].firstMatch)
        status("Calendar Appearance and Actions Could Not Be Published")
        let refused = try await receipt()
        XCTAssertEqual(refused.attempts, 0)

        startReview()
        tap(review.buttons["Publish"].firstMatch)
        status("Calendar Publish Needs Verification")
        let accepted = try await receipt()
        XCTAssertEqual(accepted.attempts, 1)
        XCTAssertEqual(accepted.accepted, 1)
        XCTAssertTrue(accepted.lostAcknowledgement && accepted.exactMobileValues && accepted.exactResolvedValues)
        XCTAssertFalse(reviewAction.exists)

        tap(settingsBar.buttons["BackButton"].firstMatch)
        tap(app.buttons["settings.release-calendar"].firstMatch)
        tap(verification)
        status("Calendar Appearance and Actions Published")
        let verified = try await receipt()
        XCTAssertEqual(verified.attempts, 1)
        XCTAssertTrue(verified.readsAfterLoss.contains("/Moonfin/Settings"))
        XCTAssertTrue(verified.readsAfterLoss.contains("/Moonfin/Settings/Resolved/mobile"))
        XCTAssertTrue(verified.peerUnchanged && verified.unrelatedPreserved && verified.globalAndTVPreserved)
        XCTAssertFalse(verification.exists)

        find(reviewAction)
        reviewAction.tap()
        status("Calendar Appearance and Actions Already Up to Date")
        let final = try await receipt()
        XCTAssertEqual(final.attempts, 1)
        XCTAssertEqual(final.wrongViewer + final.unexpectedWrites + final.appWrites, 0)
    }

    @MainActor
    func testSignedIPhonePublishesOnlyReviewedMobileCalendarFilters() async throws {
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_CALENDAR_PUBLISH_"
        guard let address = environment[prefix + "URL"], let origin = URL(string: address), origin.host == "127.0.0.1",
              let username = environment[prefix + "USER"], let password = environment[prefix + "PASSWORD"],
              let key = environment[prefix + "KEY"] else { throw XCTSkip("Run with the installed Moonbase publish fixture.") }
        struct Receipt: Decodable {
            let attempts, accepted, wrongViewer, unexpectedWrites, appWrites: Int
            let revised, lostAcknowledgement, exactMobileValues, exactResolvedValues, peerUnchanged: Bool
            let unrelatedPreserved, globalAndTVPreserved: Bool
            let readsAfterLoss: [String]
        }
        let app = XCUIApplication()
        continueAfterFailure = false
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        defer { app.terminate() }

        func tap(_ target: XCUIElement) {
            for _ in 0..<8 {
                if target.isHittable { break }
                app.swipeUp()
            }
            XCTAssertTrue(target.isHittable, app.debugDescription)
            target.tap()
        }

        func openSettings() {
            let target = app.tabBars.buttons["Settings"].firstMatch
            let collapsed = app.tabBars.buttons.matching(NSPredicate(format: "value CONTAINS %@", "Collapsed")).firstMatch
            for _ in 0..<5 {
                if target.isHittable { break }
                if collapsed.exists, collapsed.isHittable { collapsed.tap() }
                else { app.swipeDown() }
            }
            XCTAssertTrue(target.isHittable, app.debugDescription)
            target.tap()
            tap(app.buttons["settings.release-calendar"].firstMatch)
            XCTAssertTrue(app.navigationBars["Calendar Settings"].waitForExistence(timeout: 8), app.debugDescription)
        }

        func status(_ expected: String) {
            let notice = app.staticTexts.matching(NSPredicate(format: "identifier == %@ AND label == %@",
                "calendar.preferences.import-status", expected)).firstMatch
            for _ in 0..<4 {
                if notice.waitForExistence(timeout: 2) { break }
                app.swipeUp()
            }
            XCTAssertTrue(notice.exists, app.debugDescription)
        }

        func receipt(_ phase: String = "state") async throws -> Receipt {
            var request = URLRequest(url: origin.appending(path: "fixture/calendar-publish/" + phase))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            if phase != "state" { request.httpMethod = "POST" }
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        let reviewAction = app.buttons["calendar.preferences.publish-filters"].firstMatch
        let verification = app.buttons["calendar.preferences.verify-publish"].firstMatch
        let review = app.navigationBars["Publish Calendar Filters"]
        func startReview() {
            tap(reviewAction)
            XCTAssertTrue(review.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(app.descendants(matching: .any)["calendar.publish.review.episodes"].firstMatch.exists)
            XCTAssertTrue(app.staticTexts["All Libraries"].firstMatch.exists, app.debugDescription)
            XCTAssertFalse(app.descendants(matching: .any)["calendar.publish.review.movies"].firstMatch.exists)
            XCTAssertFalse(app.descendants(matching: .any)["calendar.publish.review.specials"].firstMatch.exists)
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
        if notNow.waitForExistence(timeout: 4) {
            notNow.tap()
            if !prompt.waitForNonExistence(timeout: 2), notNow.isHittable {
                notNow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            XCTAssertTrue(prompt.waitForNonExistence(timeout: 5), app.debugDescription)
        }

        openSettings()
        tap(app.buttons["calendar.preferences.import-filters"].firstMatch)
        status("Calendar Filters Imported")
        tap(reviewAction)
        status("Calendar Filters Already Up to Date")
        XCTAssertFalse(review.exists)
        let noChange = try await receipt()
        XCTAssertEqual(noChange.attempts, 0)

        let episodes = app.switches["calendar.preferences.episodes"].firstMatch
        app.swipeDown()
        app.swipeDown()
        for _ in 0..<4 where !episodes.isHittable { app.swipeUp() }
        XCTAssertTrue(episodes.isHittable, app.debugDescription)
        XCTAssertGreaterThan(episodes.frame.midY, app.navigationBars["Calendar Settings"].frame.maxY + 100)
        XCTAssertEqual(episodes.value as? String, "0")
        let innerSwitch = episodes.switches.firstMatch
        let toggle = innerSwitch.exists ? innerSwitch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                                        : episodes.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5))
        toggle.tap()
        let episodeToggleEnabled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in episodes.value as? String == "1" }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [episodeToggleEnabled], timeout: 5), .completed, app.debugDescription)
        tap(app.buttons["calendar.preferences.libraries"].firstMatch)
        tap(app.buttons["All Libraries"].firstMatch)
        tap(app.navigationBars.buttons["BackButton"].firstMatch)

        startReview()
        tap(review.buttons["Cancel"].firstMatch)
        let cancelled = try await receipt()
        XCTAssertEqual(cancelled.attempts, 0)

        startReview()
        let changed = try await receipt("revise")
        XCTAssertTrue(changed.revised)
        tap(review.buttons["Publish"].firstMatch)
        status("Calendar Filters Could Not Be Published")
        let refused = try await receipt()
        XCTAssertEqual(refused.attempts, 0)

        startReview()
        tap(review.buttons["Publish"].firstMatch)
        status("Calendar Publish Needs Verification")
        let accepted = try await receipt()
        XCTAssertEqual(accepted.attempts, 1)
        XCTAssertEqual(accepted.accepted, 1)
        XCTAssertTrue(accepted.lostAcknowledgement)
        XCTAssertTrue(accepted.exactMobileValues && accepted.exactResolvedValues)
        XCTAssertFalse(reviewAction.exists)

        tap(app.navigationBars.buttons["BackButton"].firstMatch)
        tap(app.buttons["settings.release-calendar"].firstMatch)
        tap(verification)
        status("Calendar Filters Published")
        let verified = try await receipt()
        XCTAssertEqual(verified.attempts, 1)
        XCTAssertTrue(verified.readsAfterLoss.contains("/Moonfin/Settings"))
        XCTAssertTrue(verified.readsAfterLoss.contains("/Moonfin/Settings/Resolved/mobile"))
        XCTAssertTrue(verified.peerUnchanged && verified.unrelatedPreserved && verified.globalAndTVPreserved)
        XCTAssertFalse(verification.exists)

        tap(reviewAction)
        status("Calendar Filters Already Up to Date")
        let final = try await receipt()
        XCTAssertEqual(final.attempts, 1)
        XCTAssertEqual(final.wrongViewer + final.unexpectedWrites + final.appWrites, 0)
    }

    @MainActor
    func testSignedIPhoneImportsOnlyVerifiedMobileCalendarFilters() async throws {
        let env = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_CALENDAR_IMPORT_"
        guard let address = env[prefix + "URL"], let origin = URL(string: address), origin.host == "127.0.0.1",
              let username = env[prefix + "USER"], let password = env[prefix + "PASSWORD"],
              let key = env[prefix + "KEY"] else { throw XCTSkip("Run with the installed Moonbase Calendar suite.") }
        struct Receipt: Decodable {
            let appWrites, wrongViewer, raceCount: Int
            let reads: [String]
        }
        let app = XCUIApplication()
        continueAfterFailure = false
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        defer { app.terminate() }

        func tap(_ target: XCUIElement) {
            for _ in 0..<9 {
                if target.isHittable { break }
                app.swipeUp()
            }
            XCTAssertTrue(target.isHittable, app.debugDescription)
            target.tap()
        }

        func tab(_ name: String) {
            let target = app.tabBars.buttons[name].firstMatch
            let collapsed = app.tabBars.buttons.matching(NSPredicate(format: "value CONTAINS %@", "Collapsed")).firstMatch
            for _ in 0..<5 {
                if target.isHittable { break }
                if collapsed.exists, collapsed.isHittable { collapsed.tap() }
                else { app.swipeDown() }
            }
            XCTAssertTrue(target.isHittable, app.debugDescription)
            target.tap()
        }

        func back() { tap(app.navigationBars.buttons["BackButton"].firstMatch) }

        func calendarSettings() {
            tab("Settings")
            if !app.navigationBars["Calendar Settings"].exists { tap(app.buttons["settings.release-calendar"].firstMatch) }
            XCTAssertTrue(app.navigationBars["Calendar Settings"].waitForExistence(timeout: 8), app.debugDescription)
        }

        func calendar() {
            tab("Home")
            if !app.navigationBars["Release Calendar"].exists { tap(app.buttons["home.release-calendar"].firstMatch) }
            XCTAssertTrue(app.navigationBars["Release Calendar"].waitForExistence(timeout: 8), app.debugDescription)
        }

        func control(_ phase: String = "state") async throws -> Receipt {
            var request = URLRequest(url: origin.appending(path: "fixture/calendar-import/" + phase))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            if phase != "state" { request.httpMethod = "POST" }
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func importFilters(_ expected: String) {
            let action = app.buttons["calendar.preferences.import-filters"].firstMatch
            tap(action)
            let outcome = app.staticTexts.matching(NSPredicate(format: "identifier == %@ AND label == %@",
                "calendar.preferences.import-status", expected)).firstMatch
            for _ in 0..<4 {
                if outcome.waitForExistence(timeout: 2) { break }
                app.swipeUp()
            }
            XCTAssertTrue(outcome.exists, app.debugDescription)
        }

        func switchEpisodes(to enabled: Bool) {
            let row = app.switches["calendar.preferences.episodes"].firstMatch
            for _ in 0..<4 where !row.isHittable { app.swipeDown() }
            for _ in 0..<6 where !row.isHittable { app.swipeUp() }
            XCTAssertTrue(row.isHittable, app.debugDescription)
            XCTAssertEqual(row.value as? String, enabled ? "0" : "1")
            let internalSwitch = row.switches.firstMatch
            (internalSwitch.exists ? internalSwitch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                                   : row.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5))).tap()
            XCTAssertEqual(row.value as? String, enabled ? "1" : "0")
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
        if notNow.waitForExistence(timeout: 4) {
            notNow.tap()
            if !prompt.waitForNonExistence(timeout: 2), notNow.isHittable {
                notNow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            XCTAssertTrue(prompt.waitForNonExistence(timeout: 5), app.debugDescription)
        }

        let episode = app.buttons["calendar.release.sonarr:501"].firstMatch
        let special = app.buttons["calendar.release.sonarr:502"].firstMatch
        let other = app.buttons["calendar.release.sonarr:503"].firstMatch
        let film = app.buttons["calendar.release.radarr:601:digital"].firstMatch
        calendar()
        XCTAssertTrue(episode.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(other.exists && film.exists)
        XCTAssertFalse(special.exists)

        calendarSettings()
        importFilters("Calendar Filters Imported")
        back()
        calendar()
        XCTAssertTrue(episode.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(special.exists)
        XCTAssertFalse(other.exists || film.exists)
        chooseLayout("Month Grid", in: app)
        XCTAssertTrue(app.staticTexts["calendar.weekday.0"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(episode.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(special.exists)
        XCTAssertFalse(other.exists || film.exists)
        chooseLayout("Agenda", in: app)

        _ = try await control("empty")
        calendarSettings()
        switchEpisodes(to: false)
        importFilters("Calendar Filters Imported")
        switchEpisodes(to: true)
        back()
        calendar()
        XCTAssertTrue(other.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(episode.exists && special.exists && film.exists)

        _ = try await control("foreign")
        calendarSettings()
        importFilters("Calendar Filters Could Not Be Imported")
        back()
        calendar()
        XCTAssertTrue(film.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(other.exists && special.exists)

        _ = try await control("stale")
        calendarSettings()
        importFilters("Calendar Filters Could Not Be Imported")
        back()
        calendar()
        XCTAssertTrue(film.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(other.exists && special.exists)
        let final = try await control()
        XCTAssertEqual(final.appWrites, 0)
        XCTAssertEqual(final.wrongViewer, 0)
        XCTAssertEqual(final.raceCount, 1)
        XCTAssertTrue(final.reads.contains("/Moonfin/Settings/Resolved/mobile"))
    }

    @MainActor
    func testSignedProfileCalendarVisibilityWeekStartFormatsAndEpisodeBadges() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_CALENDAR_PREFERENCES_URL"],
              URL(string: address)?.host == "127.0.0.1" else {
            throw XCTSkip("Run with the loopback Calendar preferences fixture.")
        }
        continueAfterFailure = false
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
                               (app.textFields["login.username"], "viewer")] {
            tap(field)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"])
        let libraries = app.tabBars.buttons["Libraries"]
        XCTAssertTrue(libraries.waitForExistence(timeout: 12), app.debugDescription)
        let home = app.tabBars.buttons["Home"]
        let homeLink = app.buttons["home.release-calendar"]
        let settings = app.tabBars.buttons["Settings"]
        let preferences = app.buttons["settings.release-calendar"]
        let screen = app.navigationBars["Release Calendar"]
        let calendarSettings = app.navigationBars["Calendar Settings"]

        selectTab(home, in: app)
        XCTAssertTrue(homeLink.waitForExistence(timeout: 12), app.debugDescription)
        homeLink.tap()
        XCTAssertTrue(screen.waitForExistence(timeout: 8), app.debugDescription)
        chooseLayout("Agenda", in: app)
        let episode = app.buttons["calendar.release.sonarr:303"]
        let cinema = app.buttons["calendar.release.radarr:401:cinema"]
        let digital = app.buttons["calendar.release.radarr:402:digital"]
        XCTAssertTrue(episode.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(episode.staticTexts["Season Premiere"].exists)
        XCTAssertTrue(cinema.exists)
        XCTAssertTrue(digital.exists)

        selectTab(settings, in: app)
        tap(preferences)
        let week = app.descendants(matching: .any)["calendar.preferences.week"].firstMatch
        XCTAssertTrue(week.waitForExistence(timeout: 8), app.debugDescription)
        week.tap()
        app.buttons["Monday"].tap()
        switchControl("calendar.preferences.badges", in: app).tap()
        tap(switchControl("calendar.preferences.release.cinema", in: app))
        calendarSettings.buttons["BackButton"].tap()

        selectTab(home, in: app)
        if !screen.exists { homeLink.tap() }
        XCTAssertTrue(episode.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(episode.staticTexts["Season Premiere"].exists)
        XCTAssertFalse(cinema.exists)
        XCTAssertTrue(digital.exists)
        chooseLayout("Month Grid", in: app)
        let weekday = app.staticTexts["calendar.weekday.0"]
        XCTAssertTrue(weekday.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(weekday.label, "Monday")
        chooseLayout("Agenda", in: app)

        selectTab(settings, in: app)
        tap(preferences)
        switchControl("calendar.preferences.navigation", in: app).tap()
        calendarSettings.buttons["BackButton"].tap()
        selectTab(libraries, in: app)
        XCTAssertFalse(app.buttons["catalog.release-calendar"].exists)
        XCTAssertFalse(app.buttons["catalog.seerr"].exists)
        selectTab(home, in: app)
        if screen.exists { screen.buttons.firstMatch.tap() }
        XCTAssertTrue(homeLink.waitForNonExistence(timeout: 8), app.debugDescription)
    }

    @MainActor
    func testSignedCalendarLibraryPreferenceFiltersAllLayoutsAndSurvivesReopening() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_CALENDAR_LIBRARY_FILTER_URL"],
              URL(string: address)?.host == "127.0.0.1" else {
            throw XCTSkip("Run the authorized Calendar preferences fixture with --library-filter.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()

        func tap(_ element: XCUIElement) {
            for _ in 0..<6 where !element.isHittable { app.swipeUp() }
            XCTAssertTrue(element.isHittable)
            element.tap()
        }
        let todayEpisode = app.buttons["calendar.release.sonarr:303"]
        let film = app.buttons["calendar.release.radarr:401:cinema"]
        let archivedFilm = app.buttons["calendar.release.radarr:402:digital"]
        let unassigned = app.buttons["calendar.release.radarr:403:digital"]
        func verifyShowsOnly() {
            XCTAssertTrue(todayEpisode.waitForExistence(timeout: 10))
            XCTAssertFalse(film.exists)
            XCTAssertFalse(archivedFilm.exists)
            XCTAssertFalse(unassigned.exists)
        }
        func verifyAllReleases() {
            XCTAssertTrue(todayEpisode.waitForExistence(timeout: 10))
            XCTAssertTrue(film.exists)
            XCTAssertTrue(archivedFilm.exists)
            XCTAssertTrue(unassigned.exists)
        }

        for (field, value) in [(app.textFields["login.address"], address),
                               (app.textFields["login.username"], "viewer")] {
            tap(field)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"])
        let home = app.tabBars.buttons["Home"]
        let settings = app.tabBars.buttons["Settings"]
        let homeLink = app.buttons["home.release-calendar"]
        let calendar = app.navigationBars["Release Calendar"]
        let calendarSettings = app.navigationBars["Calendar Settings"]
        XCTAssertTrue(home.waitForExistence(timeout: 12))
        selectTab(home, in: app)
        XCTAssertTrue(homeLink.waitForExistence(timeout: 12))
        tap(homeLink)
        chooseLayout("Agenda", in: app)
        verifyAllReleases()
        tap(calendar.buttons["BackButton"])

        selectTab(settings, in: app)
        tap(app.buttons["settings.release-calendar"])
        XCTAssertTrue(calendarSettings.waitForExistence(timeout: 8))
        let preferences = app.descendants(matching: .any)["calendar.preferences.libraries"].firstMatch
        for _ in 0..<4 where !preferences.exists { app.swipeUp() }
        XCTAssertTrue(preferences.waitForExistence(timeout: 10), "Calendar Settings offers a persistent Libraries choice.")
        tap(preferences)
        let librarySettings = app.navigationBars["Libraries"]
        XCTAssertTrue(librarySettings.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["All Libraries"].exists)
        for id in ["films", "shows", "mixed", "archive"] {
            XCTAssertTrue(app.switches["calendar.preferences.library." + id].exists, "An eligible authorized library is offered.")
        }
        XCTAssertFalse(app.switches["calendar.preferences.library.music"].exists)
        let shows = switchControl("calendar.preferences.library.shows", in: app)
        XCTAssertEqual(shows.value as? String, "0")
        tap(shows)
        XCTAssertEqual(shows.value as? String, "1")
        tap(librarySettings.buttons["BackButton"])
        tap(calendarSettings.buttons["BackButton"])

        selectTab(home, in: app)
        tap(homeLink)
        verifyShowsOnly()
        chooseLayout("Month Grid", in: app)
        XCTAssertTrue(app.staticTexts["calendar.weekday.0"].waitForExistence(timeout: 8))
        verifyShowsOnly()
        chooseLayout("Countdown", in: app)
        let timer = app.staticTexts["calendar.countdown.timer"]
        XCTAssertTrue(timer.waitForExistence(timeout: 8))
        verifyShowsOnly()
        tap(calendar.buttons["BackButton"])
        tap(homeLink)
        XCTAssertTrue(timer.waitForExistence(timeout: 8))
        verifyShowsOnly()

        tap(app.buttons["calendar.options"])
        tap(app.buttons["calendar.options.libraries"])
        XCTAssertFalse(app.buttons["Music Catalog"].exists)
        tap(app.buttons["All Libraries"])
        chooseLayout("Agenda", in: app)
        verifyAllReleases()
    }

    @MainActor
    func testIPadAppColdLaunchRendersNativeSignInOnIOS27() throws {
        guard #available(iOS 27.0, *), UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("Run the iOS 27 scene startup regression on a dedicated iPad.")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--fresh", "-finishedWelcome", "YES",
                               "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()
        defer { app.terminate() }

        XCTAssertTrue(app.textFields["login.address"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(app.state, .runningForeground)
    }

    @MainActor
    func testIPadCalendarMonthKeepsItsExactDayFiltersAndDetailsAcrossWidths() async throws {
        guard UIDevice.current.userInterfaceIdiom == .pad,
              let address = ProcessInfo.processInfo.environment["MOONFIN_CALENDAR_IPAD_LAYOUT_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run the signed month-width workflow on an iPad with its loopback Calendar fixture.")
        }
        struct Receipt: Decodable {
            struct Read: Decodable, Equatable { let source: String; let start: String; let end: String }
            let calendarReads: [Read]
            let unauthorizedCalendarReads: Int
            let mutations: [String]
        }

        let device = XCUIDevice.shared
        let app = XCUIApplication()
        continueAfterFailure = false
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO",
                               "-calendarSpoilerSafe", "NO"]
        device.orientation = .portrait
        app.launch()
        defer {
            app.terminate()
            device.orientation = .portrait
        }

        func until(_ predicate: @escaping () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
            let waiting = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in predicate() }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [waiting], timeout: 10), .completed, app.debugDescription, file: file, line: line)
        }
        func tap(_ element: XCUIElement) {
            for _ in 0..<5 where !element.isHittable { app.swipeUp() }
            XCTAssertTrue(element.isHittable, app.debugDescription)
            element.tap()
        }
        func receipt() async throws -> Receipt {
            let (data, response) = try await URLSession.shared.data(from: url.appending(path: "fixture/month-layout"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func measure(_ label: String, grid: XCUIElement, release: XCUIElement) {
            let text = "\(label) app: \(app.frame), grid: \(grid.frame), selected release: \(release.frame)"
            print(text)
            let item = XCTAttachment(string: text)
            item.name = label
            item.lifetime = .keepAlways
            add(item)
        }

        until { app.frame.width < app.frame.height }
        for (field, value) in [(app.textFields["login.address"], address),
                               (app.textFields["login.username"], "viewer")] {
            tap(field)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"])
        let home = app.navigationBars["Home"]
        XCTAssertTrue(home.waitForExistence(timeout: 15), app.debugDescription)
        device.orientation = .landscapeLeft
        until { app.frame.width > app.frame.height }
        let homeCalendar = app.buttons["home.release-calendar"].firstMatch
        if homeCalendar.waitForExistence(timeout: 4) {
            tap(homeCalendar)
        } else {
            tap(home.buttons["OverflowBarButtonItem"])
            tap(app.buttons["Release Calendar"].firstMatch)
        }
        chooseLayout("Month Grid", in: app)

        let grid = app.descendants(matching: .any).matching(identifier: "calendar.month.grid").firstMatch
        let calendar = app.navigationBars["Release Calendar"]
        XCTAssertTrue(calendar.waitForExistence(timeout: 8))
        let day = app.buttons["calendar.month.day.15"]
        let otherDay = app.buttons["calendar.month.day.20"]
        let release = app.buttons["calendar.release.sonarr:303"]
        let other = app.buttons["calendar.release.sonarr:304"]
        let cinema = app.buttons["calendar.release.radarr:401:cinema"]
        let digital = app.buttons["calendar.release.radarr:402:digital"]
        tap(day)
        XCTAssertTrue(cinema.waitForExistence(timeout: 8), app.debugDescription)
        tap(app.buttons["calendar.options"])
        tap(app.buttons["calendar.options.libraries"])
        tap(app.buttons["Shows"])
        XCTAssertTrue(cinema.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(release.waitForExistence(timeout: 8))
        XCTAssertTrue(day.isSelected)
        XCTAssertFalse(other.exists)
        until { grid.exists && grid.frame.maxX < release.frame.minX && release.frame.midY < grid.frame.maxY }
        measure("IPad calendar landscape", grid: grid, release: release)
        let before = try await receipt()
        XCTAssertFalse(before.calendarReads.isEmpty)

        device.orientation = .portrait
        until { app.frame.width < app.frame.height && grid.exists && release.exists && grid.frame.maxY < release.frame.minY }
        XCTAssertTrue(day.isSelected)
        XCTAssertFalse(cinema.exists || digital.exists || other.exists)
        measure("IPad calendar portrait", grid: grid, release: release)
        let rotated = try await receipt()
        XCTAssertEqual(rotated.calendarReads, before.calendarReads)

        tap(release)
        let details = app.navigationBars["Tablet Calendar Series"]
        let overview = app.staticTexts["Exact overview for the selected tablet day."]
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(overview.exists)
        device.orientation = .landscapeLeft
        until { app.frame.width > app.frame.height && details.exists && overview.exists }
        tap(details.buttons["BackButton"])
        XCTAssertTrue(calendar.waitForExistence(timeout: 8))
        until { grid.exists && release.exists && grid.frame.maxX < release.frame.minX }
        XCTAssertTrue(day.isSelected)
        XCTAssertFalse(cinema.exists || digital.exists || other.exists)
        measure("IPad calendar landscape after Details Back", grid: grid, release: release)

        tap(otherDay)
        XCTAssertTrue(other.waitForExistence(timeout: 8))
        XCTAssertTrue(release.waitForNonExistence(timeout: 8))
        XCTAssertTrue(otherDay.isSelected)
        XCTAssertFalse(digital.exists)
        let final = try await receipt()
        XCTAssertEqual(final.unauthorizedCalendarReads, 0)
        XCTAssertTrue(final.mutations.isEmpty)
        XCTAssertTrue(final.calendarReads.allSatisfy { read in
            before.calendarReads.contains(read)
        })
    }

    // Both pinned mobile Agenda layouts keep an eligible release’s reminder independent of selection.
    @MainActor
    func testIPadAgendaBellsScheduleAndCancelTheExactEpisodeAcrossLayouts() async throws {
        guard UIDevice.current.userInterfaceIdiom == .pad,
              let address = ProcessInfo.processInfo.environment["MOONFIN_CALENDAR_IPAD_AGENDA_REMINDERS_URL"],
              let origin = URL(string: address), origin.host == "127.0.0.1" else {
            throw XCTSkip("Run the signed iPad Agenda reminder companion fixture.")
        }
        struct Receipt: Decodable {
            struct Event: Decodable, Equatable {
                let method: String
                let owner: String
                let key: String?
                let keys: [String]
                let status: Int
            }

            let events: [Event]
            let viewers: [String: [String]]
            let reads: [String: Int]
            let unexpectedWrites: Int
            let unauthorized: Int
            let playback: Int
        }

        continueAfterFailure = false
        let device = XCUIDevice.shared
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO",
                               "-calendarSpoilerSafe", "NO"]
        device.orientation = .portrait
        app.launch()
        defer {
            app.terminate()
            device.orientation = .portrait
        }

        func until(_ predicate: @escaping () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
            let waiting = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in predicate() }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [waiting], timeout: 10), .completed, app.debugDescription, file: file, line: line)
        }
        func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(element.waitForExistence(timeout: 8), app.debugDescription, file: file, line: line)
            XCTAssertTrue(element.isHittable, app.debugDescription, file: file, line: line)
            element.tap()
        }
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: origin.appending(path: "fixture/ipad-agenda-reminders"))
            request.setValue("ipad-agenda-exact-reminders", forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func peerKeys() async throws -> [String] {
            struct Page: Decodable {
                struct Reminder: Decodable { let Key: String }
                let Reminders: [Reminder]
            }
            var request = URLRequest(url: origin.appending(path: "Moonfin/Calendar/Reminders"))
            request.setValue("MediaBrowser Token=\"fixture-calendar-peer-token\"", forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Page.self, from: data).Reminders.map(\.Key)
        }
        func bell(_ suffix: String) -> XCUIElement { app.buttons["calendar.agenda.reminder." + suffix].firstMatch }
        func release(_ suffix: String) -> XCUIElement { app.buttons["calendar.release." + suffix].firstMatch }

        for (field, value) in [(app.textFields["login.address"], address),
                               (app.textFields["login.username"], "viewer")] {
            tap(field)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"])
        let home = app.navigationBars["Home"]
        XCTAssertTrue(home.waitForExistence(timeout: 15), app.debugDescription)
        let savePassword = app.sheets["Save Password?"].buttons["Not Now"]
        if savePassword.waitForExistence(timeout: 3) { savePassword.tap() }
        device.orientation = .landscapeLeft
        until { app.frame.width > app.frame.height }
        let homeCalendar = app.buttons["home.release-calendar"].firstMatch
        if homeCalendar.waitForExistence(timeout: 4) {
            tap(homeCalendar)
        } else {
            tap(home.buttons["OverflowBarButtonItem"])
            tap(app.buttons["Release Calendar"].firstMatch)
        }

        let calendar = app.navigationBars["Release Calendar"].firstMatch
        let upcoming = app.buttons["Upcoming"].firstMatch
        let recent = app.buttons["Recently aired"].firstMatch
        let preview = app.descendants(matching: .any)["calendar.agenda.preview"].firstMatch
        let later = release("sonarr:502")
        let selectedBell = bell("sonarr:501")
        let otherBell = bell("radarr:451:cinema")
        let laterOverview = "A release beyond this month."
        XCTAssertTrue(calendar.waitForExistence(timeout: 10), app.debugDescription)
        until { preview.exists && upcoming.isSelected && selectedBell.label == "Remind me" }
        XCTAssertEqual(otherBell.label, "Remove Reminder")
        XCTAssertTrue(release("sonarr:505").exists && release("sonarr:506").exists, app.debugDescription)
        XCTAssertFalse(bell("sonarr:505").exists)
        XCTAssertFalse(bell("sonarr:506").exists)

        tap(later)
        until { later.isSelected && preview.staticTexts[laterOverview].exists }
        let peerBefore = try await peerKeys()
        XCTAssertEqual(peerBefore, ["episode:860:2:1", "movie:912"])
        let initial = try await receipt()
        XCTAssertEqual(initial.viewers["viewer"], ["movie:451"])
        XCTAssertTrue(initial.events.allSatisfy { $0.method == "GET" })
        XCTAssertEqual(initial.reads, ["sonarr": 1, "radarr": 1])

        tap(selectedBell)
        until { selectedBell.label == "Remove Reminder" && later.isSelected && preview.staticTexts[laterOverview].exists }
        XCTAssertTrue(calendar.exists && upcoming.isSelected)
        XCTAssertEqual(otherBell.label, "Remove Reminder")
        let scheduled = try await receipt()
        XCTAssertEqual(scheduled.viewers["viewer"], ["episode:860:2:1", "movie:451"])

        device.orientation = .portrait
        until { app.frame.width < app.frame.height && upcoming.isSelected
            && !preview.exists && selectedBell.label == "Remove Reminder" }
        tap(selectedBell)
        until { selectedBell.label == "Remind me" && calendar.exists && upcoming.isSelected }
        XCTAssertEqual(otherBell.label, "Remove Reminder")

        device.orientation = .landscapeLeft
        until { app.frame.width > app.frame.height && upcoming.isSelected && later.isSelected
            && preview.staticTexts[laterOverview].exists && selectedBell.label == "Remind me" }
        tap(recent)
        until { recent.isSelected && preview.staticTexts["The newest aired tablet episode."].exists }
        XCTAssertTrue(calendar.exists)
        XCTAssertFalse(selectedBell.exists)
        XCTAssertTrue(bell("sonarr:511").exists)

        let peerAfter = try await peerKeys()
        XCTAssertEqual(peerAfter, peerBefore)
        let final = try await receipt()
        XCTAssertEqual(final.viewers, ["viewer": ["movie:451"], "peer": peerBefore])
        XCTAssertEqual(final.reads, initial.reads)
        XCTAssertEqual(final.events.filter { $0.method != "GET" }, [
            .init(method: "POST", owner: "viewer", key: "episode:860:2:1", keys: ["episode:860:2:1", "movie:451"], status: 200),
            .init(method: "DELETE", owner: "viewer", key: "episode:860:2:1", keys: ["movie:451"], status: 204),
        ])
        XCTAssertEqual(final.unexpectedWrites, 0)
        XCTAssertEqual(final.unauthorized, 0)
        XCTAssertEqual(final.playback, 0)
    }

    @MainActor
    func testIPadCalendarAgendaKeepsAuthorizedPeriodSelectionAcrossLayouts() async throws {
        guard UIDevice.current.userInterfaceIdiom == .pad,
              let address = ProcessInfo.processInfo.environment["MOONFIN_CALENDAR_IPAD_AGENDA_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run the signed Agenda workflow on an iPad with its loopback Calendar fixture.")
        }
        struct Receipt: Decodable {
            struct Read: Decodable, Hashable { let source: String; let start: String; let end: String }
            let calendarReads: [Read]
            let unauthorizedCalendarReads: Int
            let mutations: [String]
        }

        let device = XCUIDevice.shared
        let app = XCUIApplication()
        continueAfterFailure = false
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO",
                               "-calendarSpoilerSafe", "NO"]
        device.orientation = .portrait
        app.launch()
        defer {
            app.terminate()
            device.orientation = .portrait
        }

        func until(_ predicate: @escaping () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
            let waiting = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in predicate() }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [waiting], timeout: 10), .completed, app.debugDescription, file: file, line: line)
        }
        func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(element.waitForExistence(timeout: 8), app.debugDescription, file: file, line: line)
            XCTAssertTrue(element.isHittable, app.debugDescription, file: file, line: line)
            element.tap()
        }
        func receipt() async throws -> Receipt {
            let (data, response) = try await URLSession.shared.data(from: url.appending(path: "fixture/agenda-layout"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func logGeometry(_ label: String, elements: [XCUIElement]) {
            let message = "\(label) app: \(app.frame), elements: \(elements.map(\.frame))"
            print(message)
            let attachment = XCTAttachment(string: message)
            attachment.name = label
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        for (field, value) in [(app.textFields["login.address"], address),
                               (app.textFields["login.username"], "viewer")] {
            tap(field)
            field.typeText(value)
        }
        let signIn = app.buttons["login.signIn"]
        for _ in 0..<5 where !signIn.isHittable { app.swipeUp() }
        tap(signIn)
        let home = app.navigationBars["Home"]
        XCTAssertTrue(home.waitForExistence(timeout: 15), app.debugDescription)
        device.orientation = .landscapeLeft
        until { app.frame.width > app.frame.height }
        let homeCalendar = app.buttons["home.release-calendar"].firstMatch
        if homeCalendar.waitForExistence(timeout: 4) {
            tap(homeCalendar)
        } else {
            tap(home.buttons["OverflowBarButtonItem"])
            tap(app.buttons["Release Calendar"].firstMatch)
        }
        let calendar = app.navigationBars["Release Calendar"]
        XCTAssertTrue(calendar.waitForExistence(timeout: 8))
        let upcoming = app.buttons["Upcoming"].firstMatch
        let recent = app.buttons["Recently aired"].firstMatch
        let film = app.buttons["calendar.release.radarr:451:cinema"]
        let next = app.buttons["calendar.release.sonarr:501"]
        let later = app.buttons["calendar.release.sonarr:502"]
        let newest = app.buttons["calendar.release.sonarr:511"]
        let earlier = app.buttons["calendar.release.sonarr:512"]
        let preview = app.descendants(matching: .any).matching(identifier: "calendar.agenda.preview").firstMatch
        let overview = "The exact earlier tablet episode."
        XCTAssertTrue(film.waitForExistence(timeout: 8), app.debugDescription)
        until { film.isSelected && preview.exists && film.frame.maxX < preview.frame.minX }
        XCTAssertTrue(upcoming.isSelected)
        XCTAssertTrue(preview.staticTexts["Today Tablet Film"].exists)
        XCTAssertFalse(newest.exists)
        let initial = try await receipt()
        XCTAssertEqual(Set(initial.calendarReads.map(\.source)), ["sonarr", "radarr"])
        XCTAssertEqual(Set(initial.calendarReads.map { [$0.start, $0.end] }).count, 1)

        tap(later)
        until { later.isSelected && preview.staticTexts["A release beyond this month."].exists }
        XCTAssertFalse(next.isSelected)
        XCTAssertTrue(calendar.exists)
        tap(film)
        until { film.isSelected && preview.staticTexts["Today Tablet Film"].exists }
        tap(app.buttons["calendar.options"])
        tap(app.buttons["calendar.options.libraries"])
        tap(app.buttons["Shows"])
        until { !film.exists && next.isSelected && preview.staticTexts["The first upcoming tablet episode."].exists }

        tap(recent)
        until { recent.isSelected && newest.isSelected && preview.staticTexts["The newest aired tablet episode."].exists }
        XCTAssertFalse(later.exists)
        tap(earlier)
        until { earlier.isSelected && preview.staticTexts[overview].exists }
        XCTAssertFalse(newest.isSelected)
        XCTAssertTrue(calendar.exists)
        let afterSelection = try await receipt()
        XCTAssertEqual(afterSelection.calendarReads, initial.calendarReads)
        logGeometry("IPad Agenda landscape", elements: [earlier, preview])

        tap(earlier)
        let details = app.navigationBars["Tablet Recent Series"]
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts[overview].exists)
        device.orientation = .portrait
        until { app.frame.width < app.frame.height && details.exists && app.staticTexts[overview].exists }
        tap(details.buttons["BackButton"])
        until { calendar.exists && recent.isSelected && earlier.exists && !preview.exists }
        XCTAssertFalse(film.exists || later.exists)
        logGeometry("IPad Agenda portrait", elements: [recent, earlier])

        tap(earlier)
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts[overview].exists)
        device.orientation = .landscapeLeft
        until { app.frame.width > app.frame.height && details.exists && app.staticTexts[overview].exists }
        tap(details.buttons["BackButton"])
        until { calendar.exists && recent.isSelected && earlier.isSelected && preview.staticTexts[overview].exists }
        logGeometry("IPad Agenda landscape after Details Back", elements: [earlier, preview])
        let afterRotation = try await receipt()
        XCTAssertEqual(afterRotation.calendarReads, initial.calendarReads)

        chooseLayout("Month Grid", in: app)
        let day = app.buttons["calendar.month.day.15"]
        let monthEpisode = app.buttons["calendar.release.sonarr:303"]
        let monthFilm = app.buttons["calendar.release.radarr:401:cinema"]
        tap(day)
        until { day.isSelected && monthEpisode.exists && !monthFilm.exists }
        chooseLayout("Agenda", in: app)
        until { recent.isSelected && earlier.isSelected && preview.staticTexts[overview].exists }
        chooseLayout("Month Grid", in: app)
        until { day.isSelected && monthEpisode.exists && !monthFilm.exists }
        let final = try await receipt()
        XCTAssertEqual(final.unauthorizedCalendarReads, 0)
        XCTAssertTrue(final.mutations.isEmpty)
        let newReads = Set(final.calendarReads).subtracting(initial.calendarReads)
        XCTAssertEqual(Set(newReads.map(\.source)), ["sonarr", "radarr"])
        XCTAssertEqual(Set(newReads.map { [$0.start, $0.end] }).count, 1)
    }

    @MainActor
    private func selectTab(_ tab: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<3 where !tab.exists { app.swipeDown() }
        XCTAssertTrue(tab.isHittable, app.debugDescription)
        tab.tap()
    }

    @MainActor
    private func chooseLayout(_ name: String, in app: XCUIApplication) {
        let options = app.buttons["calendar.options"]
        XCTAssertTrue(options.waitForExistence(timeout: 8), app.debugDescription)
        options.tap()
        app.buttons["Calendar Layout"].tap()
        app.buttons[name].tap()
    }

    @MainActor
    private func switchControl(_ id: String, in app: XCUIApplication) -> XCUIElement {
        let control = app.switches[id]
        XCTAssertTrue(control.waitForExistence(timeout: 8), app.debugDescription)
        return control.switches.firstMatch.exists ? control.switches.firstMatch : control
    }
}
#endif
