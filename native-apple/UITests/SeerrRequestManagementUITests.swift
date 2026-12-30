import XCTest

#if os(iOS)
final class SeerrRequestManagementUITests: XCTestCase {
    // Pinned Seerr Requests offers Newest and Last Modified within the same requester and status scope.
    @MainActor
    func testOwnedRequestsSortAndIgnoreLatePaginationFromThePreviousOrder() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_SEERR_REQUEST_SORT_FIXTURE"] == "1",
              let address = ProcessInfo.processInfo.environment["MOONFIN_SEERR_REQUEST_MANAGEMENT_FIXTURE_URL"],
              let origin = URL(string: address), origin.host == "127.0.0.1" else {
            throw XCTSkip("Run the signed iPhone request sort companion-contract fixture.")
        }

        struct Receipt: Decodable {
            struct Query: Decodable, Equatable { let sort: String; let filter: String; let skip: Int; let requester: Int }
            let queries: [Query]
            let held: Bool
            let settled: Bool
            let unauthorized: Int
            let peerTitleReads: Int
            let writes: Int
            let playback: Int
        }

        func fixture(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: origin.appending(path: "fixture/request-sort/" + action))
            request.setValue("MediaBrowser Token=\"fixture-viewer\"", forHTTPHeaderField: "Authorization")
            if action == "release" { request.httpMethod = "POST" }
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func until(_ complete: (Receipt) -> Bool) async throws -> Receipt {
            var receipt = try await fixture()
            for _ in 0..<28 where !complete(receipt) {
                try await Task.sleep(for: .milliseconds(250))
                receipt = try await fixture()
            }
            XCTAssertTrue(complete(receipt))
            return receipt
        }

        let app = try openRequests(username: "viewer")
        defer { app.terminate() }
        let sort = app.buttons["seerr.requests.sort"]
        let status = app.buttons["seerr.requests.filter"]
        let more = app.buttons["seerr.requests.more"]

        func row(_ id: Int) -> XCUIElement { app.buttons["seerr.requests.row.\(id)"] }
        func ordered(_ ids: [Int], file: StaticString = #filePath, line: UInt = #line) {
            let rows = ids.map(row)
            for item in rows {
                XCTAssertTrue(item.waitForExistence(timeout: 8), app.debugDescription, file: file, line: line)
            }
            XCTAssertTrue(zip(rows, rows.dropFirst()).allSatisfy { $0.frame.minY < $1.frame.minY },
                          app.debugDescription, file: file, line: line)
        }
        func selectSort(_ title: String) {
            XCTAssertTrue(sort.waitForExistence(timeout: 8), app.debugDescription)
            sort.tap()
            let option = app.buttons[title].firstMatch
            XCTAssertTrue(option.waitForExistence(timeout: 8), app.debugDescription)
            option.tap()
        }

