import CoreGraphics
import XCTest

#if os(iOS)
final class DownloadsOverviewUITests: XCTestCase {
    // test/ui/screens/downloads/downloads_home_test.dart
    @MainActor
    func testCompletedStorageSummaryAndIdleActiveDownloadsUseTheNativeDownloadsScreen() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo"]
        app.launch()

        selectTab("Downloads", in: app)
        let summary = app.descendants(matching: .any)["downloads.storage.summary"].firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 8), app.debugDescription)
        let emptyStorage = summary.value as? String
        XCTAssertNotNil(emptyStorage)
        XCTAssertTrue(app.descendants(matching: .any)["downloads.empty"].firstMatch.exists)

        let active = app.buttons["downloads.active.open"].firstMatch
        tap(active, in: app)
        XCTAssertTrue(app.navigationBars["Active Downloads"].waitForExistence(timeout: 8), app.debugDescription)
        let idle = app.descendants(matching: .any)["downloads.active.empty"].firstMatch
        XCTAssertTrue(idle.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["downloads.active.cancel-all"].exists)

        tap(app.navigationBars.buttons["BackButton"].firstMatch, in: app)
        selectTab("Home", in: app)
        tap(app.buttons["catalog.featured"].firstMatch, in: app)
        tap(app.buttons["detail.download"].firstMatch, in: app)
        let closeQuickLook = app.buttons["detail.quickLook.close"].firstMatch
        let leaveTitle = closeQuickLook.exists ? closeQuickLook : app.navigationBars.buttons["BackButton"].firstMatch
        tap(leaveTitle, in: app)

        selectTab("Downloads", in: app)
        XCTAssertTrue(app.navigationBars["Downloads"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["downloads.item.silent-coast"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(summary.label.contains("1 item"), app.debugDescription)
        XCTAssertNotNil(summary.value as? String)
        XCTAssertNotEqual(summary.value as? String, emptyStorage)

        tap(active, in: app)
        XCTAssertTrue(idle.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["downloads.item.silent-coast"].exists)
    }

    // test/ui/screens/downloads/saved_show_screen_test.dart and downloads_home_test.dart
    @MainActor
    func testStockSavedShowSelectsOneSeasonAndKeepsItAfterOfflineResume() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_SAVED_SHOW_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run the signed stock Saved Shows fixture on iPhone.")
        }
        continueAfterFailure = false
        let payload = try XCTUnwrap(environment["MOONFIN_SAVED_SHOW_EPISODES"])
        let episodes = try JSONDecoder().decode([String: String].self, from: Data(payload.utf8))
        let group = try XCTUnwrap(environment["MOONFIN_SAVED_SHOW_GROUP"])
        let single = try XCTUnwrap(environment["MOONFIN_SAVED_SHOW_SOLO"])
        let app = try openStockSavedShows(at: address)

        func row(_ key: String) throws -> XCUIElement {
            let id = try XCTUnwrap(episodes[key])
            return app.buttons["downloads.item.\(id)"].firstMatch
        }

        let special = try row("special")
        let first = try row("first")
        let secondStart = try row("secondStart")
        let secondResume = try row("secondResume")
        let foreign = try row("foreign")
        let solo = try row("solo")
        let picker = app.descendants(matching: .any)["downloads.series.season"].firstMatch
        let count = app.staticTexts["downloads.series.episode-count"]
        let show = app.navigationBars["Offline Atlas"]

        selectTab("Downloads", in: app)
        XCTAssertFalse(first.exists, "Default Downloads keep saved episodes inside the show group.")
        tap(app.buttons["downloads.series.\(group)"], in: app)
        XCTAssertTrue(show.waitForExistence(timeout: 8))
        XCTAssertTrue(picker.waitForExistence(timeout: 4), "A multi-season saved show offers a local season picker.")
        XCTAssertTrue(special.waitForExistence(timeout: 8))
        XCTAssertFalse(first.exists)
        XCTAssertFalse(secondStart.exists)
        XCTAssertFalse(foreign.exists)
        XCTAssertEqual(count.label, "4 episodes")

        func selectSeason(_ label: String) {
            tap(picker, in: app)
            XCTAssertTrue(app.buttons["Specials"].firstMatch.waitForExistence(timeout: 8))
            tap(app.buttons[label].firstMatch, in: app)
        }

        selectSeason("Season 1")
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        XCTAssertFalse(special.exists)
        XCTAssertFalse(secondResume.exists)
        selectSeason("Season 2")
        XCTAssertTrue(secondResume.waitForExistence(timeout: 8))
        XCTAssertTrue(secondStart.exists)
        XCTAssertFalse(first.exists)
        XCTAssertFalse(foreign.exists, "The other profile’s saved episode never enters this season.")
        XCTAssertEqual(count.label, "4 episodes")

        tap(secondResume, in: app)
        let timeline = app.buttons["playback.timeline.open"]
        if !timeline.waitForExistence(timeout: 3) { _ = app.revealPlayerCloseControl() }
        tap(timeline, in: app)
        let elapsed = app.staticTexts["playback.timeline.elapsed"]
        XCTAssertTrue(elapsed.waitForExistence(timeout: 10), app.debugDescription)
        let digits = elapsed.label.split(separator: ":").compactMap { Int($0) }
        XCTAssertFalse(digits.isEmpty)
        let seconds = digits.reduce(0) { $0 * 60 + $1 }
        XCTAssertTrue((23...40).contains(seconds), "The local player resumed near the saved 24-second bookmark, got \(elapsed.label).")
        tap(app.buttons["Done"].firstMatch, in: app)
        let close = app.revealPlayerCloseControl()
        if !close.waitForExistence(timeout: 2) { _ = app.revealPlayerCloseControl() }
        tap(close, in: app)

        XCTAssertTrue(secondResume.waitForExistence(timeout: 8))
        XCTAssertTrue(secondStart.exists)
        XCTAssertFalse(first.exists)
        XCTAssertFalse(foreign.exists)
        tap(show.buttons["BackButton"].firstMatch, in: app)
        tap(app.buttons["downloads.series.\(single)"], in: app)
        XCTAssertTrue(solo.waitForExistence(timeout: 8))
        XCTAssertFalse(picker.exists, "A show with one saved season needs no season picker.")
        XCTAssertEqual(count.label, "1 episode")
    }

    // SavedShowScreen._openEpisodeMenu opens the exact item with autoPlay false.
    @MainActor
    func testStockSavedEpisodeDetailsAndResumeStayLocal() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_SAVED_SHOW_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1",
              let fixtureKey = environment["MOONFIN_SAVED_SHOW_DETAILS_KEY"] else {
            throw XCTSkip("Run the signed stock Saved Shows fixture with --details.")
        }
        continueAfterFailure = false
        let payload = try XCTUnwrap(environment["MOONFIN_SAVED_SHOW_EPISODES"])
        let episodes = try JSONDecoder().decode([String: String].self, from: Data(payload.utf8))
        let group = try XCTUnwrap(environment["MOONFIN_SAVED_SHOW_GROUP"])
        let episode = try XCTUnwrap(episodes["secondResume"])
        let neighbor = try XCTUnwrap(episodes["secondStart"])
        let foreign = try XCTUnwrap(episodes["foreign"])
        let first = try XCTUnwrap(episodes["first"])
        let app = try openStockSavedShows(at: address)
        selectTab("Downloads", in: app)
        tap(app.buttons["downloads.series.\(group)"], in: app)
        let show = app.navigationBars["Offline Atlas"]
        XCTAssertTrue(show.waitForExistence(timeout: 8))
        let picker = app.descendants(matching: .any)["downloads.series.season"].firstMatch
        tap(picker, in: app)
        tap(app.buttons["Season 2"].firstMatch, in: app)
        let row = app.buttons["downloads.item.\(episode)"].firstMatch
        let nearbyRow = app.buttons["downloads.item.\(neighbor)"].firstMatch
        let foreignRow = app.buttons["downloads.item.\(foreign)"].firstMatch
        let firstRow = app.buttons["downloads.item.\(first)"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        XCTAssertTrue(nearbyRow.exists)
        XCTAssertFalse(foreignRow.exists)
        XCTAssertFalse(firstRow.exists)

        struct Receipt: Decodable {
            let offline: Bool
            let episodeReads: Int
            let videoReads: Int
            let artworkReads: Int
        }
        func receipt(_ route: String, method: String = "GET") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + route))
            request.httpMethod = method
            request.setValue(fixtureKey, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        let blocked = try await receipt("details-offline", method: "POST")
        XCTAssertTrue(blocked.offline)

        let details = app.navigationBars["Return Point"]
        let timeline = app.buttons["playback.timeline.open"]
        func openDetails() {
            row.press(forDuration: 1)
            let action = app.buttons["Go to details"].firstMatch
            XCTAssertTrue(action.waitForExistence(timeout: 5), "The saved episode menu offers its own offline Details action.")
            tap(action, in: app)
            XCTAssertTrue(details.waitForExistence(timeout: 8))
            XCTAssertFalse(timeline.exists, "The details action opens the episode without autoplay.")
        }

        openDetails()
        XCTAssertTrue(app.staticTexts["Offline Atlas"].exists)
        XCTAssertTrue(app.staticTexts["S2 E2"].exists)
        let overview = app.staticTexts["A saved route home from the second survey."]
        XCTAssertTrue(overview.waitForExistence(timeout: 8))
        let preview = app.images["downloads.episode-details.artwork"]
        XCTAssertTrue(preview.waitForExistence(timeout: 8))
        let image = try XCTUnwrap(preview.screenshot().image.cgImage)
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let center = try XCTUnwrap(image.cropping(to: bounds.insetBy(dx: bounds.width / 4, dy: bounds.height / 4).integral))
        var pixel = [UInt8](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes { data in
            let order = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            let context = CGContext(data: data.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                    bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: order)
            context?.draw(center, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        let (red, green, blue) = (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
        XCTAssertGreaterThan(red, max(green, blue) + 60, "The exact saved episode’s center frame is red. RGB: \(red), \(green), \(blue).")
        print("Saved episode preview center RGB: \(red), \(green), \(blue)")

        tap(details.buttons["BackButton"].firstMatch, in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        XCTAssertTrue(nearbyRow.exists)
        XCTAssertFalse(firstRow.exists)
        XCTAssertFalse(foreignRow.exists)

        openDetails()
        let resume = app.buttons["downloads.episode-details.play"]
        XCTAssertEqual(resume.label, "Resume")
        tap(resume, in: app)
        if !timeline.waitForExistence(timeout: 3) { _ = app.revealPlayerCloseControl() }
        tap(timeline, in: app)
        let elapsed = app.staticTexts["playback.timeline.elapsed"]
        XCTAssertTrue(elapsed.waitForExistence(timeout: 10))
        let seconds = elapsed.label.split(separator: ":").compactMap { Int($0) }.reduce(0) { $0 * 60 + $1 }
        XCTAssertTrue((23...40).contains(seconds), "The saved episode should resume near 24 seconds, got \(elapsed.label).")
        let local = try await receipt("details-receipt")
        XCTAssertTrue(local.offline)
        XCTAssertEqual(local.episodeReads, 0)
        XCTAssertEqual(local.videoReads, 0)
        XCTAssertEqual(local.artworkReads, 0)
        print("Offline Details and Resume provider reads: episode \(local.episodeReads), video \(local.videoReads), artwork \(local.artworkReads)")

        tap(app.buttons["Done"].firstMatch, in: app)
        let close = app.revealPlayerCloseControl()
        if !close.waitForExistence(timeout: 2) { _ = app.revealPlayerCloseControl() }
        tap(close, in: app)
        XCTAssertTrue(details.waitForExistence(timeout: 8))
    }

    // SavedShowScreen._openEpisodeMenu exposes local Details on iPad without autoplay.
    @MainActor
    func testStockJellyfinIPadSavedEpisodeDetailsReturnsToTheSameSeason() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard UIDevice.current.userInterfaceIdiom == .pad,
              let address = environment["MOONFIN_SAVED_SHOW_URL"], let url = URL(string: address),
              url.host() == "127.0.0.1", let fixtureKey = environment["MOONFIN_SAVED_SHOW_IPAD_DETAILS_KEY"] else {
            throw XCTSkip("Run the stock Saved Shows iPad Details fixture.")
        }
        continueAfterFailure = false
        let payload = try XCTUnwrap(environment["MOONFIN_SAVED_SHOW_EPISODES"])
        let episodes = try JSONDecoder().decode([String: String].self, from: Data(payload.utf8))
        let group = try XCTUnwrap(environment["MOONFIN_SAVED_SHOW_GROUP"])
        let exact = try XCTUnwrap(episodes["secondResume"])
        let neighbor = try XCTUnwrap(episodes["secondStart"])
        let earlier = try XCTUnwrap(episodes["first"])
        let otherViewer = try XCTUnwrap(episodes["foreign"])
        let device = XCUIDevice.shared
        device.orientation = .portrait
        let app = try openStockSavedShows(at: address)
        defer {
            app.terminate()
            device.orientation = .portrait
        }
        let passwordAlert = app.alerts["Save Password?"]
        if passwordAlert.exists {
            tap(passwordAlert.buttons["Not Now"].firstMatch, in: app)
            XCTAssertTrue(passwordAlert.waitForNonExistence(timeout: 8), app.debugDescription)
        }

        func waitForWidth(landscape: Bool, file: StaticString = #filePath, line: UInt = #line) {
            let expected = NSPredicate { _, _ in
                let frame = app.frame
                return !frame.isEmpty && (frame.width > frame.height) == landscape
            }
            let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: expected, object: nil)], timeout: 10)
            XCTAssertEqual(result, .completed, app.debugDescription, file: file, line: line)
        }

        struct Receipt: Decodable {
            let offline: Bool
            let episodeReads: Int
            let videoReads: Int
            let artworkReads: Int
            let deletionRequests: Int
        }
        func receipt(_ route: String, method: String = "GET") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + route))
            request.httpMethod = method
            request.setValue(fixtureKey, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        device.orientation = .landscapeLeft
        waitForWidth(landscape: true)
        tap(app.cells["arrow.down.circle"].firstMatch, in: app)
        tap(app.buttons["downloads.series." + group].firstMatch, in: app)
        let show = app.navigationBars["Offline Atlas"]
        let picker = app.descendants(matching: .any)["downloads.series.season"].firstMatch
        let row = app.buttons["downloads.item." + exact].firstMatch
        let neighboringRow = app.buttons["downloads.item." + neighbor].firstMatch
        let earlierRow = app.buttons["downloads.item." + earlier].firstMatch
        let foreignRow = app.buttons["downloads.item." + otherViewer].firstMatch
        let details = app.navigationBars["Return Point"]
        let preview = app.images["downloads.episode-details.artwork"].firstMatch
        let resume = app.buttons["downloads.episode-details.play"].firstMatch
        let overview = app.staticTexts["A saved route home from the second survey."].firstMatch

        XCTAssertTrue(show.waitForExistence(timeout: 10))
        tap(picker, in: app)
        tap(app.buttons["Season 2"].firstMatch, in: app)
        func verifySeason(file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(show.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
            XCTAssertTrue(row.waitForExistence(timeout: 8) && neighboringRow.exists, app.debugDescription, file: file, line: line)
            XCTAssertFalse(earlierRow.exists || foreignRow.exists, app.debugDescription, file: file, line: line)
            XCTAssertTrue(picker.exists, app.debugDescription, file: file, line: line)
        }
        func verifyDetails(_ layout: String) {
            XCTAssertTrue(details.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(overview.waitForExistence(timeout: 8) && app.staticTexts["S2 E2"].exists, app.debugDescription)
            XCTAssertTrue(preview.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertEqual(resume.label, "Resume")
            XCTAssertFalse(app.playerCloseControl.exists || app.buttons["playback.timeline.open"].exists)
            print("IPad saved Episode Details \(layout) app=\(app.frame), local preview=\(preview.frame).")
        }
        func openDetails(_ layout: String) {
            row.press(forDuration: 1)
            tap(app.buttons["Go to details"].firstMatch, in: app)
            verifyDetails(layout)
        }

        verifySeason()
        let blocked = try await receipt("details-offline", method: "POST")
        XCTAssertTrue(blocked.offline)
        openDetails("landscape")
        device.orientation = .portrait
        waitForWidth(landscape: false)
        verifyDetails("portrait after rotation")
        tap(details.buttons["BackButton"].firstMatch, in: app)
        verifySeason()
        openDetails("portrait re-open")
        tap(details.buttons["BackButton"].firstMatch, in: app)
        verifySeason()

        let local = try await receipt("details-receipt")
        XCTAssertTrue(local.offline)
        XCTAssertEqual(local.episodeReads, 0)
        XCTAssertEqual(local.videoReads, 0)
        XCTAssertEqual(local.artworkReads, 0)
        XCTAssertEqual(local.deletionRequests, 0)
        print("IPad saved Episode offline receipt: title \(local.episodeReads), video \(local.videoReads), artwork \(local.artworkReads), deletion \(local.deletionRequests).")
    }

    // test/offline/offline_items_api_test.dart scopes the local episode list to one season in playback order.
    @MainActor
    func testStockSavedEpisodeQueuesOnlyTheOwnedDownloadedSeason() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_SAVED_SHOW_URL"], let url = URL(string: address),
              url.host() == "127.0.0.1", let fixtureKey = environment["MOONFIN_SAVED_SHOW_QUEUE_KEY"] else {
            throw XCTSkip("Run the signed Saved Shows fixture with --episode-queue.")
        }
        continueAfterFailure = false
        let payload = try XCTUnwrap(environment["MOONFIN_SAVED_SHOW_EPISODES"])
        let episodes = try JSONDecoder().decode([String: String].self, from: Data(payload.utf8))
        let group = try XCTUnwrap(environment["MOONFIN_SAVED_SHOW_GROUP"])
        let startID = try XCTUnwrap(episodes["secondStart"])
        let nextID = try XCTUnwrap(episodes["secondResume"])
        let app = try openStockSavedShows(at: address)
        let start = app.buttons["downloads.item.\(startID)"]
        let next = app.buttons["downloads.item.\(nextID)"]
        selectTab("Downloads", in: app)
        tap(app.buttons["downloads.series.\(group)"], in: app)
        let show = app.navigationBars["Offline Atlas"]
        XCTAssertTrue(show.waitForExistence(timeout: 8))
        let picker = app.descendants(matching: .any)["downloads.series.season"].firstMatch
        tap(picker, in: app)
        tap(app.buttons["Season 2"].firstMatch, in: app)
        XCTAssertTrue(start.waitForExistence(timeout: 8))
        XCTAssertTrue(next.exists)

        struct Receipt: Decodable {
            let offline: Bool
            let episodeReads: Int
            let videoReads: Int
        }
        func receipt(_ route: String, method: String = "GET") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + route))
            request.httpMethod = method
            request.setValue(fixtureKey, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        let blocked = try await receipt("details-offline", method: "POST")
        XCTAssertTrue(blocked.offline)

        let timeline = app.buttons["playback.timeline.open"]
        func elapsed() -> Int {
            if !timeline.waitForExistence(timeout: 3) { _ = app.revealPlayerCloseControl() }
            tap(timeline, in: app)
            let label = app.staticTexts["playback.timeline.elapsed"]
            XCTAssertTrue(label.waitForExistence(timeout: 8))
            let seconds = label.label.split(separator: ":").compactMap { Int($0) }.reduce(0) { $0 * 60 + $1 }
            tap(app.buttons["Done"].firstMatch, in: app)
            return seconds
        }

        tap(start, in: app)
        XCTAssertTrue((23...40).contains(elapsed()), "The exact first episode resumes from the viewer's saved 24-second bookmark.")
        let queue = app.buttons["playback.queue"]
        if !queue.waitForExistence(timeout: 3) { _ = app.revealPlayerCloseControl() }
        XCTAssertTrue(queue.waitForExistence(timeout: 6), "A downloaded episode exposes its local same-season queue offline.")
        XCTAssertEqual(queue.value as? String, "Second Survey")
        tap(queue, in: app)
        let following = app.buttons["playback.queue.item.\(nextID)"]
        XCTAssertTrue(following.waitForExistence(timeout: 8))
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "playback.queue.item.")).allElementsBoundByIndex
        XCTAssertEqual(rows.map(\.identifier), [following.identifier], "Only the owned, saved successor in this season may be queued.")
        tap(following, in: app)
        if !queue.waitForExistence(timeout: 3) { _ = app.revealPlayerCloseControl() }
        let advanced = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Return Point"), object: queue)
        await fulfillment(of: [advanced], timeout: 8)
        XCTAssertTrue((0...15).contains(elapsed()), "The previously unplayed successor starts at the beginning of its local Original.")

        let local = try await receipt("details-receipt")
        XCTAssertTrue(local.offline)
        XCTAssertEqual(local.episodeReads, 0)
        XCTAssertEqual(local.videoReads, 0)
        print("Offline season Queue provider reads: episode/series \(local.episodeReads), video \(local.videoReads)")

        let close = app.revealPlayerCloseControl()
        if !close.waitForExistence(timeout: 2) { _ = app.revealPlayerCloseControl() }
        tap(close, in: app)
        XCTAssertTrue(show.waitForExistence(timeout: 8))
        XCTAssertTrue(start.exists)
        XCTAssertTrue(next.exists)
        let seasonOneID = try XCTUnwrap(episodes["first"])
        let foreignID = try XCTUnwrap(episodes["foreign"])
        XCTAssertFalse(app.buttons["downloads.item.\(seasonOneID)"].exists)
        XCTAssertFalse(app.buttons["downloads.item.\(foreignID)"].exists)
    }

    // test/offline/remove_watched_planner_test.dart and finished_download_dialog.dart
    @MainActor
    func testStockJellyfinAsksAfterTheOwnedDownloadedEpisodeStopsNearItsEnd() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_SAVED_SHOW_URL"], let url = URL(string: address),
              url.host() == "127.0.0.1", let fixtureKey = environment["MOONFIN_SAVED_SHOW_ASK_KEY"] else {
            throw XCTSkip("Run the signed stock iPhone Saved Shows fixture with --ask-watched.")
        }
        continueAfterFailure = false
        let payload = try XCTUnwrap(environment["MOONFIN_SAVED_SHOW_EPISODES"])
        let episodes = try JSONDecoder().decode([String: String].self, from: Data(payload.utf8))
        let group = try XCTUnwrap(environment["MOONFIN_SAVED_SHOW_GROUP"])
        let solo = try XCTUnwrap(environment["MOONFIN_SAVED_SHOW_SOLO"])
        let app = try openStockSavedShows(at: address)
        defer { app.terminate() }

        struct Receipt: Decodable {
            let offline: Bool
            let videoReads: Int
            let deletionRequests: Int
        }
        func receipt(_ route: String, method: String = "GET") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + route))
            request.httpMethod = method
            request.setValue(fixtureKey, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func row(_ key: String) throws -> XCUIElement {
            app.buttons["downloads.item.\(try XCTUnwrap(episodes[key]))"].firstMatch
        }

        selectTab("Settings", in: app)
        let downloadsSettings = app.buttons["settings.downloads"].firstMatch
        for _ in 0..<10 where !downloadsSettings.isHittable { app.swipeUp() }
        tap(downloadsSettings, in: app)
        let policy = app.buttons["settings.downloads.removeWatchedAsk"].firstMatch
        for _ in 0..<10 where !policy.isHittable { app.swipeUp() }
        XCTAssertTrue(policy.label.contains("Never") || policy.value as? String == "Never")
        tap(policy, in: app)
        tap(app.buttons["Ask me"].firstMatch, in: app)
        XCTAssertTrue(policy.label.contains("Ask me") || policy.value as? String == "Ask me")
        selectTab("Downloads", in: app)

        let prompt = app.alerts["Delete this download?"].firstMatch
        let show = app.navigationBars["Offline Atlas"]
        let showLink = app.buttons["downloads.series.\(group)"].firstMatch
        let soloLink = app.buttons["downloads.series.\(solo)"].firstMatch
        let season = app.descendants(matching: .any)["downloads.series.season"].firstMatch
        tap(showLink, in: app)
        func selectSeason(_ name: String) {
            tap(season, in: app)
            tap(app.buttons[name].firstMatch, in: app)
        }
        func close() {
            let closeButton = app.revealPlayerCloseControl()
            if !closeButton.waitForExistence(timeout: 2) { _ = app.revealPlayerCloseControl() }
            tap(closeButton, in: app)
        }
        func respond(_ choice: String, file: String) {
            XCTAssertTrue(prompt.waitForExistence(timeout: 12), app.debugDescription)
            let message = prompt.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", file)).firstMatch
            XCTAssertTrue(message.exists, prompt.debugDescription)
            tap(prompt.buttons[choice].firstMatch, in: app)
            XCTAssertTrue(prompt.waitForNonExistence(timeout: 8))
        }
        let blocked = try await receipt("details-offline", method: "POST")
        XCTAssertTrue(blocked.offline)

        selectSeason("Season 1")
        let early = try row("first")
        tap(early, in: app)
        close()
        XCTAssertTrue(early.waitForExistence(timeout: 8))
        XCTAssertFalse(prompt.waitForExistence(timeout: 1.5), "Below ninety percent must not offer removal.")

        selectSeason("Season 2")
        let keep = try row("secondStart")
        let sibling = try row("secondResume")
        tap(keep, in: app)
        let queue = app.buttons["playback.queue"].firstMatch
        if !queue.waitForExistence(timeout: 2) { _ = app.revealPlayerCloseControl() }
        tap(queue, in: app)
        let nextID = try XCTUnwrap(episodes["secondResume"])
        tap(app.buttons["playback.queue.item.\(nextID)"].firstMatch, in: app)
        if !queue.waitForExistence(timeout: 2) { _ = app.revealPlayerCloseControl() }
        let advanced = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Return Point"), object: queue)
        await fulfillment(of: [advanced], timeout: 8)
        XCTAssertFalse(prompt.waitForExistence(timeout: 1.5), "A continuing downloaded queue must not be interrupted.")
        close()
        respond("Keep", file: "Second Survey")
        XCTAssertTrue(keep.exists && sibling.exists)
        XCTAssertFalse(try row("foreign").exists)

        selectSeason("Specials")
        let delete = try row("special")
        tap(delete, in: app)
        close()
        respond("Delete", file: "Hidden Map")
        XCTAssertTrue(delete.waitForNonExistence(timeout: 8))

        if show.exists { tap(show.buttons["BackButton"].firstMatch, in: app) }
        tap(soloLink, in: app)
        let postpone = try row("solo")
        tap(postpone, in: app)
        close()
        respond("Not Now", file: "Only Trail")
        XCTAssertTrue(postpone.waitForExistence(timeout: 8))
        let final = try await receipt("details-receipt")
        XCTAssertTrue(final.offline)
        XCTAssertEqual(final.videoReads, 0)
        XCTAssertEqual(final.deletionRequests, 0)
    }

    @MainActor
    func testStockJellyfinTimedRemovalUsesOnlyAuthorizedManualWatchesAndProtectedSeries() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_SAVED_SHOW_URL"], let url = URL(string: address),
              url.host() == "127.0.0.1", let key = environment["MOONFIN_SAVED_SHOW_TIMED_KEY"] else {
            throw XCTSkip("Run the signed stock iPhone Saved Shows fixture with --timed-watched.")
        }
        continueAfterFailure = false
        let app = try openStockSavedShows(at: address)
        defer { app.terminate() }

        struct Snapshot: Decodable {
            let files: [String]
            let events: [String]
            let remoteDeletes: Int
        }
        func state(_ command: String = "state") async throws -> Snapshot {
            var request = URLRequest(url: url.appending(path: "fixture/timed-" + command))
            request.httpMethod = command == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Snapshot.self, from: data)
        }
        func waitFor(_ message: String, until matches: (Snapshot) -> Bool) async throws -> Snapshot {
            let deadline = ContinuousClock.now + .seconds(25)
            var value = try await state()
            while !matches(value), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
                value = try await state()
            }
            XCTAssertTrue(matches(value), message)
            return value
        }

        let group = try XCTUnwrap(environment["MOONFIN_SAVED_SHOW_GROUP"])
        let solo = try XCTUnwrap(environment["MOONFIN_SAVED_SHOW_SOLO"])
        let payload = try XCTUnwrap(environment["MOONFIN_SAVED_SHOW_EPISODES"])
        let ids = try JSONDecoder().decode([String: String].self, from: Data(payload.utf8))
        let activeID = try XCTUnwrap(ids["active"])
        let policy = app.buttons["settings.downloads.removeWatchedAsk"].firstMatch
        func openPolicy() {
            selectTab("Settings", in: app)
            let link = app.buttons["settings.downloads"].firstMatch
            if !policy.exists {
                for _ in 0..<10 where !link.isHittable { app.swipeUp() }
                tap(link, in: app)
            }
            for _ in 0..<10 where !policy.isHittable { app.swipeUp() }
        }
        func choose(_ mode: String) {
            openPolicy()
            tap(policy, in: app)
            tap(app.buttons[mode].firstMatch, in: app)
            XCTAssertTrue(policy.label.contains(mode) || policy.value as? String == mode)
        }
        func downloads() { selectTab("Downloads", in: app) }

        let week = try await waitFor("Exactly the expired week-old manual file should be removed on foreground refresh.") {
            !$0.files.contains("special")
        }
        XCTAssertTrue(Set(["first", "secondStart", "secondResume", "foreign", "solo", "before",
                           "kept", "pending", "active", "stale"]).isSubset(of: week.files))
        downloads()
        tap(app.buttons["downloads.series.\(solo)"].firstMatch, in: app)
        tap(app.buttons["downloads.series.actions"].firstMatch, in: app)
        XCTAssertTrue(app.buttons["Allow Automatic Removal"].firstMatch.waitForExistence(timeout: 8))
        if app.buttons["Cancel"].firstMatch.isHittable {
            tap(app.buttons["Cancel"].firstMatch, in: app)
        } else {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.6)).tap()
        }

        choose("1 day after watching")
        let day = try await waitFor("Shortening the same mode must preserve the enable cutoff and remove the two-day manual watch.") {
            !$0.files.contains("first")
        }
        XCTAssertTrue(day.files.contains("secondStart"))
        XCTAssertTrue(day.files.contains("before"))

        _ = try await state("arm")
        choose("Right after watching")
        _ = try await waitFor("The newest eligible file should be removed and the active-candidate response held.") {
            !$0.files.contains("secondStart") && $0.events.contains("active-held")
        }
        downloads()
        let soloBar = app.navigationBars["One Trail"]
        if soloBar.exists { tap(soloBar.buttons["BackButton"].firstMatch, in: app) }
        tap(app.buttons["downloads.series.\(group)"].firstMatch, in: app)
        let season = app.descendants(matching: .any)["downloads.series.season"].firstMatch
        tap(season, in: app)
        tap(app.buttons["Season 3"].firstMatch, in: app)
        let active = app.buttons["downloads.item.\(activeID)"].firstMatch
        XCTAssertTrue(active.waitForExistence(timeout: 8) && active.isHittable, app.debugDescription)
        active.coordinate(withNormalizedOffset: CGVector(dx: 0.16, dy: 0.51)).tap()
        let queue = app.buttons["playback.queue"].firstMatch
        if !queue.waitForExistence(timeout: 2) { _ = app.revealPlayerCloseControl() }
        let playing = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Active Original"), object: queue)
        await fulfillment(of: [playing], timeout: 7)
        _ = try await state("release-active")
        let protected = try await waitFor("The active file must survive a fresh positive response while its player is open.") {
            $0.events.contains("active-sent") && $0.events.contains("stale-held")
        }
        XCTAssertTrue(protected.files.contains("active") && protected.files.contains("stale"))
        tap(app.revealPlayerCloseControl(), in: app)
        choose("Never")
        let stillHeld = try await state()
        XCTAssertTrue(stillHeld.files.contains("stale"), "The stale file must exist when the policy changes.")
        XCTAssertFalse(stillHeld.events.contains("stale-sent"), "No positive stock reply may precede the policy change.")
        _ = try await state("release-stale")
        let stopped = try await waitFor("The held positive response after switching to Never must not delete the old exact file.") {
            $0.events.contains("stale-sent")
        }
        XCTAssertTrue(stopped.files.contains("stale"))
        XCTAssertTrue(Set(["before", "kept", "pending", "solo", "secondResume", "foreign"]).isSubset(of: stopped.files))
        XCTAssertEqual(stopped.remoteDeletes, 0)
    }

    // DownloadsHome._openRowMenu and _nextUnwatched select the first zero-position saved episode or fall back to the first.
    @MainActor
    func testStockSavedShowPlaysNextUnwatchedThenFallsBackToFirstBookmark() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_SAVED_SHOW_URL"], let url = URL(string: address),
              url.host() == "127.0.0.1", let fixtureKey = environment["MOONFIN_SAVED_SHOW_UNWATCHED_KEY"] else {
            throw XCTSkip("Run the signed Saved Shows fixture with --next-unwatched.")
        }
        continueAfterFailure = false
        let payload = try XCTUnwrap(environment["MOONFIN_SAVED_SHOW_EPISODES"])
        let episodes = try JSONDecoder().decode([String: String].self, from: Data(payload.utf8))
        let group = try XCTUnwrap(environment["MOONFIN_SAVED_SHOW_GROUP"])
        let solo = try XCTUnwrap(environment["MOONFIN_SAVED_SHOW_SOLO"])
        let app = try openStockSavedShows(at: address)
        selectTab("Downloads", in: app)
        let downloads = app.navigationBars["Downloads"]
        let show = app.buttons["downloads.series.\(group)"].firstMatch
        XCTAssertTrue(downloads.waitForExistence(timeout: 8))
        XCTAssertTrue(show.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["downloads.series.\(solo)"].exists)

        struct Receipt: Decodable {
            let offline: Bool
            let episodeReads: Int
            let bookmarkReads: Int
            let videoReads: Int
        }
        func receipt(_ route: String, method: String = "GET") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + route))
            request.httpMethod = method
            request.setValue(fixtureKey, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        let blocked = try await receipt("details-offline", method: "POST")
        XCTAssertTrue(blocked.offline)

        let timeline = app.buttons["playback.timeline.open"]
        func tapPlayerControl(_ control: XCUIElement) {
            if !control.waitForExistence(timeout: 2) || !control.isHittable {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.60)).tap()
            }
            XCTAssertTrue(control.isHittable, app.debugDescription)
            control.tap()
        }
        func playNextUnwatched(title: String? = nil, position: ClosedRange<Int>) {
            show.press(forDuration: 1)
            let action = app.buttons["Play next unwatched"].firstMatch
            XCTAssertTrue(action.waitForExistence(timeout: 6), "The grouped saved show offers Play next unwatched when Jellyfin is offline.")
            tap(action, in: app)
            if let title {
                let queue = app.buttons["playback.queue"]
                if !queue.waitForExistence(timeout: 3) {
                    _ = app.revealPlayerCloseControl()
                    XCTAssertTrue(queue.waitForExistence(timeout: 5))
                }
                XCTAssertEqual(queue.value as? String, title)
            }
            tapPlayerControl(timeline)
            let elapsed = app.staticTexts["playback.timeline.elapsed"]
            XCTAssertTrue(elapsed.waitForExistence(timeout: 8))
            let numbers = elapsed.label.split(separator: ":").compactMap { Int($0) }
            XCTAssertFalse(numbers.isEmpty)
            let seconds = numbers.reduce(0) { $0 * 60 + $1 }
            XCTAssertTrue(position.contains(seconds), "Expected the local start position in \(position), got \(elapsed.label).")
            tap(app.buttons["Done"].firstMatch, in: app)
            tapPlayerControl(app.playerCloseControl)
            XCTAssertTrue(downloads.waitForExistence(timeout: 8))
            XCTAssertTrue(show.exists)
        }

        playNextUnwatched(title: "Second Survey", position: 0...15)
        playNextUnwatched(title: "Return Point", position: 0...15)
        playNextUnwatched(position: 17...35)

        let offline = try await receipt("details-receipt")
        XCTAssertTrue(offline.offline)
        XCTAssertEqual(offline.episodeReads, offline.bookmarkReads, "Only existing post-close bookmark reconciliation may try the gated server.")
        XCTAssertEqual(offline.videoReads, 0)
        print("Play next unwatched provider reads: episode/series outside bookmark sync \(offline.episodeReads - offline.bookmarkReads), video \(offline.videoReads)")

        tap(show, in: app)
        let savedShow = app.navigationBars["Offline Atlas"]
        XCTAssertTrue(savedShow.waitForExistence(timeout: 8), "Ordinary activation still opens the show instead of starting playback.")
        let specialID = try XCTUnwrap(episodes["special"])
        XCTAssertTrue(app.buttons["downloads.item.\(specialID)"].exists)
        XCTAssertFalse(timeline.exists)
        tap(savedShow.buttons["BackButton"].firstMatch, in: app)
        XCTAssertTrue(show.waitForExistence(timeout: 8))
    }

    // DownloadsHome._openRowMenu and SavedShowScreen._openSeasonMenu offer these actions on touch tablets.
    @MainActor
    func testStockJellyfinIPadSavedShowActionsPlayAndRemoveOnlyTheOwnedSeason() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard UIDevice.current.userInterfaceIdiom == .pad,
              let address = environment["MOONFIN_SAVED_SHOW_URL"], let url = URL(string: address),
              url.host() == "127.0.0.1", let fixtureKey = environment["MOONFIN_SAVED_SHOW_IPAD_ACTIONS_KEY"] else {
            throw XCTSkip("Run the stock Saved Shows iPad actions fixture.")
        }
        continueAfterFailure = false
        let payload = try XCTUnwrap(environment["MOONFIN_SAVED_SHOW_EPISODES"])
        let episodes = try JSONDecoder().decode([String: String].self, from: Data(payload.utf8))
        let groupID = try XCTUnwrap(environment["MOONFIN_SAVED_SHOW_GROUP"])
        let otherGroupID = try XCTUnwrap(environment["MOONFIN_SAVED_SHOW_SOLO"])
        let successor = try XCTUnwrap(episodes["secondResume"])
        let device = XCUIDevice.shared
        device.orientation = .portrait
        let app = try openStockSavedShows(at: address)
        defer {
            app.terminate()
            device.orientation = .portrait
        }
        let passwordAlert = app.alerts["Save Password?"]
        if passwordAlert.exists {
            tap(passwordAlert.buttons["Not Now"].firstMatch, in: app)
            XCTAssertTrue(passwordAlert.waitForNonExistence(timeout: 8), app.debugDescription)
        }

        func rotate(_ orientation: UIDeviceOrientation, landscape: Bool) {
            device.orientation = orientation
            let expected = NSPredicate { _, _ in
                let frame = app.frame
                return !frame.isEmpty && (frame.width > frame.height) == landscape
            }
            let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: expected, object: nil)], timeout: 10)
            XCTAssertEqual(result, .completed, app.debugDescription)
        }
        func row(_ key: String) throws -> XCUIElement {
            app.buttons["downloads.item." + (try XCTUnwrap(episodes[key]))].firstMatch
        }
        func openPlayerControl(_ control: XCUIElement, showing destination: XCUIElement) {
            for _ in 0..<3 {
                if destination.isHittable { return }
                if !control.isHittable {
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.60)).tap()
                }
                if destination.isHittable { return }
                if control.isHittable {
                    control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                    if destination.waitForExistence(timeout: 2), destination.isHittable { return }
                }
            }
            XCTFail("The native player control did not show \(destination): \(app.debugDescription)")
        }

        struct Receipt: Decodable {
            let offline: Bool
            let episodeReads: Int
            let bookmarkReads: Int
            let videoReads: Int
            let deletionRequests: Int
            let unchanged: Bool?
        }
        func receipt(_ route: String, method: String = "GET") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + route))
            request.httpMethod = method
            request.setValue(fixtureKey, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        rotate(.landscapeLeft, landscape: true)
        tap(app.cells["arrow.down.circle"].firstMatch, in: app)
        let group = app.buttons["downloads.series." + groupID].firstMatch
        let otherGroup = app.buttons["downloads.series." + otherGroupID].firstMatch
        let downloads = app.navigationBars["Downloads"]
        let show = app.navigationBars["Offline Atlas"]
        let chosen = try row("secondStart")
        let next = try row("secondResume")
        let sibling = try row("first")
        let special = try row("special")
        let foreign = try row("foreign")
        XCTAssertTrue(downloads.waitForExistence(timeout: 8) && otherGroup.exists, app.debugDescription)
        tap(group, in: app)
        XCTAssertTrue(show.waitForExistence(timeout: 8) && special.exists, app.debugDescription)
        XCTAssertFalse(app.playerCloseControl.exists)
        tap(show.buttons["BackButton"].firstMatch, in: app)
        let blocked = try await receipt("details-offline", method: "POST")
        XCTAssertTrue(blocked.offline)

        group.press(forDuration: 1)
        tap(app.buttons["Play next unwatched"].firstMatch, in: app)
        let queue = app.buttons["playback.queue"].firstMatch
        let queueBar = app.navigationBars["Playback Queue"]
        let done = queueBar.buttons["Done"].firstMatch
        openPlayerControl(queue, showing: done)
        let following = app.buttons["playback.queue.item." + successor].firstMatch
        XCTAssertTrue(following.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Second Survey"].firstMatch.exists, app.debugDescription)
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "playback.queue.item."))
        XCTAssertEqual(rows.allElementsBoundByIndex.map(\.identifier), [following.identifier])
        XCTAssertEqual(following.label, "Return Point")
        tap(done, in: app)
        XCTAssertTrue(queueBar.waitForNonExistence(timeout: 8), app.debugDescription)
        openPlayerControl(app.playerCloseControl, showing: group)
        XCTAssertTrue(downloads.waitForExistence(timeout: 8) && group.exists && otherGroup.exists, app.debugDescription)
        print("IPad local Play next selected Second Survey and queued only Return Point in landscape width \(app.frame.width).")

        tap(group, in: app)
        let picker = app.descendants(matching: .any)["downloads.series.season"].firstMatch
        tap(picker, in: app)
        tap(app.buttons["Season 2"].firstMatch, in: app)
        XCTAssertTrue(chosen.waitForExistence(timeout: 8) && next.exists, app.debugDescription)
        XCTAssertFalse(sibling.exists || foreign.exists)
        rotate(.portrait, landscape: false)
        XCTAssertTrue(chosen.waitForExistence(timeout: 8) && next.exists, app.debugDescription)
        print("IPad saved Season 2 width after rotation \(app.frame.width).")

        let actions = app.buttons["downloads.series.actions"].firstMatch
        let title = "Delete Season 2"
        let confirmation = app.alerts[title]
        func askToDeleteSeason() {
            tap(actions, in: app)
            tap(app.buttons[title].firstMatch, in: app)
            XCTAssertTrue(confirmation.waitForExistence(timeout: 8), app.debugDescription)
            let message = confirmation.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "2 episodes")).firstMatch
            XCTAssertTrue(message.exists && message.label.contains(" • "), app.debugDescription)
        }
        askToDeleteSeason()
        tap(confirmation.buttons["Cancel"], in: app)
        XCTAssertTrue(chosen.waitForExistence(timeout: 8) && next.exists, app.debugDescription)
        XCTAssertEqual(app.staticTexts["downloads.series.episode-count"].label, "4 episodes")
        let cancellation = try await receipt("season-cancel-receipt")
        XCTAssertEqual(cancellation.unchanged, true)
        XCTAssertEqual(cancellation.deletionRequests, 0)

        rotate(.landscapeLeft, landscape: true)
        XCTAssertTrue(chosen.waitForExistence(timeout: 8) && next.exists, app.debugDescription)
        askToDeleteSeason()
        tap(confirmation.buttons["Delete"], in: app)
        XCTAssertTrue(sibling.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(chosen.exists || next.exists || foreign.exists)
        XCTAssertEqual(app.staticTexts["downloads.series.episode-count"].label, "2 episodes")
        tap(picker, in: app)
        tap(app.buttons["Specials"].firstMatch, in: app)
        XCTAssertTrue(special.waitForExistence(timeout: 8), app.debugDescription)
        tap(show.buttons["BackButton"].firstMatch, in: app)
        XCTAssertTrue(group.waitForExistence(timeout: 8) && otherGroup.exists, app.debugDescription)
        let local = try await receipt("details-receipt")
        XCTAssertTrue(local.offline)
        XCTAssertEqual(local.episodeReads, local.bookmarkReads)
        XCTAssertEqual(local.videoReads, 0)
        XCTAssertEqual(local.deletionRequests, 0)
        print("IPad saved show receipt: unrelated title reads \(local.episodeReads - local.bookmarkReads), video reads \(local.videoReads), server deletes \(local.deletionRequests).")
    }

    // SavedShowScreen._openSeasonMenu confirms deletion for the currently selected saved season.
    @MainActor
    func testStockDeletesOnlyTheConfirmedOwnedSavedSeason() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_SAVED_SHOW_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1",
              let fixtureKey = environment["MOONFIN_SAVED_SHOW_DELETION_KEY"] else {
            throw XCTSkip("Run the disposable signed Saved Shows fixture with --delete-season.")
        }
        continueAfterFailure = false
        let payload = try XCTUnwrap(environment["MOONFIN_SAVED_SHOW_EPISODES"])
        let episodes = try JSONDecoder().decode([String: String].self, from: Data(payload.utf8))
        let group = try XCTUnwrap(environment["MOONFIN_SAVED_SHOW_GROUP"])
        let app = try openStockSavedShows(at: address)

        func row(_ name: String) throws -> XCUIElement {
            let id = try XCTUnwrap(episodes[name])
            return app.buttons["downloads.item.\(id)"].firstMatch
        }
        let retained = try row("first")
        let special = try row("special")
        let selected = try row("secondStart")
        let second = try row("secondResume")
        let foreign = try row("foreign")
        selectTab("Downloads", in: app)
        tap(app.buttons["downloads.series.\(group)"], in: app)
        XCTAssertTrue(app.navigationBars["Offline Atlas"].waitForExistence(timeout: 8))
        let picker = app.descendants(matching: .any)["downloads.series.season"].firstMatch
        tap(picker, in: app)
        tap(app.buttons["Season 2"].firstMatch, in: app)
        XCTAssertTrue(selected.waitForExistence(timeout: 8))
        XCTAssertTrue(second.exists)
        XCTAssertFalse(foreign.exists)
        XCTAssertFalse(retained.exists)

        struct Receipt: Decodable {
            let offline: Bool
            let deletionRequests: Int
            let unchanged: Bool?
        }
        func receipt(_ route: String, method: String = "GET") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + route))
            request.httpMethod = method
            request.setValue(fixtureKey, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        let gate = try await receipt("details-offline", method: "POST")
        XCTAssertTrue(gate.offline)
        let actions = app.buttons["downloads.series.actions"].firstMatch
        let title = "Delete Season 2"
        let confirmation = app.alerts[title]
        func ask() {
            XCTAssertTrue(actions.waitForExistence(timeout: 5), "The selected season offers an exact local Delete Season action.")
            tap(actions, in: app)
            tap(app.buttons[title].firstMatch, in: app)
            XCTAssertTrue(confirmation.waitForExistence(timeout: 8))
            let message = confirmation.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "2 episodes")).firstMatch
            XCTAssertTrue(message.exists)
            XCTAssertTrue(message.label.contains(" • "), "The confirmation includes the selected files' combined size.")
        }

        ask()
        tap(confirmation.buttons["Cancel"], in: app)
        XCTAssertTrue(selected.waitForExistence(timeout: 8))
        XCTAssertTrue(second.exists)
        XCTAssertFalse(retained.exists)
        XCTAssertEqual(app.staticTexts["downloads.series.episode-count"].label, "4 episodes")
        let canceled = try await receipt("season-cancel-receipt")
        XCTAssertEqual(canceled.unchanged, true, "Cancel must preserve every fixture Original and caption byte.")
        XCTAssertEqual(canceled.deletionRequests, 0)

        ask()
        tap(confirmation.buttons["Delete"], in: app)
        XCTAssertTrue(retained.waitForExistence(timeout: 8), "Removing the selected last season shows the preceding saved season.")
        XCTAssertTrue(selected.waitForNonExistence(timeout: 8))
        XCTAssertFalse(second.exists)
        XCTAssertFalse(foreign.exists)
        XCTAssertEqual(app.staticTexts["downloads.series.episode-count"].label, "2 episodes")
        tap(picker, in: app)
        tap(app.buttons["Specials"].firstMatch, in: app)
        XCTAssertTrue(special.waitForExistence(timeout: 8))
        tap(picker, in: app)
        XCTAssertFalse(app.buttons["Season 2"].firstMatch.exists)
        tap(app.buttons["Season 1"].firstMatch, in: app)
        XCTAssertTrue(retained.waitForExistence(timeout: 8))

        tap(retained, in: app)
        let timeline = app.buttons["playback.timeline.open"]
        if !timeline.waitForExistence(timeout: 3) { _ = app.revealPlayerCloseControl() }
        tap(timeline, in: app)
        let elapsed = app.staticTexts["playback.timeline.elapsed"]
        XCTAssertTrue(elapsed.waitForExistence(timeout: 10))
        let seconds = elapsed.label.split(separator: ":").compactMap { Int($0) }.reduce(0) { $0 * 60 + $1 }
        XCTAssertTrue((23...40).contains(seconds), "The surviving episode resumes from its saved 24-second bookmark.")
        tap(app.buttons["Done"].firstMatch, in: app)
        let close = app.revealPlayerCloseControl()
        if !close.waitForExistence(timeout: 2) { _ = app.revealPlayerCloseControl() }
        tap(close, in: app)
        XCTAssertTrue(retained.waitForExistence(timeout: 8))
        let result = try await receipt("details-receipt")
        XCTAssertTrue(result.offline)
        XCTAssertEqual(result.deletionRequests, 0)
    }

    // Pinned DownloadsHome keeps storage, exact saved media tabs and Active Downloads outside the saved list.
    @MainActor
    func testStockJellyfinIPadDownloadsNavigationPreservesOwnedSearchAcrossWidths() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard UIDevice.current.userInterfaceIdiom == .pad,
              let address = environment["MOONFIN_SAVED_SHOW_URL"], let url = URL(string: address),
              url.host() == "127.0.0.1", let fixtureKey = environment["MOONFIN_SAVED_SHOW_IPAD_NAVIGATION_KEY"] else {
            throw XCTSkip("Run the stock Saved Shows fixture with --ipad-navigation.")
        }
        let payload = try XCTUnwrap(environment["MOONFIN_SAVED_SHOW_EPISODES"])
        let episodes = try JSONDecoder().decode([String: String].self, from: Data(payload.utf8))
        let group = try XCTUnwrap(environment["MOONFIN_SAVED_SHOW_GROUP"])
        let exact = try XCTUnwrap(episodes["secondResume"])
        let earlier = try XCTUnwrap(episodes["first"])
        let otherViewer = try XCTUnwrap(episodes["foreign"])
        continueAfterFailure = false
        let device = XCUIDevice.shared
        device.orientation = .portrait
        let app = try openStockSavedShows(at: address)
        defer {
            app.terminate()
            device.orientation = .portrait
        }

        struct Receipt: Decodable {
            let offline: Bool
            let episodeReads: Int
            let bookmarkReads: Int
            let videoReads: Int
            let artworkReads: Int
            let deletionRequests: Int
        }
        func receipt(_ route: String, method: String = "GET") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + route))
            request.httpMethod = method
            request.setValue(fixtureKey, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func until(_ predicate: @escaping () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
            let waiting = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in predicate() }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [waiting], timeout: 10), .completed, app.debugDescription, file: file, line: line)
        }

        let passwordAlert = app.alerts["Save Password?"].firstMatch
        let postpone = passwordAlert.buttons["Not Now"].firstMatch
        if postpone.waitForExistence(timeout: 3) {
            tap(postpone, in: app)
            XCTAssertTrue(passwordAlert.waitForNonExistence(timeout: 8), app.debugDescription)
        }
        tap(app.buttons["arrow.down.circle"].firstMatch, in: app)
        let downloads = app.navigationBars["Downloads"].firstMatch
        let pane = app.descendants(matching: .any)["downloads.navigation-pane"].firstMatch
        let storage = app.descendants(matching: .any)["downloads.storage.summary"].firstMatch
        let all = app.buttons["downloads.pane.filter.all"].firstMatch
        let shows = app.buttons["downloads.pane.filter.shows"].firstMatch
        let episodeFilter = app.buttons["downloads.pane.filter.episodes"].firstMatch
        let menu = app.buttons["downloads.filter"].firstMatch
        let series = app.buttons["downloads.series." + group].firstMatch
        let selected = app.buttons["downloads.item." + exact].firstMatch
        let first = app.buttons["downloads.item." + earlier].firstMatch
        let foreign = app.buttons["downloads.item." + otherViewer].firstMatch
        let active = app.descendants(matching: .any)["downloads.active.open"].firstMatch

        until { app.frame.width < app.frame.height && downloads.exists && !pane.exists && menu.isHittable
            && storage.exists && series.isHittable && !foreign.exists }
        let narrow = app.frame
        print("iPad Downloads narrow viewport \(narrow) native filter \(menu.frame) saved group \(series.frame)")

        device.orientation = .landscapeLeft
        until { app.frame.width > narrow.width && downloads.exists && storage.exists && pane.exists
            && all.isSelected && series.isHittable }
        XCTAssertTrue(storage.label.contains("5 items"), storage.debugDescription)
        XCTAssertLessThan(pane.frame.maxX, series.frame.minX + 1)
        XCTAssertFalse(menu.exists || foreign.exists)
        let wide = app.frame
        print("iPad Downloads wide viewport \(wide) pane \(pane.frame) saved group \(series.frame)")
        let offline = try await receipt("details-offline", method: "POST")
        XCTAssertTrue(offline.offline)

        tap(shows, in: app)
        until { shows.isSelected && series.isHittable && !selected.exists }
        tap(episodeFilter, in: app)
        until { episodeFilter.isSelected && selected.isHittable && first.exists && !series.exists && !foreign.exists }
        tap(app.buttons["downloads.sort"].firstMatch, in: app)
        tap(app.buttons["Name"].firstMatch, in: app)
        until { first.frame.midY < selected.frame.midY }

        let field = app.searchFields.firstMatch
        tap(field, in: app)
        field.typeText("return")
        until { selected.exists && !first.exists && !foreign.exists }
        let submit = app.keyboards.buttons["Search"].firstMatch
        if submit.exists && submit.isHittable { submit.tap() }
        tap(active, in: app)
        let activity = app.navigationBars["Active Downloads"].firstMatch
        until { activity.exists && app.descendants(matching: .any)["downloads.active.empty"].firstMatch.exists }
        tap(activity.buttons["BackButton"].firstMatch, in: app)
        until { downloads.exists && pane.exists && episodeFilter.isSelected && selected.isHittable
            && field.exists && (field.value as? String) == "return" && !first.exists }

        device.orientation = .portrait
        until { app.frame.width < wide.width && !pane.exists && storage.exists
            && selected.isHittable && field.exists && (field.value as? String) == "return" }
        XCTAssertFalse(series.exists || foreign.exists)
        let clear = field.buttons["Clear text"].firstMatch
        if !clear.isHittable { tap(field, in: app) }
        tap(clear, in: app)
        until { first.exists && selected.exists && first.frame.midY < selected.frame.midY && !series.exists }
        let final = try await receipt("details-receipt")
        XCTAssertTrue(final.offline)
        XCTAssertEqual(final.episodeReads, final.bookmarkReads)
        XCTAssertEqual(final.videoReads, 0)
        XCTAssertEqual(final.artworkReads, 0)
        XCTAssertEqual(final.deletionRequests, 0)
    }

    @MainActor
    func testStockJellyfinDownloadsTheExactSeriesAndSeasonBatch() async throws {
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_EPISODE_BATCH_"
        guard let origin = environment[prefix + "URL"].flatMap(URL.init(string:)), origin.host == "127.0.0.1",
              let key = environment[prefix + "KEY"], let profile = environment[prefix + "OWNER_NAME"] else {
            throw XCTSkip("Run the signed stock iPhone Series and Season download fixture.")
        }
        continueAfterFailure = false
        executionTimeAllowance = 360

        struct Receipt: Decodable {
            struct Scope: Decodable {
                let series: String
                let title: String
                let season: String
                let all: [String]
                let seasonItems: [String]
                let unwatched: [String]
                let mobile: String
                let excluded: String
            }
            struct Transfer: Decodable {
                let item: String
                let source: String?
                let route: String
                let status: Int
                let authorized: Bool
                let width: String?
            }
            struct Page: Decodable {
                let series: String
                let start: Int
                let season: String?
                let authorized: Bool
                let owner: Bool
            }
            struct Saved: Decodable {
                let item: String
                let source: String?
                let quality: String?
            }
            let contract: Scope
            let transfers: [Transfer]
            let pages: [Page]
            let saved: [Saved]
            let deniedPolicyReads: Int
        }

        func stock(_ action: String? = nil) async throws -> Receipt {
            let path = "fixture/episode-batch" + (action.map { "/" + $0 } ?? "")
            var request = URLRequest(url: origin.appending(path: path))
            request.httpMethod = action == nil ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func waitForStock(_ message: String, after predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(75)
            var receipt = try await stock()
            while !predicate(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(250))
                receipt = try await stock()
            }
            XCTAssertTrue(predicate(receipt), message)
            return receipt
        }

        let scope = try await stock().contract
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "lastUsed",
                               "-downloadWiFiOnly", "NO", "-downloadStorageLimitMB", "0",
                               "-detailStyleDefault", "classic"]
        app.launch()
        defer { app.terminate() }
        let home = app.navigationBars["Home"]
        if !home.waitForExistence(timeout: 4) {
            let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", profile + ",")).firstMatch
            tap(row, in: app)
        }
        XCTAssertTrue(home.waitForExistence(timeout: 15), app.debugDescription)
        selectTab("Settings", in: app)
        let reporting = app.switches["settings.downloads.reportActivity"].firstMatch
        if !reporting.exists {
            let downloadsSettings = app.buttons["settings.downloads"].firstMatch
            for _ in 0..<9 where !downloadsSettings.isHittable { app.swipeUp() }
            tap(downloadsSettings, in: app)
        }
        XCTAssertTrue(reporting.waitForExistence(timeout: 8), app.debugDescription)
        if reporting.value as? String != "0" {
            let control = reporting.switches.firstMatch
            if control.exists { tap(control, in: app) }
            else { reporting.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap() }
        }
        XCTAssertEqual(reporting.value as? String, "0", app.debugDescription)
        tap(app.navigationBars.buttons["BackButton"].firstMatch, in: app)

        selectTab("Search", in: app)
        let search = app.searchFields.firstMatch
        tap(search, in: app)
        let entry = search.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.5))
        entry.tap()
        if !app.keyboards.firstMatch.waitForExistence(timeout: 3) { entry.tap() }
        search.typeText(scope.title)
        tap(app.buttons["catalog.item." + scope.series].firstMatch, in: app)
        let full = app.buttons["detail.quickLook.fullDetails"].firstMatch
        if full.waitForExistence(timeout: 2), full.isHittable { tap(full, in: app) }

        let action = app.buttons["detail.episode-downloads.open"].firstMatch
        let all = app.buttons["detail.episode-downloads.scope.all"].firstMatch
        let unwatched = app.buttons["detail.episode-downloads.scope.unwatched"].firstMatch
        let original = app.buttons["detail.episode-downloads.quality.original"].firstMatch
        let mobile = app.buttons["detail.episode-downloads.quality.mobile360p"].firstMatch
        let cancel = app.buttons["detail.episode-downloads.cancel"].firstMatch
        let failure = app.descendants(matching: .any)["detail.episode-downloads.error"].firstMatch

        func chooseScope(_ selection: XCUIElement, allCount: Int, unwatchedCount: Int) {
            for _ in 0..<7 where !action.isHittable { app.swipeDown() }
            tap(action, in: app)
            XCTAssertTrue(all.waitForExistence(timeout: 15), app.debugDescription)
            XCTAssertEqual(all.value as? String, String(allCount))
            XCTAssertEqual(unwatched.value as? String, String(unwatchedCount))
            tap(selection, in: app)
            XCTAssertTrue(original.waitForExistence(timeout: 8), app.debugDescription)
        }

        chooseScope(unwatched, allCount: scope.all.count, unwatchedCount: scope.unwatched.count)
        tap(cancel, in: app)
        let canceled = try await stock()
        XCTAssertTrue(canceled.transfers.isEmpty && canceled.saved.isEmpty)

        chooseScope(all, allCount: scope.all.count, unwatchedCount: scope.unwatched.count)
        _ = try await stock("deny")
        tap(original, in: app)
        XCTAssertTrue(failure.waitForExistence(timeout: 10), app.debugDescription)
        let refused = try await stock()
        XCTAssertGreaterThan(refused.deniedPolicyReads, 0)
        XCTAssertTrue(refused.transfers.isEmpty && refused.saved.isEmpty)
        tap(cancel, in: app)
        _ = try await stock("allow")

        let season = app.buttons["catalog.item." + scope.season].firstMatch
        for _ in 0..<9 where !season.isHittable { app.swipeUp() }
        tap(season, in: app)
        chooseScope(unwatched, allCount: scope.seasonItems.count, unwatchedCount: 1)
        tap(mobile, in: app)
        let converted = try await waitForStock("The exact unwatched episode of the selected Season must be saved.") { receipt in
            receipt.saved.count == 1 && receipt.saved.first?.item == scope.mobile
        }
        XCTAssertEqual(converted.saved.first?.quality, "mobile360p")
        XCTAssertEqual(converted.saved.first?.source, scope.mobile)
        XCTAssertEqual(converted.transfers.map(\.item), [scope.mobile])
        XCTAssertEqual(converted.transfers.first?.route, "stream.mp4")
        XCTAssertEqual(converted.transfers.first?.width, "640")

        tap(app.navigationBars.buttons["BackButton"].firstMatch, in: app)
        chooseScope(all, allCount: scope.all.count, unwatchedCount: scope.unwatched.count)
        tap(original, in: app)
        let complete = try await waitForStock("The Series should finish every remaining exact Original.") { receipt in
            Set(receipt.saved.map(\.item)) == Set(scope.all)
        }
        XCTAssertEqual(complete.transfers.count, scope.all.count, "The already saved Mobile episode is not transferred again.")
        XCTAssertEqual(Set(complete.transfers.map(\.item)), Set(scope.all))
        XCTAssertFalse(complete.saved.contains { $0.item == scope.excluded })
        XCTAssertTrue(complete.transfers.allSatisfy { $0.item == $0.source && $0.authorized && [200, 206].contains($0.status) })
        XCTAssertTrue(complete.saved.allSatisfy { $0.item == $0.source && $0.quality == ($0.item == scope.mobile ? "mobile360p" : "original") })
        XCTAssertTrue(complete.pages.contains { $0.series == scope.series && $0.season == scope.season && $0.start > 0 && $0.owner && $0.authorized })
        XCTAssertTrue(complete.pages.contains { $0.series == scope.series && $0.season == nil && $0.start > 0 && $0.owner && $0.authorized })
        selectTab("Downloads", in: app)
        XCTAssertTrue(app.buttons["downloads.series." + scope.series].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
    }

    @MainActor
    private func openStockSavedShows(at address: String) throws -> XCUIApplication {
        let environment = ProcessInfo.processInfo.environment
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        let user = try XCTUnwrap(environment["MOONFIN_SAVED_SHOW_USER"])
        let password = try XCTUnwrap(environment["MOONFIN_SAVED_SHOW_PASSWORD"])
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], user),
                               (app.secureTextFields["login.password"], password)] {
            for _ in 0..<12 where !field.isHittable { app.swipeUp(velocity: .fast) }
            tap(field, in: app)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"], in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        let passwordSave = app.sheets["Save Password?"]
        let postpone = passwordSave.buttons["Not Now"]
        if postpone.waitForExistence(timeout: 4) {
            postpone.tap()
            if !passwordSave.waitForNonExistence(timeout: 2), postpone.isHittable {
                postpone.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            XCTAssertTrue(passwordSave.waitForNonExistence(timeout: 5))
        }
        return app
    }

    @MainActor
    private func selectTab(_ name: String, in app: XCUIApplication) {
        let phoneTab = app.tabBars.buttons[name].firstMatch
        let tab = phoneTab.exists ? phoneTab : app.buttons[name].firstMatch
        for _ in 0..<4 where !tab.isHittable { app.swipeDown() }
        tap(tab, in: app)
    }

    @MainActor
    private func tap(_ element: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(element.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(element.isHittable, app.debugDescription)
        element.tap()
    }
}
#endif
