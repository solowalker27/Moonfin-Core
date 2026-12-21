import XCTest

#if os(iOS)
final class SeerrRequestManagementUITests: XCTestCase {
    @MainActor
    func testManagerPagesFiltersAndSafelyApprovesDeclinesAndRetries() throws {
        let app = try openRequests(username: "manager")
        let other = app.buttons["seerr.requests.row.28"]
        XCTAssertTrue(other.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["seerr.requests.filter"].label.contains("Pending"))

        let more = app.buttons["seerr.requests.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 8), app.debugDescription)
        more.tap()
        let series = app.buttons["seerr.requests.row.26"]
        XCTAssertTrue(series.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(series.staticTexts["Later Series"].waitForExistence(timeout: 8), app.debugDescription)
        series.tap()
        XCTAssertTrue(app.staticTexts["Quality, 4K"].waitForExistence(timeout: 8), app.debugDescription)
        confirm("approve", title: "Approve Request", in: app)
        XCTAssertTrue(app.staticTexts["Status, Requested"].waitForExistence(timeout: 8), app.debugDescription)
        backToRequests(in: app)
        XCTAssertTrue(other.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(series.exists)

        other.tap()
        XCTAssertFalse(app.buttons["seerr.requests.action.cancel"].exists)
        confirm("decline", title: "Decline Request", in: app)
        XCTAssertTrue(app.staticTexts["Status, Declined"].waitForExistence(timeout: 8), app.debugDescription)
        backToRequests(in: app)

        selectFilter("Failed", in: app)
        let failed = app.buttons["seerr.requests.row.24"]
        XCTAssertTrue(failed.waitForExistence(timeout: 8), app.debugDescription)
        failed.tap()
        confirm("retry", title: "Retry Request", in: app)
        XCTAssertTrue(app.staticTexts["Status, Requested"].waitForExistence(timeout: 8), app.debugDescription)
        backToRequests(in: app)
        XCTAssertTrue(app.staticTexts["No Requests"].waitForExistence(timeout: 8), app.debugDescription)

        selectFilter("Approved", in: app)
        XCTAssertTrue(series.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(failed.exists)
    }

    @MainActor
    func testRegularOwnerCanBackOutThenCancelTheirPendingRequest() throws {
        let app = try openRequests(username: "viewer")
        let ownRequest = app.buttons["seerr.requests.row.29"]
        XCTAssertTrue(ownRequest.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["seerr.requests.row.28"].exists)
        ownRequest.tap()
        XCTAssertFalse(app.buttons["seerr.requests.action.approve"].exists)
        XCTAssertFalse(app.buttons["seerr.requests.action.decline"].exists)
        let cancel = app.buttons["seerr.requests.action.cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 8), app.debugDescription)
        cancel.tap()
        let confirmation = app.alerts.firstMatch
        XCTAssertTrue(confirmation.waitForExistence(timeout: 8), app.debugDescription)
        confirmation.buttons["Keep Request"].tap()
        XCTAssertTrue(cancel.exists)
        confirm("cancel", title: "Cancel Request", in: app)
        XCTAssertTrue(app.staticTexts["No Requests"].waitForExistence(timeout: 8), app.debugDescription)
    }

    // test/ui/widgets/seerr/seerr_request_action_test.dart
    @MainActor
    func testDiscoverTitleCancelsOnlyTheConfirmedOwnedPendingRequest() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_SEERR_TITLE_CANCELLATION_FIXTURE"] == "1",
              let address = ProcessInfo.processInfo.environment["MOONFIN_SEERR_REQUEST_MANAGEMENT_FIXTURE_URL"],
              let origin = URL(string: address), origin.host == "127.0.0.1" else {
            throw XCTSkip("Run the disposable Seerr request management fixture with --title-cancellation.")
        }
        struct Receipt: Decodable {
            struct Write: Decodable, Equatable { let account: String; let id: Int }
            struct Preflight: Decodable, Equatable { let account: String; let id: Int; let status: Int? }
            let deleteAttempts: [Write]
            let preflights: [Preflight]
            let titleReads: Int
            let remaining: [Int]
        }
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: origin.appending(path: "fixture/title-cancellation-state"))
            request.setValue("MediaBrowser Token=\"fixture-viewer\"", forHTTPHeaderField: "Authorization")
            let (payload, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: payload)
        }
        func tap(_ element: XCUIElement, in app: XCUIApplication) {
            for _ in 0..<5 where !element.isHittable { app.swipeUp() }
            XCTAssertTrue(element.isHittable)
            element.tap()
        }

        let app = try openDiscover(username: "viewer")
        let series = app.buttons["seerr.discovery.item.tv:719"]
        XCTAssertTrue(series.waitForExistence(timeout: 12))
        tap(series, in: app)
        let details = app.navigationBars["Returning Fixture Series"]
        XCTAssertTrue(details.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["seerr.request.hd"].waitForExistence(timeout: 8), "Another eligible season can still be requested.")
        let stale = app.buttons["seerr.title.cancel-request.141"]
        let exact = app.buttons["seerr.title.cancel-request.142"]
        let ultraHD = app.buttons["seerr.title.cancel-request.143"]
        XCTAssertTrue(exact.waitForExistence(timeout: 8), "Discover Details offers the viewer’s own pending request to cancel.")
        XCTAssertTrue(stale.exists)
        XCTAssertTrue(exact.label.contains("Seasons") && exact.label.contains("4"))
        XCTAssertTrue(ultraHD.exists)
        XCTAssertTrue(ultraHD.label.contains("Cancel 4K Request"))
        XCTAssertFalse(app.buttons["seerr.title.cancel-request.144"].exists)
        let initial = try await receipt()
        XCTAssertTrue(initial.deleteAttempts.isEmpty)

        tap(exact, in: app)
        let dialog = app.alerts.firstMatch
        XCTAssertTrue(dialog.waitForExistence(timeout: 8))
        tap(dialog.buttons["Keep Request"], in: app)
        let kept = try await receipt()
        XCTAssertEqual(kept.preflights, initial.preflights)
        XCTAssertTrue(kept.deleteAttempts.isEmpty)

        tap(stale, in: app)
        XCTAssertTrue(dialog.waitForExistence(timeout: 8))
        tap(dialog.buttons["Cancel Request"], in: app)
        XCTAssertTrue(app.alerts["Discover"].waitForExistence(timeout: 8), "A stale pending request reports its changed status.")
        tap(app.alerts["Discover"].buttons["OK"], in: app)
        XCTAssertTrue(stale.waitForNonExistence(timeout: 8))
        let changed = try await receipt()
        XCTAssertTrue(changed.deleteAttempts.isEmpty)
        XCTAssertEqual(changed.preflights, [.init(account: "viewer", id: 141, status: 2)])

        tap(exact, in: app)
        XCTAssertTrue(dialog.waitForExistence(timeout: 8))
        tap(dialog.buttons["Cancel Request"], in: app)
        XCTAssertTrue(exact.waitForNonExistence(timeout: 8))
        XCTAssertTrue(ultraHD.exists)
        XCTAssertTrue(details.exists)
        let confirmed = try await receipt()
        XCTAssertEqual(confirmed.deleteAttempts, [.init(account: "viewer", id: 142)])
        XCTAssertEqual(confirmed.preflights, [.init(account: "viewer", id: 141, status: 2), .init(account: "viewer", id: 142, status: 1)])
        XCTAssertEqual(confirmed.remaining, [141, 143, 144])
        XCTAssertGreaterThan(confirmed.titleReads, changed.titleReads)
        tap(details.buttons["BackButton"], in: app)
        XCTAssertTrue(series.waitForExistence(timeout: 8))
    }

    @MainActor
    func testShowsQualitySpecificDownloadProgressAndRefreshesTheOpenRequest() throws {
        let app = try openRequests(username: "tracker")
        let row = app.buttons["seerr.requests.row.33"]
        XCTAssertTrue(row.waitForExistence(timeout: 8), app.debugDescription)
        let listProgress = row.descendants(matching: .any)["seerr.download.4k"].firstMatch
        XCTAssertTrue(listProgress.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(listProgress.value as? String, "75%")
        row.tap()
        let detailProgress = app.descendants(matching: .any)["seerr.download.4k"].firstMatch
        XCTAssertTrue(detailProgress.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(detailProgress.value as? String, "75%")
        let refreshed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "90%"),
                                                   object: detailProgress)
        XCTAssertEqual(XCTWaiter.wait(for: [refreshed], timeout: 14), .completed, app.debugDescription)
        XCTAssertFalse(app.descendants(matching: .any)["seerr.download.hd"].firstMatch.exists)

        let title = app.buttons["seerr.requests.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 8), app.debugDescription)
        title.tap()
        let standard = app.descendants(matching: .any)["seerr.download.hd"].firstMatch
        let ultraHD = app.descendants(matching: .any)["seerr.download.4k"].firstMatch
        XCTAssertTrue(standard.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(ultraHD.exists)
        XCTAssertEqual(standard.value as? String, "50%")
        XCTAssertEqual(ultraHD.value as? String, "75%")
    }

    @MainActor
    func testArrAdminConfirmsReplacementAndSeesTheQueueReload() throws {
        let app = try openRequests(username: "queueadmin")
        let movie = app.buttons["seerr.requests.row.56"]
        XCTAssertTrue(movie.waitForExistence(timeout: 8), app.debugDescription)
        movie.tap()
        XCTAssertTrue(app.staticTexts["No seeders for release"].waitForExistence(timeout: 10), app.debugDescription)
        let replace = app.buttons["seerr.arr.replace"]
        XCTAssertTrue(replace.waitForExistence(timeout: 8), app.debugDescription)
        replace.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 8), app.debugDescription)
        alert.buttons["Keep Release"].tap()
        XCTAssertTrue(replace.exists)
        replace.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 8), app.debugDescription)
        alert.buttons["Find Another Release"].tap()
        XCTAssertTrue(app.staticTexts["Searching Indexers"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(replace.exists)
    }

    @MainActor
    func testArrReadOnlyAccountSeesStallAndSeasonWaitWithoutReplacement() throws {
        let app = try openRequests(username: "queueviewer")
        let movie = app.buttons["seerr.requests.row.56"]
        XCTAssertTrue(movie.waitForExistence(timeout: 8), app.debugDescription)
        movie.tap()
        XCTAssertTrue(app.staticTexts["No seeders for release"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["seerr.arr.replace"].exists)
        backToRequests(in: app)

        let series = app.buttons["seerr.requests.row.54"]
        XCTAssertTrue(series.waitForExistence(timeout: 8), app.debugDescription)
        series.tap()
        XCTAssertTrue(app.staticTexts["Not Found Yet"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["seerr.arr.replace"].exists)
    }

    @MainActor
    private func openRequests(username: String) throws -> XCUIApplication {
        let app = try openDiscover(username: username)
        let requests = app.buttons["seerr.requests"]
        XCTAssertTrue(requests.waitForExistence(timeout: 12), app.debugDescription)
        requests.tap()
        return app
    }

    @MainActor
    private func openDiscover(username: String) throws -> XCUIApplication {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_SEERR_REQUEST_MANAGEMENT_FIXTURE_URL"],
              URL(string: address)?.host == "127.0.0.1" else {
            throw XCTSkip("Run with the loopback Seerr request management fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()

        func tap(_ element: XCUIElement) {
            for _ in 0..<5 where !element.isHittable { app.swipeUp() }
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

    @MainActor
    private func confirm(_ action: String, title: String, in app: XCUIApplication) {
        let control = app.buttons["seerr.requests.action." + action]
        XCTAssertTrue(control.waitForExistence(timeout: 8), app.debugDescription)
        control.tap()
        let confirmation = app.alerts.firstMatch
        XCTAssertTrue(confirmation.waitForExistence(timeout: 8), app.debugDescription)
        confirmation.buttons[title].tap()
    }

    @MainActor
    private func backToRequests(in app: XCUIApplication) {
        let back = app.navigationBars["Request Details"].buttons.firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 8), app.debugDescription)
        back.tap()
    }

    @MainActor
    private func selectFilter(_ title: String, in app: XCUIApplication) {
        let menu = app.buttons["seerr.requests.filter"]
        XCTAssertTrue(menu.waitForExistence(timeout: 8), app.debugDescription)
        menu.tap()
        app.buttons[title].tap()
    }
}
#endif