        XCTAssertTrue(sort.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(sort.label.contains("Newest"), sort.label)
        ordered([601, 606])
        selectFilter("Pending", in: app)
        ordered([601, 602])
        XCTAssertFalse(row(606).exists)
        XCTAssertTrue(more.waitForExistence(timeout: 8), app.debugDescription)
        more.tap()
        _ = try await until { $0.held }

        selectSort("Last Modified")
        ordered([605, 604])
        XCTAssertTrue(status.label.contains("Pending"))
        XCTAssertTrue(sort.label.contains("Last Modified"))
        XCTAssertFalse(row(603).exists)
        _ = try await fixture("release")
        _ = try await until { $0.settled }
        ordered([605, 604])
        XCTAssertFalse(row(603).exists)
        XCTAssertTrue(more.waitForExistence(timeout: 8), app.debugDescription)
        more.tap()
        ordered([605, 604, 603, 602])
        XCTAssertFalse(row(601).exists)
        XCTAssertFalse(row(699).exists)

        row(603).tap()
        XCTAssertTrue(app.navigationBars["Request Details"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Crossed Request Three"].exists)
        backToRequests(in: app)
        ordered([605, 604, 603, 602])
        XCTAssertTrue(status.label.contains("Pending"))
        XCTAssertTrue(sort.label.contains("Last Modified"))

        var peer = URLRequest(url: origin.appending(path: "Moonfin/Seerr/Api/request").appending(queryItems: [
            .init(name: "skip", value: "0"), .init(name: "take", value: "25"), .init(name: "sort", value: "modified"),
            .init(name: "filter", value: "pending"), .init(name: "requestedBy", value: "88"),
        ]))
        peer.setValue("MediaBrowser Token=\"fixture-viewer\"", forHTTPHeaderField: "Authorization")
        let (_, denied) = try await URLSession.shared.data(for: peer)
        XCTAssertEqual((denied as? HTTPURLResponse)?.statusCode, 403)

        selectSort("Newest")
        ordered([601, 602])
        XCTAssertTrue(status.label.contains("Pending"))
        let final = try await fixture()
        XCTAssertEqual(final.queries, [
            .init(sort: "added", filter: "all", skip: 0, requester: 42),
            .init(sort: "added", filter: "pending", skip: 0, requester: 42),
            .init(sort: "added", filter: "pending", skip: 2, requester: 42),
            .init(sort: "modified", filter: "pending", skip: 0, requester: 42),
            .init(sort: "modified", filter: "pending", skip: 2, requester: 42),
            .init(sort: "added", filter: "pending", skip: 0, requester: 42),
        ])
        XCTAssertEqual(final.unauthorized, 1)
        XCTAssertEqual(final.peerTitleReads, 0)
        XCTAssertEqual(final.writes, 0)
        XCTAssertEqual(final.playback, 0)
    }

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
        XCTAssertTrue(ownRequest.staticTexts["Requested by Fixture Viewer"].exists, "A short requester stays on the label line.")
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

    // test/ui/widgets/seerr/seerr_request_tile_caption_test.dart
    @MainActor
    func testViewerCaptionsShowDateAndReadableRequesterWithoutChangingTheRequest() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_SEERR_REQUEST_CAPTIONS_FIXTURE"] == "1",
              let address = ProcessInfo.processInfo.environment["MOONFIN_SEERR_REQUEST_MANAGEMENT_FIXTURE_URL"],
              let origin = URL(string: address), origin.host == "127.0.0.1" else {
            throw XCTSkip("Run the disposable Seerr request management fixture with --request-captions.")
        }
        struct Receipt: Decodable {
            struct Query: Decodable { let viewer: String; let requestedBy: String?; let filter: String }
            struct TitleRead: Decodable { let viewer: String; let path: String }
            struct Mutation: Decodable { let viewer: String; let method: String; let path: String }
            let queries: [Query]
            let titleReads: [TitleRead]
            let mutations: [Mutation]
        }
        func requestDate(_ month: Int, _ day: Int) throws -> String {
            let date = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: month, day: day)))
            return date.formatted(.dateTime.year().month(.abbreviated).day())
        }

        let app = try openRequests(username: "viewer")
        let ultraHD = app.buttons["seerr.requests.row.261"]
        let pending = app.buttons["seerr.requests.row.262"]
        XCTAssertTrue(ultraHD.waitForExistence(timeout: 10))
        XCTAssertTrue(ultraHD.staticTexts["Partially Available"].exists)
        XCTAssertTrue(ultraHD.staticTexts["4K"].exists)
        let date = ultraHD.staticTexts[try requestDate(8, 26)]
        XCTAssertTrue(date.exists, "The Requests caption shows this exact request’s recorded date.")
        let label = ultraHD.staticTexts["Requested by"]
        let requester = ultraHD.staticTexts["Alexandria Rosamund Whitfield-Mortensen Delacroix Montgomery Lancaster"]
        XCTAssertTrue(label.exists && requester.exists)
        XCTAssertGreaterThan(requester.frame.minY, label.frame.minY)
        XCTAssertGreaterThan(requester.frame.height, label.frame.height, "The long requester can wrap instead of being clipped.")
        XCTAssertGreaterThanOrEqual(date.frame.minY, requester.frame.maxY - 1)
        XCTAssertTrue(ultraHD.frame.contains(date.frame), "The request row reserves room for the date after wrapping.")
        XCTAssertTrue(pending.staticTexts[try requestDate(9, 2)].exists)
        XCTAssertFalse(app.buttons["seerr.requests.row.263"].exists)

        ultraHD.tap()
        XCTAssertTrue(app.staticTexts["Quality, 4K"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Status, Partially Available"].exists)
        let title = app.buttons["seerr.requests.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        title.tap()
        XCTAssertTrue(app.staticTexts["Exact details for the 4K request"].waitForExistence(timeout: 8))
        app.navigationBars["Caption Fixture Series"].buttons["BackButton"].tap()
        backToRequests(in: app)
        XCTAssertTrue(ultraHD.waitForExistence(timeout: 8))
        XCTAssertTrue(date.exists)
        let layoutOnly = ProcessInfo.processInfo.environment["MOONFIN_SEERR_REQUEST_CAPTIONS_LAYOUT_ONLY"] == "1"
        if !layoutOnly {
            selectFilter("Pending", in: app)
            XCTAssertTrue(pending.waitForExistence(timeout: 8))
            XCTAssertTrue(ultraHD.waitForNonExistence(timeout: 8))
            XCTAssertTrue(pending.staticTexts[try requestDate(9, 2)].exists)
        }

        var request = URLRequest(url: origin.appending(path: "fixture/request-caption-state"))
        request.setValue("MediaBrowser Token=\"fixture-viewer\"", forHTTPHeaderField: "Authorization")
        let (payload, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let receipt = try JSONDecoder().decode(Receipt.self, from: payload)
        XCTAssertEqual(receipt.queries.map(\.filter), layoutOnly ? ["all"] : ["all", "pending"])
        XCTAssertTrue(receipt.queries.allSatisfy { $0.viewer == "viewer" && $0.requestedBy == "42" })
        XCTAssertTrue(receipt.titleReads.contains { $0.viewer == "viewer" && $0.path == "/tv/819" })
        XCTAssertTrue(receipt.titleReads.allSatisfy { $0.viewer == "viewer" && ["/tv/819", "/tv/820"].contains($0.path) })
        XCTAssertTrue(receipt.mutations.isEmpty)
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
        let choice = app.buttons[title]
        XCTAssertTrue(choice.waitForExistence(timeout: 8))
        choice.tap()
    }
}
#endif
