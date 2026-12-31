import XCTest

#if os(iOS)
final class NativeMediaBarUITests: XCTestCase {
    // Flutter setup_wizard_screen_test.dart previews the chosen mode and holds the draft until setup completes.
    @MainActor
    func testSetupPreviewChangesFeaturedHeightAndOffKeepsHomeRows() {
        continueAfterFailure = false
        let app = launch(arguments: ["--demo", "--fresh"])
        let testsTabletLayout = app.frame.width >= 700
        if testsTabletLayout { XCUIDevice.shared.orientation = .landscapeLeft }
        defer { if testsTabletLayout { XCUIDevice.shared.orientation = .portrait } }
        openMediaBarSetup(in: app)
        let preview = element("setup.mediaBar.preview", in: app)
        XCTAssertTrue(preview.waitForExistence(timeout: 8))
        selectSetupMediaBar("moonfin", in: app)
        XCTAssertEqual(preview.value as? String, "Moonfin")
        selectSetupMediaBar("banner", in: app)
        XCTAssertEqual(preview.value as? String, "Banner")
        tap(app.buttons["setup.mediaBar.continue"], in: app)
        tap(app.buttons["setup.homeRows.back"], in: app)
        XCTAssertEqual(preview.value as? String, "Banner")
        for id in ["setup.mediaBar.continue", "setup.homeRows.continue", "setup.detailStyle.continue"] {
            tap(app.buttons[id], in: app)
        }

        let featured = app.buttons["catalog.featured"]
        XCTAssertTrue(featured.waitForExistence(timeout: 8))
        let bannerHeight = featured.frame.height
        XCTAssertGreaterThan(bannerHeight, 44)
        tap(featured, in: app)
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 8))
        let previewClose = app.buttons["detail.quickLook.close"]
        let back = app.navigationBars["Details"].buttons["BackButton"]
        tap(previewClose.exists ? previewClose : back, in: app)
        XCTAssertTrue(featured.waitForExistence(timeout: 8))

        setHomeMode("moonfin", from: "Banner", in: app)
        XCTAssertTrue(featured.waitForExistence(timeout: 8))
        XCTAssertGreaterThan(featured.frame.height, bannerHeight * 1.2)
        setHomeMode("off", from: "Moonfin", in: app)
        XCTAssertTrue(app.staticTexts["Continue Watching"].waitForExistence(timeout: 8))
        XCTAssertFalse(featured.exists)
        setHomeMode("moonfin", from: "Off", in: app)
        XCTAssertTrue(featured.waitForExistence(timeout: 8))
    }

    @MainActor
    func testMakDAndAyaPreviewRetainTheirFeaturedTitleActions() {
        continueAfterFailure = false
        let app = launch(arguments: ["--demo", "--fresh"])
        let tablet = app.frame.width >= 700
        if tablet { XCUIDevice.shared.orientation = .landscapeLeft }
        defer { if tablet { XCUIDevice.shared.orientation = .portrait } }
        openMediaBarSetup(in: app)
        let preview = element("setup.mediaBar.preview", in: app)
        XCTAssertTrue(preview.waitForExistence(timeout: 8))
        for (id, label) in [("makd", "MakD"), ("aya", "Aya")] {
            selectSetupMediaBar(id, in: app)
            for _ in 0..<5 where !preview.exists { app.swipeDown() }
            XCTAssertTrue(preview.waitForExistence(timeout: 8))
            XCTAssertEqual(preview.value as? String, label)
        }
        for id in ["setup.mediaBar.continue", "setup.homeRows.continue", "setup.detailStyle.continue"] {
            tap(app.buttons[id], in: app)
        }
        let featured = app.buttons["catalog.featured"]
        XCTAssertTrue(featured.waitForExistence(timeout: 8))
        XCTAssertEqual(featured.label, "The Silent Coast")
        let ayaHeight = featured.frame.height
        verifyFeaturedTitleOpens(featured, in: app)

        setHomeMode("makd", from: "Aya", in: app)
        XCTAssertTrue(featured.waitForExistence(timeout: 8))
        XCTAssertEqual(featured.label, "The Silent Coast")
        XCTAssertGreaterThan(featured.frame.height, ayaHeight)
        verifyFeaturedTitleOpens(featured, in: app)
        setHomeMode("moonfin", from: "MakD", in: app)
    }

    @MainActor
    func testBookshelfAndGallerySelectAndOpenDistinctTitles() {
        continueAfterFailure = false
        let app = launch(arguments: ["--demo", "--fresh"])
        let tablet = app.frame.width >= 700
        if tablet { XCUIDevice.shared.orientation = .landscapeLeft }
        defer { if tablet { XCUIDevice.shared.orientation = .portrait } }
        openMediaBarSetup(in: app)
        for (id, label) in [("gallery", "Gallery"), ("bookshelf", "Bookshelf")] {
            selectSetupMediaBar(id, in: app)
            let preview = element("setup.mediaBar.preview", in: app)
            for _ in 0..<5 where !preview.exists { app.swipeDown() }
            XCTAssertTrue(preview.waitForExistence(timeout: 8))
            XCTAssertEqual(preview.value as? String, label)
        }
        for id in ["setup.mediaBar.continue", "setup.homeRows.continue", "setup.detailStyle.continue"] {
            tap(app.buttons[id], in: app)
        }

        let featured = app.buttons["catalog.featured"]
        XCTAssertTrue(featured.waitForExistence(timeout: 8))
        XCTAssertEqual(featured.label, "The Silent Coast")
        let spine = app.buttons["home.mediaBar.bookshelf.last-observatory"]
        XCTAssertEqual(spine.label, "The Last Observatory")
        XCTAssertGreaterThanOrEqual(spine.frame.width, 44)
        tap(spine, in: app)
        XCTAssertEqual(featured.label, "The Last Observatory")
        verifyFeaturedTitleOpens(featured, title: "The Last Observatory", in: app)

        setHomeMode("gallery", from: "Bookshelf", in: app)
        XCTAssertEqual(featured.label, "The Last Observatory")
        let artwork = app.buttons["home.mediaBar.gallery.harbor-lights"]
        XCTAssertEqual(artwork.label, "Harbor Lights")
        tap(artwork, in: app)
        XCTAssertEqual(featured.label, "Harbor Lights")
        verifyFeaturedTitleOpens(featured, title: "Harbor Lights", in: app)
        setHomeMode("moonfin", from: "Gallery", in: app)
    }

    @MainActor
    func testAuthenticatedGalleryUsesAdjacentArtworkFromTheSameCatalog() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_MEDIA_BAR_LAYOUT_FIXTURE_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated Media Bar artwork fixture.")
        }
        continueAfterFailure = false
        let app = launch(arguments: ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"])
        let server = app.textFields["login.address"]
        let username = app.textFields["login.username"]
        tap(server, in: app)
        server.typeText(url.appendingPathComponent("scope").absoluteString)
        tap(username, in: app)
        username.typeText("fixture-viewer")
        tap(app.buttons["login.signIn"], in: app)
        let featured = app.buttons["catalog.featured"]
        XCTAssertTrue(featured.waitForExistence(timeout: 12))
        XCTAssertEqual(featured.label, "First Gallery Film")
        let setting = openMediaBarSetting(in: app)
        tap(setting, in: app)
        tap(app.buttons["settings.mediaBar.mode.gallery"], in: app)
        app.terminate()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "lastUsed"]
        app.launch()

        let adjacent = app.buttons["home.mediaBar.gallery.gallery-next"]
        XCTAssertTrue(adjacent.waitForExistence(timeout: 12))
        XCTAssertEqual(adjacent.label, "Next Gallery Film")
        tap(adjacent, in: app)
        XCTAssertEqual(featured.label, "Next Gallery Film")
        verifyFeaturedTitleOpens(featured, title: "Next Gallery Film", in: app)
    }

    @MainActor
    func testAuthenticatedMediaBarRendersTheExactServerTitleLogo() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_MEDIA_BAR_LOGO_FIXTURE_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run with the local authenticated title logo fixture.")
        }
        continueAfterFailure = false
        let app = launch(arguments: ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"])
        let server = app.textFields["login.address"]
        let username = app.textFields["login.username"]
        tap(server, in: app)
        server.typeText(url.appendingPathComponent("scope").absoluteString)
        tap(username, in: app)
        username.typeText("fixture-viewer")
        tap(app.buttons["login.signIn"], in: app)
        let featured = app.buttons["catalog.featured"]
        XCTAssertTrue(featured.waitForExistence(timeout: 12))
        XCTAssertEqual(featured.label, "Regular Home Film")
        let setting = openMediaBarSetting(in: app)
        tap(setting, in: app)
        tap(app.buttons["settings.mediaBar.mode.makd"], in: app)
        app.terminate()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "lastUsed"]
        app.launch()
        let logo = element("home.mediaBar.titleLogo", in: app)
        XCTAssertTrue(logo.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertEqual(featured.label, "Regular Home Film")
        verifyFeaturedTitleOpens(featured, in: app)
    }

    @MainActor
    private func verifyFeaturedTitleOpens(_ featured: XCUIElement, title: String? = nil, in app: XCUIApplication) {
        tap(featured, in: app)
        if let title { XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 8)) }
        else { XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 8)) }
        let previewClose = app.buttons["detail.quickLook.close"]
        let back = app.navigationBars["Details"].buttons["BackButton"]
        tap(previewClose.exists ? previewClose : back, in: app)
        XCTAssertTrue(featured.waitForExistence(timeout: 8))
    }

    @MainActor
    func testMediaBarSkipDiscardsTheDraftAtLargestTextSize() {
        continueAfterFailure = false
        let app = launch(arguments: ["--demo", "--fresh", "-UIPreferredContentSizeCategoryName",
                                     "UICTContentSizeCategoryAccessibilityXXXL"])
        openMediaBarSetup(in: app)
        let preview = element("setup.mediaBar.preview", in: app)
        XCTAssertTrue(preview.waitForExistence(timeout: 8))
        let initial = preview.value as? String
        let replacement = initial == "Off" ? "Banner" : "Off"
        let menu = app.buttons["setup.mediaBar.mode.menu"]
        tap(menu, in: app)
        let option = app.buttons["setup.mediaBar.mode.\(replacement.lowercased())"]
        tap(option.exists ? option : app.buttons[replacement], in: app)
        XCTAssertEqual(preview.value as? String, replacement)
        tap(app.buttons["setup.mediaBar.skip"], in: app)
        let saved = openMediaBarSetting(in: app)
        XCTAssertEqual(saved.value as? String, initial)
    }

    @MainActor
    func testAuthenticatedHomeKeepsServerShelvesWhenMediaBarIsOff() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_MEDIA_BAR_FIXTURE_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run with the local authenticated Home fixture.")
        }
        continueAfterFailure = false
        let app = launch(arguments: ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"])
        let server = app.textFields["login.address"]
        let username = app.textFields["login.username"]
        tap(server, in: app)
        server.typeText(url.appendingPathComponent("scope").absoluteString)
        tap(username, in: app)
        username.typeText("fixture-viewer")
        tap(app.buttons["login.signIn"], in: app)
        let featured = app.buttons["catalog.featured"]
        XCTAssertTrue(featured.waitForExistence(timeout: 12))
        XCTAssertEqual(featured.label, "Regular Home Film")
        let setting = openMediaBarSetting(in: app)
        XCTAssertEqual(setting.value as? String, "Moonfin")
        tap(setting, in: app)
        tap(app.buttons["settings.mediaBar.mode.off"], in: app)

        app.terminate()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "lastUsed"]
        app.launch()
        XCTAssertTrue(app.buttons["catalog.item.regular-home"].waitForExistence(timeout: 12))
        XCTAssertFalse(featured.exists)
    }

    @MainActor
    func testAuthenticatedMediaBarRotatesPausesAwayFromHomeAndOpensTheSelectedItem() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_MEDIA_BAR_ROTATION_FIXTURE_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated Media Bar rotation fixture.")
        }
        continueAfterFailure = false
        let app = launch(arguments: ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"])
        let server = app.textFields["login.address"]
        let username = app.textFields["login.username"]
        tap(server, in: app)
        server.typeText(url.appendingPathComponent("scope").absoluteString)
        tap(username, in: app)
        username.typeText("fixture-viewer")
        tap(app.buttons["login.signIn"], in: app)

        let featured = app.buttons["catalog.featured"]
        XCTAssertTrue(featured.waitForExistence(timeout: 12))
        tap(openMediaBarSetting(in: app), in: app)
        let auto = app.switches["settings.mediaBar.autoAdvance"]
        for _ in 0..<5 where !auto.isHittable { app.swipeUp() }
        XCTAssertTrue(auto.isHittable)
        XCTAssertEqual(auto.value as? String, "1")
        tap(element("settings.mediaBar.interval", in: app), in: app)
        tap(app.buttons["5 seconds"], in: app)
        openTab("Home", in: app)

        let first = "First Gallery Film"
        let second = "Next Gallery Film"
        XCTAssertTrue(featured.waitForExistence(timeout: 8))
        let starting = featured.label
        XCTAssertTrue([first, second].contains(starting))
        let rotated = starting == first ? second : first
        let change = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", rotated), object: featured)
        XCTAssertEqual(XCTWaiter.wait(for: [change], timeout: 8), .completed)

        openTab("Settings", in: app)
        let intervalElapsed = expectation(description: "A full slide interval elapsed away from Home")
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.5) { intervalElapsed.fulfill() }
        wait(for: [intervalElapsed], timeout: 7)
        openTab("Home", in: app)
        XCTAssertEqual(featured.label, rotated)
        let resumes = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", starting), object: featured)
        XCTAssertEqual(XCTWaiter.wait(for: [resumes], timeout: 8), .completed)

        tap(app.buttons["home.mediaBar.pause"], in: app)
        XCTAssertEqual(app.buttons["home.mediaBar.pause"].label, "Resume Featured Titles")
        tap(app.buttons["home.mediaBar.next"], in: app)
        XCTAssertEqual(featured.label, rotated)
        verifyFeaturedTitleOpens(featured, title: rotated, in: app)
    }

    @MainActor
    func testAuthenticatedMediaBarSourcesFilterAuthorizedTitlesAndOpenTheSelectedLibraryItem() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_MEDIA_BAR_SOURCES_FIXTURE_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated Media Bar sources fixture.")
        }
        continueAfterFailure = false
        let app = launch(arguments: ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"])
        let server = app.textFields["login.address"]
        let username = app.textFields["login.username"]
        tap(server, in: app)
        server.typeText(url.appendingPathComponent("scope").absoluteString)
        tap(username, in: app)
        username.typeText("fixture-viewer")
        tap(app.buttons["login.signIn"], in: app)

        let featured = app.buttons["catalog.featured"]
        XCTAssertTrue(featured.waitForExistence(timeout: 12))
        XCTAssertEqual(featured.label, "Existing Featured Film")
        tap(openMediaBarSetting(in: app), in: app)
        let sources = app.buttons["settings.mediaBar.sources"]
        for _ in 0..<6 where !sources.isHittable { app.swipeUp() }
        tap(sources, in: app)
        XCTAssertTrue(app.navigationBars["Media Bar Sources"].waitForExistence(timeout: 8))
        let source = element("settings.mediaBar.source", in: app)
        XCTAssertTrue(source.label.contains("Source"))
        tap(source, in: app)
        tap(app.buttons["Recently Released"], in: app)
        let cinema = element("settings.mediaBar.library.secondary", in: app)
        XCTAssertTrue(cinema.exists)
        XCTAssertFalse(element("settings.mediaBar.library.books", in: app).exists)
        tap(cinema, in: app)
        tap(app.buttons["settings.mediaBar.sources.save"], in: app)
        let mediaBar = app.navigationBars["Media Bar"]
        XCTAssertTrue(mediaBar.waitForExistence(timeout: 8), app.debugDescription)
        tap(mediaBar.buttons.firstMatch, in: app)
        openTab("Home", in: app)
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Selected Library Premiere"),
                                                 object: featured)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 10), .completed)
        verifyFeaturedTitleOpens(featured, title: "Selected Library Premiere", in: app)
        XCTAssertEqual(featured.label, "Selected Library Premiere")
    }

    @MainActor
    func testAuthenticatedCollectionSuppliesOnlyItsEligibleTitlesAndKeepsExactRouting() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_MEDIA_BAR_COLLECTIONS_FIXTURE_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated native Media Bar collections fixture.")
        }
        continueAfterFailure = false
        let app = launch(arguments: ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"])
        let server = app.textFields["login.address"]
        let username = app.textFields["login.username"]
        tap(server, in: app)
        server.typeText(url.appendingPathComponent("scope").absoluteString)
        tap(username, in: app)
        username.typeText("fixture-viewer")
        tap(app.buttons["login.signIn"], in: app)

        let featured = app.buttons["catalog.featured"]
        XCTAssertTrue(featured.waitForExistence(timeout: 12))
        XCTAssertEqual(featured.label, "Existing Featured Film")
        tap(openMediaBarSetting(in: app), in: app)
        tap(app.buttons["settings.mediaBar.sources"], in: app)
        tap(element("settings.mediaBar.source", in: app), in: app)
        tap(app.buttons["Recently Released"], in: app)
        tap(app.buttons["settings.mediaBar.collections"], in: app)
        let collection = app.buttons["settings.mediaBar.collection.fixture-collection"]
        XCTAssertTrue(collection.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["settings.mediaBar.collection.ordinary-folder"].exists)
        tap(collection, in: app)
        tap(app.navigationBars["Collections"].buttons.firstMatch, in: app)
        tap(app.buttons["settings.mediaBar.sources.save"], in: app)
        tap(app.navigationBars["Media Bar"].buttons.firstMatch, in: app)
        openTab("Home", in: app)

        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Authorized Collection Premiere"),
                                                 object: featured)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 12), .completed)
        XCTAssertFalse(app.buttons["home.mediaBar.next"].exists)
        verifyFeaturedTitleOpens(featured, title: "Authorized Collection Premiere", in: app)
    }

    @MainActor
    func testAuthenticatedMediaBarRatingsUseExactServerScoresAndKeepAccessibleNamesWithoutBadges() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_MEDIA_BAR_RATINGS_FIXTURE_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated native Media Bar ratings fixture.")
        }
        continueAfterFailure = false
        let app = launch(arguments: ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"])
        let server = app.textFields["login.address"]
        let username = app.textFields["login.username"]
        for _ in 0..<16 where !server.exists { app.swipeUp(velocity: .fast) }
        tap(server, in: app)
        server.typeText(url.appendingPathComponent("scope").absoluteString)
        tap(username, in: app)
        username.typeText("fixture-viewer")
        tap(app.buttons["login.signIn"], in: app)

        let featured = app.buttons["catalog.featured"]
        XCTAssertTrue(featured.waitForExistence(timeout: 12))
        let valid = "Fixture Rated Movie"
        XCTAssertEqual(featured.label, valid)
        let spoken = "Community Rating, 7.8 out of 10, Critic Rating, 91%"
        XCTAssertEqual(featured.value as? String, spoken)
        let withBadges = try mediaBarPixels(in: featured.screenshot())

        tap(openMediaBarSetting(in: app), in: app)
        let auto = app.switches["settings.mediaBar.autoAdvance"]
        for _ in 0..<6 where !auto.isHittable { app.swipeUp() }
        auto.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5)).tap()
        XCTAssertEqual(auto.value as? String, "0")
        for identifier in ["settings.mediaBar.ratingLabels", "settings.mediaBar.ratingBadges"] {
            let toggle = app.switches[identifier]
            for _ in 0..<6 where !toggle.isHittable { app.swipeUp() }
            XCTAssertEqual(toggle.value as? String, "1")
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5)).tap()
            XCTAssertEqual(toggle.value as? String, "0")
        }
        tap(app.navigationBars["Media Bar"].buttons.firstMatch, in: app)
        openTab("Home", in: app)
        XCTAssertEqual(featured.label, valid)
        XCTAssertEqual(featured.value as? String, spoken)
        let bare = try mediaBarPixels(in: featured.screenshot())
        let changed = zip(withBadges, bare).filter { abs(Int($0) - Int($1)) > 28 }.count
        XCTAssertGreaterThan(changed, 65)

        tap(app.buttons["home.mediaBar.next"], in: app)
        XCTAssertEqual(featured.label, "Fixture Invalid Rating")
        XCTAssertFalse((featured.value as? String ?? "").contains("Rating"))
        tap(app.buttons["home.mediaBar.previous"], in: app)
        verifyFeaturedTitleOpens(featured, title: valid, in: app)
    }

    @MainActor
    func testAuthenticatedMDBListMediaBarUsesTheChosenOrderAndKeepsServerRatingsWhenUnavailable() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_MEDIA_BAR_MDBLIST_FIXTURE_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated Media Bar MDBList fixture.")
        }
        continueAfterFailure = false
        let app = launch(arguments: ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"])
        let server = app.textFields["login.address"]
        let username = app.textFields["login.username"]
        for _ in 0..<16 where !server.exists { app.swipeUp(velocity: .fast) }
        tap(server, in: app)
        server.typeText(url.appendingPathComponent("scope").absoluteString)
        tap(username, in: app)
        username.typeText("fixture-viewer")
        tap(app.buttons["login.signIn"], in: app)

        let featured = app.buttons["catalog.featured"]
        XCTAssertTrue(featured.waitForExistence(timeout: 12))
        XCTAssertEqual(featured.label, "Fixture Rated Movie")
        let core = "Community Rating, 7.8 out of 10, Critic Rating, 91%"
        XCTAssertEqual(featured.value as? String, core)

        func flip(_ toggle: XCUIElement) {
            let dx = app.frame.width >= 700 ? max(0.5, 1 - 34 / max(1, toggle.frame.width)) : 0.91
            toggle.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: 0.5)).tap()
        }

        tap(openMediaBarSetting(in: app), in: app)
        let auto = app.switches["settings.mediaBar.autoAdvance"]
        for _ in 0..<6 where !auto.isHittable { app.swipeUp() }
        flip(auto)
        XCTAssertEqual(auto.value as? String, "0")
        let additional = app.switches["settings.mediaBar.additionalRatings"]
        for _ in 0..<6 where !additional.isHittable { app.swipeUp() }
        XCTAssertEqual(additional.value as? String, "0")
        flip(additional)
        XCTAssertEqual(additional.value as? String, "1")
        tap(app.buttons["settings.mediaBar.ratingSources"], in: app)

        tap(app.buttons["settings.mediaBar.ratingSources.earlier.imdb"], in: app)
        let letterboxd = app.switches["settings.mediaBar.ratingSources.enable.letterboxd"]
        for _ in 0..<8 where !letterboxd.isHittable { app.swipeUp() }
        flip(letterboxd)
        XCTAssertEqual(letterboxd.value as? String, "1")
        tap(app.buttons["settings.mediaBar.ratingSources.save"], in: app)
        XCTAssertTrue(app.navigationBars["Media Bar"].waitForExistence(timeout: 8))
        tap(app.navigationBars["Media Bar"].buttons.firstMatch, in: app)
        openTab("Home", in: app)
        let complete = "IMDb, 8.6 out of 10, " + core + ", Letterboxd, 4.1 out of 5"
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", complete), object: featured)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 15), .completed)
        XCTAssertEqual(featured.label, "Fixture Rated Movie")

        tap(app.buttons["home.mediaBar.next"], in: app)
        XCTAssertEqual(featured.label, "Fixture Ratings Unavailable")
        XCTAssertEqual(featured.value as? String, "Community Rating, 6.2 out of 10, Critic Rating, 80%")
        tap(app.buttons["home.mediaBar.previous"], in: app)
        tap(openMediaBarSetting(in: app), in: app)
        for _ in 0..<6 where !additional.isHittable { app.swipeUp() }
        flip(additional)
        XCTAssertEqual(additional.value as? String, "0")
        tap(app.navigationBars["Media Bar"].buttons.firstMatch, in: app)
        openTab("Home", in: app)
        XCTAssertEqual(featured.value as? String, core)
        verifyFeaturedTitleOpens(featured, title: "Fixture Rated Movie", in: app)
    }

    @MainActor
    func testAuthenticatedNewReleasesAttributeEpisodesToTheFeaturedSeriesAndKeepSelectionWhenDisabled() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_MEDIA_BAR_RELEASES_FIXTURE_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated native Media Bar release fixture.")
        }
        continueAfterFailure = false
        let app = launch(arguments: ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"])
        let server = app.textFields["login.address"]
        let username = app.textFields["login.username"]
        for _ in 0..<16 where !server.exists { app.swipeUp(velocity: .fast) }
        tap(server, in: app)
        server.typeText(url.appendingPathComponent("scope").absoluteString)
        tap(username, in: app)
        username.typeText("fixture-viewer")
        tap(app.buttons["login.signIn"], in: app)

        let featured = app.buttons["catalog.featured"]
        XCTAssertTrue(featured.waitForExistence(timeout: 12))
        XCTAssertEqual(featured.label, "Existing Featured Film")
        tap(openMediaBarSetting(in: app), in: app)
        let auto = app.switches["settings.mediaBar.autoAdvance"]
        for _ in 0..<5 where !auto.isHittable { app.swipeUp() }
        auto.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5)).tap()
        XCTAssertEqual(auto.value as? String, "0")
        for _ in 0..<5 where !app.buttons["settings.mediaBar.sources"].isHittable { app.swipeDown() }
        tap(app.buttons["settings.mediaBar.sources"], in: app)
        tap(element("settings.mediaBar.source", in: app), in: app)
        tap(app.buttons["New Releases"], in: app)
        tap(app.buttons["settings.mediaBar.sources.save"], in: app)
        tap(app.navigationBars["Media Bar"].buttons.firstMatch, in: app)
        openTab("Home", in: app)

        func expectBadge(_ title: String, _ badge: String) {
            let shown = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "label == %@ AND value CONTAINS %@", title, badge), object: featured)
            XCTAssertEqual(XCTWaiter.wait(for: [shown], timeout: 12), .completed)
        }

        expectBadge("Fixture Season Drop", "New Season, Season 2")
        tap(app.buttons["home.mediaBar.next"], in: app)
        expectBadge("Fixture Weekly Series", "New Episodes, Season 3, Episode 7")

        tap(openMediaBarSetting(in: app), in: app)
        let badges = app.switches["settings.mediaBar.releaseBadges"]
        for _ in 0..<5 where !badges.isHittable { app.swipeUp() }
        XCTAssertEqual(badges.value as? String, "1")
        badges.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5)).tap()
        XCTAssertEqual(badges.value as? String, "0")
        tap(app.navigationBars["Media Bar"].buttons.firstMatch, in: app)
        openTab("Home", in: app)
        XCTAssertEqual(featured.label, "Fixture Weekly Series")
        XCTAssertFalse((featured.value as? String ?? "").contains("New Episodes"))
        verifyFeaturedTitleOpens(featured, title: "Fixture Weekly Series", in: app)
    }

    @MainActor
    func testAuthenticatedMediaBarAppliesGenreExclusionsBeforeTheRequestedTitleCount() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_MEDIA_BAR_FILTERS_FIXTURE_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated native Media Bar count and genre fixture.")
        }
        continueAfterFailure = false
        let app = launch(arguments: ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"])
        let server = app.textFields["login.address"]
        let username = app.textFields["login.username"]
        for _ in 0..<16 where !server.exists { app.swipeUp(velocity: .fast) }
        tap(server, in: app)
        server.typeText(url.appendingPathComponent("scope").absoluteString)
        tap(username, in: app)
        username.typeText("fixture-viewer")
        tap(app.buttons["login.signIn"], in: app)

        let featured = app.buttons["catalog.featured"]
        XCTAssertTrue(featured.waitForExistence(timeout: 12))
        XCTAssertEqual(featured.label, "Existing Featured Film")
        tap(openMediaBarSetting(in: app), in: app)
        let auto = app.switches["settings.mediaBar.autoAdvance"]
        for _ in 0..<5 where !auto.isHittable { app.swipeUp() }
        auto.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5)).tap()
        XCTAssertEqual(auto.value as? String, "0")
        for _ in 0..<5 where !app.buttons["settings.mediaBar.sources"].isHittable { app.swipeDown() }
        tap(app.buttons["settings.mediaBar.sources"], in: app)
        tap(element("settings.mediaBar.source", in: app), in: app)
        tap(app.buttons["Recently Released"], in: app)
        tap(element("settings.mediaBar.count", in: app), in: app)
        tap(app.buttons["5"], in: app)
        tap(element("settings.mediaBar.library.primary", in: app), in: app)
        tap(app.buttons["settings.mediaBar.excludedGenres"], in: app)
        tap(app.buttons["settings.mediaBar.genre.Horror"], in: app)
        tap(app.navigationBars["Excluded Genres"].buttons.firstMatch, in: app)
        tap(app.buttons["settings.mediaBar.sources.save"], in: app)
        tap(app.navigationBars["Media Bar"].buttons.firstMatch, in: app)
        openTab("Home", in: app)

        let films = [2, 3, 5, 6, 7].map { "Filter Fixture Film \($0)" }
        let loaded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", films[0]), object: featured)
        XCTAssertEqual(XCTWaiter.wait(for: [loaded], timeout: 15), .completed)
        let position = app.staticTexts["home.mediaBar.position"]
        for (index, title) in films.enumerated() {
            XCTAssertEqual(featured.label, title)
            XCTAssertEqual(position.label, "\(index + 1) of 5")
            tap(app.buttons["home.mediaBar.next"], in: app)
        }
        XCTAssertEqual(featured.label, films[0])
        verifyFeaturedTitleOpens(featured, title: films[0], in: app)
    }

    @MainActor
    func testAuthenticatedExternalListUsesLibraryAndOutsideDestinationsWithoutPosterFallback() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_MEDIA_BAR_EXTERNAL_FIXTURE_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated native Media Bar external sources fixture.")
        }
        continueAfterFailure = false
        let app = launch(arguments: ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"])
        let server = app.textFields["login.address"]
        let username = app.textFields["login.username"]
        tap(server, in: app)
        server.typeText(url.appendingPathComponent("scope").absoluteString)
        tap(username, in: app)
        username.typeText("fixture-viewer")
        tap(app.buttons["login.signIn"], in: app)

        let featured = app.buttons["catalog.featured"]
        XCTAssertTrue(featured.waitForExistence(timeout: 12))
        XCTAssertEqual(featured.label, "Existing Featured Film")
        tap(openMediaBarSetting(in: app), in: app)
        let auto = app.switches["settings.mediaBar.autoAdvance"]
        for _ in 0..<5 where !auto.isHittable { app.swipeUp() }
        auto.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5)).tap()
        XCTAssertEqual(auto.value as? String, "0")
        for _ in 0..<5 where !app.buttons["settings.mediaBar.sources"].isHittable { app.swipeDown() }
        tap(app.buttons["settings.mediaBar.sources"], in: app)
        tap(app.buttons["settings.mediaBar.externalLists"], in: app)
        tap(app.buttons["settings.mediaBar.externalList.tmdb_popular_movies"], in: app)
        tap(app.navigationBars["External Lists"].buttons.firstMatch, in: app)
        tap(app.buttons["settings.mediaBar.sources.save"], in: app)
        tap(app.navigationBars["Media Bar"].buttons.firstMatch, in: app)
        openTab("Home", in: app)

        let owned = "Owned External Premiere"
        let outside = "Outside External Premiere"
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label IN %@", [owned, outside]), object: featured)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed)
        if featured.label == outside {
            tap(app.buttons["home.mediaBar.next"], in: app)
        }
        XCTAssertEqual(featured.label, owned)
        verifyFeaturedTitleOpens(featured, title: owned, in: app)
        tap(app.buttons["home.mediaBar.next"], in: app)
        XCTAssertEqual(featured.label, outside)
        tap(featured, in: app)
        XCTAssertTrue(app.navigationBars[outside].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Exact outside chart details"].exists)
    }

    @MainActor
    func testAuthenticatedLocalTrailerRendersInsideHomeAndStopsWhenSelectionOrRouteChanges() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_MEDIA_BAR_PREVIEW_FIXTURE_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated native Media Bar preview fixture.")
        }
        continueAfterFailure = false
        let app = launch(arguments: ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"])
        let server = app.textFields["login.address"]
        let username = app.textFields["login.username"]
        tap(server, in: app)
        server.typeText(url.appendingPathComponent("scope").absoluteString)
        tap(username, in: app)
        username.typeText("fixture-viewer")
        tap(app.buttons["login.signIn"], in: app)

        let featured = app.buttons["catalog.featured"]
        let playing = "Trailer playing"
        XCTAssertTrue(featured.waitForExistence(timeout: 12))
        XCTAssertNotEqual(featured.value as? String, playing)
        let still = try magentaTrailerPixels(in: featured.screenshot())

        tap(openMediaBarSetting(in: app), in: app)
        let preview = app.switches["settings.mediaBar.preview"]
        let audio = app.switches["settings.mediaBar.preview.audio"]
        for _ in 0..<6 where !preview.isHittable { app.swipeUp() }
        XCTAssertEqual(preview.value as? String, "0")
        XCTAssertEqual(audio.value as? String, "0")
        let switchPosition = app.frame.width >= 700 ? max(0.5, 1 - 34 / max(1, preview.frame.width)) : 0.91
        preview.coordinate(withNormalizedOffset: CGVector(dx: switchPosition, dy: 0.5)).tap()
        XCTAssertEqual(preview.value as? String, "1", preview.debugDescription)
        let returnToSettings = app.navigationBars["Media Bar"].buttons.firstMatch
        tap(returnToSettings, in: app)
        openTab("Home", in: app)

        func waitForTrailer() {
            let visible = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", playing), object: featured)
            XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 13), .completed)
        }
        XCTAssertEqual(featured.label, "First Gallery Film")
        waitForTrailer()
        XCTAssertGreaterThan(try magentaTrailerPixels(in: featured.screenshot()), still + 200)
        tap(app.buttons["home.mediaBar.next"], in: app)
        XCTAssertEqual(featured.label, "Next Gallery Film")
        XCTAssertNotEqual(featured.value as? String, playing)
        XCTAssertLessThan(try magentaTrailerPixels(in: featured.screenshot()), still + 80)
        tap(app.buttons["home.mediaBar.previous"], in: app)
        waitForTrailer()

        openTab("Settings", in: app)
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 8))
        openTab("Home", in: app)
        waitForTrailer()
        XCUIDevice.shared.press(.home)
        let inBackground = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in app.state != .runningForeground },
                                                      object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [inBackground], timeout: 6), .completed)
        app.activate()
        waitForTrailer()
        verifyFeaturedTitleOpens(featured, title: "First Gallery Film", in: app)
    }

    @MainActor
    func testAuthenticatedTrailerVolumeAndCaptionsApplyInsideHomeWithoutStartingTheTitle() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_MEDIA_BAR_PREVIEW_FIXTURE_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated native Media Bar preview fixture.")
        }
        continueAfterFailure = false
        let app = launch(arguments: ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"])
        let server = app.textFields["login.address"]
        let username = app.textFields["login.username"]
        for _ in 0..<16 where !server.exists { app.swipeUp(velocity: .fast) }
        tap(server, in: app)
        server.typeText(url.appendingPathComponent("scope").absoluteString)
        tap(username, in: app)
        username.typeText("fixture-viewer")
        tap(app.buttons["login.signIn"], in: app)

        let featured = app.buttons["catalog.featured"]
        XCTAssertTrue(featured.waitForExistence(timeout: 12))
        let still = try magentaTrailerPixels(in: featured.screenshot())
        let auto = app.switches["settings.mediaBar.autoAdvance"]
        let preview = app.switches["settings.mediaBar.preview"]
        let audio = app.switches["settings.mediaBar.preview.audio"]
        let captions = app.switches["settings.mediaBar.preview.captions"]
        let volume = app.sliders["settings.mediaBar.preview.volume"]

        func reveal(_ element: XCUIElement) {
            for _ in 0..<8 where !element.isHittable { app.swipeUp() }
            XCTAssertTrue(element.isHittable, element.debugDescription)
        }

        func flip(_ toggle: XCUIElement) {
            reveal(toggle)
            let dx = app.frame.width >= 700 ? max(0.5, 1 - 34 / max(1, toggle.frame.width)) : 0.91
            toggle.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: 0.5)).tap()
        }

        func returnHome() {
            tap(app.navigationBars["Media Bar"].buttons.firstMatch, in: app)
            openTab("Home", in: app)
            let playing = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Trailer playing"),
                                                      object: featured)
            XCTAssertEqual(XCTWaiter.wait(for: [playing], timeout: 13), .completed)
            XCTAssertEqual(featured.label, "First Gallery Film")
        }

        tap(openMediaBarSetting(in: app), in: app)
        flip(auto)
        XCTAssertEqual(auto.value as? String, "0")
        flip(preview)
        XCTAssertEqual(preview.value as? String, "1")
        reveal(captions)
        XCTAssertEqual(audio.value as? String, "0")
        XCTAssertEqual(captions.value as? String, "0")
        reveal(volume)
        XCTAssertEqual(volume.value as? String, "100%")
        volume.adjust(toNormalizedSliderPosition: 0.35)
        let chosenVolume = try XCTUnwrap(volume.value as? String)
        XCTAssertNotEqual(chosenVolume, "100%")
        XCTAssertEqual(audio.value as? String, "0")
        returnHome()
        let captionText = app.staticTexts["home.mediaBar.preview.caption"]
        XCTAssertFalse(captionText.exists)
        let withoutCaptions = featured.screenshot()
        XCTAssertGreaterThan(try magentaTrailerPixels(in: withoutCaptions), still + 200)

        tap(openMediaBarSetting(in: app), in: app)
        reveal(volume)
        XCTAssertEqual(volume.value as? String, chosenVolume)
        flip(audio)
        XCTAssertEqual(audio.value as? String, "1")
        flip(captions)
        XCTAssertEqual(captions.value as? String, "1")
        returnHome()
        XCTAssertTrue(captionText.waitForExistence(timeout: 8))
        XCTAssertEqual(captionText.label, "PREVIEW CAPTIONS")
        let withCaptions = featured.screenshot()
        XCTAssertGreaterThan(try magentaTrailerPixels(in: withCaptions), still + 200)
        let before = try mediaBarPixels(in: withoutCaptions)
        let after = try mediaBarPixels(in: withCaptions)
        let changed = zip(before, after).filter { abs(Int($0) - Int($1)) > 35 }.count
        XCTAssertGreaterThan(changed, 12, "The selected subtitle should appear in the trailer video.")
        verifyFeaturedTitleOpens(featured, title: "First Gallery Film", in: app)
    }

    @MainActor
    func testAuthenticatedFeaturedPlayResumesAnOwnedMovieAndTheCorrectEpisodeThenReturnsToDetails() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_MEDIA_BAR_ACTIVATION_FIXTURE_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated native Media Bar activation fixture.")
        }
        continueAfterFailure = false
        let app = launch(arguments: ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                                     "-resumePlayback", "YES"])
        let server = app.textFields["login.address"]
        let username = app.textFields["login.username"]
        for _ in 0..<16 where !server.exists { app.swipeUp(velocity: .fast) }
        tap(server, in: app)
        server.typeText(url.appendingPathComponent("scope").absoluteString)
        tap(username, in: app)
        username.typeText("fixture-viewer")
        tap(app.buttons["login.signIn"], in: app)

        let featured = app.buttons["catalog.featured"]
        let detailsBack = app.navigationBars["Details"].buttons["BackButton"]
        let close = app.playerCloseControl
        let play = app.buttons["home.mediaBar.play"]
        func verifyStarted(_ itemID: String, near expected: Int64) async throws {
            let status = url.appending(path: "activation-state")
            for _ in 0..<45 {
                let (bytes, _) = try await URLSession.shared.data(from: status)
                if let response = try JSONSerialization.jsonObject(with: bytes) as? [String: [String: Int64]],
                   let actual = response["starts"]?[itemID] {
                    XCTAssertEqual(Double(actual), Double(expected), accuracy: 12_000_000)
                    return
                }
                try await Task.sleep(for: .milliseconds(200))
            }
            XCTFail("The server did not receive the start report for \(itemID).")
        }

        XCTAssertTrue(featured.waitForExistence(timeout: 12))
        tap(openMediaBarSetting(in: app), in: app)
        let auto = app.switches["settings.mediaBar.autoAdvance"]
        for _ in 0..<6 where !auto.isHittable { app.swipeUp() }
        let dx = app.frame.width >= 700 ? max(0.5, 1 - 34 / max(1, auto.frame.width)) : 0.91
        auto.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: 0.5)).tap()
        XCTAssertEqual(auto.value as? String, "0")
        tap(app.navigationBars["Media Bar"].buttons.firstMatch, in: app)
        openTab("Home", in: app)

        XCTAssertEqual(featured.label, "First Gallery Film")
        tap(featured, in: app)
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 8))
        XCTAssertFalse(close.exists)
        tap(detailsBack, in: app)

        featured.press(forDuration: 0.85)
        tap(play, in: app)
        XCTAssertTrue(close.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["playback.videoFit"].waitForExistence(timeout: 12), app.debugDescription)
        try await verifyStarted("gallery-first", near: 30_000_000)
        tap(close, in: app)
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["First Gallery Film"].exists)
        XCTAssertFalse(close.exists)
        tap(detailsBack, in: app)

        setHomeMode("makd", from: "Moonfin", in: app)
        tap(app.buttons["home.mediaBar.next"], in: app)
        XCTAssertEqual(featured.label, "Featured Fixture Series")
        XCTAssertTrue(app.buttons["home.mediaBar.details"].exists)
        tap(play, in: app)
        let queue = app.buttons["playback.queue"]
        XCTAssertTrue(queue.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertEqual(queue.value as? String, "Resume This Episode")
        XCTAssertTrue(app.buttons["playback.videoFit"].waitForExistence(timeout: 12), app.debugDescription)
        try await verifyStarted("featured-resume-episode", near: 70_000_000)
        tap(close, in: app)
        XCTAssertTrue(app.buttons["detail.play-container"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Featured Fixture Series"].exists)
        XCTAssertFalse(close.exists)
        tap(detailsBack, in: app)
        XCTAssertEqual(featured.label, "Featured Fixture Series")
    }

    @MainActor
    func testHomeActivityCardsCanPlayOwnedItemsAndStillOpenDetails() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_HOME_ACTIVITY_ACTION_FIXTURE"] == "1",
              let address = ProcessInfo.processInfo.environment["MOONFIN_MEDIA_BAR_ACTIVATION_FIXTURE_URL"],
              let fixture = URL(string: address), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated Home activity playback fixture.")
        }
        continueAfterFailure = false
        let app = launch(arguments: ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                                     "-resumePlayback", "YES"])
        let server = app.textFields["login.address"]
        let username = app.textFields["login.username"]
        for _ in 0..<16 where !server.exists { app.swipeUp(velocity: .fast) }
        tap(server, in: app)
        server.typeText(fixture.appendingPathComponent("scope").absoluteString)
        tap(username, in: app)
        username.typeText("fixture-viewer")
        tap(app.buttons["login.signIn"], in: app)

        let movie = app.buttons["catalog.item.gallery-first"].firstMatch
        let episode = app.buttons["catalog.item.featured-next"].firstMatch
        let series = app.buttons["catalog.item.gallery-next"].firstMatch
        let detailsBack = app.navigationBars["Details"].buttons["BackButton"].firstMatch
        let close = app.playerCloseControl
        let activityPicker = element("home.activity.default-action", in: app)
        let playback = app.buttons["playback.videoFit"]

        tap(movie, in: app)
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(close.exists)
        let initial = try await homeActivityPlaybackReceipt(fixture)
        XCTAssertTrue(initial.startCounts.isEmpty)
        tap(detailsBack, in: app)
        tap(app.buttons["home.options"], in: app)
        tap(app.buttons["Edit Home"], in: app)
        XCTAssertTrue(activityPicker.waitForExistence(timeout: 8), "Edit Home needs its activity-card Default Action picker.")
        tap(activityPicker, in: app)
        tap(app.buttons["Play immediately"].firstMatch, in: app)
        tap(app.buttons["Done"], in: app)

        tap(movie, in: app)
        XCTAssertTrue(playback.waitForExistence(timeout: 12), app.debugDescription)
        _ = try await homeActivityPlaybackReceipt(fixture, waitingFor: "gallery-first", expectedTicks: 30_000_000)
        app.revealPlayerCloseControl().tap()
        XCTAssertTrue(app.staticTexts["First Gallery Film"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["detail.play"].exists)
        tap(detailsBack, in: app)

        for _ in 0..<8 where !movie.isHittable { app.swipeUp() }
        XCTAssertTrue(movie.isHittable)
        movie.press(forDuration: 0.85)
        tap(app.buttons["home.activity.open-details"], in: app)
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(close.exists)
        let manual = try await homeActivityPlaybackReceipt(fixture)
        XCTAssertEqual(manual.startCounts, ["gallery-first": 1])
        tap(detailsBack, in: app)

        tap(episode, in: app)
        XCTAssertTrue(playback.waitForExistence(timeout: 12), app.debugDescription)
        _ = try await homeActivityPlaybackReceipt(fixture, waitingFor: "featured-next", expectedTicks: 0)
        app.revealPlayerCloseControl().tap()
        XCTAssertTrue(app.staticTexts["Next in the Season"].waitForExistence(timeout: 8), app.debugDescription)
        tap(detailsBack, in: app)

        tap(app.buttons["home.options"], in: app)
        tap(app.buttons["Edit Home"], in: app)
        let merge = app.switches["home.activity.merge"]
        XCTAssertTrue(merge.waitForExistence(timeout: 8), app.debugDescription)
        let toggle = merge.switches.firstMatch
        if toggle.exists {
            tap(toggle, in: app)
        } else {
            merge.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        }
        XCTAssertEqual(merge.value as? String, "1")
        tap(app.buttons["Done"], in: app)
        let merged = app.staticTexts["catalog.shelf.heading.builtin:resume"]
        XCTAssertTrue(merged.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(merged.label, "Continue Watching & Next Up")
        tap(series, in: app)
        XCTAssertTrue(playback.waitForExistence(timeout: 12), app.debugDescription)
        let final = try await homeActivityPlaybackReceipt(fixture, waitingFor: "featured-resume-episode", expectedTicks: 70_000_000)
        XCTAssertEqual(final.startCounts, ["gallery-first": 1, "featured-next": 1, "featured-resume-episode": 1])
        app.revealPlayerCloseControl().tap()
        XCTAssertTrue(app.buttons["detail.play-container"].waitForExistence(timeout: 8), app.debugDescription)
        tap(detailsBack, in: app)
        XCTAssertTrue(app.staticTexts["Continue Watching & Next Up"].waitForExistence(timeout: 8), app.debugDescription)
    }

    @MainActor
    func testPlexChromecastUsesItsConfirmedEncoderAndPreservesLocalPlayback() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_PLEX_HOME_ACTIVITY_URL"],
              let fixture = URL(string: address), fixture.host == "127.0.0.1",
              ProcessInfo.processInfo.environment["MOONFIN_PLEX_CHROMECAST"] == "1" else {
            throw XCTSkip("Run with the authenticated Plex Chromecast fixture and its seeded profile.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["MOONFIN_CHROMECAST_FIXTURE_URL"] = fixture.absoluteString
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-resumePlayback", "YES",
                               "-mergeOpenServerLibraries", "NO", "-maximumBitrate", "0"]
        app.launch()
        tap(app.buttons["catalog.item.41"].firstMatch, in: app)
        tap(app.buttons["detail.play"], in: app)
        XCTAssertTrue(app.playerCloseControl.waitForExistence(timeout: 10))
        let cast = app.buttons["playback.googleCast"]
        if !cast.waitForExistence(timeout: 4) || !cast.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.6)).tap()
        }
        XCTAssertTrue(cast.waitForExistence(timeout: 8), "The authorized Plex movie needs a Chromecast destination.")

        struct Receipt: Decodable {
            struct Load: Decodable {
                let receiver: String
                let position: Double
            }
            let decisions: [String]
            let encoderSession: String?
            let encoderStops: [String]
            let receiverReads: Int
            let localSessions: [String]
            let loads: [Load]
            let commands: [String]
        }
        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: fixture.appendingPathComponent("fixture/plex-cast-receipt"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        tap(cast, in: app)
        let before = try await receipt()
        XCTAssertTrue(before.decisions.isEmpty)
        tap(app.buttons["cast.receiver.fixture-receiver"], in: app)
        XCTAssertTrue(app.staticTexts["Casting to Fixture Receiver"].waitForExistence(timeout: 15), app.debugDescription)
        tap(app.buttons["Done"], in: app)
        XCTAssertTrue(app.staticTexts["cast.cover.receiver"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.playerCloseControl.exists)
        tap(app.buttons["cast.cover.controls"], in: app)
        tap(app.buttons["cast.pause"], in: app)
        tap(app.buttons["cast.stop"], in: app)
        XCTAssertTrue(app.buttons["cast.receiver.fixture-receiver"].waitForExistence(timeout: 8))
        tap(app.buttons["Done"], in: app)
        XCTAssertTrue(app.playerCloseControl.waitForExistence(timeout: 8))

        let stopped = try await receipt()
        let encoder = try XCTUnwrap(stopped.encoderSession)
        let load = try XCTUnwrap(stopped.loads.first)
        XCTAssertEqual(load.receiver, "fixture-receiver")
        XCTAssertGreaterThanOrEqual(load.position, 16)
        XCTAssertEqual(stopped.decisions, ["probe", encoder])
        XCTAssertEqual(stopped.encoderStops, [encoder])
        XCTAssertGreaterThan(stopped.receiverReads, 0)
        XCTAssertEqual(stopped.commands, ["pause", "stop"])
        XCTAssertEqual(Set(stopped.localSessions).count, 1)
        XCTAssertFalse(stopped.localSessions.contains(encoder))
    }

    @MainActor
    func testPlexHomeActivityOpensDetailsOrPlaysExactAuthorizedParts() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_PLEX_HOME_ACTIVITY_URL"],
              let fixture = URL(string: address), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated Plex Home activity fixture and a seeded profile.")
        }
        continueAfterFailure = false
        let app = launch(arguments: ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                                     "-alwaysAuthenticateSavedProfiles", "NO", "-resumePlayback", "YES",
                                     "-mergeOpenServerLibraries", "NO", "-maximumBitrate", "0"])
        let movie = app.buttons["catalog.item.41"].firstMatch
        let next = app.buttons["catalog.item.81"].firstMatch
        let denied = app.buttons["catalog.item.43"].firstMatch
        let detail = app.buttons["detail.play"]
        let detailsBack = app.navigationBars["Details"].buttons["BackButton"].firstMatch
        let close = app.playerCloseControl
        XCTAssertTrue(movie.waitForExistence(timeout: 14), app.debugDescription)
        tap(movie, in: app)
        XCTAssertTrue(detail.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(close.exists)
        let before = try await plexActivityReceipt(fixture)
        XCTAssertTrue(before.parts.isEmpty)
        XCTAssertTrue(before.playing.isEmpty)
        tap(detailsBack, in: app)

        tap(app.buttons["home.options"], in: app)
        tap(app.buttons["Edit Home"], in: app)
        let picker = element("home.activity.default-action", in: app)
        tap(picker, in: app)
        tap(app.buttons["Play immediately"].firstMatch, in: app)
        tap(app.buttons["Done"], in: app)

        tap(movie, in: app)
        XCTAssertTrue(close.waitForExistence(timeout: 12), app.debugDescription)
        let moviePlayback = try await plexActivityReceipt(fixture, untilPlaying: "41")
        XCTAssertEqual(Set(moviePlayback.parts), ["410"])
        XCTAssertEqual(Double(try XCTUnwrap(moviePlayback.playing["41"])), 17_000, accuracy: 1_500)
        tap(close, in: app)
        tap(detailsBack, in: app)

        movie.press(forDuration: 0.85)
        tap(app.buttons["home.activity.open-details"], in: app)
        XCTAssertTrue(detail.waitForExistence(timeout: 10))
        XCTAssertFalse(close.exists)
        let manual = try await plexActivityReceipt(fixture)
        XCTAssertEqual(manual.playing.keys.sorted(), ["41"])
        tap(detailsBack, in: app)

        tap(next, in: app)
        XCTAssertTrue(close.waitForExistence(timeout: 12), app.debugDescription)
        let episodePlayback = try await plexActivityReceipt(fixture, untilPlaying: "81")
        XCTAssertEqual(Set(episodePlayback.parts), ["410", "810"])
        XCTAssertEqual(Double(try XCTUnwrap(episodePlayback.playing["81"])), 0, accuracy: 1_500)
        XCTAssertTrue(episodePlayback.paths.contains("/plex/library/metadata/71/children"))
        tap(close, in: app)
        tap(detailsBack, in: app)

        XCTAssertTrue(movie.waitForExistence(timeout: 8), app.debugDescription)
        movie.swipeLeft()
        tap(denied, in: app)
        XCTAssertTrue(app.alerts["Media Details"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(close.exists)
        let final = try await plexActivityReceipt(fixture)
        XCTAssertEqual(Set(final.deniedDetails), ["43"])
        XCTAssertEqual(final.playing.keys.sorted(), ["41", "81"])
        XCTAssertEqual(Set(final.parts), ["410", "810"])
        XCTAssertTrue(final.unauthorized.isEmpty)
    }

    @MainActor
    func testCombinedPlexHomePagesBothShelvesForItsAuthorizedProfile() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_PLEX_HOME_ACTIVITY_PAGING"] == "1",
              let address = environment["MOONFIN_PLEX_HOME_ACTIVITY_URL"],
              let fixture = URL(string: address), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the Plex paging fixture and its seeded profile.")
        }
        continueAfterFailure = false
        let app = launch(arguments: ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                                     "-alwaysAuthenticateSavedProfiles", "NO", "-mergeOpenServerLibraries", "NO"])
        let resumeHeading = app.staticTexts["catalog.shelf.heading.builtin:resume"]
        let nextHeading = app.staticTexts["catalog.shelf.heading.builtin:next"]
        let more = app.buttons["home.activity.loadMore"]
        XCTAssertTrue(resumeHeading.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertEqual(resumeHeading.label, "Continue Watching")
        XCTAssertTrue(nextHeading.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(more.exists)

        tap(app.buttons["home.options"], in: app)
        tap(app.buttons["Edit Home"], in: app)
        let merge = app.switches["home.activity.merge"]
        XCTAssertTrue(merge.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(merge.value as? String, "0")
        merge.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: merge)
        await fulfillment(of: [enabled], timeout: 5)
        tap(app.buttons["Done"], in: app)

        XCTAssertTrue(resumeHeading.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(resumeHeading.label, "Continue Watching & Next Up")
        XCTAssertFalse(nextHeading.exists)
        let first = app.buttons["catalog.item.41"]
        let next = app.buttons["catalog.item.81"]
        let film = app.buttons["catalog.item.44"]
        let episode = app.buttons["catalog.item.83"]
        XCTAssertTrue(first.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(next.exists, app.debugDescription)
        XCTAssertFalse(film.exists)
        XCTAssertFalse(episode.exists)
        XCTAssertEqual(app.buttons.matching(identifier: "catalog.item.41").count, 1)
        let initialX = first.frame.minX
        let before = try await plexActivityReceipt(fixture)
        XCTAssertTrue(more.waitForExistence(timeout: 8), "The combined Plex shelf needs a paging control.")
        tap(more, in: app)
        XCTAssertTrue(more.waitForNonExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(first.frame.minX, initialX, accuracy: 1)

        let shelf = try XCTUnwrap(app.scrollViews.containing(.button, identifier: "catalog.item.41")
            .allElementsBoundByIndex.last)
        let viewport = shelf.frame.intersection(app.frame)
        XCTAssertFalse(viewport.isEmpty, app.debugDescription)
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let start = origin.withOffset(CGVector(dx: viewport.maxX - app.frame.minX - 32, dy: viewport.midY - app.frame.minY))
        let end = origin.withOffset(CGVector(dx: viewport.minX - app.frame.minX + 32, dy: viewport.midY - app.frame.minY))
        for _ in 0..<5 {
            if episode.exists {
                let frame = episode.frame
                if viewport.contains(CGPoint(x: frame.midX, y: frame.midY)) { break }
            }
            start.press(forDuration: 0.06, thenDragTo: end)
        }
        XCTAssertTrue(film.exists, app.debugDescription)
        XCTAssertTrue(episode.isHittable, app.debugDescription)
        XCTAssertLessThan(film.frame.minX, episode.frame.minX)
        tap(episode, in: app)
        XCTAssertTrue(app.staticTexts["Paged Plex Episode"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.playerCloseControl.exists)
        let after = try await plexActivityReceipt(fixture)
        let route = "/plex/hubs/continueWatching/items"
        XCTAssertGreaterThan(after.paths.filter { $0 == route }.count, before.paths.filter { $0 == route }.count)
        XCTAssertTrue(after.paths.contains("/plex/library/metadata/83"))
        XCTAssertTrue(after.playing.isEmpty)
        XCTAssertTrue(after.unauthorized.isEmpty)
    }

    private struct PlexActivityReceipt: Decodable {
        let playing: [String: Int]
        let parts: [String]
        let paths: [String]
        let deniedDetails: [String]
        let unauthorized: [String]
    }

    private func plexActivityReceipt(_ fixture: URL, untilPlaying id: String? = nil) async throws -> PlexActivityReceipt {
        let deadline = ContinuousClock.now + .seconds(12)
        repeat {
            let (data, response) = try await URLSession.shared.data(from: fixture.appending(path: "fixture/home-activity"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let receipt = try JSONDecoder().decode(PlexActivityReceipt.self, from: data)
            if id == nil || id.flatMap({ receipt.playing[$0] }) != nil { return receipt }
            try await Task.sleep(for: .milliseconds(200))
        } while ContinuousClock.now < deadline
        throw NSError(domain: "Plex Home activity fixture", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "Plex did not report the requested title in time."])
    }

    private struct HomeActivityPlaybackReceipt: Decodable {
        let starts: [String: Int64]
        let startCounts: [String: Int]
    }

    private func homeActivityPlaybackReceipt(_ fixture: URL, waitingFor itemID: String? = nil,
                                             expectedTicks: Int64 = 0) async throws -> HomeActivityPlaybackReceipt {
        for _ in 0..<45 {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("activation-state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let receipt = try JSONDecoder().decode(HomeActivityPlaybackReceipt.self, from: data)
            guard let itemID else { return receipt }
            if let actual = receipt.starts[itemID] {
                XCTAssertEqual(Double(actual), Double(expectedTicks), accuracy: 12_000_000)
                return receipt
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw NSError(domain: "Home activity playback fixture", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "The expected owned item never reported playback."])
    }

    @MainActor
    private func mediaBarPixels(in screenshot: XCUIScreenshot) throws -> [UInt8] {
        let image = try XCTUnwrap(screenshot.image.cgImage)
        let dimensions = 70
        var pixels = [UInt8](repeating: 0, count: dimensions * dimensions * 4)
        try pixels.withUnsafeMutableBytes { data in
            let context = try XCTUnwrap(CGContext(data: data.baseAddress, width: dimensions, height: dimensions,
                bitsPerComponent: 8, bytesPerRow: dimensions * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: dimensions, height: dimensions))
        }
        return pixels
    }

    @MainActor
    private func magentaTrailerPixels(in screenshot: XCUIScreenshot) throws -> Int {
        let pixels = try mediaBarPixels(in: screenshot)
        var count = 0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            if pixels[index] > 125 && pixels[index + 1] < 75 && pixels[index + 2] > 125 { count += 1 }
        }
        return count
    }

    @MainActor
    func testSingleArtworkModeSwipesAndKeepsTheSelectedTitleAcrossLayoutChanges() {
        continueAfterFailure = false
        let app = launch(arguments: ["--demo"])
        let featured = app.buttons["catalog.featured"]
        XCTAssertTrue(featured.waitForExistence(timeout: 8))
        tap(app.buttons["home.mediaBar.pause"], in: app)
        XCTAssertEqual(featured.label, "The Silent Coast")
        XCTAssertFalse(app.buttons["home.mediaBar.previous"].isEnabled)
        XCTAssertGreaterThanOrEqual(app.buttons["home.mediaBar.next"].frame.height, 44)
        featured.swipeLeft()
        let details = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true"),
                                                 object: app.navigationBars["Details"])
        details.isInverted = true
        XCTAssertEqual(XCTWaiter.wait(for: [details], timeout: 1), .completed)
        XCTAssertEqual(featured.label, "Harbor Lights")
        setHomeMode("banner", from: "Moonfin", in: app)
        XCTAssertEqual(featured.label, "Harbor Lights")
        tap(app.buttons["home.mediaBar.previous"], in: app)
        XCTAssertEqual(featured.label, "The Silent Coast")
        verifyFeaturedTitleOpens(featured, title: "The Silent Coast", in: app)
    }

    @MainActor
    private func selectSetupMediaBar(_ mode: String, in app: XCUIApplication) {
        let option = app.buttons["setup.mediaBar.mode.\(mode)"]
        let footer = app.buttons["setup.mediaBar.skip"]
        for _ in 0..<6 {
            if option.exists, option.frame.maxY <= footer.frame.minY, option.isHittable {
                option.tap()
                return
            }
            app.swipeUp()
        }
        XCTFail("The \(mode) option was not visible above the setup controls.")
    }

    @MainActor
    private func openMediaBarSetup(in app: XCUIApplication) {
        tap(app.buttons["setup.continue"], in: app)
        tap(app.buttons["setup.appearance.continue"], in: app)
    }

    @MainActor
    private func openMediaBarSetting(in app: XCUIApplication) -> XCUIElement {
        openTab("Settings", in: app)
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 8))
        let setting = element("settings.mediaBar", in: app)
        for _ in 0..<4 where !setting.isHittable { app.swipeDown() }
        for _ in 0..<8 where !setting.isHittable { app.swipeUp() }
        XCTAssertTrue(setting.isHittable, setting.debugDescription)
        return setting
    }

    @MainActor
    private func setHomeMode(_ mode: String, from previous: String, in app: XCUIApplication) {
        let setting = openMediaBarSetting(in: app)
        XCTAssertEqual(setting.value as? String, previous)
        tap(setting, in: app)
        tap(app.buttons["settings.mediaBar.mode.\(mode)"], in: app)
        let settingsBack = app.navigationBars["Media Bar"].buttons.firstMatch
        if settingsBack.isHittable { settingsBack.tap() }
        openTab("Home", in: app)
    }

    @MainActor
    private func launch(arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        return app
    }

    @MainActor
    private func openTab(_ title: String, in app: XCUIApplication) {
        let symbol = title == "Home" ? "house" : "gearshape"
        let destinations = [app.buttons[symbol].firstMatch, app.cells[symbol].firstMatch,
                            app.tabBars.buttons[title].firstMatch, app.staticTexts[title].firstMatch]
        for _ in 0..<5 {
            if let destination = destinations.first(where: { $0.exists && $0.isHittable }) {
                destination.tap()
                return
            }
            let sidebar = app.buttons["Show Sidebar"].firstMatch
            if sidebar.exists && sidebar.isHittable { sidebar.tap() }
            else { app.swipeDown() }
        }
        XCTFail("Could not open the \(title) destination.")
    }

    @MainActor
    private func element(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @MainActor
    private func tap(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<8 where !element.isHittable { app.swipeUp() }
        XCTAssertTrue(element.waitForExistence(timeout: 8), element.debugDescription)
        element.tap()
    }
}

#elseif os(tvOS)
final class NativeMediaBarUITests: XCTestCase {
    // The pinned Home rail loads the rest of the Since You Watched row near Siri focus's edge.
    @MainActor
    func testStockJellyfinTVMovieRecommendationsKeepTheExactLateCardOnBack() async throws {
        try await verifyStockJellyfinTVRecommendationRail(scope: .movie)
    }

    // Recently watched Episodes seed the pinned TV Shows row through their exact Series parent.
    @MainActor
    func testStockJellyfinTVSeriesRecommendationsKeepTheExactLateCardOnBack() async throws {
        try await verifyStockJellyfinTVRecommendationRail(scope: .series)
    }

    @MainActor
    func testStockJellyfinTVMixedRecommendationsPreserveBothAnchorsAndLateFocus() async throws {
        try await verifyStockJellyfinTVRecommendationRail(scope: .mixed)
    }

    private enum StockRecommendationScope: String {
        case movie, series, mixed
    }

    @MainActor
    private func verifyStockJellyfinTVRecommendationRail(scope: StockRecommendationScope) async throws {
        struct Stock: Decodable {
            struct Title: Decodable { let id: String; let title: String; let type: String? }
            let anchor: Title
            let secondAnchor: Title?
            let tail: Title
            let watched: Title
            let hidden: Title
            let hiddenStatus: Int?
            let hiddenIDs: [String]?
            let hiddenStatuses: [String: Int]?
            let visibleIDs: [String]
            let movieIDs: [String]?
            let seriesIDs: [String]?
            let seedEpisodes: [String]?
        }
        struct Receipt: Decodable {
            struct Read: Decodable {
                let kind: String
                let types: String?
                let anchor: String?
                let authorized: Bool
                let status: Int
            }
            struct Detail: Decodable { let item: String; let authorized: Bool; let status: Int }
            let recommendations: [Read]
            let mixedRecommendationOffset: Int?
            let playedSeeds: [Read]
            let details: [Detail]
            let playback: [String]
            let writes: [String]
        }
        let env = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_TV_\(scope.rawValue.uppercased())_RECOMMENDATIONS_"
        guard let address = env[prefix + "URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = env[prefix + "KEY"], let raw = env[prefix + "STOCK"] else {
            throw XCTSkip("Run with the stock Apple TV Jellyfin recommendation fixture.")
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(raw.utf8))
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let heading = app.staticTexts["catalog.shelf.heading.recommendations:1"].firstMatch
        let cardPrefix = "catalog.item."
        let eligible = Set(stock.visibleIDs).subtracting([stock.anchor.id, stock.watched.id])
        let tailIdentifier = cardPrefix + stock.tail.id
        app.launch()
        defer { app.terminate() }

        func cards(in railHeading: XCUIElement) -> [XCUIElement] {
            guard railHeading.exists else { return [] }
            let top = railHeading.frame.maxY
            if scope != .movie {
                guard let rail = app.scrollViews.allElementsBoundByAccessibilityElement.first(where: {
                    $0.exists && $0.frame.minY >= top - 1 && $0.frame.minY < top + 65
                }) else { return [] }
                let ids = stock.visibleIDs + (stock.hiddenIDs ?? [stock.hidden.id]) + (stock.seedEpisodes ?? [])
                return ids.map { rail.buttons[cardPrefix + $0].firstMatch }.filter(\.exists)
            }
            return app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", cardPrefix))
                .allElementsBoundByAccessibilityElement.filter { $0.exists && $0.frame.midY > top && $0.frame.midY < top + 425 }
        }
        func focusedCard(in railHeading: XCUIElement) -> XCUIElement? {
            cards(in: railHeading).first { card in
                guard card.exists, card.frame.intersects(app.frame) else { return false }
                return card.hasFocus || card.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus)
            }
        }
        func expectFocus(_ identifier: String) {
            let predicate = NSPredicate { _, _ in focusedCard(in: heading)?.identifier == identifier }
            let expectation = XCTNSPredicateExpectation(predicate: predicate, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 8), .completed, app.debugDescription)
        }

        if scope == .mixed {
            XCTAssertEqual(Set(try XCTUnwrap(stock.hiddenIDs)), Set(try XCTUnwrap(stock.hiddenStatuses).keys))
            XCTAssertEqual(try XCTUnwrap(stock.hiddenStatuses).values.sorted(), [404, 404])
        } else {
            XCTAssertEqual(stock.hiddenStatus, 404)
        }
        XCTAssertGreaterThan(eligible.count, 15)
        XCTAssertTrue(app.navigationBars["Home"].firstMatch.waitForExistence(timeout: 15), app.debugDescription)
        for _ in 0..<12 where focusedCard(in: heading) == nil { remote.press(.down) }
        XCTAssertTrue(heading.exists, app.debugDescription)
        if scope == .mixed {
            XCTAssertEqual(heading.label, "Since you watched \(stock.anchor.title)")
            let series = try XCTUnwrap(stock.secondAnchor)
            let secondHeading = app.staticTexts["catalog.shelf.heading.recommendations:2"].firstMatch
            func move(_ direction: XCUIRemote.Button, into rail: XCUIElement) {
                remote.press(direction)
                let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    focusedCard(in: rail) != nil
                }, object: nil)
                XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 8), .completed, app.debugDescription)
            }
            move(.down, into: secondHeading)
            XCTAssertEqual(secondHeading.label, "Since you watched \(series.title)")
            move(.up, into: heading)
        } else {
            XCTAssertTrue(heading.label.contains(stock.anchor.title))
        }
        for _ in 0..<18 {
            let current = try XCTUnwrap(focusedCard(in: heading), app.debugDescription).identifier
            remote.press(.left)
            if focusedCard(in: heading)?.identifier == current { break }
        }
        let first = try XCTUnwrap(focusedCard(in: heading), app.debugDescription)
        XCTAssertNotEqual(first.identifier, tailIdentifier)
        let before = try await receipt()
        XCTAssertEqual(Set(before.recommendations.map(\.kind)), ["similar", "candidates"])
        XCTAssertTrue(before.recommendations.allSatisfy { $0.authorized && $0.status == 200 })
        let seedType: String
        switch scope {
        case .movie: seedType = "Movie"
        case .series: seedType = "Episode"
        case .mixed: seedType = "Movie,Episode"
        }
        XCTAssertTrue(before.playedSeeds.contains { $0.types == seedType && $0.authorized && $0.status == 200 })
        if scope == .series {
            let seeds = try XCTUnwrap(stock.seedEpisodes)
            XCTAssertEqual(seeds.count, 2)
            XCTAssertTrue(before.details.contains { $0.item == stock.anchor.id && $0.authorized && $0.status == 200 })
            XCTAssertTrue(before.recommendations.contains { $0.kind == "similar" && $0.anchor == stock.anchor.id })
            XCTAssertTrue(before.recommendations.contains { $0.kind == "candidates" && $0.types == "Series" })
            XCTAssertFalse(cards(in: heading).contains { seeds.contains(String($0.identifier.dropFirst(cardPrefix.count))) })
        }
        if scope == .mixed {
            let series = try XCTUnwrap(stock.secondAnchor)
            let seeds = try XCTUnwrap(stock.seedEpisodes)
            XCTAssertEqual(stock.anchor.type, "Movie")
            XCTAssertEqual(series.type, "Series")
            XCTAssertEqual(stock.tail.type, "Series")
            XCTAssertEqual(seeds.count, 2)
            XCTAssertEqual(before.mixedRecommendationOffset, 0)
            XCTAssertEqual(before.recommendations.filter { $0.kind == "candidates" }.map(\.types), ["Movie,Series", "Movie,Series"])
            XCTAssertEqual(Set(before.recommendations.compactMap(\.anchor)), Set([stock.anchor.id, series.id]))
            XCTAssertEqual(before.recommendations.count, 4)
            XCTAssertTrue(before.details.contains { $0.item == series.id && $0.authorized && $0.status == 200 })
            XCTAssertFalse(cards(in: heading).contains { seeds.contains(String($0.identifier.dropFirst(cardPrefix.count))) })
        }

        var visited = Set<String>()
        var previous: String?
        for _ in 0..<24 {
            let id = try XCTUnwrap(focusedCard(in: heading), app.debugDescription).identifier
            XCTAssertTrue(eligible.contains(String(id.dropFirst(cardPrefix.count))))
            visited.insert(id)
            if id == tailIdentifier { break }
            previous = id
            remote.press(.right)
        }
        expectFocus(tailIdentifier)
        XCTAssertGreaterThan(visited.count, 15)
        XCTAssertFalse(cards(in: heading).contains { $0.identifier == cardPrefix + stock.watched.id })
        for hidden in stock.hiddenIDs ?? [stock.hidden.id] {
            XCTAssertFalse(cards(in: heading).contains { $0.identifier == cardPrefix + hidden })
        }
        if scope == .mixed {
            let movies = try XCTUnwrap(stock.movieIDs).map { cardPrefix + $0 }
            let series = try XCTUnwrap(stock.seriesIDs).map { cardPrefix + $0 }
            XCTAssertFalse(visited.isDisjoint(with: movies))
            XCTAssertFalse(visited.isDisjoint(with: series))
        }
        let scrolled = try await receipt()
        XCTAssertEqual(scrolled.recommendations.count, before.recommendations.count)

        remote.press(.select)
        let details = app.navigationBars["Details"].firstMatch
        XCTAssertTrue(details.waitForExistence(timeout: 10), app.debugDescription)
        let exactTitle = app.staticTexts.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label == %@", "detail.style.", stock.tail.title
        )).firstMatch
        XCTAssertTrue(exactTitle.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(details.waitForNonExistence(timeout: 8), app.debugDescription)
        expectFocus(tailIdentifier)
        remote.press(.left)
        expectFocus(try XCTUnwrap(previous))
        remote.press(.right)
        expectFocus(tailIdentifier)
        let after = try await receipt()
        XCTAssertEqual(after.recommendations.count, before.recommendations.count)
        XCTAssertTrue(after.details.contains { $0.item == stock.tail.id && $0.authorized && $0.status == 200 })
        XCTAssertTrue(after.writes.isEmpty && after.playback.isEmpty)
    }

    @MainActor
    func testStockJellyfinTVMixedRecommendationVisibilitySwitchesSources() async throws {
        struct Stock: Decodable {
            struct Title: Decodable { let id: String; let title: String }
            let anchor: Title
            let secondAnchor: Title
            let tail: Title
            let watched: Title
            let viewer: String
            let visibleIDs: [String]
            let movieIDs: [String]
            let seriesIDs: [String]
            let seedEpisodes: [String]
            let allowedLibraries: [String]
            let userHiddenStatuses: [String: Int]
            let hiddenStatuses: [String: Int]
        }
        struct Receipt: Decodable {
            struct Read: Decodable {
                let kind: String
                let types: String?
                let anchor: String?
                let parent: String?
                let caller: String?
                let bypass: String?
                let authorized: Bool
                let status: Int
            }
            struct Detail: Decodable { let item: String; let authorized: Bool; let status: Int }
            struct Similar: Decodable {
                let anchor: String
                let caller: String
                let bypass: String
                let items: [Stock.Title]
            }
            let recommendations: [Read]
            let mixedRecommendationOffset: Int?
            let playedSeeds: [Read]
            let details: [Detail]
            let serverSimilar: [Similar]?
            let playback: [String]
            let writes: [String]
        }

        let prefix = "MOONFIN_TV_SOURCES_VISIBILITY_RECOMMENDATIONS_"
        let env = ProcessInfo.processInfo.environment
        guard let origin = env[prefix + "URL"].flatMap(URL.init(string:)), origin.host == "127.0.0.1",
              let key = env[prefix + "KEY"], let raw = env[prefix + "STOCK"] else {
            throw XCTSkip("Run with the ordinary stock Apple TV mixed recommendation visibility fixture.")
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(raw.utf8))
        XCTAssertEqual(stock.userHiddenStatuses.values.sorted(), [200, 200, 200])
        XCTAssertEqual(stock.hiddenStatuses.values.sorted(), [404, 404])
        XCTAssertEqual(stock.seedEpisodes.count, 2)
        XCTAssertEqual(stock.allowedLibraries.count, 2)

        func receipt() async throws -> Receipt {
            var request = URLRequest(url: origin.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let home = app.navigationBars["Home"].firstMatch
        let heading = app.staticTexts["catalog.shelf.heading.recommendations:1"].firstMatch
        let second = app.staticTexts["catalog.shelf.heading.recommendations:2"].firstMatch
        let editor = app.navigationBars["Edit Home"].firstMatch
        let options = app.buttons["home.options"].firstMatch
        let prefixID = "catalog.item."
        app.launch()
        defer { app.terminate() }

        func focused(_ item: XCUIElement) -> Bool {
            guard item.exists, item.frame.intersects(app.frame) else { return false }
            if item.hasFocus || item.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus) {
                return true
            }
            guard !item.identifier.isEmpty else { return false }
            let cell = app.cells.containing(item.elementType, identifier: item.identifier).firstMatch
            return cell.exists && (cell.hasFocus || cell.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func rail(in header: XCUIElement) -> XCUIElement? {
            guard header.exists else { return nil }
            let bottom = header.frame.maxY
            return app.scrollViews.allElementsBoundByAccessibilityElement.first(where: {
                $0.exists && $0.frame.minY >= bottom - 1 && $0.frame.minY < bottom + 65
            })
        }
        func card(_ id: String, in row: XCUIElement) -> XCUIElement {
            row.buttons[prefixID + id].firstMatch
        }
        func focusedID(in header: XCUIElement, ids: [String]) -> String? {
            guard let row = rail(in: header) else { return nil }
            return ids.first { id in
                let tile = card(id, in: row)
                return tile.exists && tile.frame.intersects(app.frame) &&
                    (tile.hasFocus || tile.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus))
            }
        }
        func expect(_ description: String, _ outcome: @escaping () -> Bool) {
            let condition = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in outcome() }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [condition], timeout: 8), .completed, description + "\n" + app.debugDescription)
        }
        func expectCardFocus(_ id: String) {
            expect("The exact recommendation card must have Siri focus.") {
                guard let row = rail(in: heading) else { return false }
                return focused(card(id, in: row))
            }
        }
        func expectAnchors(firstIDs: [String], secondIDs: [String]) {
            XCTAssertTrue(heading.waitForExistence(timeout: 12), app.debugDescription)
            XCTAssertEqual(heading.label, "Since you watched \(stock.anchor.title)")
            for _ in 0..<8 where focusedID(in: heading, ids: firstIDs) == nil { remote.press(.down) }
            expect("Siri focus enters the visible Movie anchor shelf.") { focusedID(in: heading, ids: firstIDs) != nil }
            remote.press(.down)
            expect("Siri focus crosses to the Series anchor shelf.") { focusedID(in: second, ids: secondIDs) != nil }
            XCTAssertEqual(second.label, "Since you watched \(stock.secondAnchor.title)")
            remote.press(.up)
            expect("Siri focus returns to the Movie anchor shelf.") { focusedID(in: heading, ids: firstIDs) != nil }
        }
        func openAndRestore(_ title: Stock.Title, previous: String) {
            expectCardFocus(title.id)
            remote.press(.select)
            let details = app.navigationBars["Details"].firstMatch
            XCTAssertTrue(details.waitForExistence(timeout: 10), app.debugDescription)
            let exact = app.staticTexts.matching(NSPredicate(
                format: "identifier BEGINSWITH %@ AND label == %@", "detail.style.", title.title
            )).firstMatch
            XCTAssertTrue(exact.waitForExistence(timeout: 8), app.debugDescription)
            remote.press(.menu)
            XCTAssertTrue(details.waitForNonExistence(timeout: 8), app.debugDescription)
            expectCardFocus(title.id)
            remote.press(.left)
            expectCardFocus(previous)
            remote.press(.right)
            expectCardFocus(title.id)
        }
        func mixedSeeds(_ result: Receipt) -> [Receipt.Read] {
            result.playedSeeds.filter { $0.types == "Movie,Episode" }
        }
        func selectMediaServer() async throws {
            for _ in 0..<18 where !focused(options) {
                remote.press(.left)
                remote.press(.down)
            }
            expect("Siri focus reaches Home Options.") { focused(options) }
            remote.press(.select)
            XCTAssertTrue(app.descendants(matching: .any)["Edit Home"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(editor.waitForExistence(timeout: 8), app.debugDescription)

            let provider = app.segmentedControls.containing(.button, identifier: "Media Server").firstMatch
            let moonfin = provider.buttons["Moonfin"].firstMatch
            let server = provider.buttons["Media Server"].firstMatch
            for _ in 0..<65 {
                let frame = provider.frame
                if !frame.isEmpty && frame.intersects(app.frame) { break }
                remote.press(.down)
            }
            func providerIsFocused() -> Bool { [moonfin, server].contains(where: focused) || focused(provider) }
            for _ in 0..<10 where !providerIsFocused() { remote.press(.down) }
            expect("The native source segments can receive Siri focus in Edit Home.") { providerIsFocused() }
            XCTAssertTrue(moonfin.isSelected, app.debugDescription)
            if !server.hasFocus { remote.press(.right) }
            expect("The Media Server segment can receive Siri focus.") { server.hasFocus || server.isSelected }
            remote.press(.select)
            expect("Media Server becomes the selected native source.") { server.isSelected }
            remote.press(.menu)
            XCTAssertTrue(editor.waitForNonExistence(timeout: 8) && home.waitForExistence(timeout: 8), app.debugDescription)
            let homeTab = app.tabBars.buttons["Home"].firstMatch
            for _ in 0..<18 where !focused(homeTab) { remote.press(.up) }
            expect("Siri focus reaches the Home tab again after editing.") { focused(homeTab) }
        }

        let permitted = Set(stock.visibleIDs)
        let excluded = Set(stock.userHiddenStatuses.keys).union(stock.hiddenStatuses.keys)
        XCTAssertTrue(home.waitForExistence(timeout: 15), app.debugDescription)
        expectAnchors(firstIDs: stock.visibleIDs, secondIDs: stock.visibleIDs)
        for _ in 0..<18 {
            let current = try XCTUnwrap(focusedID(in: heading, ids: stock.visibleIDs), app.debugDescription)
            remote.press(.left)
            if focusedID(in: heading, ids: stock.visibleIDs) == current { break }
        }
        let moonfin = try await receipt()
        XCTAssertEqual(moonfin.mixedRecommendationOffset, 0)
        XCTAssertEqual(mixedSeeds(moonfin).compactMap(\.parent).sorted(), stock.allowedLibraries.sorted())
        XCTAssertTrue(mixedSeeds(moonfin).allSatisfy { $0.authorized && $0.status == 200 })
        XCTAssertEqual(moonfin.recommendations.map(\.kind), Array(repeating: "candidates", count: 4))
        XCTAssertTrue(moonfin.recommendations.allSatisfy { $0.types == "Movie,Series" && $0.authorized && $0.status == 200 })
        XCTAssertEqual(moonfin.recommendations.compactMap(\.parent).sorted(), (stock.allowedLibraries + stock.allowedLibraries).sorted())
        XCTAssertTrue(moonfin.details.contains { $0.item == stock.secondAnchor.id && $0.authorized && $0.status == 200 })
        XCTAssertTrue(moonfin.serverSimilar?.isEmpty ?? true)

        var visited = Set<String>()
        var previous: String?
        for _ in 0..<35 {
            let current = try XCTUnwrap(focusedID(in: heading, ids: stock.visibleIDs), app.debugDescription)
            visited.insert(current)
            if current == stock.tail.id { break }
            previous = current
            remote.press(.right)
        }
        XCTAssertGreaterThan(visited.count, 15)
        XCTAssertTrue(visited.isSubset(of: permitted) && visited.isDisjoint(with: excluded))
        XCTAssertTrue(visited.isDisjoint(with: stock.seedEpisodes))
        XCTAssertFalse(visited.isDisjoint(with: stock.movieIDs))
        XCTAssertFalse(visited.isDisjoint(with: stock.seriesIDs))
        openAndRestore(stock.tail, previous: try XCTUnwrap(previous))
        let afterMoonfin = try await receipt()
        XCTAssertEqual(afterMoonfin.recommendations.count, moonfin.recommendations.count)
        XCTAssertEqual(mixedSeeds(afterMoonfin).count, mixedSeeds(moonfin).count)
        XCTAssertTrue(afterMoonfin.details.contains { $0.item == stock.tail.id && $0.authorized && $0.status == 200 })

        try await selectMediaServer()
        var server = try await receipt()
        let deadline = ContinuousClock.now + .seconds(12)
        while (server.serverSimilar?.count ?? 0) < 2 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(120))
            server = try await receipt()
        }
        let newSeeds = mixedSeeds(server).dropFirst(mixedSeeds(afterMoonfin).count)
        XCTAssertEqual(newSeeds.compactMap(\.parent).sorted(), stock.allowedLibraries.sorted())
        XCTAssertTrue(newSeeds.allSatisfy { $0.authorized && $0.status == 200 })
        let similar = server.recommendations.dropFirst(afterMoonfin.recommendations.count)
        XCTAssertEqual(similar.map(\.kind), ["similar", "similar"])
        XCTAssertEqual(Set(similar.compactMap(\.anchor)), [stock.anchor.id, stock.secondAnchor.id])
        XCTAssertTrue(similar.allSatisfy { $0.caller == stock.viewer && $0.bypass == "moonfin" && $0.authorized && $0.status == 200 })
        let responses = try XCTUnwrap(server.serverSimilar)
        XCTAssertEqual(responses.count, 2)
        XCTAssertTrue(responses.allSatisfy { $0.caller == stock.viewer && $0.bypass == "moonfin" })
        let movie = try XCTUnwrap(responses.first { $0.anchor == stock.anchor.id })
        let show = try XCTUnwrap(responses.first { $0.anchor == stock.secondAnchor.id })
        let order = movie.items.map(\.id)
        XCTAssertGreaterThan(order.count, 15)
        XCTAssertFalse(Set(order).isDisjoint(with: stock.userHiddenStatuses.keys))
        XCTAssertTrue(Set(order).isDisjoint(with: stock.hiddenStatuses.keys))
        expectAnchors(firstIDs: order, secondIDs: show.items.map(\.id))
        let first = try XCTUnwrap(order.first)
        for _ in 0..<10 where focusedID(in: heading, ids: [first]) == nil { remote.press(.left) }
        expectCardFocus(first)
        for id in order.dropFirst() {
            remote.press(.right)
            expectCardFocus(id)
        }
        let late = try XCTUnwrap(movie.items.last)
        openAndRestore(late, previous: try XCTUnwrap(order.dropLast().last))
        let final = try await receipt()
        XCTAssertEqual(final.recommendations.count, server.recommendations.count)
        XCTAssertEqual(mixedSeeds(final).count, mixedSeeds(server).count)
        XCTAssertTrue(final.details.contains { $0.item == late.id && $0.authorized && $0.status == 200 })
        XCTAssertTrue(final.writes.isEmpty && final.playback.isEmpty)
    }

    @MainActor
    func testStockJellyfinTVPureRecommendationVisibilitySwitchesMediaAndSources() async throws {
        struct Stock: Decodable {
            struct Title: Decodable { let id: String; let title: String; let type: String }
            struct Scope: Decodable {
                let parent: String
                let seedType: String
                let anchor: Title
                let tail: Title
                let seedIDs: [String]
            }
            let pureScopes: [Scope]
            let viewer: String
            let movieIDs: [String]
            let seriesIDs: [String]
            let userHiddenStatuses: [String: Int]
            let hiddenStatuses: [String: Int]
        }
        struct Receipt: Decodable {
            struct Read: Decodable {
                let kind: String
                let types: String?
                let parent: String?
                let anchor: String?
                let caller: String?
                let bypass: String?
                let authorized: Bool
                let status: Int
            }
            struct Detail: Decodable { let item: String; let authorized: Bool; let status: Int }
            struct Similar: Decodable { let anchor: String; let items: [Stock.Title] }
            let recommendations: [Read]
            let playedSeeds: [Read]
            let details: [Detail]
            let serverSimilar: [Similar]?
            let writes: [String]
            let playback: [String]
        }
        let env = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_TV_PURE_VISIBILITY_RECOMMENDATIONS_"
        guard let origin = env[prefix + "URL"].flatMap(URL.init(string:)), origin.host == "127.0.0.1",
              let key = env[prefix + "KEY"], let raw = env[prefix + "STOCK"] else {
            throw XCTSkip("Run with the stock Apple TV single-media recommendation visibility fixture.")
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(raw.utf8))
        XCTAssertEqual(stock.pureScopes.map(\.seedType), ["Movie", "Episode"])
        XCTAssertEqual(stock.userHiddenStatuses.values.sorted(), [200, 200, 200, 200])
        XCTAssertEqual(stock.hiddenStatuses.values.sorted(), [404, 404])
        let movies = stock.pureScopes[0]
        let shows = stock.pureScopes[1]

        func receipt() async throws -> Receipt {
            var request = URLRequest(url: origin.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let home = app.navigationBars["Home"].firstMatch
        let editor = app.navigationBars["Edit Home"].firstMatch
        let options = app.buttons["home.options"].firstMatch
        let heading = app.staticTexts["catalog.shelf.heading.recommendations:1"].firstMatch
        app.launch()
        defer { app.terminate() }

        func focused(_ item: XCUIElement) -> Bool {
            guard item.exists, item.frame.intersects(app.frame) else { return false }
            if item.hasFocus || item.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus) {
                return true
            }
            guard !item.identifier.isEmpty else { return false }
            let cell = app.cells.containing(item.elementType, identifier: item.identifier).firstMatch
            return cell.exists && (cell.hasFocus || cell.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func rail() -> XCUIElement? {
            guard heading.exists else { return nil }
            let bottom = heading.frame.maxY
            return app.scrollViews.allElementsBoundByAccessibilityElement.first {
                $0.exists && $0.frame.minY >= bottom - 1 && $0.frame.minY < bottom + 65
            }
        }
        func card(_ id: String, in row: XCUIElement) -> XCUIElement {
            row.buttons["catalog.item." + id].firstMatch
        }
        func focusedID(in ids: [String]) -> String? {
            guard let row = rail() else { return nil }
            return ids.first {
                let tile = card($0, in: row)
                return tile.exists && tile.frame.intersects(app.frame) &&
                    (tile.hasFocus || tile.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus))
            }
        }
        func expect(_ message: String, _ outcome: @escaping () -> Bool) {
            let condition = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in outcome() }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [condition], timeout: 8), .completed, message + "\n" + app.debugDescription)
        }
        func expectCard(_ id: String) {
            expect("Siri focus belongs to the exact recommendation card.") {
                guard let row = rail() else { return false }
                return focused(card(id, in: row))
            }
        }
        func openAndRestore(_ item: Stock.Title, previous: String) {
            expectCard(item.id)
            remote.press(.select)
            let details = app.navigationBars["Details"].firstMatch
            XCTAssertTrue(details.waitForExistence(timeout: 10), app.debugDescription)
            let title = app.staticTexts.matching(NSPredicate(
                format: "identifier BEGINSWITH %@ AND label == %@", "detail.style.", item.title
            )).firstMatch
            XCTAssertTrue(title.waitForExistence(timeout: 8), app.debugDescription)
            remote.press(.menu)
            XCTAssertTrue(details.waitForNonExistence(timeout: 8), app.debugDescription)
            expectCard(item.id)
            remote.press(.left)
            expectCard(previous)
            remote.press(.right)
            expectCard(item.id)
        }

        func selectSegment(in group: String, from old: String, to new: String, direction: XCUIRemote.Button) throws {
            for _ in 0..<18 where !focused(options) {
                remote.press(.left)
                remote.press(.down)
            }
            expect("Siri focus reaches Home Options.") { focused(options) }
            remote.press(.select)
            XCTAssertTrue(app.descendants(matching: .any)["Edit Home"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(editor.waitForExistence(timeout: 8), app.debugDescription)

            let matching = app.segmentedControls.containing(.button, identifier: group)
            func visible(_ item: XCUIElement) -> Bool {
                guard item.exists else { return false }
                let frame = item.frame
                return !frame.isEmpty && frame.intersects(app.frame)
            }
            func visiblePicker() -> XCUIElement? {
                if group == "Media Server" {
                    let provider = matching.firstMatch
                    return visible(provider) ? provider : nil
                }
                // Another Home editor section has the same media labels. Use the control
                // directly after the Since You Watched row count.
                let count = app.segmentedControls["home.recommendations.count"].firstMatch
                guard count.exists else { return nil }
                let countFrame = count.frame
                guard !countFrame.isEmpty else { return nil }
                return matching.allElementsBoundByAccessibilityElement.first { candidate in
                    guard visible(candidate) else { return false }
                    let distance = candidate.frame.minY - countFrame.minY
                    return distance >= countFrame.height && distance <= countFrame.height + 45
                }
            }
            var rendered = visiblePicker()
            for _ in 0..<65 where rendered == nil {
                remote.press(.down)
                rendered = visiblePicker()
            }
            let picker = try XCTUnwrap(rendered, app.debugDescription)
            let current = picker.buttons[old].firstMatch
            let next = picker.buttons[new].firstMatch
            func pickerIsFocused() -> Bool { [current, next].contains(where: focused) || focused(picker) }
            for _ in 0..<10 where !pickerIsFocused() { remote.press(.down) }
            expect("The native segments receive Siri focus.") { pickerIsFocused() }
            XCTAssertTrue(current.isSelected, app.debugDescription)
            if !next.hasFocus { remote.press(direction) }
            expect("The requested native segment receives Siri focus.") { next.hasFocus || next.isSelected }
            remote.press(.select)
            expect("The requested native segment becomes selected.") { next.isSelected }
            remote.press(.menu)
            XCTAssertTrue(editor.waitForNonExistence(timeout: 8) && home.waitForExistence(timeout: 8), app.debugDescription)
            let homeTab = app.tabBars.buttons["Home"].firstMatch
            for _ in 0..<18 where !focused(homeTab) { remote.press(.up) }
            expect("Siri focus returns to the Home tab after editing.") { focused(homeTab) }
        }

        func verify(_ scope: Stock.Scope, server: Bool, phase: Int) async throws {
            let deadline = ContinuousClock.now + .seconds(15)
            var loaded = try await receipt()
            func response(_ receipt: Receipt) -> Receipt.Similar? {
                receipt.serverSimilar?.first { $0.anchor == scope.anchor.id }
            }
            while (loaded.recommendations.count <= phase || (server && response(loaded) == nil)),
                  ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(120))
                loaded = try await receipt()
            }
            XCTAssertEqual(loaded.playedSeeds.count, phase + 1)
            XCTAssertEqual(loaded.recommendations.count, phase + 1)
            let seed = try XCTUnwrap(loaded.playedSeeds.last)
            let query = try XCTUnwrap(loaded.recommendations.last)
            XCTAssertEqual(seed.types, scope.seedType)
            XCTAssertEqual(seed.parent, scope.parent)
            XCTAssertTrue(seed.authorized && seed.status == 200 && query.authorized && query.status == 200)
            if scope.seedType == "Episode" {
                XCTAssertEqual(scope.seedIDs.count, 2)
                XCTAssertTrue(loaded.details.contains { $0.item == scope.anchor.id && $0.authorized && $0.status == 200 })
            }

            let localIDs = scope.seedType == "Movie" ? stock.movieIDs : stock.seriesIDs
            let supplied: [Stock.Title]
            if server {
                XCTAssertEqual(query.kind, "similar")
                XCTAssertEqual(query.anchor, scope.anchor.id)
                XCTAssertEqual(query.caller, stock.viewer)
                XCTAssertEqual(query.bypass, "moonfin")
                XCTAssertNil(query.parent)
                supplied = try XCTUnwrap(response(loaded)).items
                XCTAssertGreaterThan(supplied.count, 15)
                XCTAssertTrue(supplied.allSatisfy { $0.type == scope.anchor.type })
                XCTAssertFalse(Set(supplied.map(\.id)).isDisjoint(with: stock.userHiddenStatuses.keys))
                XCTAssertTrue(Set(supplied.map(\.id)).isDisjoint(with: stock.hiddenStatuses.keys))
            } else {
                XCTAssertEqual(query.kind, "candidates")
                XCTAssertEqual(query.types, scope.anchor.type)
                XCTAssertEqual(query.parent, scope.parent)
                supplied = []
            }
            let ids = server ? supplied.map(\.id) : localIDs
            XCTAssertTrue(heading.waitForExistence(timeout: 12), app.debugDescription)
            XCTAssertEqual(heading.label, "Since you watched " + scope.anchor.title)
            for _ in 0..<8 where focusedID(in: ids) == nil { remote.press(.down) }
            expect("Siri focus enters this title's own recommendation rail.") { focusedID(in: ids) != nil }

            let late: Stock.Title
            let previous: String
            if server {
                let first = try XCTUnwrap(ids.first)
                for _ in 0..<18 where focusedID(in: [first]) == nil { remote.press(.left) }
                expectCard(first)
                for id in ids.dropFirst() {
                    remote.press(.right)
                    expectCard(id)
                }
                late = try XCTUnwrap(supplied.last)
                previous = try XCTUnwrap(ids.dropLast().last)
            } else {
                for _ in 0..<25 {
                    let current = try XCTUnwrap(focusedID(in: ids), app.debugDescription)
                    remote.press(.left)
                    if focusedID(in: ids) == current { break }
                }
                var visited = Set<String>()
                var neighbor: String?
                for _ in 0..<35 {
                    let current = try XCTUnwrap(focusedID(in: ids), app.debugDescription)
                    visited.insert(current)
                    if current == scope.tail.id { break }
                    neighbor = current
                    remote.press(.right)
                }
                XCTAssertGreaterThan(visited.count, 15)
                XCTAssertTrue(visited.isDisjoint(with: stock.userHiddenStatuses.keys) && visited.isDisjoint(with: stock.hiddenStatuses.keys))
                XCTAssertTrue(visited.isDisjoint(with: scope.seedIDs))
                late = scope.tail
                previous = try XCTUnwrap(neighbor)
            }
            openAndRestore(late, previous: previous)
            let final = try await receipt()
            XCTAssertEqual(final.playedSeeds.count, loaded.playedSeeds.count)
            XCTAssertEqual(final.recommendations.count, loaded.recommendations.count)
            XCTAssertTrue(final.details.contains { $0.item == late.id && $0.authorized && $0.status == 200 })
            XCTAssertTrue(final.writes.isEmpty && final.playback.isEmpty)
        }

        XCTAssertTrue(home.waitForExistence(timeout: 15), app.debugDescription)
        try await verify(movies, server: false, phase: 0)
        try selectSegment(in: "Media Server", from: "Moonfin", to: "Media Server", direction: .right)
        try await verify(movies, server: true, phase: 1)
        try selectSegment(in: "Movies and TV Shows", from: "Movies", to: "TV Shows", direction: .right)
        try await verify(shows, server: true, phase: 2)
        try selectSegment(in: "Media Server", from: "Media Server", to: "Moonfin", direction: .left)
        try await verify(shows, server: false, phase: 3)
    }

    @MainActor
    func testStockJellyfinTVRewatchUsesVisibleMovieAndShowLibraries() async throws {
        struct Stock: Decodable {
            struct Title: Decodable {
                let library: String
                let item: String
                let title: String
                let firstEpisode: String?
                let firstTitle: String?
                let episodeIDs: [String]?
            }

            let movie: Title
            let hiddenMovie: Title
            let show: Title
            let toggleShow: Title
            let deniedMovie: Title
            let deniedShow: Title
            let deniedStatuses: [String: Int]
            let hiddenStatus: Int
        }
        struct Receipt: Decodable {
            struct History: Decodable, Hashable {
                let parent: String?
                let type: String
                let authorized: Bool
                let status: Int
                let phase: Int
            }

            struct Read: Decodable {
                let item: String
                let authorized: Bool
                let status: Int
                let phase: Int
            }

            struct Settings: Decodable {
                let sent: [String]
                let hidden: [String]
                let sameViewer: Bool
                let otherFieldsPreserved: Bool
                let status: Int
            }

            let watched: [History]
            let series: [Read]
            let details: [Read]
            let settings: [Settings]
            let playback: [String]
            let unexpectedWrites: [String]
        }

        let prefix = "MOONFIN_TV_REWATCH_VISIBILITY_"
        let env = ProcessInfo.processInfo.environment
        guard let origin = env[prefix + "URL"].flatMap(URL.init(string:)), origin.host == "127.0.0.1",
              let key = env[prefix + "KEY"], let raw = env[prefix + "STOCK"] else {
            throw XCTSkip("Run with the ordinary stock Apple TV Rewatch library visibility fixture.")
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(raw.utf8))
        let first = try XCTUnwrap(stock.show.firstEpisode)
        let restored = try XCTUnwrap(stock.toggleShow.firstEpisode)
        let denied = try XCTUnwrap(stock.deniedShow.firstEpisode)
        XCTAssertEqual(stock.hiddenStatus, 200)
        XCTAssertEqual(stock.deniedStatuses.values.sorted(), [404, 404])

        func receipt() async throws -> Receipt {
            var request = URLRequest(url: origin.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let home = app.tabBars.buttons["Home"].firstMatch
        let libraries = app.tabBars.buttons["Libraries"].firstMatch
        let tabSettings = app.tabBars.buttons["Settings"].firstMatch
        let heading = app.staticTexts["catalog.shelf.heading.builtin:rewatch"].firstMatch
        let navigation = app.tables.buttons["catalog.libraries.navigation-settings"].firstMatch
        let picker = app.navigationBars["Library Navigation"].firstMatch
        app.launch()
        defer { app.terminate() }

        func focused(_ item: XCUIElement) -> Bool {
            guard item.exists, item.frame.intersects(app.frame) else { return false }
            if item.hasFocus || item.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus) { return true }
            let cell = app.cells.containing(item.elementType, identifier: item.identifier).firstMatch
            return cell.exists && (cell.hasFocus || cell.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func expectFocus(_ item: XCUIElement) {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(item) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 8), .completed, app.debugDescription)
        }
        func showTab(_ tab: XCUIElement, title: String, direction: XCUIRemote.Button) {
            for _ in 0..<12 where ![home, libraries, tabSettings].contains(where: focused) { remote.press(.up) }
            for _ in 0..<6 where !focused(tab) { remote.press(direction) }
            expectFocus(tab)
            let bar = app.navigationBars[title].firstMatch
            if !bar.waitForExistence(timeout: 2) { remote.press(.select) }
            XCTAssertTrue(bar.waitForExistence(timeout: 8), app.debugDescription)
        }
        func rail() -> XCUIElement? {
            guard heading.exists else { return nil }
            let bottom = heading.frame.maxY
            return app.scrollViews.allElementsBoundByAccessibilityElement.first(where: {
                $0.exists && $0.frame.minY >= bottom - 1 && $0.frame.minY < bottom + 65
            })
        }
        func card(_ item: String, in rail: XCUIElement) -> XCUIElement {
            rail.buttons["catalog.item." + item].firstMatch
        }
        func expectShelf(showsRestoredSeries: Bool) throws {
            XCTAssertTrue(heading.waitForExistence(timeout: 12), app.debugDescription)
            let visible = try XCTUnwrap(rail(), app.debugDescription)
            XCTAssertTrue(card(stock.movie.item, in: visible).exists)
            XCTAssertTrue(card(first, in: visible).exists)
            if showsRestoredSeries {
                XCTAssertTrue(card(restored, in: visible).waitForExistence(timeout: 8), app.debugDescription)
            } else {
                XCTAssertTrue(card(restored, in: visible).waitForNonExistence(timeout: 8), app.debugDescription)
            }
            let later = (try XCTUnwrap(stock.show.episodeIDs)).filter { $0 != first }
                + (try XCTUnwrap(stock.toggleShow.episodeIDs)).filter { $0 != restored }
            for item in [stock.hiddenMovie.item, stock.deniedMovie.item, denied, stock.show.item, stock.toggleShow.item] + later {
                XCTAssertFalse(card(item, in: visible).exists)
            }
        }
        func expectPhase(_ phase: Int, showsRestoredSeries: Bool) async throws {
            let result = try await receipt()
            var expected: Set<Receipt.History> = [
                .init(parent: stock.movie.library, type: "Movie", authorized: true, status: 200, phase: phase),
                .init(parent: stock.show.library, type: "Episode", authorized: true, status: 200, phase: phase)
            ]
            if showsRestoredSeries {
                expected.insert(.init(parent: stock.toggleShow.library, type: "Episode", authorized: true, status: 200, phase: phase))
            }
            XCTAssertEqual(Set(result.watched.filter { $0.phase == phase }), expected)
            let series = Set(result.series.filter { $0.phase == phase && $0.authorized && $0.status == 200 }.map(\.item))
            if showsRestoredSeries {
                XCTAssertTrue(series.isSuperset(of: [stock.show.item, stock.toggleShow.item]))
            } else {
                XCTAssertEqual(series, [stock.show.item])
            }
        }
        func openAndReturn(_ item: String, title: String) throws {
            let visible = try XCTUnwrap(rail(), app.debugDescription)
            let target = card(item, in: visible)
            let choices = [stock.movie.item, first, restored].map { card($0, in: visible) }
            for _ in 0..<5 where !choices.contains(where: focused) { remote.press(.down) }
            for _ in 0..<4 where !focused(target) {
                let current = try XCTUnwrap(choices.first(where: focused), app.debugDescription)
                remote.press(current.frame.midX < target.frame.midX ? .right : .left)
            }
            expectFocus(target)
            remote.press(.select)
            let details = app.navigationBars["Details"].firstMatch
            XCTAssertTrue(details.waitForExistence(timeout: 10), app.debugDescription)
            let label = app.staticTexts.matching(NSPredicate(
                format: "identifier BEGINSWITH %@ AND label == %@", "detail.style.", title
            )).firstMatch
            XCTAssertTrue(label.waitForExistence(timeout: 8), app.debugDescription)
            remote.press(.menu)
            XCTAssertTrue(details.waitForNonExistence(timeout: 8), app.debugDescription)
            expectFocus(card(item, in: try XCTUnwrap(rail(), app.debugDescription)))
        }
        func changeShowInNavigation(to visible: Bool) async throws {
            showTab(libraries, title: "Libraries", direction: .right)
            XCTAssertTrue(navigation.waitForExistence(timeout: 10), app.debugDescription)
            for _ in 0..<10 where !focused(navigation) {
                remote.press(.down)
                try await Task.sleep(for: .milliseconds(160))
            }
            expectFocus(navigation)
            remote.press(.select)
            XCTAssertTrue(picker.waitForExistence(timeout: 8), app.debugDescription)
            let toggle = app.switches["library.navigation." + stock.toggleShow.library].firstMatch
            let deniedToggle = app.switches["library.navigation." + stock.deniedShow.library].firstMatch
            XCTAssertTrue(toggle.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(deniedToggle.exists)
            XCTAssertEqual(toggle.value as? String, visible ? "0" : "1")
            for _ in 0..<8 where !focused(toggle) { remote.press(.down) }
            expectFocus(toggle)
            remote.press(.select)
            let saved = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "value == %@ AND enabled == YES", visible ? "1" : "0"), object: toggle
            )
            XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 12), .completed, app.debugDescription)
            remote.press(.menu)
            XCTAssertTrue(picker.waitForNonExistence(timeout: 8), app.debugDescription)
            let library = app.buttons["catalog.library." + stock.toggleShow.library].firstMatch
            let changeApplied = visible ? library.waitForExistence(timeout: 8) : library.waitForNonExistence(timeout: 8)
            XCTAssertTrue(changeApplied, app.debugDescription)
            showTab(home, title: "Home", direction: .left)
        }

        try expectShelf(showsRestoredSeries: true)
        try await expectPhase(0, showsRestoredSeries: true)
        try await changeShowInNavigation(to: false)
        try expectShelf(showsRestoredSeries: false)
        try await expectPhase(1, showsRestoredSeries: false)
        try await changeShowInNavigation(to: true)
        try expectShelf(showsRestoredSeries: true)
        try await expectPhase(2, showsRestoredSeries: true)
        try openAndReturn(stock.movie.item, title: stock.movie.title)
        try openAndReturn(restored, title: try XCTUnwrap(stock.toggleShow.firstTitle))

        let result = try await receipt()
        XCTAssertEqual(result.settings.count, 2)
        XCTAssertTrue(result.settings.allSatisfy { $0.sameViewer && $0.otherFieldsPreserved && $0.status == 204 })
        XCTAssertEqual(Set(result.settings[0].sent), Set([stock.hiddenMovie.library, stock.toggleShow.library]))
        XCTAssertEqual(result.settings[0].sent, result.settings[0].hidden)
        XCTAssertEqual(result.settings[1].sent, [stock.hiddenMovie.library])
        XCTAssertEqual(result.settings[1].hidden, [stock.hiddenMovie.library])
        XCTAssertTrue(result.details.contains { $0.item == stock.movie.item && $0.authorized && $0.status == 200 })
        XCTAssertTrue(result.details.contains { $0.item == restored && $0.authorized && $0.status == 200 })
        XCTAssertTrue(result.playback.isEmpty && result.unexpectedWrites.isEmpty)
    }

    @MainActor
    func testStockJellyfinEditHomeGroupsStartCollapsedAndPreserveEnabledOrder() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_TV_HIDDEN_PAGING_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let key = environment["MOONFIN_TV_HIDDEN_PAGING_KEY"],
              let fixture = environment["MOONFIN_TV_HIDDEN_PAGING_STOCK"] else {
            throw XCTSkip("Run with the ordinary stock Jellyfin Edit Home groups fixture.")
        }
        struct Stock: Decodable {
            struct Rows: Decodable { let movieID: String; let episodeID: String }
            let editOrder: Rows
        }
        struct Receipt: Decodable {
            struct Page: Decodable { let offset: Int; let authorized: Bool; let status: Int }
            struct Activity: Decodable {}
            let pages: [Page]
            let transport: [Activity]
            let otherPaging: [Activity]
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(fixture.utf8)).editOrder
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        let home = app.tabBars.buttons["Home"].firstMatch
        let options = app.buttons["home.options"].firstMatch
        let editor = app.navigationBars["Edit Home"].firstMatch
        let resumeHeading = app.staticTexts["catalog.shelf.heading.builtin:resume"].firstMatch
        let nextHeading = app.staticTexts["catalog.shelf.heading.builtin:next"].firstMatch
        let pinnedHeading = app.staticTexts["Pinned Libraries"].firstMatch
        let movie = app.buttons["catalog.item.\(stock.movieID)"].firstMatch
        let episode = app.buttons["catalog.item.\(stock.episodeID)"].firstMatch
        let resume = app.switches["home.row.builtin:resume"].firstMatch
        let nextUp = app.switches["home.row.builtin:next"].firstMatch
        let pinned = app.switches["home.row.builtin:pinned"].firstMatch
        let latest = app.switches["home.row.builtin:latest"].firstMatch
        let favorite = app.switches["home.row.supplement:favoriteMovies"].firstMatch
        let general = app.descendants(matching: .any).matching(identifier: "home.rows.group.general").firstMatch
        let favorites = app.descendants(matching: .any).matching(identifier: "home.rows.group.favorites").firstMatch
        let editorRowIDs = ["home.row.builtin:resume", "home.row.builtin:next", "home.row.builtin:pinned"]

        func focused(_ element: XCUIElement) -> Bool {
            guard element.exists else { return false }
            if element.hasFocus || element.children(matching: .other).allElementsBoundByIndex.contains(where: { $0.hasFocus }) {
                return true
            }
            let cell = app.cells.containing(element.elementType, identifier: element.identifier).firstMatch
            return cell.exists && cell.hasFocus
        }
        func waitForFocus(_ element: XCUIElement, message: String) async throws {
            let deadline = ContinuousClock.now + .seconds(6)
            while !focused(element), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
            XCTAssertTrue(focused(element), message + "\n" + app.debugDescription)
        }
        func reach(_ element: XCUIElement, using direction: XCUIRemote.Button) {
            for _ in 0..<20 {
                if focused(element) { break }
                remote.press(direction)
            }
            XCTAssertTrue(focused(element), app.debugDescription)
        }
        func openEditor() {
            reach(options, using: .down)
            remote.press(.select)
            let edit = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Edit Home")).firstMatch
            XCTAssertTrue(edit.waitForExistence(timeout: 8), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(editor.waitForExistence(timeout: 8), app.debugDescription)
        }
        func assertHome(pinned expected: Bool) {
            XCTAssertTrue(home.waitForExistence(timeout: 10), app.debugDescription)
            for _ in 0..<8 where !resumeHeading.exists || !nextHeading.exists { remote.press(.up) }
            XCTAssertTrue(resumeHeading.exists && nextHeading.exists, app.debugDescription)
            XCTAssertLessThan(resumeHeading.frame.minY, nextHeading.frame.minY, app.debugDescription)
            XCTAssertTrue(movie.exists && episode.exists, app.debugDescription)
            if expected {
                for _ in 0..<8 where !pinnedHeading.exists { remote.press(.down) }
                XCTAssertTrue(pinnedHeading.waitForExistence(timeout: 8), app.debugDescription)
                XCTAssertLessThan(nextHeading.frame.minY, pinnedHeading.frame.minY, app.debugDescription)
            } else {
                XCTAssertFalse(pinnedHeading.exists, app.debugDescription)
            }
        }
        func assertEnabledOrder(pinned expected: Bool) {
            let order = app.switches.matching(NSPredicate(format: "identifier IN %@", editorRowIDs))
                .allElementsBoundByIndex.filter { $0.value as? String == "1" }.map(\.identifier)
            XCTAssertEqual(order, expected ? editorRowIDs : Array(editorRowIDs.prefix(2)), app.debugDescription)
        }
        func assertInitiallyCollapsed(pinned expected: Bool) async throws {
            XCTAssertEqual(pinned.exists, expected, "A disabled Pinned Libraries toggle must wait inside its closed group.\n" + app.debugDescription)
            XCTAssertFalse(latest.exists, app.debugDescription)
            XCTAssertFalse(favorite.exists, app.debugDescription)
            XCTAssertTrue(general.exists && favorites.exists, app.debugDescription)
            try await waitForFocus(resume, message: "Edit Home should initially focus its first enabled row.")
            assertEnabledOrder(pinned: expected)
        }
        func closeEditor() {
            remote.press(.menu)
            XCTAssertTrue(editor.waitForNonExistence(timeout: 8), app.debugDescription)
        }

        assertHome(pinned: false)
        openEditor()
        try await assertInitiallyCollapsed(pinned: false)
        reach(general, using: .down)
        remote.press(.select)
        XCTAssertTrue(pinned.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(pinned.value as? String, "0")
        XCTAssertEqual(latest.value as? String, "0")
        XCTAssertFalse(favorite.exists, app.debugDescription)
        reach(pinned, using: .down)
        remote.press(.select)
        try await waitForFocus(latest, message: "Enabling Pinned Libraries keeps focus with the next disabled row in General.")
        XCTAssertEqual(pinned.value as? String, "1")
        XCTAssertEqual(latest.value as? String, "0")
        assertEnabledOrder(pinned: true)
        reach(general, using: .up)
        remote.press(.select)
        XCTAssertTrue(latest.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(pinned.value as? String, "1")
        closeEditor()
        assertHome(pinned: true)

        app.terminate()
        app.launch()
        assertHome(pinned: true)
        openEditor()
        try await assertInitiallyCollapsed(pinned: true)
        reach(favorites, using: .down)
        remote.press(.select)
        XCTAssertTrue(favorite.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(favorite.value as? String, "0")
        XCTAssertFalse(latest.exists, app.debugDescription)
        reach(favorites, using: .up)
        remote.press(.select)
        XCTAssertTrue(favorite.waitForNonExistence(timeout: 8), app.debugDescription)
        reach(pinned, using: .up)
        remote.press(.select)
        try await waitForFocus(nextUp, message: "Disabling the last enabled row returns focus to its enabled neighbor.")
        XCTAssertTrue(pinned.waitForNonExistence(timeout: 8), app.debugDescription)
        assertEnabledOrder(pinned: false)
        reach(general, using: .down)
        remote.press(.select)
        XCTAssertTrue(pinned.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(pinned.value as? String, "0")
        XCTAssertEqual(latest.value as? String, "0")
        XCTAssertTrue(focused(general), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(pinned.waitForNonExistence(timeout: 8), app.debugDescription)
        closeEditor()
        assertHome(pinned: false)
        app.terminate()
        app.launch()
        assertHome(pinned: false)

        var request = URLRequest(url: address.appending(path: "fixture/state"))
        request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
        let (data, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        XCTAssertTrue(receipt.transport.isEmpty && receipt.otherPaging.isEmpty)
        XCTAssertTrue(receipt.pages.allSatisfy { $0.offset == 0 && $0.authorized && $0.status == 200 })
    }

    // The pinned grouped Collections test enables exactly one collection via Select.
    @MainActor
    func testStockJellyfinEditHomeAddsAndRemovesTheExactCollection() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_TV_HIDDEN_PAGING_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let key = environment["MOONFIN_TV_HIDDEN_PAGING_KEY"],
              let fixture = environment["MOONFIN_TV_HIDDEN_PAGING_STOCK"] else {
            throw XCTSkip("Run with the ordinary stock Jellyfin Edit Home collection fixture.")
        }
        struct Stock: Decodable {
            struct Order: Decodable { let movieID: String; let episodeID: String }
            struct Collection: Decodable {
                let title: String
                let retained: String
                let added: String
                let retainedMovie: String
                let targetMovie: String
                let targetDetails: String
                let targetSource: String
                let bookmarkTicks: Int64
                let peerName: String
            }
            let editOrder: Order
            let editCollection: Collection
        }
        struct Receipt: Decodable {
            struct Transport: Decodable {
                let event: String
                let item: String
                let source: String?
                let session: String?
                let position: Int64?
                let authorized: Bool
                let status: Int
            }
            struct CollectionRequest: Decodable { let collection: String?; let status: Int; let viewer: String }
            struct Write: Decodable { let method: String; let path: String }
            let transport: [Transport]
            let collections: [CollectionRequest]
            let unexpectedWrites: [Write]
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(fixture.utf8))
        let collection = stock.editCollection
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func received(_ condition: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(15)
            var current = try await receipt()
            while !condition(current), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                current = try await receipt()
            }
            XCTAssertTrue(condition(current), "The signed renderer should report the intended authenticated requests.")
            return current
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        let home = app.tabBars.buttons["Home"].firstMatch
        let options = app.buttons["home.options"].firstMatch
        let editor = app.navigationBars["Edit Home"].firstMatch
        let picker = app.navigationBars["Add a Home Row"].firstMatch
        let collections = app.navigationBars["Collections"].firstMatch
        let add = app.descendants(matching: .any).matching(identifier: "home.custom.add").firstMatch
        let category = app.descendants(matching: .any).matching(identifier: "home.custom.BoxSet").firstMatch
        let resume = app.switches["home.row.builtin:resume"].firstMatch
        let nextUp = app.switches["home.row.builtin:next"].firstMatch
        let retainedRow = rowID(collection.retained)
        let targetRow = rowID(collection.added)
        let retainedToggle = app.switches["home.row.\(retainedRow)"].firstMatch
        let targetToggle = app.switches["home.row.\(targetRow)"].firstMatch
        let resumeHeading = app.staticTexts["catalog.shelf.heading.builtin:resume"].firstMatch
        let nextHeading = app.staticTexts["catalog.shelf.heading.builtin:next"].firstMatch
        let retainedHeading = app.staticTexts["catalog.shelf.heading.\(retainedRow)"].firstMatch
        let targetHeading = app.staticTexts["catalog.shelf.heading.\(targetRow)"].firstMatch
        let retainedMovie = app.buttons["catalog.item.\(collection.retainedMovie)"].firstMatch
        let targetMovie = app.buttons["catalog.item.\(collection.targetMovie)"].firstMatch
        let resumeMovie = app.buttons["catalog.item.\(stock.editOrder.movieID)"].firstMatch
        let episode = app.buttons["catalog.item.\(stock.editOrder.episodeID)"].firstMatch
        let details = app.staticTexts[collection.targetDetails].firstMatch

        func rowID(_ providerID: String) -> String {
            "home-custom:10:collection\(providerID.utf8.count):\(providerID)"
        }
        func focused(_ element: XCUIElement) -> Bool {
            guard element.exists else { return false }
            if element.hasFocus || element.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus) {
                return true
            }
            let identifier = element.identifier
            let cell = identifier.isEmpty
                ? app.cells.matching(NSPredicate(format: "label == %@", element.label)).firstMatch
                : app.cells.containing(element.elementType, identifier: identifier).firstMatch
            return cell.exists && cell.hasFocus
        }
        func waitForFocus(_ element: XCUIElement, because message: String) async throws {
            let deadline = ContinuousClock.now + .seconds(6)
            while !focused(element), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
            XCTAssertTrue(focused(element), message + "\n" + app.debugDescription)
        }
        func reach(_ element: XCUIElement, using direction: XCUIRemote.Button, moves: Int = 18) {
            for _ in 0..<moves {
                if focused(element) { break }
                remote.press(direction)
            }
            XCTAssertTrue(focused(element), app.debugDescription)
        }
        func openEditor() {
            XCTAssertTrue(home.waitForExistence(timeout: 12), app.debugDescription)
            if !focused(options) {
                for _ in 0..<8 where !focused(options) && !focused(home) { remote.press(.up) }
            }
            reach(options, using: .down)
            remote.press(.select)
            let edit = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Edit Home")).firstMatch
            XCTAssertTrue(edit.waitForExistence(timeout: 8), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(editor.waitForExistence(timeout: 8), app.debugDescription)
        }
        func assertHome(hasTarget: Bool) {
            XCTAssertTrue(home.waitForExistence(timeout: 12), app.debugDescription)
            for _ in 0..<7 {
                if resumeHeading.exists { break }
                remote.press(.up)
            }
            XCTAssertTrue(resumeHeading.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(nextHeading.exists && resumeMovie.exists && episode.exists, app.debugDescription)
            XCTAssertLessThan(resumeHeading.frame.minY, nextHeading.frame.minY)
            reach(retainedMovie, using: .down, moves: 8)
            XCTAssertTrue(retainedHeading.exists, app.debugDescription)
            if hasTarget {
                reach(targetMovie, using: .down, moves: 4)
                XCTAssertTrue(targetHeading.exists, app.debugDescription)
            } else {
                reach(options, using: .down, moves: 5)
                XCTAssertFalse(targetHeading.exists || targetMovie.exists, app.debugDescription)
            }
        }
        func openCollections() {
            reach(add, using: .down, moves: 28)
            remote.press(.select)
            XCTAssertTrue(picker.waitForExistence(timeout: 8), app.debugDescription)
            reach(category, using: .down, moves: 5)
            remote.press(.select)
            XCTAssertTrue(collections.waitForExistence(timeout: 8), app.debugDescription)
        }
        func returnThroughPicker() async throws {
            remote.press(.menu)
            XCTAssertTrue(picker.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(collections.exists, app.debugDescription)
            try await waitForFocus(category, because: "One Back restores the Collections category.")
            remote.press(.menu)
            XCTAssertTrue(editor.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(picker.exists, app.debugDescription)
            try await waitForFocus(add, because: "One Back restores Add a Home Row in Edit Home.")
        }
        func leaveEditor() {
            remote.press(.menu)
            XCTAssertTrue(editor.waitForNonExistence(timeout: 8), app.debugDescription)
        }

        assertHome(hasTarget: false)
        openEditor()
        XCTAssertEqual(retainedToggle.value as? String, "1")
        XCTAssertFalse(targetToggle.exists)
        openCollections()
        let sameNamedChoices = app.buttons.matching(NSPredicate(format: "label == %@", collection.title))
        let choice = sameNamedChoices.matching(NSPredicate(format: "enabled == true")).firstMatch
        let choiceCell = app.cells.containing(NSPredicate(format: "elementType == %d AND label == %@ AND enabled == true",
                                                         XCUIElement.ElementType.button.rawValue, collection.title)).firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(sameNamedChoices.count, 2)
        try await returnThroughPicker()
        XCTAssertFalse(targetToggle.exists, "Backing out of the picker leaves both local row selections untouched.")

        openCollections()
        XCTAssertTrue(choice.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<3 {
            if choice.hasFocus || (choiceCell.exists && choiceCell.hasFocus) { break }
            remote.press(.down)
        }
        XCTAssertTrue(choice.hasFocus || (choiceCell.exists && choiceCell.hasFocus), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(choice.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(sameNamedChoices.count, 2)
        try await returnThroughPicker()
        XCTAssertEqual(targetToggle.value as? String, "1")
        XCTAssertEqual(retainedToggle.value as? String, "1")
        XCTAssertEqual(resume.value as? String, "1")
        XCTAssertEqual(nextUp.value as? String, "1")
        leaveEditor()
        assertHome(hasTarget: true)
        let edited = try await receipt()
        XCTAssertTrue(edited.transport.isEmpty && edited.unexpectedWrites.isEmpty)

        app.terminate()
        app.launch()
        assertHome(hasTarget: true)
        reach(targetMovie, using: .down)
        remote.press(.select)
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        let play = app.buttons["detail.play"].firstMatch
        XCTAssertEqual(play.label, "Resume")
        reach(play, using: .down, moves: 6)
        remote.press(.select)
        XCTAssertTrue(app.playerCloseControl.waitForExistence(timeout: 12), app.debugDescription)
        let playing = try await received {
            $0.transport.contains { $0.event == "start" } &&
            $0.transport.contains { $0.event == "progress" && ($0.position ?? 0) > collection.bookmarkTicks + 5_000_000 }
        }
        let start = try XCTUnwrap(playing.transport.first { $0.event == "start" })
        let session = try XCTUnwrap(start.session)
        XCTAssertEqual(start.source, collection.targetSource)
        XCTAssertEqual(start.position, collection.bookmarkTicks)
        remote.press(.menu)
        XCTAssertTrue(app.playerCloseControl.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(details.waitForNonExistence(timeout: 8), app.debugDescription)
        try await waitForFocus(targetMovie, because: "Backing out of Details restores focus to the exact collection member.")
        let stopped = try await received { $0.transport.contains { $0.event == "stop" && $0.session == session } }
        XCTAssertEqual(stopped.transport.filter { ["negotiate", "start", "stop"].contains($0.event) }.map(\.event),
                       ["negotiate", "start", "stop"])
        XCTAssertTrue(stopped.transport.allSatisfy {
            $0.item == collection.targetMovie && $0.authorized && (200..<300).contains($0.status)
        })

        openEditor()
        reach(targetToggle, using: .down)
        let targetCell = app.cells.containing(.switch, identifier: targetToggle.identifier).firstMatch
        let exactRemoval = app.buttons["home.row.remove.\(targetRow)"].firstMatch
        let remove = exactRemoval.exists ? exactRemoval : targetCell.buttons["Remove Row"].firstMatch
        XCTAssertTrue(remove.exists, app.debugDescription)
        if exactRemoval.exists {
            for _ in 0..<2 {
                if remove.hasFocus { break }
                remote.press(.down)
            }
        } else {
            if !remove.hasFocus { remote.press(.right) }
            if !remove.hasFocus { remote.press(.down) }
            if !remove.hasFocus { remote.press(.right) }
        }
        XCTAssertTrue(remove.hasFocus, "The exact collection needs an independently focusable Remove Row control.\n" + app.debugDescription)
        XCTAssertGreaterThan(remove.frame.width, remove.frame.height, "The Remove Row label should fit on one line.")
        XCTAssertEqual(targetToggle.value as? String, "1")
        remote.press(.select)
        XCTAssertTrue(targetToggle.waitForNonExistence(timeout: 8), app.debugDescription)
        try await waitForFocus(retainedToggle, because: "Removing this last row keeps focus on its surviving neighbor.")
        XCTAssertEqual(retainedToggle.value as? String, "1")
        leaveEditor()
        assertHome(hasTarget: false)
        app.terminate()
        app.launch()
        assertHome(hasTarget: false)

        let settings = app.tabBars.buttons["Settings"].firstMatch
        let switchProfile = app.buttons["Switch or Add Account"].firstMatch
        let peer = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", collection.peerName)).firstMatch
        for _ in 0..<7 where !focused(home) && !focused(settings) { remote.press(.up) }
        reach(settings, using: .right, moves: 5)
        if !switchProfile.waitForExistence(timeout: 2) { remote.press(.select) }
        for _ in 0..<8 {
            if focused(switchProfile) { break }
            remote.press(.up)
        }
        reach(switchProfile, using: .down, moves: 8)
        remote.press(.select)
        XCTAssertTrue(peer.waitForExistence(timeout: 8), app.debugDescription)
        reach(peer, using: .down, moves: 5)
        remote.press(.select)
        XCTAssertTrue(targetHeading.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(targetMovie.exists && !retainedHeading.exists, app.debugDescription)
        let finished = try await received { $0.collections.contains { $0.collection == collection.added && $0.viewer == "peer" } }
        XCTAssertEqual(finished.transport.filter { $0.event == "stop" }.count, 1)
        XCTAssertTrue(finished.unexpectedWrites.isEmpty, "\\(finished.unexpectedWrites)")
        XCTAssertTrue(finished.collections.contains { $0.collection == nil && $0.viewer == "active" && $0.status == 200 })
        XCTAssertTrue(finished.collections.contains { $0.collection == collection.added && $0.viewer == "active" && $0.status == 200 })
        XCTAssertTrue(finished.collections.contains { $0.collection == collection.retained && $0.viewer == "active" && $0.status == 200 })
        XCTAssertTrue(finished.collections.allSatisfy { $0.status == 200 && $0.viewer != "unknown" })
    }

    // Follow the pinned TV Collections group: discovery and each newly found row start off.
    @MainActor
    func testStockJellyfinEditHomeDiscoversOnlyOptedInCollectionShelves() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_TV_HIDDEN_PAGING_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let key = environment["MOONFIN_TV_HIDDEN_PAGING_KEY"],
              let fixture = environment["MOONFIN_TV_HIDDEN_PAGING_STOCK"] else {
            throw XCTSkip("Run with the ordinary stock Jellyfin Edit Home collection discovery fixture.")
        }
        struct Stock: Decodable {
            struct Order: Decodable { let movieID: String; let episodeID: String }
            struct Collection: Decodable {
                let retained: String
                let added: String
                let retainedMovie: String
                let targetMovie: String
                let targetDetails: String
                let targetSource: String
                let bookmarkTicks: Int64
                let peerName: String
            }
            let editOrder: Order
            let editCollection: Collection
        }
        struct Receipt: Decodable {
            struct Request: Decodable {
                let collection: String?
                let status: Int
                let viewer: String
                let offset: Int
                let limit: Int
                let recursive: String?
                let sortBy: String?
                let sortOrder: String?
            }
            struct Event: Decodable {
                let event: String
                let item: String
                let position: Int64?
                let source: String?
                let session: String?
                let authorized: Bool
                let status: Int
            }
            struct Write: Decodable {}
            let collections: [Request]
            let transport: [Event]
            let unexpectedWrites: [Write]
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(fixture.utf8))
        let collection = stock.editCollection
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func received(_ condition: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(15)
            var current = try await receipt()
            while !condition(current), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                current = try await receipt()
            }
            XCTAssertTrue(condition(current), "The stock fixture should see the exact authorized collection or playback read.")
            return current
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        let home = app.tabBars.buttons["Home"].firstMatch
        let options = app.buttons["home.options"].firstMatch
        let editor = app.navigationBars["Edit Home"].firstMatch
        let discovery = app.switches["home.collections.discovery"].firstMatch
        let group = app.buttons["home.rows.group.collections"].firstMatch
        let manualID = "home-custom:10:collection\(collection.retained.utf8.count):\(collection.retained)"
        let peerManualID = "home-custom:10:collection\(collection.added.utf8.count):\(collection.added)"
        let foundID = "home-discovered-collection:\(collection.added.lowercased())"
        let overlapID = "home-discovered-collection:\(collection.retained.lowercased())"
        let aggregate = app.switches["home.row.supplement:collections"].firstMatch
        let found = app.switches["home.row.\(foundID)"].firstMatch
        let overlap = app.switches["home.row.\(overlapID)"].firstMatch
        let manual = app.switches["home.row.\(manualID)"].firstMatch
        let manualHeading = app.staticTexts["catalog.shelf.heading.\(manualID)"].firstMatch
        let peerManualHeading = app.staticTexts["catalog.shelf.heading.\(peerManualID)"].firstMatch
        let foundHeading = app.staticTexts["catalog.shelf.heading.\(foundID)"].firstMatch
        let overlapHeading = app.staticTexts["catalog.shelf.heading.\(overlapID)"].firstMatch
        let manualMember = app.buttons["catalog.item.\(collection.retainedMovie)"].firstMatch
        let foundMember = app.buttons["catalog.item.\(collection.targetMovie)"].firstMatch
        let resumeHeading = app.staticTexts["catalog.shelf.heading.builtin:resume"].firstMatch
        let nextHeading = app.staticTexts["catalog.shelf.heading.builtin:next"].firstMatch

        func focused(_ element: XCUIElement) -> Bool {
            guard element.exists else { return false }
            if element.hasFocus || element.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus) {
                return true
            }
            let identifier = element.identifier
            let cell = identifier.isEmpty ? app.cells[element.label].firstMatch :
                app.cells.containing(element.elementType, identifier: identifier).firstMatch
            return cell.exists && (cell.hasFocus || cell.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func reach(_ element: XCUIElement, using direction: XCUIRemote.Button, moves: Int = 24) {
            for _ in 0..<moves {
                if focused(element) { break }
                remote.press(direction)
            }
            XCTAssertTrue(focused(element), app.debugDescription)
        }
        func openEditor() {
            reach(options, using: .down)
            remote.press(.select)
            let edit = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Edit Home")).firstMatch
            XCTAssertTrue(edit.waitForExistence(timeout: 8), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(editor.waitForExistence(timeout: 8), app.debugDescription)
        }
        func leaveEditor() {
            remote.press(.menu)
            XCTAssertTrue(editor.waitForNonExistence(timeout: 8), app.debugDescription)
        }
        func assertShelves(found expected: Bool) {
            XCTAssertTrue(home.waitForExistence(timeout: 12), app.debugDescription)
            for _ in 0..<8 {
                if resumeHeading.exists || focused(home) { break }
                remote.press(.up)
            }
            XCTAssertTrue(resumeHeading.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(nextHeading.exists, app.debugDescription)
            XCTAssertLessThan(resumeHeading.frame.minY, nextHeading.frame.minY)
            XCTAssertTrue(app.buttons["catalog.item.\(stock.editOrder.movieID)"].exists)
            XCTAssertTrue(app.buttons["catalog.item.\(stock.editOrder.episodeID)"].exists)
            reach(manualMember, using: .down, moves: 8)
            XCTAssertTrue(manualHeading.exists, app.debugDescription)
            if expected {
                reach(foundMember, using: .down, moves: 6)
                XCTAssertTrue(foundHeading.exists, app.debugDescription)
            } else {
                reach(options, using: .down, moves: 8)
                XCTAssertFalse(foundHeading.exists || foundMember.exists, app.debugDescription)
            }
            XCTAssertFalse(overlapHeading.exists, "A manually configured shelf for a collection owns its one Home row.")
        }
        func discoveryReads(_ read: Receipt, viewer: String) -> [Receipt.Request] {
            read.collections.filter { $0.viewer == viewer && $0.collection == nil }
        }

        assertShelves(found: false)
        let initial = try await receipt()
        XCTAssertTrue(discoveryReads(initial, viewer: "active").isEmpty)
        openEditor()
        XCTAssertTrue(discovery.waitForExistence(timeout: 6),
                      "Edit Home needs the ordinary Display Collections Rows opt-in.\n" + app.debugDescription)
        XCTAssertEqual(discovery.value as? String, "0")
        XCTAssertFalse(found.exists || overlap.exists, app.debugDescription)
        reach(discovery, using: .down)
        remote.press(.select)
        let listed = try await received { !discoveryReads($0, viewer: "active").isEmpty }
        let initialRequests = discoveryReads(listed, viewer: "active")
        XCTAssertEqual(initialRequests.count, 1)
        XCTAssertTrue(initialRequests.allSatisfy {
            $0.offset == 0 && $0.limit == 250 && $0.status == 200 && $0.recursive == "true" &&
                $0.sortBy == "SortName" && $0.sortOrder == "Ascending"
        })
        XCTAssertFalse(listed.collections.contains { $0.collection == collection.added })
        XCTAssertEqual(discovery.value as? String, "1")
        XCTAssertFalse(found.exists, "Discovery must leave new rows in the collapsed Collections group.")
        reach(group, using: .up)
        remote.press(.select)
        XCTAssertTrue(found.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(found.value as? String, "0")
        XCTAssertEqual(aggregate.value as? String, "0")
        XCTAssertFalse(app.buttons["home.row.move-up.\(foundID)"].exists)
        XCTAssertFalse(overlap.exists)
        XCTAssertEqual(manual.value as? String, "1")
        reach(found, using: .down, moves: 6)
        remote.press(.select)
        XCTAssertEqual(found.value as? String, "1")
        let focusDeadline = ContinuousClock.now + .seconds(6)
        while !focused(aggregate), ContinuousClock.now < focusDeadline { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(focused(aggregate), "Enabling the last discovered row returns focus to its surviving Collections neighbor.")
        leaveEditor()
        assertShelves(found: true)

        app.terminate()
        app.launch()
        assertShelves(found: true)
        remote.press(.select)
        let details = app.staticTexts[collection.targetDetails].firstMatch
        let play = app.buttons["detail.play"].firstMatch
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(play.label, "Resume")
        reach(play, using: .down, moves: 6)
        remote.press(.select)
        XCTAssertTrue(app.playerCloseControl.waitForExistence(timeout: 12), app.debugDescription)
        let playing = try await received {
            $0.transport.contains { $0.event == "start" } &&
                $0.transport.contains { $0.event == "progress" && ($0.position ?? 0) > collection.bookmarkTicks + 5_000_000 }
        }
        let start = try XCTUnwrap(playing.transport.first { $0.event == "start" })
        let session = try XCTUnwrap(start.session)
        XCTAssertEqual(start.source, collection.targetSource)
        XCTAssertEqual(start.position, collection.bookmarkTicks)
        remote.press(.menu)
        XCTAssertTrue(app.playerCloseControl.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(details.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(foundMember.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        let stopped = try await received { $0.transport.contains { $0.event == "stop" && $0.session == session } }
        XCTAssertEqual(stopped.transport.filter { ["negotiate", "start", "stop"].contains($0.event) }.map(\.event),
                       ["negotiate", "start", "stop"])
        XCTAssertTrue(stopped.transport.allSatisfy {
            $0.item == collection.targetMovie && $0.authorized && (200..<300).contains($0.status)
        })

        let settings = app.tabBars.buttons["Settings"].firstMatch
        let switchProfile = app.buttons["Switch or Add Account"].firstMatch
        let peer = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", collection.peerName)).firstMatch
        for _ in 0..<8 {
            if focused(home) || focused(settings) { break }
            remote.press(.up)
        }
        reach(settings, using: .right, moves: 5)
        if !switchProfile.waitForExistence(timeout: 2) { remote.press(.select) }
        for _ in 0..<8 {
            if focused(switchProfile) { break }
            remote.press(.up)
        }
        reach(switchProfile, using: .down, moves: 8)
        remote.press(.select)
        XCTAssertTrue(peer.waitForExistence(timeout: 8), app.debugDescription)
        reach(peer, using: .down, moves: 5)
        remote.press(.select)
        XCTAssertTrue(peerManualHeading.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(foundHeading.exists, "The other viewer has only their manually configured shelf.")
        let finished = try await received { $0.collections.contains { $0.collection == collection.added && $0.viewer == "peer" } }
        XCTAssertTrue(discoveryReads(finished, viewer: "peer").isEmpty)
        XCTAssertTrue(finished.collections.allSatisfy { $0.status == 200 && $0.viewer != "unknown" })
        XCTAssertTrue(finished.unexpectedWrites.isEmpty)
        XCTAssertEqual(finished.transport.filter { $0.event == "stop" }.count, 1)
    }

    // The pinned Collections Row Options pass their own field and direction to the aggregate BoxSet row.
    @MainActor
    func testStockJellyfinCollectionRowSortUsesServerOrderAndStaysWithItsViewer() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_TV_HIDDEN_PAGING_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let key = environment["MOONFIN_TV_HIDDEN_PAGING_KEY"],
              let fixture = environment["MOONFIN_TV_HIDDEN_PAGING_STOCK"] else {
            throw XCTSkip("Run with the ordinary stock Jellyfin aggregate collection sorting fixture.")
        }
        struct Stock: Decodable {
            struct Collection: Decodable {
                let retained: String
                let added: String
                let retainedMovie: String
                let targetMovie: String
                let peerName: String
            }
            struct Sort: Decodable {
                let titleOrder: [String]
                let dateOrder: [String]
                let descendingDateOrder: [String]
                let titles: [String: String]
                let members: [String: String]
            }
            let editCollection: Collection
            let collectionSort: Sort
        }
        struct Receipt: Decodable {
            struct Request: Decodable {
                let collection: String?
                let status: Int
                let viewer: String
                let offset: Int
                let limit: Int
                let recursive: String?
                let sortBy: String?
                let sortOrder: String?
            }
            struct Detail: Decodable { let item: String; let status: Int; let authorized: Bool }
            struct Event: Decodable {}
            let collections: [Request]
            let details: [Detail]
            let transport: [Event]
            let unexpectedWrites: [Event]
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(fixture.utf8))
        let sort = stock.collectionSort
        let custom = stock.editCollection
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func received(_ condition: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(12)
            var result = try await receipt()
            while !condition(result), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                result = try await receipt()
            }
            XCTAssertTrue(condition(result), "The exact ordinary Jellyfin read should complete in its viewer scope.")
            return result
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        let home = app.tabBars.buttons["Home"].firstMatch
        let options = app.buttons["home.options"].firstMatch
        let editor = app.navigationBars["Edit Home"].firstMatch
        let field = app.descendants(matching: .any).matching(identifier: "home.collections.sort").firstMatch
        let direction = app.descendants(matching: .any).matching(identifier: "home.collections.sort-order").firstMatch
        let aggregate = app.staticTexts["catalog.shelf.heading.supplement:collections"].firstMatch
        let manualID = "home-custom:10:collection\(custom.retained.utf8.count):\(custom.retained)"
        let peerID = "home-custom:10:collection\(custom.added.utf8.count):\(custom.added)"
        let foundID = "home-discovered-collection:\(custom.added.lowercased())"
        let manual = app.staticTexts["catalog.shelf.heading.\(manualID)"].firstMatch
        let automatic = app.staticTexts["catalog.shelf.heading.\(foundID)"].firstMatch
        let peerManual = app.staticTexts["catalog.shelf.heading.\(peerID)"].firstMatch
        let retainedMember = app.buttons["catalog.item.\(custom.retainedMovie)"].firstMatch
        let discoveredMember = app.buttons["catalog.item.\(custom.targetMovie)"].firstMatch

        func card(_ id: String) -> XCUIElement { app.buttons["catalog.item.\(id)"].firstMatch }
        func focused(_ element: XCUIElement) -> Bool {
            guard element.exists else { return false }
            if element.hasFocus || element.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus) {
                return true
            }
            let identifier = element.identifier
            let cell = identifier.isEmpty ? app.cells[element.label].firstMatch :
                app.cells.containing(element.elementType, identifier: identifier).firstMatch
            return cell.exists && (cell.hasFocus || cell.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func reach(_ element: XCUIElement, using direction: XCUIRemote.Button, moves: Int = 27) {
            for _ in 0..<moves {
                if focused(element) { break }
                remote.press(direction)
            }
            XCTAssertTrue(focused(element), app.debugDescription)
        }
        func waitForFocus(_ element: XCUIElement) async throws {
            let deadline = ContinuousClock.now + .seconds(6)
            while !focused(element), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
            XCTAssertTrue(focused(element), app.debugDescription)
        }
        func assertOrder(_ order: [String], using direction: XCUIRemote.Button = .down) {
            XCTAssertTrue(home.waitForExistence(timeout: 12), app.debugDescription)
            for _ in 0..<8 {
                if aggregate.exists && order.allSatisfy({ card($0).exists }) { break }
                remote.press(direction)
            }
            XCTAssertTrue(aggregate.exists, app.debugDescription)
            let cards = order.map(card)
            XCTAssertTrue(cards.allSatisfy(\.exists), app.debugDescription)
            XCTAssertEqual(cards.map(\.label), order.compactMap { sort.titles[$0] })
            let centers = cards.map { $0.frame.midX }
            XCTAssertEqual(centers, centers.sorted(), "The aggregate cards must appear in stock Jellyfin's requested order.")
            XCTAssertEqual(Set(centers).count, order.count)
        }
        func openEditor() {
            reach(options, using: .down, moves: 12)
            remote.press(.select)
            let edit = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Edit Home")).firstMatch
            XCTAssertTrue(edit.waitForExistence(timeout: 8), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(editor.waitForExistence(timeout: 8), app.debugDescription)
        }
        func leaveEditor() {
            remote.press(.menu)
            XCTAssertTrue(editor.waitForNonExistence(timeout: 8), app.debugDescription)
        }
        func select(_ label: String, from picker: XCUIElement, choices title: String) async throws {
            reach(picker, using: .down)
            remote.press(.select)
            let choices = app.navigationBars[title].firstMatch
            XCTAssertTrue(choices.waitForExistence(timeout: 8), app.debugDescription)
            let option = app.buttons[label].firstMatch
            XCTAssertTrue(option.waitForExistence(timeout: 8), app.debugDescription)
            reach(option, using: .down, moves: 8)
            remote.press(.select)
            XCTAssertTrue(choices.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(editor.waitForExistence(timeout: 8), app.debugDescription)
            try await waitForFocus(picker)
        }
        func aggregateReads(_ read: Receipt, viewer: String) -> [Receipt.Request] {
            read.collections.filter { $0.viewer == viewer && $0.collection == nil && $0.limit == 18 }
        }

        assertOrder(sort.titleOrder)
        openEditor()
        XCTAssertTrue(field.waitForExistence(timeout: 6),
                      "Edit Home needs the pinned Collections Row Sorting preference.\n" + app.debugDescription)
        XCTAssertTrue(direction.exists, app.debugDescription)
        try await select("Date Added", from: field, choices: "Collections Row Sorting")
        let ascending = try await received { read in
            aggregateReads(read, viewer: "active").contains {
                $0.sortBy == "DateCreated,SortName" && $0.sortOrder == "Ascending" && $0.status == 200
            }
        }
        XCTAssertTrue(aggregateReads(ascending, viewer: "active").allSatisfy { $0.offset == 0 && $0.recursive == "true" })
        leaveEditor()
        assertOrder(sort.dateOrder, using: .up)

        openEditor()
        try await select("Descending", from: direction, choices: "Sort Order")
        _ = try await received { read in
            aggregateReads(read, viewer: "active").contains {
                $0.sortBy == "DateCreated,SortName" && $0.sortOrder == "Descending" && $0.status == 200
            }
        }
        leaveEditor()
        assertOrder(sort.descendingDateOrder, using: .up)
        app.terminate()
        app.launch()
        assertOrder(sort.descendingDateOrder)

        let selected = try XCTUnwrap(sort.descendingDateOrder.first)
        let selectedCard = card(selected)
        reach(selectedCard, using: .down, moves: 8)
        remote.press(.select)
        let details = app.navigationBars["Details"].firstMatch
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        let memberID = try XCTUnwrap(sort.members[selected])
        let member = card(memberID)
        XCTAssertTrue(member.waitForExistence(timeout: 8), app.debugDescription)
        let entered = try await received { read in
            read.details.contains { $0.item == selected && $0.authorized && $0.status == 200 } &&
                read.collections.contains { $0.collection == selected && $0.viewer == "active" && $0.status == 200 }
        }
        XCTAssertTrue(entered.transport.isEmpty)
        remote.press(.menu)
        XCTAssertTrue(details.waitForNonExistence(timeout: 8), app.debugDescription)
        try await waitForFocus(selectedCard)
        assertOrder(sort.descendingDateOrder)

        reach(retainedMember, using: .down, moves: 8)
        XCTAssertTrue(manual.exists, app.debugDescription)
        reach(discoveredMember, using: .down, moves: 8)
        XCTAssertTrue(automatic.exists, app.debugDescription)
        let active = try await receipt()
        let activeDiscovery = active.collections.filter { $0.viewer == "active" && $0.collection == nil && $0.limit == 250 }
        XCTAssertFalse(activeDiscovery.isEmpty)
        XCTAssertTrue(activeDiscovery.allSatisfy { $0.sortBy == "SortName" && $0.sortOrder == "Ascending" })

        let settings = app.tabBars.buttons["Settings"].firstMatch
        let switchProfile = app.buttons["Switch or Add Account"].firstMatch
        let peer = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", custom.peerName)).firstMatch
        for _ in 0..<9 {
            if focused(home) || focused(settings) { break }
            remote.press(.up)
        }
        reach(settings, using: .right, moves: 5)
        if !switchProfile.waitForExistence(timeout: 2) { remote.press(.select) }
        for _ in 0..<8 {
            if focused(switchProfile) { break }
            remote.press(.up)
        }
        reach(switchProfile, using: .down, moves: 8)
        remote.press(.select)
        XCTAssertTrue(peer.waitForExistence(timeout: 8), app.debugDescription)
        reach(peer, using: .down, moves: 5)
        remote.press(.select)
        _ = try await received { read in
            aggregateReads(read, viewer: "peer").contains {
                $0.sortBy == "SortName" && $0.sortOrder == "Ascending" && $0.status == 200
            }
        }
        assertOrder(sort.titleOrder)
        XCTAssertTrue(peerManual.exists, app.debugDescription)
        XCTAssertFalse(automatic.exists, app.debugDescription)
        let finished = try await receipt()
        XCTAssertTrue(aggregateReads(finished, viewer: "peer").allSatisfy { $0.sortBy == "SortName" && $0.sortOrder == "Ascending" })
        XCTAssertTrue(finished.collections.allSatisfy { $0.status == 200 && $0.viewer != "unknown" })
        XCTAssertTrue(finished.unexpectedWrites.isEmpty && finished.transport.isEmpty)
    }

    @MainActor
    func testStockJellyfinDiscoversOnlyAuthorizedOptedInPlaylistShelves() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_TV_HIDDEN_PAGING_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let key = environment["MOONFIN_TV_HIDDEN_PAGING_KEY"],
              let fixture = environment["MOONFIN_TV_HIDDEN_PAGING_STOCK"] else {
            throw XCTSkip("Run against the ordinary stock Jellyfin playlist discovery fixture.")
        }
        struct Stock: Decodable {
            struct Playlists: Decodable {
                let manual: String
                let selected: String
                let publicID: String
                let shared: String
                let privateID: String
                let manualMovie: String
                let targetMovie: String
                let targetSource: String
                let targetDetails: String
                let bookmarkTicks: Int64
                let peerName: String
                let activeIDs: [String]
                let peerIDs: [String]
            }
            let editPlaylists: Playlists
        }
        struct Receipt: Decodable {
            struct Discovery: Decodable {
                let viewer: String
                let status: Int
                let ids: [String]
                let limit: Int
                let offset: Int
                let recursive: String?
                let sortBy: String?
                let sortOrder: String?
            }
            struct ItemRead: Decodable {
                let playlist: String
                let viewer: String
                let resource: String
                let status: Int
                let scoped: Bool
            }
            struct Event: Decodable {
                let event: String
                let item: String
                let source: String?
                let session: String?
                let position: Int64?
                let status: Int
                let authorized: Bool
            }
            struct UnusedWrite: Decodable {}
            let playlistDiscovery: [Discovery]
            let playlistReads: [ItemRead]
            let transport: [Event]
            let unexpectedWrites: [UnusedWrite]
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(fixture.utf8)).editPlaylists
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func received(_ predicate: (Receipt) -> Bool) async throws -> Receipt {
            var state = try await receipt()
            let deadline = ContinuousClock.now + .seconds(15)
            while !predicate(state), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                state = try await receipt()
            }
            XCTAssertTrue(predicate(state), "Expected the exact authorized playlist or playback event.")
            return state
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        let home = app.tabBars.buttons["Home"].firstMatch
        let options = app.buttons["home.options"].firstMatch
        let editor = app.navigationBars["Edit Home"].firstMatch
        let discovery = app.switches["home.playlists.discovery"].firstMatch
        let group = app.buttons["home.rows.group.playlists"].firstMatch
        let aggregate = app.switches["home.row.supplement:playlists"].firstMatch
        let manualID = "home-custom:8:playlist\(stock.manual.utf8.count):\(stock.manual)"
        func autoID(_ playlist: String) -> String { "home-discovered-playlist:\(playlist.lowercased())" }
        func row(_ playlist: String) -> XCUIElement { app.switches["home.row.\(autoID(playlist))"].firstMatch }
        func shelf(_ id: String) -> XCUIElement { app.staticTexts["catalog.shelf.heading.\(id)"].firstMatch }
        func card(_ item: String) -> XCUIElement { app.buttons["catalog.item.\(item)"].firstMatch }
        let manual = app.switches["home.row.\(manualID)"].firstMatch
        let selected = row(stock.selected)

        func focused(_ element: XCUIElement) -> Bool {
            guard element.exists else { return false }
            if element.hasFocus || element.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus) {
                return true
            }
            let identifier = element.identifier
            let cell = identifier.isEmpty ? app.cells[element.label].firstMatch :
                app.cells.containing(element.elementType, identifier: identifier).firstMatch
            return cell.exists && (cell.hasFocus || cell.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func reach(_ element: XCUIElement, _ direction: XCUIRemote.Button, moves: Int = 30) {
            for _ in 0..<moves {
                if focused(element) { break }
                remote.press(direction)
            }
            XCTAssertTrue(focused(element), app.debugDescription)
        }
        func waitForFocus(_ element: XCUIElement) async throws {
            let deadline = ContinuousClock.now + .seconds(6)
            while !focused(element) && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
            XCTAssertTrue(focused(element), app.debugDescription)
        }
        func openEditor() {
            reach(options, .down, moves: 12)
            remote.press(.select)
            let edit = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Edit Home")).firstMatch
            XCTAssertTrue(edit.waitForExistence(timeout: 8), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(editor.waitForExistence(timeout: 8), app.debugDescription)
        }
        func assertActiveShelves() {
            XCTAssertTrue(home.waitForExistence(timeout: 12))
            let manualMember = card(stock.manualMovie)
            reach(manualMember, .down, moves: 9)
            XCTAssertTrue(shelf(manualID).exists)
            reach(card(stock.targetMovie), .down, moves: 7)
            XCTAssertTrue(shelf(autoID(stock.selected)).exists)
            XCTAssertFalse(shelf(autoID(stock.manual)).exists)
            XCTAssertFalse(shelf(autoID(stock.privateID)).exists)
        }
        func exactDiscovery(_ reads: [Receipt.Discovery], viewer: String, expected: [String]) {
            let scoped = reads.filter { $0.viewer == viewer }
            XCTAssertFalse(scoped.isEmpty)
            XCTAssertTrue(scoped.allSatisfy {
                $0.ids == expected && $0.status == 200 && $0.limit == 250 && $0.offset == 0 &&
                    $0.recursive == "true" && $0.sortBy == "SortName" && $0.sortOrder == "Ascending"
            })
        }

        XCTAssertTrue(home.waitForExistence(timeout: 12))
        _ = try await received { $0.playlistReads.contains { $0.playlist == stock.manual && $0.viewer == "active" } }
        let initial = try await receipt()
        XCTAssertTrue(initial.playlistDiscovery.isEmpty, "The default Off gate must send no playlist discovery request.")
        XCTAssertTrue(initial.playlistReads.allSatisfy { $0.playlist == stock.manual && $0.scoped && $0.status == 200 })
        openEditor()
        XCTAssertTrue(discovery.waitForExistence(timeout: 6), "Edit Home needs the ordinary Display Playlists Rows opt-in.")
        XCTAssertEqual(discovery.value as? String, "0")
        XCTAssertFalse(selected.exists)
        reach(discovery, .down)
        remote.press(.select)
        let listed = try await received { !$0.playlistDiscovery.isEmpty }
        XCTAssertEqual(listed.playlistDiscovery.count, 1)
        exactDiscovery(listed.playlistDiscovery, viewer: "active", expected: stock.activeIDs)
        XCTAssertTrue(listed.playlistReads.allSatisfy { $0.playlist == stock.manual })
        XCTAssertEqual(discovery.value as? String, "1")
        XCTAssertFalse(selected.exists)
        reach(group, .up)
        remote.press(.select)
        XCTAssertTrue(selected.waitForExistence(timeout: 8))
        XCTAssertEqual(selected.value as? String, "0")
        XCTAssertEqual(row(stock.publicID).value as? String, "0")
        XCTAssertEqual(row(stock.shared).value as? String, "0")
        XCTAssertEqual(aggregate.value as? String, "0")
        XCTAssertEqual(manual.value as? String, "1")
        XCTAssertFalse(row(stock.manual).exists)
        XCTAssertFalse(row(stock.privateID).exists)
        reach(selected, .down, moves: 8)
        remote.press(.select)
        _ = try await received { $0.playlistReads.contains { $0.playlist == stock.selected && $0.viewer == "active" } }
        try await waitForFocus(row(stock.publicID))
        remote.press(.menu)
        XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
        app.terminate()
        app.launch()
        assertActiveShelves()
        remote.press(.select)
        let details = app.staticTexts[stock.targetDetails].firstMatch
        let play = app.buttons["detail.play"].firstMatch
        XCTAssertTrue(details.waitForExistence(timeout: 8))
        XCTAssertEqual(play.label, "Resume")
        reach(play, .down, moves: 6)
        remote.press(.select)
        XCTAssertTrue(app.playerCloseControl.waitForExistence(timeout: 12))
        let playing = try await received {
            $0.transport.contains { $0.event == "progress" && ($0.position ?? 0) > stock.bookmarkTicks + 5_000_000 }
        }
        let start = try XCTUnwrap(playing.transport.first { $0.event == "start" })
        let session = try XCTUnwrap(start.session)
        XCTAssertEqual(start.source, stock.targetSource)
        XCTAssertEqual(start.position, stock.bookmarkTicks)
        remote.press(.menu)
        XCTAssertTrue(app.playerCloseControl.waitForNonExistence(timeout: 8))
        XCTAssertTrue(details.waitForExistence(timeout: 8))
        remote.press(.menu)
        XCTAssertTrue(details.waitForNonExistence(timeout: 8))
        try await waitForFocus(card(stock.targetMovie))
        let stopped = try await received { $0.transport.contains { $0.event == "stop" && $0.session == session } }
        XCTAssertEqual(stopped.transport.filter { ["negotiate", "start", "stop"].contains($0.event) }.map(\.event),
                       ["negotiate", "start", "stop"])
        XCTAssertTrue(stopped.transport.allSatisfy {
            $0.item == stock.targetMovie && (200..<300).contains($0.status) && $0.authorized
        })

        let settings = app.tabBars.buttons["Settings"].firstMatch
        let switchProfile = app.buttons["Switch or Add Account"].firstMatch
        let peer = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", stock.peerName)).firstMatch
        for _ in 0..<9 {
            if focused(home) || focused(settings) { break }
            remote.press(.up)
        }
        reach(settings, .right, moves: 5)
        if !switchProfile.waitForExistence(timeout: 2) { remote.press(.select) }
        for _ in 0..<8 {
            if focused(switchProfile) { break }
            remote.press(.up)
        }
        reach(switchProfile, .down, moves: 8)
        remote.press(.select)
        XCTAssertTrue(peer.waitForExistence(timeout: 8))
        reach(peer, .down, moves: 5)
        remote.press(.select)
        XCTAssertTrue(home.waitForExistence(timeout: 12))
        openEditor()
        XCTAssertEqual(discovery.value as? String, "0")
        let secondDefault = try await receipt()
        XCTAssertFalse(secondDefault.playlistDiscovery.contains { $0.viewer == "peer" })
        reach(discovery, .down)
        remote.press(.select)
        let peerListed = try await received { $0.playlistDiscovery.contains { $0.viewer == "peer" } }
        exactDiscovery(peerListed.playlistDiscovery, viewer: "active", expected: stock.activeIDs)
        exactDiscovery(peerListed.playlistDiscovery, viewer: "peer", expected: stock.peerIDs)
        reach(group, .up)
        remote.press(.select)
        XCTAssertTrue(row(stock.privateID).waitForExistence(timeout: 8))
        XCTAssertEqual(row(stock.privateID).value as? String, "0")
        XCTAssertFalse(row(stock.selected).exists || row(stock.manual).exists)
        XCTAssertTrue(peerListed.playlistReads.contains { $0.playlist == stock.selected && $0.viewer == "active" })
        XCTAssertTrue(peerListed.playlistReads.allSatisfy {
            $0.viewer == "active" && [stock.selected, stock.manual].contains($0.playlist) &&
                $0.resource == "Items" && $0.scoped && $0.status == 200
        })
        XCTAssertTrue(peerListed.unexpectedWrites.isEmpty)
    }

    @MainActor
    func testStockJellyfinAggregatePlaylistSortKeepsExactFocusAndViewer() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_TV_HIDDEN_PAGING_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let key = environment["MOONFIN_TV_HIDDEN_PAGING_KEY"],
              let fixture = environment["MOONFIN_TV_HIDDEN_PAGING_STOCK"] else {
            throw XCTSkip("Run with the ordinary stock Jellyfin aggregate playlist-sorting fixture.")
        }
        struct Stock: Decodable {
            struct Playlists: Decodable {
                struct Aggregate: Decodable {
                    let alpha: [String]
                    let dateAscending: [String]
                    let dateDescending: [String]
                    let peerAlpha: [String]
                    let collection: String
                    let titles: [String: String]
                    let members: [String: [String]]
                }
                let aggregateSort: Aggregate
                let manual: String
                let selected: String
                let shared: String
                let privateID: String
                let manualMovie: String
                let targetMovie: String
                let peerName: String
            }
            let editPlaylists: Playlists
            let rawResume: [Movie]
            struct Movie: Decodable {
                let id: String
                let title: String
            }
        }
        struct Receipt: Decodable {
            struct ListRead: Decodable {
                let viewer: String
                let status: Int
                let limit: Int
                let offset: Int
                let recursive: String?
                let sortBy: String?
                let sortOrder: String?
                let ids: [String]
            }
            struct MemberRead: Decodable {
                let playlist: String
                let viewer: String
                let status: Int
                let limit: Int
                let scoped: Bool
                let resource: String
            }
            struct ParentRead: Decodable {
                let playlist: String
                let viewer: String
                let status: Int
                let sortBy: String?
                let sortOrder: String?
            }
            struct CollectionRead: Decodable {
                let collection: String?
                let viewer: String
                let status: Int
                let limit: Int
                let sortBy: String?
                let sortOrder: String?
            }
            struct Detail: Decodable { let item: String; let authorized: Bool; let status: Int }
            struct UnusedEvent: Decodable {}
            let playlistDiscovery: [ListRead]
            let playlistReads: [MemberRead]
            let playlistParentReads: [ParentRead]
            let collections: [CollectionRead]
            let details: [Detail]
            let transport: [UnusedEvent]
            let unexpectedWrites: [UnusedEvent]
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(fixture.utf8))
        let playlists = stock.editPlaylists
        let expected = playlists.aggregateSort
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func received(_ predicate: (Receipt) -> Bool) async throws -> Receipt {
            var state = try await receipt()
            let deadline = ContinuousClock.now + .seconds(15)
            while !predicate(state), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                state = try await receipt()
            }
            XCTAssertTrue(predicate(state), "Expected the exact authenticated stock aggregate or detail read.")
            return state
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        let home = app.tabBars.buttons["Home"].firstMatch
        let options = app.buttons["home.options"].firstMatch
        let editor = app.navigationBars["Edit Home"].firstMatch
        let field = app.buttons["home.playlists.sort"].firstMatch
        let direction = app.buttons["home.playlists.sort-order"].firstMatch
        let collectionSort = app.buttons["home.collections.sort"].firstMatch
        let aggregate = app.staticTexts["catalog.shelf.heading.supplement:playlists"].firstMatch
        let manualID = "home-custom:8:playlist\(playlists.manual.utf8.count):\(playlists.manual)"
        let discoveredID = "home-discovered-playlist:\(playlists.selected.lowercased())"
        let manual = app.staticTexts["catalog.shelf.heading.\(manualID)"].firstMatch
        let discovered = app.staticTexts["catalog.shelf.heading.\(discoveredID)"].firstMatch

        func card(_ id: String) -> XCUIElement { app.buttons["catalog.item.\(id)"].firstMatch }
        func focused(_ element: XCUIElement) -> Bool {
            guard element.exists else { return false }
            if element.hasFocus || element.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus) {
                return true
            }
            let identifier = element.identifier
            let cell = identifier.isEmpty ? app.cells[element.label].firstMatch :
                app.cells.containing(element.elementType, identifier: identifier).firstMatch
            return cell.exists && (cell.hasFocus || cell.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func reach(_ element: XCUIElement, using direction: XCUIRemote.Button, moves: Int = 34) {
            for _ in 0..<moves {
                if focused(element) { break }
                remote.press(direction)
            }
            XCTAssertTrue(focused(element), app.debugDescription)
        }
        func waitForFocus(_ element: XCUIElement) async throws {
            let deadline = ContinuousClock.now + .seconds(6)
            while !focused(element), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
            XCTAssertTrue(focused(element), app.debugDescription)
        }
        func assertOrder(_ order: [String], using direction: XCUIRemote.Button = .down) {
            XCTAssertTrue(home.waitForExistence(timeout: 12))
            for _ in 0..<8 {
                if aggregate.exists && order.allSatisfy({ card($0).exists }) { break }
                remote.press(direction)
            }
            XCTAssertTrue(aggregate.exists, app.debugDescription)
            let cards = order.map(card)
            XCTAssertTrue(cards.allSatisfy(\.exists), app.debugDescription)
            XCTAssertEqual(cards.map(\.label), order.compactMap { expected.titles[$0] })
            let centers = cards.map { $0.frame.midX }
            XCTAssertEqual(centers, centers.sorted(), "The aggregate shelf must render the scoped stock order.")
            XCTAssertEqual(Set(centers).count, order.count)
        }
        func openEditor() {
            reach(options, using: .down, moves: 12)
            remote.press(.select)
            let edit = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Edit Home")).firstMatch
            XCTAssertTrue(edit.waitForExistence(timeout: 8))
            remote.press(.select)
            XCTAssertTrue(editor.waitForExistence(timeout: 8))
        }
        func leaveEditor() {
            remote.press(.menu)
            XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
        }
        func select(_ label: String, from picker: XCUIElement, title: String) async throws {
            reach(picker, using: .down)
            remote.press(.select)
            let choices = app.navigationBars[title].firstMatch
            XCTAssertTrue(choices.waitForExistence(timeout: 8))
            let option = app.buttons[label].firstMatch
            XCTAssertTrue(option.waitForExistence(timeout: 8))
            reach(option, using: .down, moves: 8)
            remote.press(.select)
            XCTAssertTrue(choices.waitForNonExistence(timeout: 8))
            try await waitForFocus(picker)
        }
        func aggregateRead(_ read: Receipt, viewer: String, order: [String], field: String, direction: String) -> Bool {
            let authorizedIDs = Set(order)
            return read.playlistDiscovery.contains {
                $0.viewer == viewer && $0.recursive == "true" && $0.status == 200 && $0.limit == 18 && $0.offset == 0
                    && $0.sortBy == field && $0.sortOrder == direction && Set($0.ids) == authorizedIDs
            }
        }

        assertOrder(expected.alpha)
        let before = try await received { read in
            read.collections.contains { $0.collection == nil && $0.viewer == "active" && $0.limit == 18 && $0.status == 200 }
                && read.playlistReads.contains { $0.playlist == playlists.manual && $0.viewer == "active" }
        }
        XCTAssertFalse(card(playlists.privateID).exists)
        openEditor()
        XCTAssertTrue(collectionSort.label.contains("Playlist Order"), collectionSort.debugDescription)
        try await select("Date Added", from: field, title: "Playlist Row Sorting")
        let ascending = try await received {
            aggregateRead($0, viewer: "active", order: expected.dateAscending, field: "DateCreated,SortName", direction: "Ascending")
                && $0.playlistParentReads.contains {
                    $0.playlist == playlists.selected && $0.viewer == "active" && $0.status == 200
                        && $0.sortBy == "DateCreated,SortName" && $0.sortOrder == "Ascending"
                }
        }
        XCTAssertEqual(ascending.collections.count, before.collections.count)
        XCTAssertEqual(ascending.playlistReads.filter { $0.playlist == playlists.manual }.count,
                       before.playlistReads.filter { $0.playlist == playlists.manual }.count)
        leaveEditor()
        assertOrder(expected.dateAscending, using: .up)
        openEditor()
        try await select("Descending", from: direction, title: "Sort Order")
        let descending = try await received {
            aggregateRead($0, viewer: "active", order: expected.dateDescending, field: "DateCreated,SortName", direction: "Descending")
                && $0.playlistParentReads.contains {
                    $0.playlist == playlists.selected && $0.viewer == "active" && $0.status == 200
                        && $0.sortBy == "DateCreated,SortName" && $0.sortOrder == "Descending"
                }
        }
        XCTAssertEqual(descending.collections.count, before.collections.count)
        leaveEditor()
        assertOrder(expected.dateDescending, using: .up)
        app.terminate()
        app.launch()
        assertOrder(expected.dateDescending)

        let selected = try XCTUnwrap(expected.dateDescending.first)
        XCTAssertEqual(selected, playlists.shared)
        let selectedCard = card(selected)
        reach(selectedCard, using: .down, moves: 8)
        remote.press(.select)
        let details = app.navigationBars["Details"].firstMatch
        XCTAssertTrue(details.waitForExistence(timeout: 8))
        let memberID = try XCTUnwrap(expected.members[selected]?.first)
        let member = try XCTUnwrap(stock.rawResume.first { $0.id == memberID }?.title)
        XCTAssertTrue(app.buttons[member].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        let entered = try await received {
            $0.details.contains { $0.item == selected && $0.authorized && $0.status == 200 }
                && $0.playlistReads.contains {
                    $0.playlist == selected && $0.viewer == "active" && $0.resource == "Items" && $0.scoped && $0.status == 200
                }
        }
        XCTAssertTrue(entered.transport.isEmpty)
        remote.press(.menu)
        XCTAssertTrue(details.waitForNonExistence(timeout: 8))
        try await waitForFocus(selectedCard)
        assertOrder(expected.dateDescending)
        reach(card(playlists.manualMovie), using: .down, moves: 8)
        XCTAssertTrue(manual.exists)
        let discoveredMember = card(playlists.targetMovie)
        for _ in 0..<8 {
            if discovered.exists && discoveredMember.exists { break }
            remote.press(.down)
        }
        XCTAssertTrue(discovered.exists && discoveredMember.exists, app.debugDescription)
        let active = try await receipt()
        XCTAssertTrue(active.collections.allSatisfy {
            $0.collection == nil && $0.viewer == "active" && $0.limit == 18
                && $0.sortBy == "SortName" && $0.sortOrder == "Ascending" && $0.status == 200
        })
        XCTAssertTrue(active.playlistDiscovery.filter { $0.limit == 250 }.allSatisfy {
            $0.sortBy == "SortName" && $0.sortOrder == "Ascending" && $0.viewer == "active"
        })

        let settings = app.tabBars.buttons["Settings"].firstMatch
        let switchProfile = app.buttons["Switch or Add Account"].firstMatch
        let peer = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", playlists.peerName)).firstMatch
        for _ in 0..<9 {
            if focused(home) || focused(settings) { break }
            remote.press(.up)
        }
        reach(settings, using: .right, moves: 5)
        if !switchProfile.waitForExistence(timeout: 2) { remote.press(.select) }
        for _ in 0..<8 {
            if focused(switchProfile) { break }
            remote.press(.up)
        }
        reach(switchProfile, using: .down, moves: 8)
        remote.press(.select)
        XCTAssertTrue(peer.waitForExistence(timeout: 8))
        reach(peer, using: .down, moves: 5)
        remote.press(.select)
        _ = try await received {
            aggregateRead($0, viewer: "peer", order: expected.peerAlpha, field: "SortName", direction: "Ascending")
        }
        assertOrder(expected.peerAlpha)
        XCTAssertFalse(card(playlists.manual).exists || card(playlists.selected).exists)
        for _ in 0..<15 {
            if focused(options) { break }
            let needsLeft = expected.peerAlpha.dropFirst().contains { card($0).hasFocus }
            remote.press(needsLeft ? .left : .down)
        }
        openEditor()
        reach(field, using: .down)
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        XCTAssertTrue(field.label.contains("Playlist Order"), field.debugDescription)
        XCTAssertTrue(direction.label.contains("Ascending"), direction.debugDescription)
        XCTAssertEqual(app.switches["home.playlists.discovery"].firstMatch.value as? String, "0")
        let final = try await receipt()
        XCTAssertTrue(final.playlistDiscovery.filter { $0.viewer == "peer" }.allSatisfy { $0.limit == 18 })
        XCTAssertTrue(final.playlistReads.allSatisfy {
            $0.viewer == "active" && $0.resource == "Items" && $0.status == 200 && $0.scoped
                && [playlists.manual, playlists.selected, playlists.shared].contains($0.playlist)
        })
        XCTAssertTrue(final.playlistParentReads.allSatisfy {
            $0.playlist == playlists.selected && $0.viewer == "active" && $0.status == 200
        })
        XCTAssertTrue(final.transport.isEmpty && final.unexpectedWrites.isEmpty)
    }

    @MainActor
    func testStockJellyfinDiscoveredPlaylistSortPreservesStoredOccurrencesAndExactBack() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_TV_HIDDEN_PAGING_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let key = environment["MOONFIN_TV_HIDDEN_PAGING_KEY"],
              let fixture = environment["MOONFIN_TV_HIDDEN_PAGING_STOCK"] else {
            throw XCTSkip("Run with the signed stock Jellyfin playlist member ordering fixture.")
        }
        struct Stock: Decodable {
            struct Playlists: Decodable {
                struct Ordering: Decodable {
                    let defaultOrder: [String]
                    let descendingOrder: [String]
                    let repeatedID: String
                }
                let ordering: Ordering
                let manual: String
                let selected: String
                let manualMovie: String
                let targetMovie: String
                let targetSource: String
                let targetDetails: String
                let bookmarkTicks: Int64
                let peerName: String
            }
            let editPlaylists: Playlists
        }
        struct Receipt: Decodable {
            struct Read: Decodable {
                let playlist: String
                let viewer: String
                let status: Int
                let limit: Int
                let scoped: Bool
                let resource: String
            }
            struct ParentRead: Decodable {
                let playlist: String
                let viewer: String
                let status: Int
                let limit: Int
                let recursive: String
                let sortBy: String?
                let sortOrder: String?
            }
            struct Event: Decodable {
                let event: String
                let item: String
                let source: String?
                let session: String?
                let position: Int64?
                let status: Int
                let authorized: Bool
            }
            struct Write: Decodable {}
            let playlistReads: [Read]
            let playlistParentReads: [ParentRead]
            let transport: [Event]
            let unexpectedWrites: [Write]
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(fixture.utf8)).editPlaylists
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func received(_ predicate: (Receipt) -> Bool) async throws -> Receipt {
            var state = try await receipt()
            let deadline = ContinuousClock.now + .seconds(15)
            while !predicate(state), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                state = try await receipt()
            }
            XCTAssertTrue(predicate(state), "Expected the exact authenticated playlist read or playback event.")
            return state
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        let home = app.tabBars.buttons["Home"].firstMatch
        let options = app.buttons["home.options"].firstMatch
        let editor = app.navigationBars["Edit Home"].firstMatch
        let sort = app.buttons["home.playlists.sort"].firstMatch
        let direction = app.buttons["home.playlists.sort-order"].firstMatch
        let manualID = "home-custom:8:playlist\(stock.manual.utf8.count):\(stock.manual)"
        let discoveredID = "home-discovered-playlist:\(stock.selected.lowercased())"
        let details = app.staticTexts[stock.targetDetails].firstMatch
        let play = app.buttons["detail.play"].firstMatch

        func cards(_ id: String) -> XCUIElementQuery { app.buttons.matching(identifier: "catalog.item.\(id)") }
        func card(_ id: String, occurrence: Int = 0) -> XCUIElement { cards(id).element(boundBy: occurrence) }
        func focused(_ element: XCUIElement) -> Bool {
            guard element.exists else { return false }
            if element.hasFocus || element.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus) {
                return true
            }
            let identifier = element.identifier
            let cell = identifier.isEmpty ? app.cells[element.label].firstMatch :
                app.cells.containing(element.elementType, identifier: identifier).firstMatch
            return cell.exists && (cell.hasFocus || cell.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func reach(_ element: XCUIElement, _ direction: XCUIRemote.Button, moves: Int = 30) {
            for _ in 0..<moves {
                if focused(element) { break }
                remote.press(direction)
            }
            XCTAssertTrue(focused(element), app.debugDescription)
        }
        func waitForFocus(_ element: XCUIElement) async throws {
            let deadline = ContinuousClock.now + .seconds(6)
            while !focused(element), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
            XCTAssertTrue(focused(element), app.debugDescription)
        }
        func openEditor() {
            reach(options, .down, moves: 12)
            remote.press(.select)
            let edit = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Edit Home")).firstMatch
            XCTAssertTrue(edit.waitForExistence(timeout: 8))
            remote.press(.select)
            XCTAssertTrue(editor.waitForExistence(timeout: 8))
        }
        func select(_ label: String, from picker: XCUIElement, title: String) async throws {
            reach(picker, .down)
            remote.press(.select)
            let choices = app.navigationBars[title].firstMatch
            XCTAssertTrue(choices.waitForExistence(timeout: 8))
            let option = app.buttons[label].firstMatch
            XCTAssertTrue(option.waitForExistence(timeout: 8))
            reach(option, .down, moves: 7)
            remote.press(.select)
            XCTAssertTrue(choices.waitForNonExistence(timeout: 8))
            try await waitForFocus(picker)
        }
        func shelf(_ id: String) -> XCUIElement { app.staticTexts["catalog.shelf.heading.\(id)"].firstMatch }
        func startPlaylist(at item: String) {
            XCTAssertTrue(home.waitForExistence(timeout: 12))
            reach(card(stock.manualMovie), .down, moves: 9)
            XCTAssertTrue(shelf(manualID).exists)
            reach(card(item), .down, moves: 7)
            XCTAssertTrue(shelf(discoveredID).exists)
        }

        startPlaylist(at: try XCTUnwrap(stock.ordering.defaultOrder.first))
        let initial = try await received { $0.playlistReads.contains { $0.playlist == stock.selected } }
        XCTAssertTrue(initial.playlistParentReads.isEmpty)
        let firstOccurrence = card(stock.targetMovie)
        let laterOccurrence = app.buttons["catalog.item.\(stock.targetMovie).occurrence.1"].firstMatch
        XCTAssertTrue(laterOccurrence.exists, "The default stock playlist shows both occurrences.")
        XCTAssertEqual(firstOccurrence.label, laterOccurrence.label)
        XCTAssertLessThan(firstOccurrence.frame.midX, laterOccurrence.frame.midX)
        XCTAssertTrue(firstOccurrence.hasFocus)
        for id in stock.ordering.defaultOrder.dropFirst().dropLast() {
            remote.press(.right)
            XCTAssertTrue(card(id).hasFocus)
        }
        remote.press(.right)
        try await waitForFocus(laterOccurrence)
        remote.press(.select)
        XCTAssertTrue(details.waitForExistence(timeout: 8))
        XCTAssertEqual(play.label, "Resume")
        reach(play, .down, moves: 6)
        remote.press(.select)
        XCTAssertTrue(app.playerCloseControl.waitForExistence(timeout: 12))
        let playing = try await received {
            $0.transport.contains { $0.event == "progress" && ($0.position ?? 0) > stock.bookmarkTicks + 5_000_000 }
        }
        let start = try XCTUnwrap(playing.transport.first { $0.event == "start" })
        let session = try XCTUnwrap(start.session)
        XCTAssertEqual(start.source, stock.targetSource)
        XCTAssertEqual(start.position, stock.bookmarkTicks)
        remote.press(.menu)
        XCTAssertTrue(app.playerCloseControl.waitForNonExistence(timeout: 8))
        XCTAssertTrue(details.waitForExistence(timeout: 8))
        remote.press(.menu)
        XCTAssertTrue(details.waitForNonExistence(timeout: 8))
        try await waitForFocus(laterOccurrence)
        XCTAssertFalse(firstOccurrence.hasFocus)
        let stopped = try await received { $0.transport.contains { $0.event == "stop" && $0.session == session } }
        XCTAssertEqual(stopped.transport.filter { ["negotiate", "start", "stop"].contains($0.event) }.map(\.event),
                       ["negotiate", "start", "stop"])
        XCTAssertTrue(stopped.transport.allSatisfy { $0.item == stock.targetMovie && $0.authorized && (200..<300).contains($0.status) })

        app.terminate()
        app.launch()
        XCTAssertTrue(home.waitForExistence(timeout: 12))
        openEditor()
        XCTAssertTrue(sort.waitForExistence(timeout: 8))
        XCTAssertTrue(sort.label.contains("Playlist Order"), sort.debugDescription)
        try await select("Name", from: sort, title: "Playlist Row Sorting")
        try await select("Descending", from: direction, title: "Sort Order")
        let sorted = try await received { state in
            state.playlistParentReads.contains {
                $0.playlist == stock.selected && $0.viewer == "active" && $0.status == 200 &&
                    $0.recursive == "false" && $0.sortBy == "SortName" && $0.sortOrder == "Descending" && $0.limit == 500
            }
        }
        XCTAssertTrue(sorted.playlistReads.contains { $0.playlist == stock.selected && $0.scoped && $0.limit == 500 })
        XCTAssertTrue(sorted.playlistReads.filter { $0.playlist == stock.manual }.allSatisfy { $0.limit == 0 && $0.scoped })
        remote.press(.menu)
        XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
        app.terminate()
        app.launch()
        startPlaylist(at: try XCTUnwrap(stock.ordering.descendingOrder.first))
        XCTAssertFalse(laterOccurrence.exists, "The explicit catalog order follows stock's unique results.")
        for id in stock.ordering.descendingOrder.dropFirst() {
            remote.press(.right)
            XCTAssertTrue(card(id).hasFocus)
        }

        let settings = app.tabBars.buttons["Settings"].firstMatch
        let switchProfile = app.buttons["Switch or Add Account"].firstMatch
        let peer = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", stock.peerName)).firstMatch
        for _ in 0..<9 {
            if focused(home) || focused(settings) { break }
            remote.press(.up)
        }
        reach(settings, .right, moves: 5)
        if !switchProfile.waitForExistence(timeout: 2) { remote.press(.select) }
        for _ in 0..<8 {
            if focused(switchProfile) { break }
            remote.press(.up)
        }
        reach(switchProfile, .down, moves: 8)
        remote.press(.select)
        XCTAssertTrue(peer.waitForExistence(timeout: 8))
        reach(peer, .down, moves: 5)
        remote.press(.select)
        XCTAssertTrue(home.waitForExistence(timeout: 12))
        openEditor()
        XCTAssertTrue(sort.waitForExistence(timeout: 8))
        XCTAssertTrue(sort.label.contains("Playlist Order"), sort.debugDescription)
        XCTAssertTrue(direction.label.contains("Ascending"), direction.debugDescription)
        let finished = try await receipt()
        XCTAssertTrue(finished.playlistParentReads.allSatisfy {
            $0.playlist == stock.selected && $0.viewer == "active" && $0.status == 200 && $0.recursive == "false"
        })
        XCTAssertTrue(finished.playlistReads.allSatisfy {
            [stock.manual, stock.selected].contains($0.playlist) && $0.viewer == "active" &&
                $0.status == 200 && $0.scoped && $0.resource == "Items"
        })
        XCTAssertEqual(finished.transport.filter { $0.event == "stop" }.count, 1)
        XCTAssertTrue(finished.unexpectedWrites.isEmpty)
    }

    @MainActor
    func testStockJellyfinDiscoveredPlaylistShowsOnlyItsLinkedEpisodes() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_TV_HIDDEN_PAGING_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let key = environment["MOONFIN_TV_HIDDEN_PAGING_KEY"],
              let fixture = environment["MOONFIN_TV_HIDDEN_PAGING_STOCK"] else {
            throw XCTSkip("Run with the signed stock Jellyfin discovered playlist Episodes fixture.")
        }
        struct Stock: Decodable {
            struct Playlists: Decodable {
                struct Episodes: Decodable {
                    let series: String
                    let seriesName: String
                    let episode: String
                    let otherEpisode: String
                    let episodeSource: String
                    let episodeDetails: String
                    let bookmarkTicks: Int64
                    let dedicatedOrder: [String]
                    let dedicatedCollapsed: [String]
                    let sortedOrder: [String]
                    let sortedCollapsed: [String]
                }
                let episodes: Episodes
                let manual: String
                let selected: String
                let manualMovie: String
                let peerName: String
            }
            let editPlaylists: Playlists
        }
        struct Receipt: Decodable {
            struct Read: Decodable {
                let playlist: String
                let viewer: String
                let status: Int
                let limit: Int
                let scoped: Bool
                let resource: String
            }
            struct ParentRead: Decodable {
                let playlist: String
                let viewer: String
                let status: Int
                let limit: Int
                let recursive: String
                let sortBy: String?
                let sortOrder: String?
            }
            struct Detail: Decodable { let item: String; let status: Int; let authorized: Bool }
            struct EpisodeRead: Decodable { let limit: Int }
            struct Event: Decodable {
                let event: String
                let item: String
                let source: String?
                let session: String?
                let position: Int64?
                let status: Int
                let authorized: Bool
            }
            struct Write: Decodable {}
            let playlistReads: [Read]
            let playlistParentReads: [ParentRead]
            let details: [Detail]
            let seriesEpisodes: [EpisodeRead]
            let transport: [Event]
            let unexpectedWrites: [Write]
        }
        let playlist = try JSONDecoder().decode(Stock.self, from: Data(fixture.utf8)).editPlaylists
        let episodes = playlist.episodes
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func received(_ predicate: (Receipt) -> Bool) async throws -> Receipt {
            var state = try await receipt()
            let deadline = ContinuousClock.now + .seconds(15)
            while !predicate(state), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                state = try await receipt()
            }
            XCTAssertTrue(predicate(state), "Expected the exact scoped playlist, Details, or playback event.")
            return state
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        let home = app.tabBars.buttons["Home"].firstMatch
        let options = app.buttons["home.options"].firstMatch
        let editor = app.navigationBars["Edit Home"].firstMatch
        let episodeToggle = app.switches["home.playlists.show-episodes"].firstMatch
        let sort = app.buttons["home.playlists.sort"].firstMatch
        let direction = app.buttons["home.playlists.sort-order"].firstMatch
        let details = app.navigationBars["Details"].firstMatch
        let manualID = "home-custom:8:playlist\(playlist.manual.utf8.count):\(playlist.manual)"
        let discoveredID = "home-discovered-playlist:\(playlist.selected.lowercased())"

        func card(_ id: String, occurrence: Int = 0) -> XCUIElement {
            let identifier = "catalog.item.\(id)" + (occurrence == 0 ? "" : ".occurrence.\(occurrence)")
            return app.buttons[identifier].firstMatch
        }
        func shelf(_ id: String) -> XCUIElement { app.staticTexts["catalog.shelf.heading.\(id)"].firstMatch }
        func focused(_ element: XCUIElement) -> Bool {
            guard element.exists else { return false }
            if element.hasFocus || element.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus) {
                return true
            }
            let identifier = element.identifier
            let cell = identifier.isEmpty ? app.cells[element.label].firstMatch :
                app.cells.containing(element.elementType, identifier: identifier).firstMatch
            return cell.exists && (cell.hasFocus || cell.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func reach(_ element: XCUIElement, _ direction: XCUIRemote.Button, moves: Int = 34) {
            for _ in 0..<moves {
                if focused(element) { break }
                remote.press(direction)
            }
            XCTAssertTrue(focused(element), app.debugDescription)
        }
        func waitForFocus(_ element: XCUIElement) async throws {
            let deadline = ContinuousClock.now + .seconds(6)
            while !focused(element), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
            XCTAssertTrue(focused(element), app.debugDescription)
        }
        func openEditor() {
            XCTAssertTrue(home.waitForExistence(timeout: 12))
            reach(options, .down, moves: 14)
            remote.press(.select)
            let edit = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Edit Home")).firstMatch
            XCTAssertTrue(edit.waitForExistence(timeout: 8))
            remote.press(.select)
            XCTAssertTrue(editor.waitForExistence(timeout: 8))
        }
        func leaveEditor() {
            remote.press(.menu)
            XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
        }
        func restart() {
            app.terminate()
            app.launch()
            XCTAssertTrue(home.waitForExistence(timeout: 12))
        }
        func beginShelf(first id: String) {
            XCTAssertTrue(home.waitForExistence(timeout: 12))
            reach(card(playlist.manualMovie), .down, moves: 9)
            XCTAssertTrue(shelf(manualID).exists)
            reach(card(id), .down, moves: 7)
            XCTAssertTrue(shelf(discoveredID).exists)
        }
        func walk(_ order: [String]) async throws {
            beginShelf(first: try XCTUnwrap(order.first))
            var occurrences: [String: Int] = [:]
            for (index, id) in order.enumerated() {
                let count = occurrences[id, default: 0]
                if index != 0 { remote.press(.right) }
                try await waitForFocus(card(id, occurrence: count))
                occurrences[id] = count + 1
            }
        }
        func change(_ title: String, in picker: XCUIElement, navigationTitle: String) async throws {
            reach(picker, .down)
            remote.press(.select)
            let choices = app.navigationBars[navigationTitle].firstMatch
            XCTAssertTrue(choices.waitForExistence(timeout: 8))
            let choice = app.buttons[title].firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 8))
            reach(choice, .down, moves: 8)
            remote.press(.select)
            XCTAssertTrue(choices.waitForNonExistence(timeout: 8))
            try await waitForFocus(picker)
        }

        beginShelf(first: try XCTUnwrap(episodes.dedicatedCollapsed.first))
        let initial = try await received {
            $0.playlistReads.contains { $0.playlist == playlist.selected && $0.viewer == "active" && $0.limit == 500 }
        }
        XCTAssertTrue(initial.details.allSatisfy { $0.item != episodes.series })
        XCTAssertTrue(initial.seriesEpisodes.isEmpty && initial.playlistParentReads.isEmpty)
        XCTAssertTrue(card(episodes.series).exists, "The default playlist preview folds linked episodes into their Series.")
        XCTAssertEqual(card(episodes.series).label, episodes.seriesName)
        XCTAssertFalse(card(episodes.episode).exists || card(episodes.otherEpisode).exists)
        remote.press(.right)
        try await waitForFocus(card(episodes.series))
        remote.press(.select)
        _ = try await received {
            $0.details.contains { $0.item == episodes.series && $0.authorized && $0.status == 403 }
        }
        let denied = app.alerts["Media Details"].firstMatch
        XCTAssertTrue(denied.waitForExistence(timeout: 8))
        XCTAssertTrue(denied.buttons["OK"].exists)
        remote.press(.select)
        XCTAssertTrue(denied.waitForNonExistence(timeout: 8))
        XCTAssertTrue(details.exists)
        if environment["MOONFIN_TV_PLAYLIST_DENIED_BACK_ONLY"] == "1" {
            let detailControls = app.buttons.matching(NSPredicate(
                format: "identifier BEGINSWITH %@ OR identifier BEGINSWITH %@", "detail.", "catalog.item."
            ))
            for _ in 0..<8 {
                if detailControls.allElementsBoundByIndex.contains(where: \.hasFocus) { break }
                remote.press(.down)
            }
            XCTAssertTrue(detailControls.allElementsBoundByIndex.contains(where: \.hasFocus), app.debugDescription)
            remote.press(.menu)
            XCTAssertTrue(details.waitForNonExistence(timeout: 8), app.debugDescription)
            try await waitForFocus(card(episodes.series))
            let deniedBack = try await receipt()
            XCTAssertTrue(deniedBack.transport.isEmpty && deniedBack.seriesEpisodes.isEmpty)
            return
        }

        restart()
        openEditor()
        reach(episodeToggle, .down)
        XCTAssertEqual(episodeToggle.value as? String, "0")
        remote.press(.select)
        XCTAssertEqual(episodeToggle.value as? String, "1")
        try await waitForFocus(episodeToggle)
        leaveEditor()
        restart()
        try await walk(episodes.dedicatedOrder)
        XCTAssertFalse(card(episodes.series).exists)
        let laterEpisode = card(episodes.episode, occurrence: 1)
        remote.press(.left)
        try await waitForFocus(laterEpisode)
        let expanded = try await receipt()
        XCTAssertTrue(expanded.seriesEpisodes.isEmpty, "Showing the playlist's own episodes must make no Episodes lookup.")
        XCTAssertEqual(expanded.details.filter { $0.item == episodes.series }.count, 1)
        remote.press(.select)
        let synopsis = app.staticTexts[episodes.episodeDetails].firstMatch
        let resume = app.buttons["detail.play"].firstMatch
        XCTAssertTrue(synopsis.waitForExistence(timeout: 8))
        XCTAssertEqual(resume.label, "Resume")
        reach(resume, .down, moves: 6)
        remote.press(.select)
        XCTAssertTrue(app.playerCloseControl.waitForExistence(timeout: 12))
        let playing = try await received {
            $0.transport.contains { $0.event == "progress" && ($0.position ?? 0) > episodes.bookmarkTicks + 5_000_000 }
        }
        let start = try XCTUnwrap(playing.transport.first { $0.event == "start" })
        let session = try XCTUnwrap(start.session)
        XCTAssertEqual(start.source, episodes.episodeSource)
        XCTAssertEqual(start.position, episodes.bookmarkTicks)
        remote.press(.menu)
        XCTAssertTrue(app.playerCloseControl.waitForNonExistence(timeout: 8))
        XCTAssertTrue(synopsis.waitForExistence(timeout: 8))
        remote.press(.menu)
        XCTAssertTrue(details.waitForNonExistence(timeout: 8))
        try await waitForFocus(laterEpisode)
        XCTAssertFalse(card(episodes.episode).hasFocus)
        let stopped = try await received { $0.transport.contains { $0.event == "stop" && $0.session == session } }
        XCTAssertEqual(stopped.transport.filter { ["negotiate", "start", "stop"].contains($0.event) }.map(\.event),
                       ["negotiate", "start", "stop"])
        XCTAssertTrue(stopped.transport.allSatisfy {
            $0.item == episodes.episode && $0.authorized && (200..<300).contains($0.status)
        })

        restart()
        openEditor()
        try await change("Name", in: sort, navigationTitle: "Playlist Row Sorting")
        try await change("Descending", in: direction, navigationTitle: "Sort Order")
        _ = try await received {
            $0.playlistParentReads.contains {
                $0.playlist == playlist.selected && $0.viewer == "active" && $0.status == 200 &&
                    $0.limit == 500 && $0.recursive == "false" && $0.sortBy == "SortName" && $0.sortOrder == "Descending"
            }
        }
        leaveEditor()
        restart()
        try await walk(episodes.sortedOrder)
        XCTAssertFalse(card(episodes.series).exists || laterEpisode.exists)
        restart()
        openEditor()
        reach(episodeToggle, .down)
        XCTAssertEqual(episodeToggle.value as? String, "1")
        remote.press(.select)
        XCTAssertEqual(episodeToggle.value as? String, "0")
        leaveEditor()
        restart()
        try await walk(episodes.sortedCollapsed)
        XCTAssertFalse(card(episodes.episode).exists || card(episodes.otherEpisode).exists)
        let done = try await receipt()
        XCTAssertEqual(done.details.filter { $0.item == episodes.series }.count, 1)
        XCTAssertTrue(done.seriesEpisodes.allSatisfy { $0.limit != 100 })
        XCTAssertTrue(done.playlistReads.allSatisfy {
            [playlist.manual, playlist.selected].contains($0.playlist) && $0.viewer == "active" && $0.status == 200 && $0.scoped
        })
        XCTAssertTrue(done.playlistParentReads.allSatisfy { $0.playlist == playlist.selected && $0.viewer == "active" })
        XCTAssertEqual(done.transport.filter { $0.event == "stop" }.count, 1)
        XCTAssertTrue(done.unexpectedWrites.isEmpty)

        let settings = app.tabBars.buttons["Settings"].firstMatch
        let switchProfile = app.buttons["Switch or Add Account"].firstMatch
        let peer = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", playlist.peerName)).firstMatch
        for _ in 0..<9 {
            if focused(home) || focused(settings) { break }
            remote.press(.up)
        }
        reach(settings, .right, moves: 5)
        if !switchProfile.waitForExistence(timeout: 2) { remote.press(.select) }
        for _ in 0..<8 {
            if focused(switchProfile) { break }
            remote.press(.up)
        }
        reach(switchProfile, .down, moves: 8)
        remote.press(.select)
        XCTAssertTrue(peer.waitForExistence(timeout: 8))
        reach(peer, .down, moves: 5)
        remote.press(.select)
        XCTAssertTrue(home.waitForExistence(timeout: 12))
        openEditor()
        reach(episodeToggle, .down)
        XCTAssertEqual(episodeToggle.value as? String, "0")
        let peerState = try await receipt()
        XCTAssertTrue(peerState.playlistReads.allSatisfy { $0.viewer == "active" })
        XCTAssertTrue(peerState.playlistParentReads.allSatisfy { $0.viewer == "active" })
    }

    // Translate the pinned stock collection-member sort path without expanding a series into episodes.
    @MainActor
    func testStockJellyfinDiscoveredCollectionMemberOrderKeepsSeriesCollapsed() async throws {
        try await verifyStockJellyfinDiscoveredCollectionMembers(showEpisodes: false)
    }

    @MainActor
    func testStockJellyfinDiscoveredCollectionShowsIndividualEpisodes() async throws {
        try await verifyStockJellyfinDiscoveredCollectionMembers(showEpisodes: true)
    }

    @MainActor
    private func verifyStockJellyfinDiscoveredCollectionMembers(showEpisodes: Bool) async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_TV_HIDDEN_PAGING_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let key = environment["MOONFIN_TV_HIDDEN_PAGING_KEY"],
              let fixture = environment["MOONFIN_TV_HIDDEN_PAGING_STOCK"] else {
            throw XCTSkip("Run with the ordinary stock Jellyfin discovered collection member fixture.")
        }
        struct Stock: Decodable {
            struct Collection: Decodable {
                let retained: String
                let added: String
                let targetMovie: String
                let targetDetails: String
                let targetSource: String
                let bookmarkTicks: Int64
            }
            struct Members: Decodable {
                struct Expansion: Decodable {
                    let episodeOrder: [String]
                    let ordinaryEpisode: String
                    let episodeSource: String
                    let episodeDetails: String
                    let bookmarkTicks: Int64
                    let expandedOrder: [String]
                }
                let expansion: Expansion?
                let series: String
                let episode: String
                let defaultOrder: [String]
                let reverseNameOrder: [String]
                let manualOrder: [String]
            }
            let editCollection: Collection
            let collectionMembers: Members
        }
        struct Receipt: Decodable {
            struct Read: Decodable {
                let collection: String?
                let status: Int
                let viewer: String
                let limit: Int
                let recursive: String?
                let sortBy: String?
                let sortOrder: String?
            }
            struct Detail: Decodable { let item: String; let status: Int; let authorized: Bool }
            struct Event: Decodable {
                let event: String
                let item: String
                let source: String?
                let session: String?
                let position: Int64?
                let status: Int
                let authorized: Bool
            }
            struct OnlyCount: Decodable {}
            let collections: [Read]
            let details: [Detail]
            struct EpisodeRead: Decodable {
                let authorized: Bool
                let status: Int
                let limit: Int
                let viewer: String
            }
            let seriesEpisodes: [EpisodeRead]
            let transport: [Event]
            let unexpectedWrites: [OnlyCount]
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(fixture.utf8))
        let collection = stock.editCollection
        let members = stock.collectionMembers
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func received(_ condition: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(15)
            var result = try await receipt()
            while !condition(result), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                result = try await receipt()
            }
            XCTAssertTrue(condition(result), "Expected a scoped stock Jellyfin collection read or playback event.")
            return result
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        let home = app.tabBars.buttons["Home"].firstMatch
        let options = app.buttons["home.options"].firstMatch
        let editor = app.navigationBars["Edit Home"].firstMatch
        let field = app.buttons["home.collections.sort"].firstMatch
        let direction = app.buttons["home.collections.sort-order"].firstMatch
        let expansionToggle = app.switches["home.collections.show-episodes"].firstMatch
        let manualID = "home-custom:10:collection\(collection.retained.utf8.count):\(collection.retained)"
        let foundID = "home-discovered-collection:\(collection.added.lowercased())"
        let manual = app.staticTexts["catalog.shelf.heading.\(manualID)"].firstMatch
        let automatic = app.staticTexts["catalog.shelf.heading.\(foundID)"].firstMatch

        func card(_ id: String) -> XCUIElement { app.buttons["catalog.item.\(id)"].firstMatch }
        func focused(_ element: XCUIElement) -> Bool {
            guard element.exists else { return false }
            if element.hasFocus || element.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus) {
                return true
            }
            let identifier = element.identifier
            let cell = identifier.isEmpty ? app.cells[element.label].firstMatch :
                app.cells.containing(element.elementType, identifier: identifier).firstMatch
            return cell.exists && (cell.hasFocus || cell.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func reach(_ element: XCUIElement, using direction: XCUIRemote.Button, moves: Int = 29) {
            for _ in 0..<moves {
                if focused(element) { break }
                remote.press(direction)
            }
            XCTAssertTrue(focused(element), app.debugDescription)
        }
        func waitForFocus(_ element: XCUIElement) async throws {
            let deadline = ContinuousClock.now + .seconds(6)
            while !focused(element), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
            XCTAssertTrue(focused(element), app.debugDescription)
        }
        func assertOrder(_ ordered: [String], in heading: XCUIElement, using direction: XCUIRemote.Button = .down) {
            for _ in 0..<8 {
                if heading.exists && ordered.allSatisfy({ card($0).exists }) { break }
                remote.press(direction)
            }
            XCTAssertTrue(heading.exists, app.debugDescription)
            let cards = ordered.map(card)
            XCTAssertTrue(cards.allSatisfy(\.exists), app.debugDescription)
            XCTAssertTrue(cards.allSatisfy { $0.frame.minY >= heading.frame.minY })
            let centers = cards.map { $0.frame.midX }
            XCTAssertEqual(centers, centers.sorted(), "The Home rail must show the stock member order.")
            XCTAssertEqual(Set(centers).count, ordered.count)
        }
        func openEditor() {
            reach(options, using: .down, moves: 12)
            remote.press(.select)
            let edit = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Edit Home")).firstMatch
            XCTAssertTrue(edit.waitForExistence(timeout: 8), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(editor.waitForExistence(timeout: 8), app.debugDescription)
        }
        func select(_ label: String, from picker: XCUIElement, choices title: String) async throws {
            reach(picker, using: .down)
            remote.press(.select)
            let choices = app.navigationBars[title].firstMatch
            XCTAssertTrue(choices.waitForExistence(timeout: 8), app.debugDescription)
            let option = app.buttons[label].firstMatch
            XCTAssertTrue(option.waitForExistence(timeout: 8), app.debugDescription)
            reach(option, using: .down, moves: 7)
            remote.press(.select)
            XCTAssertTrue(choices.waitForNonExistence(timeout: 8), app.debugDescription)
            try await waitForFocus(picker)
        }
        func focusFirstMember(_ id: String) {
            let item = card(id)
            for _ in 0..<8 {
                if focused(item) || focused(home) { break }
                remote.press(.up)
            }
            if !focused(item) { reach(item, using: .down, moves: 9) }
        }

        XCTAssertTrue(home.waitForExistence(timeout: 12), app.debugDescription)
        assertOrder(members.manualOrder, in: manual)
        if !showEpisodes {
            assertOrder(members.defaultOrder, in: automatic)
        }
        let initial = try await receipt()
        XCTAssertTrue(initial.seriesEpisodes.isEmpty)
        XCTAssertFalse(members.defaultOrder.contains(members.episode))
        XCTAssertFalse(initial.collections.contains { $0.collection == nil && $0.limit == 18 })
        if showEpisodes {
            let expansion = try XCTUnwrap(members.expansion)
            assertOrder(members.defaultOrder, in: automatic)
            XCTAssertFalse(card(members.episode).exists)
            XCTAssertTrue(members.defaultOrder.contains(expansion.ordinaryEpisode))
            openEditor()
            XCTAssertTrue(expansionToggle.waitForExistence(timeout: 5), "Edit Home must offer Show Individual Episodes.")
            reach(expansionToggle, using: .down)
            XCTAssertEqual(expansionToggle.value as? String, "0")
            remote.press(.select)
            XCTAssertEqual(expansionToggle.value as? String, "1")
            try await waitForFocus(expansionToggle)
            let expanded = try await received {
                $0.seriesEpisodes.contains { $0.viewer == "active" && $0.authorized && $0.status == 200 && $0.limit == 100 }
            }
            XCTAssertTrue(expanded.seriesEpisodes.allSatisfy { $0.authorized && $0.limit == 100 && $0.status == 200 })
            XCTAssertTrue(expanded.collections.filter { $0.collection == collection.retained }.allSatisfy {
                $0.sortBy == nil && $0.sortOrder == nil
            })
            XCTAssertFalse(expanded.collections.contains { $0.collection == nil && $0.limit == 18 })
            remote.press(.menu)
            XCTAssertTrue(editor.waitForNonExistence(timeout: 8), app.debugDescription)
            app.terminate()
            app.launch()
            XCTAssertTrue(home.waitForExistence(timeout: 12), app.debugDescription)
            assertOrder(members.manualOrder, in: manual)

            func traverse(_ order: [String]) throws {
                focusFirstMember(try XCTUnwrap(order.first))
                XCTAssertTrue(automatic.exists, app.debugDescription)
                for (index, id) in order.enumerated() {
                    if index > 0 { remote.press(.right) }
                    XCTAssertTrue(focused(card(id)), app.debugDescription)
                }
            }
            try traverse(expansion.expandedOrder)
            XCTAssertFalse(card(members.series).exists)
            let episodeOffset = try XCTUnwrap(expansion.expandedOrder.firstIndex(of: members.episode))
            for _ in (episodeOffset + 1)..<expansion.expandedOrder.count { remote.press(.left) }
            XCTAssertTrue(focused(card(members.episode)), app.debugDescription)
            remote.press(.select)
            let details = app.navigationBars["Details"].firstMatch
            let synopsis = app.staticTexts[expansion.episodeDetails].firstMatch
            let resume = app.buttons["detail.play"].firstMatch
            XCTAssertTrue(synopsis.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(resume.label, "Resume")
            reach(resume, using: .down, moves: 6)
            remote.press(.select)
            XCTAssertTrue(app.playerCloseControl.waitForExistence(timeout: 12), app.debugDescription)
            let playing = try await received {
                $0.transport.contains { $0.event == "progress" && ($0.position ?? 0) > expansion.bookmarkTicks + 5_000_000 }
            }
            let start = try XCTUnwrap(playing.transport.first { $0.event == "start" })
            let session = try XCTUnwrap(start.session)
            XCTAssertEqual(start.source, expansion.episodeSource)
            XCTAssertEqual(start.position, expansion.bookmarkTicks)
            remote.press(.menu)
            XCTAssertTrue(app.playerCloseControl.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(synopsis.waitForExistence(timeout: 8), app.debugDescription)
            remote.press(.menu)
            XCTAssertTrue(details.waitForNonExistence(timeout: 8), app.debugDescription)
            try await waitForFocus(card(members.episode))
            let stopped = try await received { $0.transport.contains { $0.event == "stop" && $0.session == session } }
            XCTAssertEqual(stopped.transport.filter { ["negotiate", "start", "stop"].contains($0.event) }.map(\.event),
                           ["negotiate", "start", "stop"])
            XCTAssertTrue(stopped.transport.allSatisfy {
                $0.item == members.episode && $0.authorized && (200..<300).contains($0.status)
            })
            XCTAssertTrue(stopped.details.contains { $0.item == members.episode && $0.authorized && $0.status == 200 })
            XCTAssertTrue(stopped.unexpectedWrites.isEmpty)
            app.terminate()
            app.launch()
            XCTAssertTrue(home.waitForExistence(timeout: 12), app.debugDescription)
            openEditor()
            reach(expansionToggle, using: .down)
            XCTAssertEqual(expansionToggle.value as? String, "1")
            remote.press(.select)
            XCTAssertEqual(expansionToggle.value as? String, "0")
            remote.press(.menu)
            XCTAssertTrue(editor.waitForNonExistence(timeout: 8), app.debugDescription)
            try traverse(members.defaultOrder)
            XCTAssertFalse(card(members.episode).exists)
            let collapsed = try await receipt()
            XCTAssertFalse(collapsed.seriesEpisodes.contains { $0.status != 200 || $0.viewer != "active" })
            var denial = URLRequest(url: address.appending(path: "fixture/deny-collection-episodes"))
            denial.httpMethod = "POST"
            denial.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (_, denialResponse) = try await URLSession.shared.data(for: denial)
            XCTAssertEqual((denialResponse as? HTTPURLResponse)?.statusCode, 204)
            app.terminate()
            app.launch()
            XCTAssertTrue(home.waitForExistence(timeout: 12), app.debugDescription)
            openEditor()
            reach(expansionToggle, using: .down)
            XCTAssertEqual(expansionToggle.value as? String, "0")
            remote.press(.select)
            XCTAssertEqual(expansionToggle.value as? String, "1")
            let denied = try await received {
                $0.seriesEpisodes.contains { $0.authorized && $0.limit == 100 && $0.status == 403 }
            }
            XCTAssertTrue(denied.seriesEpisodes.allSatisfy { $0.viewer == "active" && $0.authorized })
            XCTAssertEqual(denied.transport.filter { $0.event == "stop" }.count, 1)
            XCTAssertTrue(denied.unexpectedWrites.isEmpty)
            remote.press(.menu)
            XCTAssertTrue(editor.waitForNonExistence(timeout: 8), app.debugDescription)
            try traverse(members.defaultOrder)
            XCTAssertFalse(card(members.episode).exists)
            return
        }
        openEditor()
        try await select("Name", from: field, choices: "Collections Row Sorting")
        try await select("Descending", from: direction, choices: "Sort Order")
        let sorted = try await received { state in
            state.collections.contains {
                $0.viewer == "active" && $0.collection == collection.added && $0.sortBy == "SortName" &&
                    $0.sortOrder == "Descending" && $0.recursive == "false" && $0.limit == 18 && $0.status == 200
            }
        }
        XCTAssertTrue(sorted.seriesEpisodes.isEmpty, "A collapsed discovered series must not fetch its episodes.")
        XCTAssertTrue(sorted.collections.filter { $0.collection == collection.retained }.allSatisfy { $0.sortBy == nil && $0.sortOrder == nil })
        XCTAssertTrue(sorted.collections.filter { $0.collection == nil }.allSatisfy {
            $0.limit == 250 && $0.sortBy == "SortName" && $0.sortOrder == "Ascending"
        })
        remote.press(.menu)
        XCTAssertTrue(editor.waitForNonExistence(timeout: 8), app.debugDescription)
        assertOrder(members.reverseNameOrder, in: automatic, using: .up)
        app.terminate()
        app.launch()
        XCTAssertTrue(home.waitForExistence(timeout: 12), app.debugDescription)
        assertOrder(members.manualOrder, in: manual)
        assertOrder(members.reverseNameOrder, in: automatic)

        let first = try XCTUnwrap(members.reverseNameOrder.first)
        focusFirstMember(first)
        let seriesPosition = try XCTUnwrap(members.reverseNameOrder.firstIndex(of: members.series))
        for _ in 0..<seriesPosition { remote.press(.right) }
        XCTAssertTrue(focused(card(members.series)), app.debugDescription)
        remote.press(.select)
        let details = app.navigationBars["Details"].firstMatch
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        _ = try await received { $0.details.contains { $0.item == members.series && $0.authorized && $0.status == 200 } }
        remote.press(.menu)
        XCTAssertTrue(details.waitForNonExistence(timeout: 8), app.debugDescription)
        try await waitForFocus(card(members.series))

        let moviePosition = try XCTUnwrap(members.reverseNameOrder.firstIndex(of: collection.targetMovie))
        for _ in moviePosition..<seriesPosition { remote.press(.left) }
        XCTAssertTrue(focused(card(collection.targetMovie)), app.debugDescription)
        remote.press(.select)
        let synopsis = app.staticTexts[collection.targetDetails].firstMatch
        let play = app.buttons["detail.play"].firstMatch
        XCTAssertTrue(synopsis.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(play.label, "Resume")
        reach(play, using: .down, moves: 6)
        remote.press(.select)
        XCTAssertTrue(app.playerCloseControl.waitForExistence(timeout: 12), app.debugDescription)
        let playing = try await received {
            $0.transport.contains { $0.event == "start" } &&
                $0.transport.contains { $0.event == "progress" && ($0.position ?? 0) > collection.bookmarkTicks + 5_000_000 }
        }
        let start = try XCTUnwrap(playing.transport.first { $0.event == "start" })
        let session = try XCTUnwrap(start.session)
        XCTAssertEqual(start.source, collection.targetSource)
        XCTAssertEqual(start.position, collection.bookmarkTicks)
        remote.press(.menu)
        XCTAssertTrue(app.playerCloseControl.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(synopsis.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(synopsis.waitForNonExistence(timeout: 8), app.debugDescription)
        try await waitForFocus(card(collection.targetMovie))
        let stopped = try await received { $0.transport.contains { $0.event == "stop" && $0.session == session } }
        XCTAssertEqual(stopped.transport.filter { ["negotiate", "start", "stop"].contains($0.event) }.map(\.event),
                       ["negotiate", "start", "stop"])
        XCTAssertTrue(stopped.transport.allSatisfy {
            $0.item == collection.targetMovie && $0.authorized && (200..<300).contains($0.status)
        })
        XCTAssertTrue(stopped.collections.allSatisfy { $0.viewer == "active" && $0.status == 200 })
        XCTAssertTrue(stopped.unexpectedWrites.isEmpty)
    }

    @MainActor
    func testStockJellyfinEditHomeMovesOneVisibleRowAcrossDisabledPinnedLibraries() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_TV_HIDDEN_PAGING_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let key = environment["MOONFIN_TV_HIDDEN_PAGING_KEY"],
              let fixture = environment["MOONFIN_TV_HIDDEN_PAGING_STOCK"] else {
            throw XCTSkip("Run with the ordinary stock Jellyfin Edit Home fixture.")
        }
        struct Stock: Decodable {
            struct Order: Decodable {
                let movieID: String
                let episodeID: String
                let movieDetails: String
                let source: String
                let ticks: Int64
            }
            let editOrder: Order
        }
        struct Receipt: Decodable {
            struct Event: Decodable {
                let event: String
                let item: String
                let source: String?
                let session: String?
                let position: Int64?
                let authorized: Bool
                let status: Int
            }
            struct Page: Decodable {
                let offset: Int
                let authorized: Bool
                let status: Int
            }
            let details: [Event]
            let transport: [Event]
            let pages: [Page]
            struct OtherPage: Decodable { let path: String; let status: Int }
            let otherPaging: [OtherPage]
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(fixture.utf8)).editOrder
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func received(_ condition: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(15)
            var current = try await receipt()
            while !condition(current), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                current = try await receipt()
            }
            XCTAssertTrue(condition(current), "The selected stock movie should play and report its authorized session.")
            return current
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        let home = app.tabBars.buttons["Home"].firstMatch
        let options = app.buttons["home.options"].firstMatch
        let resumeHeading = app.staticTexts["catalog.shelf.heading.builtin:resume"].firstMatch
        let nextHeading = app.staticTexts["catalog.shelf.heading.builtin:next"].firstMatch
        let pinnedHeading = app.staticTexts["Pinned Libraries"].firstMatch
        let movie = app.buttons["catalog.item.\(stock.movieID)"].firstMatch
        let episode = app.buttons["catalog.item.\(stock.episodeID)"].firstMatch
        let editor = app.navigationBars["Edit Home"].firstMatch
        func toggle(_ id: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: "home.row.builtin:\(id)").firstMatch
        }
        let resumeToggle = toggle("resume")
        let pinnedToggle = toggle("pinned")
        let nextToggle = toggle("next")
        let general = app.descendants(matching: .any).matching(identifier: "home.rows.group.general").firstMatch
        let nextCell = app.cells.containing(.switch, identifier: "home.row.builtin:next").firstMatch
        func moveControl(_ direction: String, label: String) -> XCUIElement {
            let control = app.buttons["home.row.move-\(direction).builtin:next"].firstMatch
            return control.exists ? control : nextCell.buttons[label].firstMatch
        }
        var moveUp: XCUIElement { moveControl("up", label: "Move Up") }
        var moveDown: XCUIElement { moveControl("down", label: "Move Down") }
        func editorOrder() -> [String] {
            let identifiers = ["resume", "next"].map { "home.row.builtin:" + $0 }
            return app.switches.matching(NSPredicate(format: "identifier IN %@", identifiers))
                .allElementsBoundByIndex.map(\.identifier)
        }
        func focused(_ element: XCUIElement?) -> Bool {
            guard let element, element.exists else { return false }
            if element.hasFocus || element.children(matching: .other).allElementsBoundByIndex.contains(where: { $0.hasFocus }) {
                return true
            }
            let cell = app.cells.containing(element.elementType, identifier: element.identifier).firstMatch
            return cell.exists && cell.hasFocus
        }
        func reaches(_ destination: XCUIElement, direction: XCUIRemote.Button, moves: Int) {
            for _ in 0..<moves where !focused(destination) { remote.press(direction) }
            XCTAssertTrue(focused(destination), app.debugDescription)
        }
        func assertHomeOrder(nextFirst: Bool) {
            XCTAssertTrue(home.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(resumeHeading.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(nextHeading.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(nextHeading.frame.minY < resumeHeading.frame.minY, nextFirst)
            XCTAssertTrue(movie.exists && episode.exists, app.debugDescription)
            XCTAssertFalse(pinnedHeading.exists)
        }
        func openEditor() {
            reaches(options, direction: .down, moves: 12)
            remote.press(.select)
            let edit = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Edit Home")).firstMatch
            XCTAssertTrue(edit.waitForExistence(timeout: 8), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(editor.waitForExistence(timeout: 8), app.debugDescription)
        }
        func assertPinnedOff() {
            XCTAssertTrue(pinnedToggle.exists, app.debugDescription)
            XCTAssertEqual(pinnedToggle.value as? String, "0", pinnedToggle.debugDescription)
        }
        assertHomeOrder(nextFirst: false)
        openEditor()
        for _ in 0..<24 {
            if focused(nextCell) || focused(nextToggle) || focused(moveUp) || focused(moveDown) { break }
            remote.press(.down)
        }
        XCTAssertTrue(focused(nextCell) || focused(nextToggle) || focused(moveUp) || focused(moveDown), app.debugDescription)
        XCTAssertEqual(editorOrder(), ["home.row.builtin:resume", "home.row.builtin:next"], app.debugDescription)
        XCTAssertFalse(pinnedToggle.exists, app.debugDescription)
        XCTAssertEqual(nextToggle.value as? String, "1")
        XCTAssertEqual(resumeToggle.value as? String, "1")
        if !focused(moveUp), focused(nextToggle) || focused(nextCell) { remote.press(.down) }
        if !focused(moveUp), focused(moveDown) { remote.press(.left) }
        XCTAssertTrue(focused(moveUp), "The Siri Remote must focus Next Up’s own Move Up without selecting its Toggle.\n\(app.debugDescription)")
        XCTAssertTrue(moveUp.isEnabled, app.debugDescription)
        remote.press(.select)
        let expectedOrder = ["home.row.builtin:next", "home.row.builtin:resume"]
        let deadline = ContinuousClock.now + .seconds(6)
        while editorOrder() != expectedOrder, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(150))
        }
        XCTAssertEqual(editorOrder(), expectedOrder,
                       "One Move Up must place Next Up ahead of the previous enabled Home row.")
        XCTAssertEqual(nextToggle.value as? String, "1")
        XCTAssertEqual(resumeToggle.value as? String, "1")
        XCTAssertTrue(moveDown.isEnabled)
        let focusDeadline = ContinuousClock.now + .seconds(6)
        while !focused(moveDown), ContinuousClock.now < focusDeadline { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(focused(moveDown), app.debugDescription)
        XCTAssertFalse(pinnedToggle.exists, app.debugDescription)
        for _ in 0..<12 {
            if focused(general) { break }
            remote.press(.down)
        }
        XCTAssertTrue(focused(general), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(pinnedToggle.waitForExistence(timeout: 8), app.debugDescription)
        assertPinnedOff()
        remote.press(.select)
        XCTAssertTrue(pinnedToggle.waitForNonExistence(timeout: 8), app.debugDescription)

        remote.press(.menu)
        XCTAssertTrue(editor.waitForNonExistence(timeout: 8), app.debugDescription)
        assertHomeOrder(nextFirst: true)
        let edited = try await receipt()
        XCTAssertTrue(edited.transport.isEmpty && edited.otherPaging.isEmpty)
        app.terminate()
        app.launch()
        assertHomeOrder(nextFirst: true)
        reaches(movie, direction: .down, moves: 12)
        remote.press(.select)
        let details = app.staticTexts[stock.movieDetails].firstMatch
        let play = app.buttons["detail.play"].firstMatch
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(play.label, "Resume")
        reaches(play, direction: .down, moves: 6)
        remote.press(.select)
        XCTAssertTrue(app.playerCloseControl.waitForExistence(timeout: 12), app.debugDescription)
        let playing = try await received { read in
            read.transport.contains { $0.event == "start" }
                && read.transport.contains { $0.event == "progress" && ($0.position ?? 0) > stock.ticks + 5_000_000 }
        }
        let start = try XCTUnwrap(playing.transport.first { $0.event == "start" })
        let session = try XCTUnwrap(start.session)
        XCTAssertEqual(start.source, stock.source)
        XCTAssertEqual(start.position, stock.ticks)
        remote.press(.menu)
        XCTAssertTrue(app.playerCloseControl.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(details.waitForNonExistence(timeout: 8), app.debugDescription)
        assertHomeOrder(nextFirst: true)
        let stopped = try await received { $0.transport.contains { $0.event == "stop" && $0.session == session } }
        let lifecycle = stopped.transport.filter { ["negotiate", "start", "stop"].contains($0.event) }
        XCTAssertEqual(lifecycle.map(\.event), ["negotiate", "start", "stop"])
        XCTAssertEqual(lifecycle.last?.source, stock.source)
        XCTAssertTrue(stopped.transport.allSatisfy { $0.item == stock.movieID && $0.authorized && (200..<300).contains($0.status) })
        XCTAssertTrue(stopped.details.contains { $0.item == stock.movieID && $0.authorized && $0.status == 200 })
        XCTAssertTrue(stopped.otherPaging.isEmpty && stopped.pages.allSatisfy { $0.offset == 0 && $0.authorized && $0.status == 200 })
    }

    @MainActor
    func testStockJellyfinHiddenHomePagesKeepTheirRawOffsets() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_TV_HIDDEN_PAGING_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let key = environment["MOONFIN_TV_HIDDEN_PAGING_KEY"],
              let fixture = environment["MOONFIN_TV_HIDDEN_PAGING_STOCK"] else {
            throw XCTSkip("Run with the ordinary stock Jellyfin hidden Home paging fixture.")
        }
        struct Stock: Decodable {
            struct Item: Decodable { let id: String }
            let exhaust: Bool
            let standalone: Bool
            let holdsFirstPage: Bool
            let visibleResume: [Item]
            let visibleNextUp: [Item]
            let details: [String: String]
        }
        struct Receipt: Decodable {
            struct Page: Decodable {
                let source: String
                let offset: Int
                let limit: Int
                let status: Int
                let authorized: Bool
            }
            struct Detail: Decodable {
                let item: String
                let status: Int
                let authorized: Bool
            }
            struct OtherRequest: Decodable {}
            let pages: [Page]
            let details: [Detail]
            let otherPaging: [OtherRequest]
            let transport: [OtherRequest]
            let held: Bool
        }
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func received(_ condition: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(14)
            var read = try await receipt()
            while !condition(read), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                read = try await receipt()
            }
            XCTAssertTrue(condition(read), "The fully hidden leading pages must still advance their raw Home cursors.")
            return read
        }
        func assertRawOffsets(_ read: Receipt, resume: [Int], nextUp: [Int]) {
            XCTAssertEqual(read.pages.filter { $0.source == "resume" }.map(\.offset), resume)
            XCTAssertEqual(read.pages.filter { $0.source == "nextUp" }.map(\.offset), nextUp)
            XCTAssertTrue(read.pages.allSatisfy { $0.authorized && $0.limit == 18 && $0.status == 200 })
            XCTAssertTrue(read.otherPaging.isEmpty && read.transport.isEmpty)
        }

        continueAfterFailure = false
        let stock = try JSONDecoder().decode(Stock.self, from: Data(fixture.utf8))
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        let home = app.tabBars.buttons["Home"].firstMatch
        let resumeHeading = app.staticTexts["catalog.shelf.heading.builtin:resume"].firstMatch
        let heading = stock.standalone ? app.staticTexts["catalog.shelf.heading.builtin:next"].firstMatch : resumeHeading
        let latest = app.staticTexts["catalog.shelf.heading.builtin:latest"].firstMatch
        let more = app.buttons["home.activity.loadMore"].firstMatch
        XCTAssertTrue(home.waitForExistence(timeout: 12), app.debugDescription)
        let firstUnfilteredRow = stock.standalone ? resumeHeading : latest
        XCTAssertTrue(firstUnfilteredRow.waitForExistence(timeout: 12), app.debugDescription)
        if stock.holdsFirstPage {
            let held = try await received { $0.held }
            assertRawOffsets(held, resume: [0], nextUp: [0])
            let saved = try XCTUnwrap(stock.visibleResume.first)
            let savedCard = app.buttons["catalog.item.\(saved.id)"].firstMatch
            let savedDetails = app.staticTexts[try XCTUnwrap(stock.details[saved.id])].firstMatch
            XCTAssertTrue(savedCard.waitForExistence(timeout: 8), app.debugDescription)
            let savedIdentifiers = stock.visibleResume.map { "catalog.item." + $0.id }
            let savedRow = app.buttons.matching(NSPredicate(format: "identifier IN %@", savedIdentifiers))
            func focusedSavedCard() -> XCUIElement? {
                let lower = resumeHeading.frame.maxY
                let upper = heading.exists ? heading.frame.minY : .infinity
                return savedRow.allElementsBoundByIndex.first {
                    $0.exists && $0.hasFocus && $0.frame.midY > lower && $0.frame.midY < upper
                }
            }
            for _ in 0..<4 where !home.hasFocus && focusedSavedCard() == nil { remote.press(.up) }
            for _ in 0..<4 where focusedSavedCard() == nil { remote.press(.down) }
            XCTAssertNotNil(focusedSavedCard(), app.debugDescription)
            for _ in 0..<6 where !savedCard.exists || !savedCard.hasFocus { remote.press(.left) }
            XCTAssertTrue(savedCard.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(savedDetails.waitForExistence(timeout: 8), app.debugDescription)
            var release = URLRequest(url: address.appending(path: "fixture/release"))
            release.httpMethod = "POST"
            release.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (_, response) = try await URLSession.shared.data(for: release)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let released = try await received { read in
                read.pages.contains { $0.source == "nextUp" && $0.offset == 18 }
            }
            assertRawOffsets(released, resume: [0], nextUp: [0, 18])
            XCTAssertTrue(savedDetails.exists)
            remote.press(.menu)
            XCTAssertTrue(savedDetails.waitForNonExistence(timeout: 8), app.debugDescription)
        }
        let resumeOffsets = stock.standalone ? [0] : [0, 18, 36]
        let nextOffsets = stock.holdsFirstPage ? [0, 18, 18, 36] : [0, 18, 36]
        let initial = try await received { $0.pages.count >= resumeOffsets.count + nextOffsets.count }
        assertRawOffsets(initial, resume: resumeOffsets, nextUp: nextOffsets)
        if stock.exhaust {
            XCTAssertTrue(heading.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(more.exists)
            for _ in 0..<3 where !home.hasFocus { remote.press(.up) }
            remote.press(.down)
            XCTAssertTrue(firstUnfilteredRow.exists, app.debugDescription)
            assertRawOffsets(try await receipt(), resume: resumeOffsets, nextUp: nextOffsets)
            return
        }

        XCTAssertTrue(heading.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(more.waitForExistence(timeout: 8), "Later stock items should remain available through native Load More.")
        let items = stock.standalone ? stock.visibleNextUp : stock.visibleResume + stock.visibleNextUp
        let identifiers = Set(items.map { "catalog.item." + $0.id })
        let first = try XCTUnwrap(items.first)
        let target = try XCTUnwrap(stock.visibleNextUp.dropFirst(stock.standalone ? 1 : 0).first)
        let firstCard = app.buttons["catalog.item.\(first.id)"].firstMatch
        let targetCard = app.buttons["catalog.item.\(target.id)"].firstMatch
        let details = app.staticTexts[try XCTUnwrap(stock.details[target.id])].firstMatch
        XCTAssertTrue(firstCard.waitForExistence(timeout: 8), app.debugDescription)
        let rowCards = app.buttons.matching(NSPredicate(format: "identifier IN %@", Array(identifiers)))
        func focusedRowCard() -> XCUIElement? {
            let lower = heading.frame.maxY
            let upper = stock.standalone || !latest.exists ? CGFloat.infinity : latest.frame.minY
            return rowCards.allElementsBoundByIndex.first {
                $0.hasFocus && $0.frame.midY > lower && $0.frame.midY < upper
            }
        }
        for _ in 0..<4 where !home.hasFocus && focusedRowCard() == nil { remote.press(.up) }
        for _ in 0..<6 where focusedRowCard() == nil { remote.press(.down) }
        for _ in 0..<10 where !targetCard.exists || !targetCard.hasFocus {
            let focused = try XCTUnwrap(focusedRowCard(), app.debugDescription)
            remote.press(targetCard.exists && targetCard.frame.midX < focused.frame.midX ? .left : .right)
        }
        XCTAssertTrue(targetCard.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        let lower = heading.frame.maxY
        let upper = stock.standalone ? targetCard.frame.maxY : latest.frame.minY
        let displayed = app.buttons.allElementsBoundByIndex.filter {
            $0.identifier.hasPrefix("catalog.item.") && $0.frame.midY > lower && $0.frame.midY < upper
        }.map(\.identifier)
        XCTAssertTrue(displayed.contains("catalog.item.\(target.id)"))
        XCTAssertTrue(Set(displayed).isSubset(of: identifiers))
        XCTAssertEqual(displayed.count, Set(displayed).count)

        remote.press(.select)
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.playerCloseControl.exists)
        remote.press(.menu)
        XCTAssertTrue(details.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(targetCard.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        remote.press(.left)
        XCTAssertFalse(targetCard.hasFocus, "The neighboring paged card should remain reachable.")
        if stock.standalone { XCTAssertTrue(firstCard.hasFocus, app.debugDescription) }
        remote.press(.right)
        XCTAssertTrue(targetCard.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        let returned = try await receipt()
        assertRawOffsets(returned, resume: resumeOffsets, nextUp: nextOffsets)
        XCTAssertTrue(returned.details.contains { $0.item == target.id && $0.authorized && $0.status == 200 })
        XCTAssertTrue(returned.details.filter { identifiers.contains("catalog.item." + $0.item) }.allSatisfy { $0.item == target.id })

        if stock.standalone {
            for _ in 0..<4 {
                let focused = try XCTUnwrap(focusedRowCard(), app.debugDescription)
                if focused.frame.maxX >= more.frame.midX { break }
                remote.press(.right)
            }
        }
        for _ in 0..<3 where !more.hasFocus { remote.press(.up) }
        XCTAssertTrue(more.hasFocus, app.debugDescription)
        remote.press(.select)
        let manual = try await received { $0.pages.count >= resumeOffsets.count + nextOffsets.count + 1 }
        assertRawOffsets(manual, resume: resumeOffsets, nextUp: nextOffsets + [54])
        XCTAssertTrue(more.waitForNonExistence(timeout: 8), app.debugDescription)
    }

    @MainActor
    func testStockJellyfinStandaloneResumePagesKeepTheirBookmarkAndScope() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_TV_HIDDEN_PAGING_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let key = environment["MOONFIN_TV_HIDDEN_PAGING_KEY"],
              let fixture = environment["MOONFIN_TV_HIDDEN_PAGING_STOCK"] else {
            throw XCTSkip("Run with the ordinary stock Jellyfin standalone Continue Watching fixture.")
        }
        struct Stock: Decodable {
            struct Item: Decodable { let id: String }
            struct Bookmark: Decodable { let source: String; let ticks: Int64 }
            let exhaust: Bool
            let both: Bool
            let holdsFirstPage: Bool
            let visibleResume: [Item]
            let visibleNextUp: [Item]
            let hiddenEpisodes: [String]
            let details: [String: String]
            let bookmark: Bookmark?
        }
        struct Receipt: Decodable {
            struct Page: Decodable {
                let source: String
                let offset: Int
                let limit: Int
                let status: Int
                let authorized: Bool
            }
            struct Event: Decodable {
                let event: String
                let item: String
                let source: String?
                let session: String?
                let position: Int64?
                let status: Int
                let authorized: Bool
            }
            struct OtherPage: Decodable {}
            let pages: [Page]
            let details: [Event]
            let transport: [Event]
            let otherPaging: [OtherPage]
            let held: Bool
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(fixture.utf8))
        func relay(_ path: String, method: String = "GET") async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/\(path)"))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func received(_ message: String, _ condition: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(14)
            var receipt = try await relay("state")
            while !condition(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                receipt = try await relay("state")
            }
            XCTAssertTrue(condition(receipt), message)
            return receipt
        }
        func assertOffsets(_ receipt: Receipt, resume: [Int], nextUp: [Int], idle: Bool = true) {
            XCTAssertEqual(receipt.pages.filter { $0.source == "resume" }.map(\.offset), resume)
            XCTAssertEqual(receipt.pages.filter { $0.source == "nextUp" }.map(\.offset), nextUp)
            XCTAssertTrue(receipt.otherPaging.isEmpty)
            XCTAssertTrue(receipt.pages.allSatisfy { $0.authorized && $0.status == 200 && $0.limit == 18 })
            if idle { XCTAssertTrue(receipt.transport.isEmpty) }
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        let home = app.tabBars.buttons["Home"].firstMatch
        let resumeHeading = app.staticTexts["catalog.shelf.heading.builtin:resume"].firstMatch
        let nextHeading = app.staticTexts["catalog.shelf.heading.builtin:next"].firstMatch
        let resumeMore = app.buttons["home.resume.loadMore"].firstMatch
        let nextMore = app.buttons["home.activity.loadMore"].firstMatch
        let next = stock.visibleNextUp.first.map { app.buttons["catalog.item.\($0.id)"].firstMatch }
        XCTAssertTrue(home.waitForExistence(timeout: 12), app.debugDescription)
        let nextOffsets = stock.both ? [0, 18, 36] : [0]
        if stock.holdsFirstPage {
            let held = try await received("The Next Up cursor should continue while the authenticated Resume page is held.") {
                $0.held && $0.pages.count >= nextOffsets.count + 1
            }
            assertOffsets(held, resume: [0], nextUp: nextOffsets)
            XCTAssertTrue(try XCTUnwrap(next).waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(nextMore.exists && nextMore.isEnabled, app.debugDescription)
            XCTAssertTrue(resumeMore.exists && !resumeMore.isEnabled, app.debugDescription)
            _ = try await relay("release", method: "POST")
        }
        let resumeOffsets = [0, 18, 36]
        let loaded = try await received("Continue Watching must advance through the hidden raw pages independently.") {
            $0.pages.count >= resumeOffsets.count + nextOffsets.count
        }
        assertOffsets(loaded, resume: resumeOffsets, nextUp: nextOffsets)
        if stock.exhaust {
            XCTAssertTrue(resumeHeading.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(resumeMore.exists)
            for _ in 0..<3 where !home.hasFocus { remote.press(.up) }
            remote.press(.down)
            if stock.both {
                XCTAssertTrue(nextHeading.waitForNonExistence(timeout: 8), app.debugDescription)
                XCTAssertFalse(nextMore.exists)
            } else {
                XCTAssertTrue(try XCTUnwrap(next).waitForExistence(timeout: 8), app.debugDescription)
            }
            assertOffsets(try await relay("state"), resume: resumeOffsets, nextUp: nextOffsets)
            return
        }
        XCTAssertTrue(nextHeading.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(try XCTUnwrap(next).waitForExistence(timeout: 8), app.debugDescription)

        let first = try XCTUnwrap(stock.visibleResume.first)
        let target = try XCTUnwrap(stock.visibleResume.dropFirst().first)
        let firstCard = app.buttons["catalog.item.\(first.id)"].firstMatch
        let targetCard = app.buttons["catalog.item.\(target.id)"].firstMatch
        let selectedDetails = app.staticTexts[try XCTUnwrap(stock.details[target.id])].firstMatch
        let identifiers = stock.visibleResume.map { "catalog.item." + $0.id }
        let rowCards = app.buttons.matching(NSPredicate(format: "identifier IN %@", identifiers))
        XCTAssertTrue(resumeHeading.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(resumeMore.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(firstCard.waitForExistence(timeout: 8), app.debugDescription)
        func focusedResume() -> XCUIElement? {
            let lower = resumeHeading.frame.maxY
            let upper = nextHeading.exists ? nextHeading.frame.minY : .infinity
            return rowCards.allElementsBoundByIndex.first {
                $0.exists && $0.hasFocus && $0.frame.midY > lower && $0.frame.midY < upper
            }
        }
        func focusTarget() throws {
            for _ in 0..<4 where !home.hasFocus && focusedResume() == nil { remote.press(.up) }
            for _ in 0..<4 where focusedResume() == nil { remote.press(.down) }
            for _ in 0..<10 where !targetCard.exists || !targetCard.hasFocus {
                let focused = try XCTUnwrap(focusedResume(), app.debugDescription)
                remote.press(targetCard.exists && targetCard.frame.midX < focused.frame.midX ? .left : .right)
            }
            XCTAssertTrue(targetCard.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        }
        try focusTarget()
        let lower = resumeHeading.frame.maxY
        let upper = targetCard.frame.maxY
        let displayed = app.buttons.allElementsBoundByIndex.filter {
            $0.identifier.hasPrefix("catalog.item.") && $0.frame.midY > lower && $0.frame.midY < upper
        }.map(\.identifier)
        XCTAssertTrue(displayed.contains(targetCard.identifier))
        XCTAssertTrue(Set(displayed).isSubset(of: Set(identifiers)))
        XCTAssertEqual(displayed.count, Set(displayed).count)
        XCTAssertTrue(stock.hiddenEpisodes.allSatisfy { !displayed.contains("catalog.item." + $0) })
        remote.press(.select)
        XCTAssertTrue(selectedDetails.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(app.buttons["detail.play"].label, "Resume")
        XCTAssertFalse(app.playerCloseControl.exists)
        remote.press(.menu)
        XCTAssertTrue(selectedDetails.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(targetCard.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        remote.press(.left)
        XCTAssertTrue(firstCard.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        remote.press(.right)
        XCTAssertTrue(targetCard.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        let returned = try await relay("state")
        assertOffsets(returned, resume: resumeOffsets, nextUp: nextOffsets)
        XCTAssertTrue(returned.details.contains { $0.item == target.id && $0.authorized && $0.status == 200 })

        for _ in 0..<4 {
            let focused = try XCTUnwrap(focusedResume(), app.debugDescription)
            if focused.frame.maxX >= resumeMore.frame.midX { break }
            remote.press(.right)
        }
        for _ in 0..<3 where !resumeMore.hasFocus { remote.press(.up) }
        XCTAssertTrue(resumeMore.hasFocus, app.debugDescription)
        remote.press(.select)
        let manual = try await received("Continue Watching Load More should only continue its own row.") {
            $0.pages.count >= resumeOffsets.count + nextOffsets.count + 1
        }
        assertOffsets(manual, resume: resumeOffsets + [54], nextUp: nextOffsets)
        XCTAssertTrue(resumeMore.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(nextMore.exists, app.debugDescription)
        if stock.both { return }

        let bookmark = try XCTUnwrap(stock.bookmark)
        try focusTarget()
        remote.press(.select, forDuration: 1)
        let resume = app.cells.containing(.other, identifier: "Resume").firstMatch
        XCTAssertTrue(resume.wait(for: \.hasFocus, toEqual: true, timeout: 6), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(app.playerCloseControl.waitForExistence(timeout: 12), app.debugDescription)
        let playing = try await received("The stock session must start at the exact saved bookmark and advance.") { receipt in
            receipt.transport.contains { $0.event == "start" }
                && receipt.transport.contains { $0.event == "progress" && ($0.position ?? 0) > bookmark.ticks + 5_000_000 }
        }
        assertOffsets(playing, resume: resumeOffsets + [54], nextUp: nextOffsets, idle: false)
        let started = try XCTUnwrap(playing.transport.first { $0.event == "start" })
        let session = try XCTUnwrap(started.session)
        XCTAssertEqual(started.position, bookmark.ticks)
        XCTAssertEqual(started.source, bookmark.source)
        remote.press(.menu)
        XCTAssertTrue(app.playerCloseControl.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(selectedDetails.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["detail.play"].wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        let stopped = try await received("Closing the native player should report one exact accepted Stop.") {
            $0.transport.contains { $0.event == "stop" && $0.session == session }
        }
        XCTAssertTrue(stopped.transport.allSatisfy { $0.item == target.id && $0.authorized && (200..<300).contains($0.status) })
        let lifecycle = stopped.transport.filter { ["negotiate", "start", "stop"].contains($0.event) }
        XCTAssertEqual(lifecycle.map(\.event), ["negotiate", "start", "stop"])
        XCTAssertEqual(lifecycle.last?.source, bookmark.source)
        XCTAssertEqual(lifecycle.last?.session, session)
        XCTAssertTrue(stopped.pages.filter { $0.source == "nextUp" }.allSatisfy { $0.offset == 0 })
        remote.press(.menu)
        XCTAssertTrue(selectedDetails.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(targetCard.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
    }

    @MainActor
    func testStockJellyfinHomeNextUpHideSuppressesOnlyTheSelectedSeries() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_TV_NEXT_UP_HIDE_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let key = environment["MOONFIN_TV_NEXT_UP_HIDE_KEY"],
              let fixture = environment["MOONFIN_TV_NEXT_UP_HIDE_STOCK"],
              let otherUsername = environment["MOONFIN_TV_NEXT_UP_HIDE_OTHER_USERNAME"] else {
            throw XCTSkip("Run with the ordinary stock Jellyfin Next Up Hide fixture.")
        }
        struct Stock: Decodable {
            struct Item: Decodable {
                let id: String
                let title: String
            }
            let combined: Bool
            let items: [String: Item]
        }
        struct Receipt: Decodable {
            struct Write: Decodable {
                let method: String
                let item: String
                let route: String
                let status: Int
                let authorized: Bool
            }
            struct Transport: Decodable {}
            let writes: [Write]
            let transport: [Transport]
            let liveWrites: [Transport]
        }
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        continueAfterFailure = false
        let stock = try JSONDecoder().decode(Stock.self, from: Data(fixture.utf8))
        let target = try XCTUnwrap(stock.items["fresh"])
        let sameSeries = try XCTUnwrap(stock.items["nextSibling"])
        let legacy = try XCTUnwrap(stock.items["target"])
        let neighbor = try XCTUnwrap(stock.items[stock.combined ? "survivor" : "nextSurvivor"])
        let otherNextUp = try XCTUnwrap(stock.items["nextSurvivor"])
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        let targetCard = app.buttons[target.title].firstMatch
        let neighborCard = app.buttons[neighbor.title].firstMatch
        let sameSeriesCard = app.buttons[sameSeries.title].firstMatch
        let otherNextUpCard = app.buttons[otherNextUp.title].firstMatch
        let watchedRow = "catalog.shelf.heading.builtin:resume"
        let targetRow = stock.combined ? watchedRow : "catalog.shelf.heading.builtin:next"
        let actionLabel = "Hide from Next Up"
        let hideRow = app.cells.containing(.other, identifier: actionLabel).firstMatch

        func isOnRow(_ item: Stock.Item, _ row: String) -> Bool {
            let heading = app.staticTexts[row].firstMatch
            guard heading.exists else { return false }
            let lower = heading.frame.maxY
            let headings = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@", "catalog.shelf.heading."))
            let upper = headings.allElementsBoundByIndex.map { $0.frame.minY }.filter { $0 > lower }.min() ?? .greatestFiniteMagnitude
            return app.buttons.matching(identifier: "catalog.item.\(item.id)").allElementsBoundByIndex.contains {
                $0.frame.midY > lower && $0.frame.midY < upper
            }
        }
        func assertBothRowsHidden() {
            XCTAssertTrue(app.staticTexts[watchedRow].exists && app.staticTexts[targetRow].exists, app.debugDescription)
            XCTAssertFalse(isOnRow(target, targetRow), "The selected series must be absent from Next Up.")
            XCTAssertFalse(isOnRow(sameSeries, watchedRow), "The saved sibling must also leave Continue Watching.")
            XCTAssertFalse(isOnRow(legacy, watchedRow), "The pre-existing Resume-only preference must survive.")
            XCTAssertTrue(isOnRow(neighbor, targetRow), "The unrelated neighboring episode must remain available.")
        }
        func focusHide() {
            remote.press(.select, forDuration: 1)
            XCTAssertTrue(hideRow.waitForExistence(timeout: 5),
                          "The Jellyfin episode needs the native contextual Hide from Next Up action. \(app.debugDescription)")
            for _ in 0..<3 where !hideRow.hasFocus { remote.press(.down) }
            XCTAssertTrue(hideRow.hasFocus, app.debugDescription)
        }
        func formControlFocused(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            if control.hasFocus { return true }
            let row = app.cells[control.label].firstMatch
            return row.exists && (row.hasFocus || row.descendants(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus))
        }

        XCTAssertTrue(targetCard.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(sameSeriesCard.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(isOnRow(target, targetRow) && isOnRow(sameSeries, watchedRow), app.debugDescription)
        XCTAssertFalse(isOnRow(legacy, watchedRow))
        let rowCards = stock.combined ? [targetCard, neighborCard, sameSeriesCard, otherNextUpCard] : [targetCard, neighborCard]
        func focusedCard() -> XCUIElement? { rowCards.first { $0.exists && $0.hasFocus } }
        for _ in 0..<4 where focusedCard() == nil {
            remote.press(.down)
        }
        for _ in 0..<4 where targetCard.exists && !targetCard.hasFocus {
            let focused = try XCTUnwrap(focusedCard())
            remote.press(targetCard.frame.minX > focused.frame.minX ? .right : .left)
        }
        XCTAssertTrue(targetCard.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        focusHide()
        remote.press(.menu)
        XCTAssertTrue(hideRow.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(targetCard.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertTrue(isOnRow(target, targetRow) && isOnRow(sameSeries, watchedRow))
        let canceled = try await receipt()
        XCTAssertTrue(canceled.writes.isEmpty && canceled.transport.isEmpty && canceled.liveWrites.isEmpty)

        focusHide()
        remote.press(.select)
        let hideDeadline = ContinuousClock.now + .seconds(8)
        while isOnRow(target, targetRow), ContinuousClock.now < hideDeadline {
            try await Task.sleep(for: .milliseconds(150))
        }
        assertBothRowsHidden()
        XCTAssertTrue(neighborCard.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        if stock.combined {
            let resetDeadline = ContinuousClock.now + .seconds(10)
            var reset = try await receipt()
            while reset.writes.isEmpty, ContinuousClock.now < resetDeadline {
                try await Task.sleep(for: .milliseconds(150))
                reset = try await receipt()
            }
            XCTAssertEqual(reset.writes.count, 1)
        }

        app.terminate()
        app.launch()
        XCTAssertTrue(neighborCard.waitForExistence(timeout: 12), app.debugDescription)
        assertBothRowsHidden()

        let home = app.descendants(matching: .any)["Home"].firstMatch
        let settings = app.tabBars.buttons["Settings"].firstMatch
        let switchProfile = app.buttons["Switch or Add Account"].firstMatch
        let otherProfile = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", otherUsername)).firstMatch
        for _ in 0..<6 where !home.hasFocus && !settings.hasFocus { remote.press(.up) }
        for _ in 0..<5 where !settings.hasFocus { remote.press(.right) }
        XCTAssertTrue(settings.hasFocus, app.debugDescription)
        if !switchProfile.waitForExistence(timeout: 2) { remote.press(.select) }
        for _ in 0..<12 where !formControlFocused(switchProfile) { remote.press(.down) }
        XCTAssertTrue(formControlFocused(switchProfile), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(otherProfile.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<5 where !formControlFocused(otherProfile) { remote.press(.down) }
        XCTAssertTrue(formControlFocused(otherProfile), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(targetCard.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(sameSeriesCard.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(isOnRow(target, targetRow) && isOnRow(sameSeries, watchedRow), app.debugDescription)

        let finished = try await receipt()
        if stock.combined {
            XCTAssertEqual(finished.writes.count, 1)
            let write = try XCTUnwrap(finished.writes.first)
            XCTAssertEqual(write.method, "DELETE")
            XCTAssertEqual(write.route, "UserPlayedItems")
            XCTAssertEqual(write.item, target.id)
            XCTAssertTrue(write.authorized && (200..<300).contains(write.status))
        } else {
            XCTAssertTrue(finished.writes.isEmpty, "Hiding an episode that is already unstarted needs only local series suppression.")
        }
        XCTAssertTrue(finished.transport.isEmpty && finished.liveWrites.isEmpty)
    }

    @MainActor
    func testStockJellyfinHomeHideResetsOnlyTheSelectedEpisode() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_TV_HOME_HIDE_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let key = environment["MOONFIN_TV_HOME_HIDE_KEY"],
              let fixture = environment["MOONFIN_TV_HOME_HIDE_STOCK"] else {
            throw XCTSkip("Run with the ordinary stock Jellyfin Home Hide fixture.")
        }
        struct Stock: Decodable {
            struct Item: Decodable {
                let id: String
                let source: String
                let title: String
                let synopsis: String
            }
            let items: [String: Item]
            let survivorTicks: Int64
        }
        struct Receipt: Decodable {
            struct Write: Decodable {
                let method: String
                let item: String
                let route: String
                let status: Int
                let authorized: Bool
            }
            struct Transport: Decodable {
                let event: String
                let item: String
                let position: Int64?
                let source: String?
                let session: String?
                let authorized: Bool
                let status: Int
            }
            let writes: [Write]
            let transport: [Transport]
        }
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func received(_ condition: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(15)
            var state = try await receipt()
            while !condition(state), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                state = try await receipt()
            }
            XCTAssertTrue(condition(state), "Stock Jellyfin should receive the exact ordinary-viewer action.")
            return state
        }

        continueAfterFailure = false
        let stock = try JSONDecoder().decode(Stock.self, from: Data(fixture.utf8))
        let target = try XCTUnwrap(stock.items["target"])
        let sibling = try XCTUnwrap(stock.items["sibling"])
        let survivor = try XCTUnwrap(stock.items["survivor"])
        let fresh = try XCTUnwrap(stock.items["fresh"])
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        let targetCard = app.buttons[target.title].firstMatch
        let siblingCard = app.buttons[sibling.title].firstMatch
        let survivorCard = app.buttons[survivor.title].firstMatch
        let freshCard = app.buttons[fresh.title].firstMatch
        let survivorDetails = app.staticTexts[survivor.synopsis].firstMatch
        let hideLabel = "Hide from Continue Watching"
        let hideRow = app.cells.containing(.other, identifier: hideLabel).firstMatch
        let player = app.playerCloseControl
        let resumeHeading = app.staticTexts["catalog.shelf.heading.builtin:resume"].firstMatch

        func isOnResumeShelf(_ item: Stock.Item) -> Bool {
            guard resumeHeading.exists else { return false }
            let lower = resumeHeading.frame.maxY
            let headings = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@", "catalog.shelf.heading."))
            let upper = headings.allElementsBoundByIndex.map { $0.frame.minY }.filter { $0 > lower }.min() ?? .greatestFiniteMagnitude
            return app.buttons.matching(identifier: "catalog.item.\(item.id)").allElementsBoundByIndex.contains {
                $0.frame.midY > lower && $0.frame.midY < upper
            }
        }

        XCTAssertTrue(targetCard.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<5 where !targetCard.hasFocus && !survivorCard.hasFocus && !(siblingCard.exists && siblingCard.hasFocus) {
            remote.press(.down)
        }
        for _ in 0..<3 where !targetCard.hasFocus { remote.press(.left) }
        XCTAssertTrue(targetCard.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertTrue(isOnResumeShelf(target))

        func focusHide() {
            remote.press(.select, forDuration: 1)
            XCTAssertTrue(hideRow.waitForExistence(timeout: 5), app.debugDescription)
            if !hideRow.hasFocus { remote.press(.down) }
            XCTAssertTrue(hideRow.hasFocus, app.debugDescription)
        }
        focusHide()
        remote.press(.menu)
        XCTAssertTrue(hideRow.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(targetCard.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        let canceled = try await receipt()
        XCTAssertTrue(canceled.writes.isEmpty && canceled.transport.isEmpty)
        focusHide()
        remote.press(.select)
        let hideDeadline = ContinuousClock.now + .seconds(8)
        while isOnResumeShelf(target), ContinuousClock.now < hideDeadline {
            try await Task.sleep(for: .milliseconds(150))
        }
        XCTAssertTrue(resumeHeading.exists)
        XCTAssertFalse(isOnResumeShelf(target) || isOnResumeShelf(sibling),
                       "The selected series should stay hidden from this viewer’s Resume shelf.")
        let hidden = try await received { $0.writes.count == 1 }
        let write = try XCTUnwrap(hidden.writes.first)
        XCTAssertEqual(write.method, "DELETE")
        XCTAssertEqual(write.route, "UserPlayedItems")
        XCTAssertEqual(write.item, target.id)
        XCTAssertTrue(write.authorized && (200..<300).contains(write.status))
        XCTAssertTrue(hidden.transport.isEmpty, "Hide should not begin playback of the removed episode or its neighbor.")
        XCTAssertTrue(survivorCard.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(survivorDetails.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(app.buttons["detail.play"].label, "Resume")
        XCTAssertFalse(player.exists)
        remote.press(.menu)
        XCTAssertTrue(survivorDetails.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(survivorCard.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)

        remote.press(.select, forDuration: 1)
        let resume = app.cells.containing(.other, identifier: "Resume").firstMatch
        XCTAssertTrue(resume.wait(for: \.hasFocus, toEqual: true, timeout: 5), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(player.waitForExistence(timeout: 12), app.debugDescription)
        let playing = try await received { state in
            state.transport.contains { $0.event == "start" }
                && state.transport.contains { $0.event == "progress" && ($0.position ?? 0) > stock.survivorTicks + 5_000_000 }
        }
        let start = try XCTUnwrap(playing.transport.first { $0.event == "start" })
        let session = try XCTUnwrap(start.session)
        XCTAssertEqual(start.source, survivor.source)
        XCTAssertEqual(start.position, stock.survivorTicks)
        remote.press(.menu)
        XCTAssertTrue(player.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(survivorDetails.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["detail.play"].wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(survivorDetails.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(survivorCard.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)

        for _ in 0..<5 where !freshCard.hasFocus { remote.press(.down) }
        XCTAssertTrue(freshCard.hasFocus, app.debugDescription)
        remote.press(.select, forDuration: 1)
        let play = app.cells.containing(.other, identifier: "Play").firstMatch
        XCTAssertTrue(play.wait(for: \.hasFocus, toEqual: true, timeout: 5), app.debugDescription)
        XCTAssertFalse(hideRow.exists, "An unstarted Next Up episode does not offer Hide from Continue Watching.")
        remote.press(.menu)
        XCTAssertTrue(play.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(freshCard.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)

        let stopped = try await received { $0.transport.contains { $0.event == "stop" && $0.session == session } }
        XCTAssertEqual(stopped.writes.count, 1)
        XCTAssertTrue(stopped.transport.allSatisfy { $0.item == survivor.id && $0.authorized && (200..<300).contains($0.status) })
        let lifecycle = stopped.transport.filter { ["negotiate", "start", "stop"].contains($0.event) }
        XCTAssertEqual(lifecycle.map(\.event), ["negotiate", "start", "stop"])
        XCTAssertEqual(lifecycle.last?.session, session)
        XCTAssertEqual(lifecycle.last?.source, survivor.source)
        for _ in 0..<5 where !survivorCard.hasFocus { remote.press(.up) }
        XCTAssertTrue(survivorCard.hasFocus && resumeHeading.exists, app.debugDescription)
        XCTAssertFalse(isOnResumeShelf(target) || isOnResumeShelf(sibling))
    }

    @MainActor
    func testStockJellyfinFavoriteRowsGateKeepsTheSavedShelvesAndLibrary() async throws {
        try await stockJellyfinFavoriteRows(sortsRows: false)
    }

    // FavoritesScreen._buildTabs scopes the ordinary Favorites grid by the selected media type.
    @MainActor
    func testStockJellyfinAppleTVTypesAndPagesTheFavoritesLibrary() async throws {
        struct Stock: Decodable {
            let target: String
            let actorSeries: String
            let peerFavorites: [String]
            let typedLibrary: [String: [String: [String]]]
        }
        struct Receipt: Decodable {
            struct Page: Decodable {
                let role: String
                let event: String
                let authorized: Bool
                let status: Int
                let types: String?
                let limit: Int
                let offset: Int
                let sort: String?
                let direction: String?
                let recursive: String?
                let total: Int?
                let ids: [String]
            }
            struct Detail: Decodable {
                let item: String
                let authorized: Bool
                let status: Int
            }
            let favorites: [Page]
            let details: [Detail]
            let transport: [Detail]
            let writes: [Detail]
            let held: Bool
            let heldChunks: Int
            let released: Bool
        }
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_TV_FAVORITE_ROWS_"
        guard environment[prefix + "TYPED_LIBRARY"] == "1", let raw = environment[prefix + "URL"],
              let address = URL(string: raw), address.host() == "127.0.0.1", let key = environment[prefix + "KEY"],
              let fixture = environment[prefix + "STOCK"] else {
            throw XCTSkip("Run the stock Apple TV typed Favorites library fixture.")
        }
        continueAfterFailure = false
        let stock = try JSONDecoder().decode(Stock.self, from: Data(fixture.utf8))
        func exactIDs(_ type: String, _ sort: String) throws -> [String] {
            try XCTUnwrap(stock.typedLibrary[type]?[sort])
        }
        func state(releasing: Bool = false) async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: releasing ? "fixture/release" : "fixture/state"))
            if releasing { request.httpMethod = "POST" }
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func observe(_ reason: String, until ready: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(15)
            var receipt = try await state()
            while !ready(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                receipt = try await state()
            }
            XCTAssertTrue(ready(receipt), reason)
            return receipt
        }
        func page(_ kind: String, sort: String, offset: Int, expected: [String]) async throws {
            let snapshot = try await observe("The current viewer receives the exact \(kind) Favorites page for \(sort) at \(offset).") {
                $0.favorites.contains { $0.event == "library" && $0.types == kind && $0.role == "primary"
                    && $0.authorized && $0.status == 200 && $0.offset == offset && $0.limit == 30
                    && $0.sort == sort && $0.recursive == "true" && $0.total == expected.count
                    && $0.direction == (sort == "SortName" ? "Ascending" : "Descending")
                    && $0.ids == Array(expected.dropFirst(offset).prefix(30)) }
            }
            XCTAssertTrue(snapshot.transport.isEmpty && snapshot.writes.isEmpty)
        }

        let remote = XCUIRemote.shared
        let app = XCUIApplication()
        app.launch()
        defer { app.terminate() }
        let home = app.tabBars.buttons["Home"].firstMatch
        let libraries = app.tabBars.buttons["Libraries"].firstMatch
        let settings = app.tabBars.buttons["Settings"].firstMatch
        let libraryTab = app.navigationBars["Libraries"].firstMatch
        let destination = app.navigationBars["Favorites"].firstMatch
        let favorites = app.cells["Favorites"].firstMatch
        let kind = app.buttons["catalog.favorites.media-type"].firstMatch
        let options = app.buttons["catalog.view-options"].firstMatch
        let alphabet = app.buttons["catalog.alphabet.jump"].firstMatch
        let details = app.navigationBars["Details"].firstMatch
        let footer = app.buttons["Load More"].firstMatch

        func card(_ id: String) -> XCUIElement { app.buttons["catalog.item." + id].firstMatch }
        func focused(_ item: XCUIElement) -> Bool {
            guard item.exists, item.frame.intersects(app.frame) else { return false }
            if item.hasFocus || item.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus) { return true }
            let cell = app.cells.containing(item.elementType, identifier: item.identifier).firstMatch
            return cell.exists && (cell.hasFocus || cell.descendants(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func moveToHeader(_ target: XCUIElement) {
            let header = [kind, options, alphabet]
            for _ in 0..<20 where !header.contains(where: focused) { remote.press(.up) }
            for _ in 0..<6 where !focused(target) {
                guard let current = header.first(where: focused) else { break }
                remote.press(current.frame.midX < target.frame.midX ? .right : .left)
            }
            XCTAssertTrue(focused(target), app.debugDescription)
        }
        func menuFocused(_ label: String) -> Bool {
            guard let snapshot = try? app.snapshot() else { return false }
            func contains(_ node: any XCUIElementSnapshot) -> Bool {
                node.label == label || node.identifier == label || node.children.contains(where: contains)
            }
            var pending: [(any XCUIElementSnapshot, (any XCUIElementSnapshot)?)] = [(snapshot, nil)]
            while let (node, parentCell) = pending.popLast() {
                let cell = node.elementType == .cell ? node : parentCell
                if node.hasFocus && (contains(node) || (cell.map(contains) ?? false)) { return true }
                pending.append(contentsOf: node.children.map { ($0, cell) })
            }
            return false
        }
        func chooseMenuChoice(_ label: String) {
            XCTAssertTrue(app.descendants(matching: .any)[label].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<10 where !menuFocused(label) { remote.press(.down) }
            for _ in 0..<10 where !menuFocused(label) { remote.press(.up) }
            XCTAssertTrue(menuFocused(label), app.debugDescription)
            remote.press(.select)
        }
        func chooseKind(_ label: String) {
            moveToHeader(kind)
            remote.press(.select)
            chooseMenuChoice(label)
            XCTAssertEqual(kind.value as? String, label, app.debugDescription)
        }
        func loadMovieContinuation() {
            for _ in 0..<24 where !focused(footer) { remote.press(.down) }
            if !focused(footer), footer.exists {
                for _ in 0..<9 where !focused(footer) { remote.press(.right) }
                for _ in 0..<9 where !focused(footer) { remote.press(.left) }
            }
            XCTAssertTrue(focused(footer), app.debugDescription)
            remote.press(.select)
        }

        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15))
        for _ in 0..<16 where ![home, libraries, settings].contains(where: focused) { remote.press(.up) }
        for _ in 0..<6 where !focused(libraries) { remote.press(.right) }
        XCTAssertTrue(focused(libraries), app.debugDescription)
        if !libraryTab.waitForExistence(timeout: 2) { remote.press(.select) }
        XCTAssertTrue(libraryTab.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<18 where !focused(favorites) { remote.press(.down) }
        XCTAssertTrue(focused(favorites), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(destination.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(kind.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(kind.value as? String, "All")
        _ = try await observe("All preserves the existing recursive stock Favorites query.") {
            $0.favorites.contains { $0.role == "primary" && $0.authorized && $0.status == 200
                && $0.types == nil && $0.limit == 60 && $0.offset == 0 && $0.recursive == "true" }
        }

        let movies = try exactIDs("Movie", "title")
        let episodes = try exactIDs("Episode", "title")
        let shows = try exactIDs("Series", "title")
        let episode = try XCTUnwrap(episodes.first)
        let episodeCard = card(episode)
        chooseKind("Movies")
        try await page("Movie", sort: "SortName", offset: 0, expected: movies)
        XCTAssertFalse(card(stock.actorSeries).exists || episodeCard.exists, app.debugDescription)
        loadMovieContinuation()
        _ = try await observe("Stock holds the genuine second Movie page.") { $0.held && $0.heldChunks > 0 }

        chooseKind("Episodes")
        try await page("Episode", sort: "SortName", offset: 0, expected: episodes)
        _ = try await state(releasing: true)
        _ = try await observe("The held Movie reply completes after the explicit release.") { $0.released }
        XCTAssertTrue(episodeCard.waitForExistence(timeout: 8), app.debugDescription)
        for id in movies.suffix(2) { XCTAssertFalse(card(id).exists, app.debugDescription) }
        XCTAssertEqual(kind.value as? String, "Episodes")
        moveToHeader(kind)
        for _ in 0..<3 where !focused(episodeCard) { remote.press(.down) }
        for _ in 0..<6 where !focused(episodeCard) { remote.press(.left) }
        XCTAssertTrue(focused(episodeCard), app.debugDescription)
        let before = try await state()
        remote.press(.select)
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        _ = try await observe("The short Select loads only the exact authorized Favorite Episode Details.") {
            $0.details.dropFirst(before.details.count).contains { $0.item == episode && $0.authorized && $0.status == 200 }
        }
        remote.press(.menu)
        XCTAssertTrue(details.waitForNonExistence(timeout: 8) && destination.exists, app.debugDescription)
        let restore = NSPredicate { _, _ in focused(episodeCard) }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: restore, object: nil)], timeout: 8),
                       .completed, app.debugDescription)
        XCTAssertEqual(kind.value as? String, "Episodes")

        chooseKind("TV Shows")
        try await page("Series", sort: "SortName", offset: 0, expected: shows)
        XCTAssertFalse(episodeCard.exists || card(stock.target).exists, app.debugDescription)
        moveToHeader(options)
        remote.press(.select)
        chooseMenuChoice("Sort By")
        chooseMenuChoice("Date Added")
        if !app.descendants(matching: .any)["Sort By"].firstMatch.waitForNonExistence(timeout: 1) {
            remote.press(.menu)
        }
        let newestShows = try exactIDs("Series", "added")
        try await page("Series", sort: "DateCreated", offset: 0, expected: newestShows)
        chooseKind("Movies")
        let newestMovies = try exactIDs("Movie", "added")
        try await page("Movie", sort: "DateCreated", offset: 0, expected: newestMovies)
        loadMovieContinuation()
        try await page("Movie", sort: "DateCreated", offset: 30, expected: newestMovies)
        for id in stock.peerFavorites { XCTAssertFalse(card(id).exists, app.debugDescription) }
        chooseKind("All")
        func newestAllPage(_ page: Receipt.Page) -> Bool {
            page.types == nil && page.role == "primary" && page.authorized && page.status == 200
                && page.offset == 0 && page.limit == 60 && page.sort == "DateCreated"
        }
        let all = try await observe("All returns to the same viewer's original Favorites scope with the chosen sort.") {
            $0.favorites.contains(where: newestAllPage)
        }
        let firstAllID = try XCTUnwrap(all.favorites.last(where: newestAllPage)?.ids.first)
        let firstAllCard = card(firstAllID)
        XCTAssertTrue(firstAllCard.waitForExistence(timeout: 8), app.debugDescription)
        moveToHeader(kind)
        for _ in 0..<3 where !focused(firstAllCard) { remote.press(.down) }
        for _ in 0..<6 where !focused(firstAllCard) { remote.press(.left) }
        XCTAssertTrue(focused(firstAllCard), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(destination.waitForNonExistence(timeout: 8) && libraryTab.exists, app.debugDescription)
        let final = try await state()
        XCTAssertTrue(final.transport.isEmpty && final.writes.isEmpty)
        XCTAssertFalse(final.details.contains { stock.peerFavorites.contains($0.item) })
        XCTAssertFalse(app.playerCloseControl.exists)
        print("Apple TV typed Favorites verified exact category, same-card Back, stale page cancellation and shared Date Added sorting.")
    }

    @MainActor
    func testStockJellyfinFavoriteRowsSortBothTypedShelves() async throws {
        try await stockJellyfinFavoriteRows(sortsRows: true)
    }

    @MainActor
    func testStockJellyfinFavoriteRowsPageAtTheFocusedTail() async throws {
        try await stockJellyfinFavoriteRows(sortsRows: false, pagesRows: true)
    }

    // The pinned Home card context menu exposes the exact local title’s Favorite action.
    @MainActor
    func testStockJellyfinLocalFavoriteMovieRemovalKeepsOwnerAndFocus() async throws {
        try await stockJellyfinFavoriteRows(sortsRows: false, removesFavoriteType: "Movie")
    }

    @MainActor
    func testStockJellyfinLocalFavoriteEpisodeRemovalKeepsOwnerAndFocus() async throws {
        try await stockJellyfinFavoriteRows(sortsRows: false, removesFavoriteType: "Episode")
    }

    @MainActor
    func testStockJellyfinLocalFavoriteShowRemovalKeepsOwnerAndFocus() async throws {
        try await stockJellyfinFavoriteRows(sortsRows: false, removesFavoriteType: "Series")
    }

    @MainActor
    func testStockJellyfinFavoriteMovieContextPlaysOnlyItsExactOriginal() async throws {
        try await stockJellyfinFavoriteRows(sortsRows: false, pagesRows: true, playsFavoriteMovie: true)
    }

    @MainActor
    func testStockJellyfinFavoriteRowsDiscardHeldPageAfterSortChange() async throws {
        try await stockJellyfinFavoriteRows(sortsRows: false, pagesRows: true, holdsPage: true)
    }

    @MainActor
    func testStockJellyfinFavoriteEpisodesKeepExactEpisodeAndViewer() async throws {
        try await stockJellyfinFavoriteRows(sortsRows: false, checksEpisodes: true)
    }

    @MainActor
    func testStockJellyfinFavoriteEpisodeContextPlaysOnlyItsExactOriginal() async throws {
        try await stockJellyfinFavoriteRows(sortsRows: false, checksEpisodes: true, playsFavoriteEpisode: true)
    }

    @MainActor
    func testStockJellyfinFavoriteEpisodeOpensOnlyItsExactSeries() async throws {
        try await stockJellyfinFavoriteRows(sortsRows: false, checksEpisodes: true, checksEpisodeSeries: true)
    }

    @MainActor
    func testStockJellyfinFavoritePeopleKeepPersonAndAppearanceScope() async throws {
        try await stockJellyfinFavoriteRows(sortsRows: false, checksPeople: true)
    }

    @MainActor
    func testStockJellyfinFavoriteMusicVideosKeepExactTypeAndMovingPlayback() async throws {
        try await stockJellyfinFavoriteRows(sortsRows: false, checksMusicVideos: true)
    }

    @MainActor
    func testStockJellyfinFavoriteArtistsKeepArtistAlbumAndAudioScope() async throws {
        try await stockJellyfinFavoriteRows(sortsRows: false, checksArtists: true)
    }

    @MainActor
    func testStockJellyfinFavoriteAlbumsContinueToExactAlbumAndTrack() async throws {
        try await stockJellyfinFavoriteRows(sortsRows: false, checksAlbums: true)
    }

    @MainActor
    func testStockJellyfinFavoriteSongsContinueToExactDetailsAndTrack() async throws {
        try await stockJellyfinFavoriteRows(sortsRows: false, checksSongs: true)
    }

    @MainActor
    private func stockJellyfinFavoriteRows(sortsRows: Bool, pagesRows: Bool = false, holdsPage: Bool = false,
                                          playsFavoriteMovie: Bool = false, checksEpisodes: Bool = false,
                                          playsFavoriteEpisode: Bool = false, checksEpisodeSeries: Bool = false,
                                          checksPeople: Bool = false,
                                          checksMusicVideos: Bool = false, checksArtists: Bool = false,
                                          checksAlbums: Bool = false, checksSongs: Bool = false,
                                          removesFavoriteType: String? = nil) async throws {
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_TV_FAVORITE_ROWS_"
        guard let address = environment[prefix + "URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let fixture = environment[prefix + "STOCK"], let key = environment[prefix + "KEY"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin Favorites row fixture.")
        }
        struct FavoriteEpisodes: Decodable {
            let ids: [String]
            let target: String
            let source: String
            let overview: String
            let peer: String
            let peerSource: String
            let peerOverview: String
            let nonFavorite: String
        }
        struct FavoritePeople: Decodable {
            let ids: [String]
            let target: String
            let name: String
            let peer: String
            let peerName: String
            let nonFavorite: String
        }
        struct FavoriteAudioItems: Decodable {
            let ids: [String]
            let target: String
            let peer: String
            let albumName: String
            let trackName: String
            let name: String
            let track: String
            let peerTrack: String
            let source: String
            let nonFavorite: String
            let primaryLibrary: [String]
            let peerLibrary: [String]
        }
        struct FavoriteArtists: Decodable {
            let ids: [String]
            let target: String
            let name: String
            let peer: String
            let peerName: String
            let album: String
            let track: String
            let source: String
            let peerAlbum: String
            let peerTrack: String
            let albumName: String
            let trackName: String
            let nonFavorite: String
            let primaryLibrary: [String]
            let peerLibrary: [String]
        }
        struct FavoriteMusicVideos: Decodable {
            let ids: [String]
            let target: String
            let source: String
            let overview: String
            let peer: String
            let peerSource: String
            let peerOverview: String
            let nonFavorite: String
            let primaryLibrary: [String]
            let peerLibrary: [String]
        }
        struct Stock: Decodable {
            struct MoviePlayback: Decodable {
                let mode: String
                let target: String
                let source: String
                let overview: String
                let ticks: Int64
            }
            struct EpisodePlayback: Decodable {
                let mode: String
                let ticks: Int64
                let sibling: String
            }
            struct EpisodeSeries: Decodable {
                let id: String
                let name: String
                let overview: String
                let season: String
                let peer: String
                let denied: Bool
            }
            struct Removal: Decodable {
                let type: String
                let target: String
                let peer: String
                let series: String
                let name: String
                let refused: Bool
            }
            struct ShowRemoval: Decodable {
                let show: String
                let showOverview: String
                let season: String
                let episodes: [String]
                let episode: String
                let episodeOverview: String
                let source: String
            }
            let genre: String
            let peerGenre: String
            let target: String
            let actorSeries: String
            let peerSeries: String
            let primaryFavorites: [String]
            let peerFavorites: [String]
            let deniedItem: String
            let anchorID: String
            let synopsis: String
            let source: String
            let ticks: Int64
            let peerName: String
            let orders: [String: [String: [String]]]?
            let pages: [String: [String: [String]]]?
            let episodes: FavoriteEpisodes?
            let moviePlayback: MoviePlayback?
            let episodePlayback: EpisodePlayback?
            let episodeSeries: EpisodeSeries?
            let people: FavoritePeople?
            let musicVideos: FavoriteMusicVideos?
            let artists: FavoriteArtists?
            let albums: FavoriteAudioItems?
            let songs: FavoriteAudioItems?
            let removal: Removal?
            let showRemoval: ShowRemoval?
        }
        struct Receipt: Decodable {
            struct Query: Decodable {
                let event: String
                let role: String
                let authorized: Bool
                let status: Int
                let types: String?
                let sort: String?
                let direction: String?
                let recursive: String?
                let limit: Int
                let offset: Int
                let total: Int?
                let ids: [String]
            }
            struct Catalog: Decodable {
                let event: String
                let role: String
                let authorized: Bool
                let genre: String?
            }
            struct Event: Decodable {
                let event: String
                let item: String
                let authorized: Bool
                let status: Int
                let position: Int64?
                let source: String?
                let session: String?
                let method: String?
            }
            struct Person: Decodable {
                let event: String
                let person: String
                let ids: [String]
                let role: String
                let authorized: Bool
            }
            struct Artist: Decodable {
                let event: String
                let item: String
                let ids: [String]
                let role: String
                let authorized: Bool
                let status: Int
            }
            struct FavoriteChange: Decodable {
                let method: String
                let status: Int
                let authorized: Bool
                let favorite: Bool?
            }
            struct ShowHierarchy: Decodable {
                let series: String
                let event: String
                let season: String?
                let status: Int
                let authorized: Bool
                let ids: [String]
            }
            let showHierarchy: [ShowHierarchy]
            struct SeriesRead: Decodable {
                let item: String
                let status: Int
                let authorized: Bool
            }
            let episodeSeries: [SeriesRead]
            let favorites: [Query]
            let people: [Person]
            let artists: [Artist]
            let catalog: [Catalog]
            let details: [Event]
            let transport: [Event]
            let writes: [Event]
            let removalFlow: [FavoriteChange]
            let held: Bool
            let heldChunks: Int
            let released: Bool
        }
        func receipt(releasing: Bool = false) async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: releasing ? "fixture/release" : "fixture/state"))
            if releasing { request.httpMethod = "POST" }
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func received(_ message: String, _ condition: (Receipt) -> Bool) async throws -> Receipt {
            let timeout = ContinuousClock.now + .seconds(15)
            var current = try await receipt()
            while !condition(current), ContinuousClock.now < timeout {
                try await Task.sleep(for: .milliseconds(150))
                current = try await receipt()
            }
            XCTAssertTrue(condition(current), message)
            return current
        }

        continueAfterFailure = false
        let stock = try JSONDecoder().decode(Stock.self, from: Data(fixture.utf8))
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        let home = app.tabBars.buttons["Home"].firstMatch
        let libraries = app.tabBars.buttons["Libraries"].firstMatch
        let settings = app.tabBars.buttons["Settings"].firstMatch
        let libraryTab = app.navigationBars["Libraries"].firstMatch
        let favoriteLibrary = app.buttons["Favorites"].firstMatch
        let library = app.navigationBars["Favorites"].firstMatch
        let options = app.buttons["home.options"].firstMatch
        let editor = app.navigationBars["Edit Home"].firstMatch
        let master = app.switches["home.favorites.display"].firstMatch
        let group = app.buttons["home.rows.group.favorites"].firstMatch
        let favoriteMovies = app.switches["home.row.supplement:favoriteMovies"].firstMatch
        let favoriteShows = app.switches["home.row.supplement:favoriteShows"].firstMatch
        let movieHeading = app.staticTexts["catalog.shelf.heading.supplement:favoriteMovies"].firstMatch
        let seriesHeading = app.staticTexts["catalog.shelf.heading.supplement:favoriteShows"].firstMatch
        let primaryGenre = app.staticTexts["catalog.shelf.heading.home-discovered-genre:\(stock.genre.lowercased())"].firstMatch
        let peerGenre = app.staticTexts["catalog.shelf.heading.home-discovered-genre:\(stock.peerGenre.lowercased())"].firstMatch
        let anchor = app.buttons["catalog.item.\(stock.anchorID)"].firstMatch
        let movie = app.buttons["catalog.item.\(stock.target)"].firstMatch
        let series = app.buttons["catalog.item.\(stock.actorSeries)"].firstMatch
        let player = app.playerCloseControl

        func focused(_ item: XCUIElement) -> Bool {
            guard item.exists, item.frame.intersects(app.frame) else { return false }
            if item.hasFocus || item.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus) {
                return true
            }
            let cell = item.identifier.isEmpty ? app.cells[item.label].firstMatch :
                app.cells.containing(item.elementType, identifier: item.identifier).firstMatch
            return cell.exists && (cell.hasFocus || cell.descendants(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func reach(_ item: XCUIElement, _ direction: XCUIRemote.Button, moves: Int = 20, message: String = "") {
            for _ in 0..<moves where !focused(item) { remote.press(direction) }
            XCTAssertTrue(focused(item), "\(message)\n\(app.debugDescription)")
        }
        func waitUntilFocused(_ item: XCUIElement) async throws {
            let deadline = ContinuousClock.now + .seconds(8)
            while !focused(item), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(120)) }
            XCTAssertTrue(focused(item), app.debugDescription)
        }
        func focusHomeOptions() {
            for _ in 0..<12 where !focused(options) {
                remote.press(.left)
                remote.press(.down)
            }
            XCTAssertTrue(focused(options), app.debugDescription)
        }
        func openEditor() {
            focusHomeOptions()
            remote.press(.select)
            XCTAssertTrue(app.descendants(matching: .any)["Edit Home"].firstMatch.waitForExistence(timeout: 8))
            remote.press(.select)
            XCTAssertTrue(editor.waitForExistence(timeout: 8), app.debugDescription)
        }
        func reachMaster() {
            reach(master, .down, moves: 28, message: "Edit Home must expose the native Display Favorites Rows switch.")
        }
        func leaveEditor() {
            remote.press(.menu)
            XCTAssertTrue(editor.waitForNonExistence(timeout: 8), app.debugDescription)
        }
        func focusTabs() {
            for _ in 0..<16 where ![home, libraries, settings].contains(where: focused) { remote.press(.up) }
        }
        func checkLibrary(_ expectedIDs: [String], role: String, visibleIDs: [String]? = nil) async throws {
            focusTabs()
            reach(libraries, .right, moves: 6)
            if !libraryTab.waitForExistence(timeout: 2) { remote.press(.select) }
            XCTAssertTrue(libraryTab.waitForExistence(timeout: 8), app.debugDescription)
            reach(favoriteLibrary, .down, moves: 16)
            remote.press(.select)
            XCTAssertTrue(library.waitForExistence(timeout: 8), app.debugDescription)
            for id in visibleIDs ?? expectedIDs {
                XCTAssertTrue(app.buttons["catalog.item.\(id)"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
            }
            let otherIDs = (role == "primary" ? stock.peerFavorites : stock.primaryFavorites)
            for id in otherIDs { XCTAssertFalse(app.buttons["catalog.item.\(id)"].firstMatch.exists) }
            _ = try await received("The ordinary Favorites library must request the exact active viewer’s saved titles.") {
                $0.favorites.contains { query in
                    query.event == "library" && query.role == role && query.authorized && query.status == 200
                        && Set(query.ids) == Set(expectedIDs) && query.limit == 60
                }
            }
            remote.press(.menu)
            XCTAssertTrue(library.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(libraryTab.exists, app.debugDescription)
            focusTabs()
            reach(home, .left, moves: 6)
            if !anchor.waitForExistence(timeout: 2) { remote.press(.select) }
            XCTAssertTrue(anchor.waitForExistence(timeout: 8), app.debugDescription)
        }
        func shelfReads(_ state: Receipt, role: String = "primary") -> [Receipt.Query] {
            state.favorites.filter { $0.event == "shelf" && $0.role == role }
        }
        func sawExactShelves(_ state: Receipt) -> Bool {
            let reads = shelfReads(state)
            return reads.contains { $0.types == "Movie" && $0.ids == [stock.target] }
                && reads.contains { $0.types == "Series" && $0.ids == [stock.actorSeries] }
        }
        func assertShelfReads(_ state: Receipt) {
            XCTAssertTrue(sawExactShelves(state))
            XCTAssertTrue(shelfReads(state).allSatisfy {
                $0.authorized && $0.status == 200 && $0.recursive == "true" && $0.limit == 15 && $0.sort == "SortName"
                    && ($0.types == "Movie" ? $0.ids == [stock.target] : $0.types == "Series" && $0.ids == [stock.actorSeries])
            })
        }
        func focusMovieShelf() {
            focusHomeOptions()
            reach(series, .up, moves: 5)
            reach(movie, .up, moves: 5)
            XCTAssertTrue(movieHeading.exists && seriesHeading.exists, app.debugDescription)
            XCTAssertLessThan(movieHeading.frame.minY, seriesHeading.frame.minY)
            XCTAssertFalse(app.buttons["catalog.item.\(stock.deniedItem)"].firstMatch.exists)
        }

        func playExactTitle(id: String, source: String, overview: String, heading: XCUIElement,
                            card: XCUIElement, ticks: Int64, expectedWrites: Int = 0,
                            verifyPicture: (() async throws -> Void)? = nil) async throws {
            let details = app.staticTexts.matching(NSPredicate(format: "label == %@", overview)).firstMatch
            remote.press(.select)
            XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
            let play = app.buttons["detail.play"].firstMatch
            XCTAssertEqual(play.label, "Resume")
            let detailActions = [play, app.buttons["detail.favorite"].firstMatch,
                                 app.buttons["detail.personal-rating"].firstMatch, app.buttons["detail.moreActions"].firstMatch]
            for _ in 0..<6 where !detailActions.contains(where: focused) { remote.press(.down) }
            reach(play, .left, moves: 6)
            remote.press(.select)
            XCTAssertTrue(player.waitForExistence(timeout: 12), app.debugDescription)
            let playing = try await received("The exact favorite must start on its saved stock bookmark and advance.") {
                $0.transport.contains { $0.event == "start" } &&
                    $0.transport.contains { $0.event == "progress" && ($0.position ?? 0) > ticks + 5_000_000 }
            }
            let start = try XCTUnwrap(playing.transport.first { $0.event == "start" })
            XCTAssertEqual(start.position, ticks)
            XCTAssertEqual(start.source, source)
            XCTAssertEqual(start.method, "DirectPlay")
            let session = try XCTUnwrap(start.session)
            try await verifyPicture?()
            remote.press(.menu)
            XCTAssertTrue(player.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(details.exists)
            remote.press(.menu)
            XCTAssertTrue(details.waitForNonExistence(timeout: 8), app.debugDescription)
            try await waitUntilFocused(card)
            XCTAssertTrue(heading.exists, app.debugDescription)
            let stopped = try await received("The exact original favorite play session must report Stop.") {
                $0.transport.contains { $0.event == "stop" && $0.session == session }
            }
            XCTAssertTrue(stopped.transport.allSatisfy { $0.item == id && $0.authorized && (200..<300).contains($0.status) })
            XCTAssertEqual(stopped.transport.filter { ["negotiate", "start", "stop"].contains($0.event) }.map(\.event),
                           ["negotiate", "start", "stop"])
            XCTAssertEqual(stopped.writes.count, expectedWrites)
        }

        func playExactMovie(expectedWrites: Int = 0) async throws {
            try await playExactTitle(id: stock.target, source: stock.source, overview: stock.synopsis,
                                    heading: movieHeading, card: movie, ticks: stock.ticks, expectedWrites: expectedWrites)
        }

        func switchToPeer() {
            focusTabs()
            reach(settings, .right, moves: 6)
            let accounts = app.buttons["Switch or Add Account"].firstMatch
            if !accounts.waitForExistence(timeout: 2) { remote.press(.select) }
            reach(accounts, .down)
            remote.press(.select)
            let peer = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", stock.peerName)).firstMatch
            XCTAssertTrue(peer.waitForExistence(timeout: 8), app.debugDescription)
            reach(peer, .down, moves: 9)
            remote.press(.select)
            XCTAssertTrue(anchor.waitForExistence(timeout: 12), app.debugDescription)
        }

        if let removesFavoriteType {
            let removal = try XCTUnwrap(stock.removal)
            XCTAssertEqual(removal.type, removesFavoriteType)
            let episodes = stock.episodes
            let removesEpisode = removesFavoriteType == "Episode"
            let removesShow = removesFavoriteType == "Series"
            let shelfName = removesEpisode ? "Favorite Episodes" : removesShow ? "Favorite Shows" : "Favorite Movies"
            let ids = try XCTUnwrap(removesEpisode ? episodes?.ids : stock.pages?[removesFavoriteType]?["name"])
            let index = try XCTUnwrap(ids.firstIndex(of: removal.target))
            XCTAssertEqual(index, 16)
            XCTAssertNotEqual(removal.target, removal.peer)
            XCTAssertNotEqual(removal.target, removal.series)
            XCTAssertNotEqual(removal.target, stock.target)
            func card(_ id: String) -> XCUIElement { app.buttons["catalog.item.\(id)"].firstMatch }
            func typedReads(_ state: Receipt) -> [Receipt.Query] {
                shelfReads(state).filter { $0.types == removesFavoriteType }
            }
            func traverseRight(_ ids: ArraySlice<String>) async throws {
                for id in ids {
                    remote.press(.right)
                    try await waitUntilFocused(card(id))
                }
            }
            let selected = card(removal.target)
            let neighbor = card(ids[index + 1])
            let remove = app.descendants(matching: .any)["Remove from Favorites"].firstMatch
            let refusal = app.alerts["Could Not Update Favorites"].firstMatch
            XCTAssertTrue(anchor.waitForExistence(timeout: 12), app.debugDescription)
            let initial = try await received("The exact local favorite shelf and its typed sibling must load before context actions.") {
                let other = shelfReads($0).contains { query in
                    removesShow ? query.types == "Movie" && query.ids == [stock.target]
                        : query.types == "Series" && query.ids.contains(removal.series)
                }
                return !typedReads($0).isEmpty && other
            }
            XCTAssertEqual(typedReads(initial).map(\.offset), [0])
            XCTAssertTrue(initial.writes.isEmpty && initial.transport.isEmpty && initial.favorites.allSatisfy { $0.role == "primary" })
            focusHomeOptions()
            if !removesEpisode && !removesShow { reach(card(removal.series), .up, moves: 5) }
            reach(card(ids[0]), .up, moves: 5)
            try await traverseRight(ids[1...index])
            XCTAssertEqual(selected.label, removal.name)
            let paged = try await received("The removal target must be on a genuine second typed page.") {
                typedReads($0).contains { $0.offset == 15 && $0.ids.contains(removal.target) }
            }
            XCTAssertEqual(typedReads(paged).map(\.offset), [0, 15])
            XCTAssertTrue(typedReads(paged).allSatisfy { $0.authorized && $0.limit == 15 && $0.total == ids.count && $0.status == 200
                    && $0.sort == (removesEpisode ? "DateCreated,SortName" : "SortName") && $0.direction == "Ascending" })
            XCTAssertTrue(paged.writes.isEmpty && paged.transport.isEmpty)

            func openRemoveMenu() async throws {
                try await waitUntilFocused(selected)
                remote.press(.select, forDuration: 1)
                XCTAssertTrue(remove.waitForExistence(timeout: 8),
                              "The Apple TV local \(shelfName) card must offer Remove from Favorites.")
                if removesShow {
                    reach(remove, .down, moves: 7)
                } else {
                    let title = NSPredicate(format: "elementType == %d AND label == %@",
                                            XCUIElement.ElementType.staticText.rawValue, removal.name)
                    let menu = app.collectionViews.containing(title).firstMatch
                    XCTAssertTrue(menu.exists, app.debugDescription)
                    let action = menu.cells.containing(NSPredicate(format: "label == %@", "Remove from Favorites")).firstMatch
                    remote.press(.down)
                    try await waitUntilFocused(action)
                }
            }
            try await openRemoveMenu()
            let focusedOnly = try await receipt()
            XCTAssertTrue(focusedOnly.removalFlow.isEmpty && focusedOnly.writes.isEmpty && focusedOnly.transport.isEmpty)
            XCTAssertEqual(focusedOnly.favorites.count, paged.favorites.count)
            remote.press(.menu)
            XCTAssertTrue(remove.waitForNonExistence(timeout: 8), app.debugDescription)
            try await waitUntilFocused(selected)
            let cancelled = try await receipt()
            XCTAssertTrue(cancelled.removalFlow.isEmpty && cancelled.writes.isEmpty && cancelled.transport.isEmpty)
            XCTAssertEqual(cancelled.favorites.count, paged.favorites.count)

            if removal.refused {
                try await openRemoveMenu()
                remote.press(.select)
                XCTAssertTrue(refusal.waitForExistence(timeout: 8), app.debugDescription)
                let rejected = try await received("The deliberate refused removal must leave the exact authorized title intact.") {
                    $0.writes.count == 1
                }
                XCTAssertEqual(rejected.removalFlow.map(\.method), ["GET", "DELETE"])
                XCTAssertEqual(rejected.removalFlow.map(\.status), [200, 403])
                XCTAssertEqual(rejected.removalFlow.map(\.favorite), [true, nil])
                XCTAssertTrue(rejected.removalFlow.allSatisfy(\.authorized))
                XCTAssertEqual(rejected.writes.map(\.status), [403])
                XCTAssertTrue(rejected.writes.allSatisfy { $0.authorized && $0.item == removal.target })
                XCTAssertTrue(selected.exists && rejected.transport.isEmpty)
                remote.press(.select)
                XCTAssertTrue(refusal.waitForNonExistence(timeout: 8), app.debugDescription)
                try await waitUntilFocused(selected)
            }

            try await openRemoveMenu()
            remote.press(.select)
            let accepted = try await received("One deliberate removal must be accepted for the exact authorized title.") {
                $0.removalFlow.last?.favorite == false
            }
            let expectedMethods = ["GET", "DELETE", "GET"]
            let allMethods = removal.refused ? ["GET", "DELETE"] + expectedMethods : expectedMethods
            let change = accepted.removalFlow.suffix(3)
            XCTAssertEqual(accepted.removalFlow.map(\.method), allMethods)
            XCTAssertEqual(change.map(\.favorite), [true, nil, false])
            XCTAssertTrue(change.allSatisfy { $0.authorized && (200..<300).contains($0.status) })
            XCTAssertTrue(selected.waitForNonExistence(timeout: 8), app.debugDescription)
            try await waitUntilFocused(neighbor)
            XCTAssertEqual(accepted.writes.filter { (200..<300).contains($0.status) }.count, 1)
            XCTAssertTrue(accepted.writes.allSatisfy { $0.authorized && $0.item == removal.target })
            XCTAssertTrue(accepted.transport.isEmpty)
            XCTAssertEqual(typedReads(accepted).map(\.offset), [0, 15])
            let otherReads = shelfReads(accepted).filter { $0.types != removesFavoriteType }
            XCTAssertEqual(otherReads.map(\.offset), removesEpisode ? [0, 0] : [0])
            XCTAssertTrue(otherReads.contains {
                removesShow ? $0.types == "Movie" && $0.ids == [stock.target]
                    : $0.types == "Series" && $0.ids.contains(removal.series)
            })

            try await traverseRight(ids[(index + 2)...])
            let continued = try await received("The exact surviving favorites must fill the remainder of the local cursor.") {
                typedReads($0).contains { $0.offset == 29 && $0.ids == Array(ids[30...]) }
            }
            XCTAssertEqual(typedReads(continued).map(\.offset), [0, 15, 29])
            let tail = try XCTUnwrap(typedReads(continued).last)
            XCTAssertEqual(tail.total, ids.count - 1)
            XCTAssertTrue(tail.authorized && tail.status == 200 && tail.limit == 15)
            if removesEpisode {
                let survivor = try XCTUnwrap(episodes)
                let heading = app.staticTexts["catalog.shelf.heading.supplement:favoriteEpisodes"].firstMatch
                try await playExactTitle(id: survivor.target, source: survivor.source, overview: survivor.overview,
                                         heading: heading, card: card(survivor.target), ticks: stock.ticks,
                                         expectedWrites: accepted.writes.count)
            } else if removesShow {
                let survivor = try XCTUnwrap(stock.showRemoval)
                let season = card(survivor.season)
                let first = card(try XCTUnwrap(survivor.episodes.first))
                let episode = card(survivor.episode)
                let showDetails = app.staticTexts[survivor.showOverview].firstMatch
                let seasons = app.staticTexts["Seasons"].firstMatch
                let episodesHeading = app.staticTexts["Episodes"].firstMatch
                remote.press(.select)
                XCTAssertTrue(showDetails.waitForExistence(timeout: 8), app.debugDescription)
                XCTAssertTrue(seasons.waitForExistence(timeout: 8), app.debugDescription)
                reach(season, .down, moves: 10)
                remote.press(.select)
                XCTAssertTrue(episodesHeading.waitForExistence(timeout: 8), app.debugDescription)
                reach(first, .down, moves: 8)
                reach(episode, .right, moves: 3)
                let browsed = try await received("The surviving show must open only its authorized Season and exact Episodes.") {
                    $0.showHierarchy.contains {
                        $0.event == "Seasons" && $0.series == survivor.show && $0.authorized
                            && $0.status == 200 && $0.ids == [survivor.season]
                    } && $0.showHierarchy.contains {
                        $0.event == "Episodes" && $0.series == survivor.show && $0.season == survivor.season
                            && $0.authorized && $0.status == 200 && $0.ids == survivor.episodes
                    }
                }
                XCTAssertTrue(browsed.showHierarchy.allSatisfy { $0.series == survivor.show && $0.authorized })
                XCTAssertTrue(browsed.transport.isEmpty)
                try await playExactTitle(id: survivor.episode, source: survivor.source, overview: survivor.episodeOverview,
                                         heading: episodesHeading, card: episode, ticks: stock.ticks,
                                         expectedWrites: accepted.writes.count)
                remote.press(.menu)
                XCTAssertTrue(episodesHeading.waitForNonExistence(timeout: 8), app.debugDescription)
                XCTAssertTrue(showDetails.exists)
                try await waitUntilFocused(season)
                remote.press(.menu)
                XCTAssertTrue(showDetails.waitForNonExistence(timeout: 8), app.debugDescription)
                try await waitUntilFocused(card(survivor.show))
                let returned = try await receipt()
                XCTAssertEqual(typedReads(returned).map(\.offset), [0, 15, 29])
            } else {
                try await playExactMovie(expectedWrites: accepted.writes.count)
            }
            let saved = stock.primaryFavorites.filter { $0 != removal.target }
            try await checkLibrary(saved, role: "primary", visibleIDs: [ids[0]])
            switchToPeer()
            let peerState = try await received("The ordinary peer must still see its separate same-named favorite.") {
                shelfReads($0, role: "peer").contains { $0.types == removesFavoriteType && $0.ids.contains(removal.peer) }
            }
            XCTAssertFalse(card(removal.target).exists)
            XCTAssertTrue(peerState.writes.allSatisfy { $0.authorized && $0.item == removal.target })
            try await checkLibrary(stock.peerFavorites, role: "peer", visibleIDs: [removal.peer])
            let final = try await receipt()
            XCTAssertEqual(final.writes.count, accepted.writes.count)
            XCTAssertEqual(final.removalFlow.count, accepted.removalFlow.count)
            return
        }

        if checksAlbums || checksSongs {
            let selection = try XCTUnwrap(checksSongs ? stock.songs : stock.albums)
            let shelfName = checksSongs ? "Favorite Songs" : "Favorite Albums"
            let type = checksSongs ? "Audio" : "MusicAlbum"
            let row = checksSongs ? "favoriteSongs" : "favoriteAlbums"
            XCTAssertEqual(selection.ids.count, 21)
            XCTAssertEqual(selection.ids.last, selection.target)
            XCTAssertNotEqual(selection.target, selection.peer)
            XCTAssertNotEqual(selection.track, selection.peerTrack)
            let heading = app.staticTexts["catalog.shelf.heading.supplement:\(row)"].firstMatch
            let play = app.buttons["detail.play"].firstMatch
            let detail = checksSongs ? play : app.staticTexts["Tracks"].firstMatch
            func card(_ id: String) -> XCUIElement { app.buttons["catalog.item.\(id)"].firstMatch }
            func reads(_ state: Receipt, role: String = "primary") -> [Receipt.Query] {
                shelfReads(state, role: role).filter { $0.types == type }
            }
            func exactPages(_ requests: [Receipt.Query], offsets: [Int], ids: [String], direction: String) {
                XCTAssertEqual(requests.map(\.limit), offsets.map { _ in 15 },
                               "\(shelfName) must use 15-item cursor requests through the existing shelf.")
                XCTAssertEqual(requests.map(\.offset), offsets)
                for query in requests {
                    XCTAssertTrue(query.authorized && query.status == 200 && query.total == ids.count
                                  && query.sort == "SortName" && query.direction == direction && query.recursive == "true")
                    XCTAssertEqual(query.ids, Array(ids.dropFirst(query.offset).prefix(15)))
                }
            }
            func sawSelection(_ state: Receipt, role: String, id: String, track: String) -> Bool {
                let sawDetails = state.artists.contains {
                    $0.event == "details" && $0.item == id && $0.ids == [id]
                        && $0.role == role && $0.authorized && $0.status == 200
                }
                if checksSongs { return sawDetails }
                return sawDetails && state.artists.contains {
                    $0.event == "tracks" && $0.item == id && $0.ids == [track]
                        && $0.role == role && $0.authorized && $0.status == 200
                }
            }
            func reachSavedAudioRow(_ firstItem: XCUIElement) {
                focusHomeOptions()
                reach(firstItem, .up, moves: 5)
                XCTAssertTrue(heading.exists)
            }

            let first = try await received("The saved \(shelfName) row must load for the ordinary viewer.") {
                !reads($0).isEmpty
            }
            exactPages(reads(first), offsets: [0], ids: selection.ids, direction: "Descending")
            XCTAssertTrue(anchor.waitForExistence(timeout: 12), app.debugDescription)
            let actor = card(selection.target)
            XCTAssertFalse(actor.exists)
            reachSavedAudioRow(card(selection.ids[0]))
            reach(card(selection.ids[6]), .right, moves: 8)
            exactPages(reads(try await receipt()), offsets: [0], ids: selection.ids, direction: "Descending")
            remote.press(.right)
            let second = try await received("Focus at the \(shelfName) page tail must request the same authorized typed order at offset 15.") {
                reads($0).contains { $0.offset == 15 }
            }
            exactPages(reads(second), offsets: [0, 15], ids: selection.ids, direction: "Descending")
            reach(actor, .right, moves: 15)
            XCTAssertFalse(card(selection.peer).exists || card(selection.nonFavorite).exists)

            remote.press(.select)
            XCTAssertTrue(detail.waitForExistence(timeout: 8), app.debugDescription)
            let track = checksSongs ? play :
                app.buttons.matching(NSPredicate(format: "label CONTAINS %@", selection.trackName)).firstMatch
            XCTAssertTrue(track.waitForExistence(timeout: 8), app.debugDescription)
            let browsed = try await received("The page-two selection must use the exact authorized detail and audio identity.") {
                sawSelection($0, role: "primary", id: selection.target, track: selection.track)
            }
            XCTAssertTrue(browsed.transport.isEmpty)
            if checksSongs {
                XCTAssertEqual(play.label, "Play")
                if !focused(play) { remote.press(.down) }
                reach(play, .left, moves: 6)
            } else {
                reach(track, .down, moves: 8)
            }
            remote.press(.select)
            XCTAssertTrue(player.waitForExistence(timeout: 12), app.debugDescription)
            let artistLabel = app.staticTexts["playback.music.artist"].firstMatch
            let albumLabel = app.staticTexts["playback.music.album"].firstMatch
            XCTAssertTrue(artistLabel.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(artistLabel.label, selection.name)
            XCTAssertEqual(albumLabel.label, selection.albumName)
            let playing = try await received("The exact authorized track must direct-play and advance.") {
                $0.transport.contains { $0.item == selection.track && $0.event == "progress" && ($0.position ?? 0) > 5_000_000 }
                    && $0.artists.contains { $0.event == "audio" && $0.item == selection.track && $0.role == "primary"
                        && $0.authorized && (200..<300).contains($0.status) }
            }
            let start = try XCTUnwrap(playing.transport.first { $0.event == "start" })
            XCTAssertEqual(start.item, selection.track)
            XCTAssertEqual(start.source, selection.source)
            XCTAssertEqual(start.method, "DirectPlay")
            let session = try XCTUnwrap(start.session)
            remote.press(.menu)
            XCTAssertTrue(player.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(detail.exists)
            remote.press(.menu)
            XCTAssertTrue(detail.waitForNonExistence(timeout: 8), app.debugDescription)
            try await waitUntilFocused(actor)
            let stopped = try await received("Back must send one accepted Stop for the same exact track.") {
                $0.transport.contains { $0.event == "stop" && $0.session == session }
            }
            XCTAssertTrue(stopped.transport.allSatisfy { $0.item == selection.track && $0.authorized && (200..<300).contains($0.status) })
            XCTAssertEqual(stopped.transport.filter { ["negotiate", "start", "stop"].contains($0.event) }.map(\.event),
                           ["negotiate", "start", "stop"])
            exactPages(reads(stopped), offsets: [0, 15], ids: selection.ids, direction: "Descending")

            app.terminate()
            app.launch()
            XCTAssertTrue(anchor.waitForExistence(timeout: 12), app.debugDescription)
            let relaunched = try await received("Relaunch must restore the enabled \(shelfName) shelf and saved order.") {
                reads($0).count > reads(stopped).count
            }
            exactPages(reads(relaunched), offsets: [0, 15, 0], ids: selection.ids, direction: "Descending")
            reachSavedAudioRow(card(selection.ids[0]))
            try await checkLibrary(selection.primaryLibrary, role: "primary", visibleIDs: [checksSongs ? selection.target : stock.target])

            switchToPeer()
            let peer = try await received("The peer must see only their own ascending \(shelfName) page.") {
                !reads($0, role: "peer").isEmpty
            }
            exactPages(reads(peer, role: "peer"), offsets: [0], ids: [selection.peer], direction: "Ascending")
            let peerCard = card(selection.peer)
            reachSavedAudioRow(peerCard)
            XCTAssertFalse(actor.exists)
            remote.press(.select)
            XCTAssertTrue(detail.waitForExistence(timeout: 8), app.debugDescription)
            let scoped = try await received("The peer must receive only their authorized same-named selection.") {
                sawSelection($0, role: "peer", id: selection.peer, track: selection.peerTrack)
            }
            XCTAssertEqual(scoped.artists.filter { $0.role == "primary" }.count,
                           relaunched.artists.filter { $0.role == "primary" }.count)
            remote.press(.menu)
            XCTAssertTrue(detail.waitForNonExistence(timeout: 8), app.debugDescription)
            try await waitUntilFocused(peerCard)
            try await checkLibrary(selection.peerLibrary, role: "peer", visibleIDs: [checksSongs ? selection.peer : stock.deniedItem])
            let final = try await receipt()
            exactPages(reads(final), offsets: [0, 15, 0], ids: selection.ids, direction: "Descending")
            exactPages(reads(final, role: "peer"), offsets: [0], ids: [selection.peer], direction: "Ascending")
            let otherType = checksSongs ? "MusicAlbum" : "Audio"
            XCTAssertFalse(final.favorites.contains { $0.event == "shelf" && $0.types == otherType })
            XCTAssertTrue(final.writes.isEmpty)
            XCTAssertEqual(final.transport.filter { $0.event == "start" }.map(\.item), [selection.track])
            return
        }

        if checksArtists {
            let artists = try XCTUnwrap(stock.artists)
            XCTAssertEqual(artists.ids.count, 17)
            XCTAssertEqual(artists.ids.last, artists.target)
            XCTAssertNotEqual(artists.target, artists.peer)
            XCTAssertNotEqual(artists.album, artists.peerAlbum)
            XCTAssertNotEqual(artists.track, artists.peerTrack)
            let toggle = app.switches["home.row.supplement:favoriteArtists"].firstMatch
            let heading = app.staticTexts["catalog.shelf.heading.supplement:favoriteArtists"].firstMatch
            let albums = app.staticTexts["Albums"].firstMatch
            let tracks = app.staticTexts["Tracks"].firstMatch
            func card(_ id: String) -> XCUIElement { app.buttons["catalog.item.\(id)"].firstMatch }
            func reads(_ state: Receipt, role: String = "primary") -> [Receipt.Query] {
                shelfReads(state, role: role).filter { $0.types == "MusicArtist" }
            }
            func exactPages(_ requests: [Receipt.Query], offsets: [Int], ids: [String], direction: String) {
                XCTAssertEqual(requests.map(\.offset), offsets)
                for query in requests {
                    XCTAssertTrue(query.authorized && query.status == 200 && query.limit == 15 && query.total == ids.count
                                  && query.sort == "SortName" && query.direction == direction && query.recursive == "true")
                    XCTAssertEqual(query.ids, Array(ids.dropFirst(query.offset).prefix(15)))
                }
            }
            func sawPath(_ state: Receipt, role: String, artist: String, album: String, track: String?) -> Bool {
                func saw(_ event: String, item: String, ids: [String]) -> Bool {
                    state.artists.contains {
                        $0.event == event && $0.item == item && $0.ids == ids && $0.role == role && $0.authorized && $0.status == 200
                    }
                }
                return saw("details", item: artist, ids: [artist]) && saw("albums", item: artist, ids: [album])
                    && (track.map { saw("tracks", item: album, ids: [$0]) } ?? true)
            }

            XCTAssertTrue(anchor.waitForExistence(timeout: 12), app.debugDescription)
            let initial = try await received("The independent Genre loads while Favorites is off.") {
                $0.catalog.contains { $0.event == "genreMembers" && $0.role == "primary" && $0.genre == stock.genre && $0.authorized }
            }
            XCTAssertTrue(initial.favorites.isEmpty)
            XCTAssertTrue(initial.artists.isEmpty)
            XCTAssertFalse(heading.exists)
            openEditor()
            reachMaster()
            XCTAssertEqual(master.value as? String, "0")
            XCTAssertFalse(toggle.exists)
            remote.press(.select)
            try await waitUntilFocused(master)
            reach(group, .up, moves: 15)
            XCTAssertEqual(group.value as? String, "Collapsed")
            remote.press(.select)
            reach(toggle, .down, moves: 10, message: "Edit Home must expose the individually disabled Favorite Artists row.")
            XCTAssertEqual(toggle.value as? String, "0")
            let beforeEnable = try await receipt()
            XCTAssertTrue(reads(beforeEnable).isEmpty)
            remote.press(.select)
            leaveEditor()

            let first = try await received("Favorite Artists must request only MusicArtist favorites under the active viewer.") {
                !reads($0).isEmpty
            }
            exactPages(reads(first), offsets: [0], ids: artists.ids, direction: "Descending")
            focusHomeOptions()
            reach(card(artists.ids[0]), .up, moves: 5)
            reach(card(artists.ids[6]), .right, moves: 8)
            exactPages(reads(try await receipt()), offsets: [0], ids: artists.ids, direction: "Descending")
            remote.press(.right)
            let second = try await received("The Artist continuation must retain the exact type and order.") {
                reads($0).contains { $0.offset == 15 }
            }
            exactPages(reads(second), offsets: [0, 15], ids: artists.ids, direction: "Descending")
            let actor = card(artists.target)
            reach(actor, .right, moves: 12)
            XCTAssertFalse(card(artists.peer).exists || card(artists.nonFavorite).exists)
            let album = card(artists.album)
            remote.press(.select)
            XCTAssertTrue(albums.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(album.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(card(artists.peerAlbum).exists)
            reach(album, .down, moves: 8)
            remote.press(.select)
            XCTAssertTrue(tracks.waitForExistence(timeout: 8), app.debugDescription)
            let track = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", artists.trackName)).firstMatch
            XCTAssertTrue(track.waitForExistence(timeout: 8), app.debugDescription)
            let browsed = try await received("The exact Artist and Album must use the ordinary authorized item routes.") {
                sawPath($0, role: "primary", artist: artists.target, album: artists.album, track: artists.track)
            }
            XCTAssertTrue(browsed.transport.isEmpty)
            reach(track, .down, moves: 8)
            remote.press(.select)
            XCTAssertTrue(player.waitForExistence(timeout: 12), app.debugDescription)
            let artistLabel = app.staticTexts["playback.music.artist"].firstMatch
            let albumLabel = app.staticTexts["playback.music.album"].firstMatch
            XCTAssertTrue(artistLabel.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(artistLabel.label, artists.name)
            XCTAssertEqual(albumLabel.label, artists.albumName)
            let playing = try await received("The exact silent track must be delivered and advance under the active viewer.") {
                $0.transport.contains { $0.item == artists.track && $0.event == "progress" && ($0.position ?? 0) > 5_000_000 }
                    && $0.artists.contains { $0.event == "audio" && $0.item == artists.track && $0.role == "primary"
                        && $0.authorized && (200..<300).contains($0.status) }
            }
            let start = try XCTUnwrap(playing.transport.first { $0.event == "start" })
            XCTAssertEqual(start.item, artists.track)
            XCTAssertEqual(start.source, artists.source)
            XCTAssertEqual(start.method, "DirectPlay")
            let session = try XCTUnwrap(start.session)
            remote.press(.menu)
            XCTAssertTrue(player.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(tracks.exists)
            remote.press(.menu)
            XCTAssertTrue(tracks.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(albums.exists)
            try await waitUntilFocused(album)
            remote.press(.menu)
            XCTAssertTrue(albums.waitForNonExistence(timeout: 8), app.debugDescription)
            try await waitUntilFocused(actor)
            let stopped = try await received("Back must send one accepted Stop for the selected track.") {
                $0.transport.contains { $0.event == "stop" && $0.session == session }
            }
            XCTAssertTrue(stopped.transport.allSatisfy { $0.item == artists.track && $0.authorized && (200..<300).contains($0.status) })
            XCTAssertEqual(stopped.transport.filter { ["negotiate", "start", "stop"].contains($0.event) }.map(\.event),
                           ["negotiate", "start", "stop"])
            XCTAssertTrue(stopped.writes.isEmpty)
            exactPages(reads(stopped), offsets: [0, 15], ids: artists.ids, direction: "Descending")
            app.terminate()
            app.launch()
            XCTAssertTrue(anchor.waitForExistence(timeout: 12), app.debugDescription)
            let relaunched = try await received("The enabled Artist row and its sort must survive relaunch.") {
                reads($0).count > reads(stopped).count
            }
            exactPages(reads(relaunched), offsets: [0, 15, 0], ids: artists.ids, direction: "Descending")
            focusHomeOptions()
            reach(card(artists.ids[0]), .up, moves: 5)
            XCTAssertTrue(heading.exists)
            try await checkLibrary(artists.primaryLibrary, role: "primary", visibleIDs: [stock.target])

            switchToPeer()
            let peer = try await received("The peer must see only their separately authorized artist.") {
                !reads($0, role: "peer").isEmpty
            }
            exactPages(reads(peer, role: "peer"), offsets: [0], ids: [artists.peer], direction: "Ascending")
            focusHomeOptions()
            let peerCard = card(artists.peer)
            reach(peerCard, .up, moves: 5)
            XCTAssertFalse(card(artists.target).exists)
            remote.press(.select)
            XCTAssertTrue(card(artists.peerAlbum).waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(album.exists)
            let scoped = try await received("The peer's exact same-named album must belong to the peer artist.") {
                sawPath($0, role: "peer", artist: artists.peer, album: artists.peerAlbum, track: nil)
            }
            XCTAssertEqual(scoped.artists.filter { $0.role == "primary" }.count, relaunched.artists.filter { $0.role == "primary" }.count)
            remote.press(.menu)
            XCTAssertTrue(albums.waitForNonExistence(timeout: 8), app.debugDescription)
            try await waitUntilFocused(peerCard)
            try await checkLibrary(artists.peerLibrary, role: "peer", visibleIDs: [stock.deniedItem])
            let final = try await receipt()
            exactPages(reads(final), offsets: [0, 15, 0], ids: artists.ids, direction: "Descending")
            XCTAssertTrue(final.writes.isEmpty)
            XCTAssertEqual(final.transport.filter { $0.event == "start" }.map(\.item), [artists.track])
            return
        }

        if checksMusicVideos {
            let videos = try XCTUnwrap(stock.musicVideos)
            XCTAssertEqual(videos.ids.count, 17)
            XCTAssertEqual(videos.ids.last, videos.target)
            XCTAssertNotEqual(videos.target, videos.peer)
            XCTAssertNotEqual(videos.source, videos.peerSource)
            let toggle = app.switches["home.row.supplement:favoriteMusicVideos"].firstMatch
            let heading = app.staticTexts["catalog.shelf.heading.supplement:favoriteMusicVideos"].firstMatch
            func card(_ id: String) -> XCUIElement { app.buttons["catalog.item.\(id)"].firstMatch }
            func musicVideoReads(_ state: Receipt, role: String = "primary") -> [Receipt.Query] {
                shelfReads(state, role: role).filter { $0.types == "MusicVideo" }
            }
            func exactPages(_ requests: [Receipt.Query], offsets: [Int], ids: [String], sort: String) {
                XCTAssertEqual(requests.map(\.offset), offsets)
                for query in requests {
                    XCTAssertTrue(query.authorized && query.status == 200 && query.limit == 15 && query.total == ids.count
                                  && query.sort == sort && query.direction == "Ascending" && query.recursive == "true")
                    XCTAssertEqual(query.ids, Array(ids.dropFirst(query.offset).prefix(15)))
                }
            }
            func verifyMovingPicture() async throws {
                let point = CGPoint(x: app.frame.midX, y: app.frame.height * 0.40 + app.frame.minY)
                let deadline = ContinuousClock.now + .seconds(5)
                var blue: [UInt8]?
                var green: [UInt8]?
                repeat {
                    let pixel = try screenshotColor(in: app, at: point)
                    let rgb = pixel.map(Int.init)
                    if rgb[2] - rgb[1] > 65 && rgb[2] - rgb[0] > 65 { blue = pixel }
                    if rgb[1] - rgb[2] > 65 && rgb[1] - rgb[0] > 65 { green = pixel }
                    if blue != nil && green != nil { break }
                    try await Task.sleep(for: .milliseconds(150))
                } while ContinuousClock.now < deadline
                let samples = "Silent Music Video playback colors: blue \(try XCTUnwrap(blue)), green \(try XCTUnwrap(green))."
                let attachment = XCTAttachment(string: samples)
                attachment.name = "Rendered synthetic video pixels"
                attachment.lifetime = .keepAlways
                add(attachment)
                print(samples)
            }

            XCTAssertTrue(anchor.waitForExistence(timeout: 12), app.debugDescription)
            let initial = try await received("The independent Genre should load before the Favorites master is enabled.") {
                $0.catalog.contains { $0.event == "genreMembers" && $0.role == "primary" && $0.genre == stock.genre && $0.authorized }
            }
            XCTAssertTrue(initial.favorites.isEmpty)
            XCTAssertFalse(heading.exists)
            openEditor()
            reachMaster()
            XCTAssertEqual(master.value as? String, "0")
            XCTAssertFalse(toggle.exists)
            remote.press(.select)
            try await waitUntilFocused(master)
            reach(group, .up, moves: 15)
            XCTAssertEqual(group.value as? String, "Collapsed")
            remote.press(.select)
            reach(toggle, .down, moves: 10, message: "Edit Home must expose the individually disabled Favorite Music Videos row.")
            XCTAssertEqual(toggle.value as? String, "0")
            let beforeEnable = try await receipt()
            XCTAssertTrue(musicVideoReads(beforeEnable).isEmpty)
            remote.press(.select)
            leaveEditor()

            let first = try await received("The opted-in row must read exact MusicVideo favorites through the authorized scope.") {
                !musicVideoReads($0).isEmpty && sawExactShelves($0)
            }
            let sort = "DateCreated,SortName"
            exactPages(musicVideoReads(first), offsets: [0], ids: videos.ids, sort: sort)
            focusHomeOptions()
            reach(card(videos.ids[0]), .up, moves: 5)
            reach(card(videos.ids[6]), .right, moves: 8)
            exactPages(musicVideoReads(try await receipt()), offsets: [0], ids: videos.ids, sort: sort)
            remote.press(.right)
            let second = try await received("MusicVideo favorites must keep their type and order on the next stock page.") {
                musicVideoReads($0).contains { $0.offset == 15 }
            }
            exactPages(musicVideoReads(second), offsets: [0, 15], ids: videos.ids, sort: sort)
            reach(card(videos.target), .right, moves: 12)
            XCTAssertFalse(card(videos.peer).exists || card(videos.nonFavorite).exists)
            try await playExactTitle(id: videos.target, source: videos.source, overview: videos.overview,
                                    heading: heading, card: card(videos.target), ticks: stock.ticks,
                                    verifyPicture: verifyMovingPicture)
            let returned = try await receipt()
            exactPages(musicVideoReads(returned), offsets: [0, 15], ids: videos.ids, sort: sort)

            app.terminate()
            app.launch()
            XCTAssertTrue(anchor.waitForExistence(timeout: 12), app.debugDescription)
            let persisted = try await received("The enabled Music Videos shelf and its sort must survive relaunch.") {
                musicVideoReads($0).count > musicVideoReads(returned).count
            }
            exactPages(musicVideoReads(persisted), offsets: [0, 15, 0], ids: videos.ids, sort: sort)
            focusHomeOptions()
            reach(card(videos.ids[0]), .up, moves: 5)
            XCTAssertTrue(heading.exists)
            let visible = videos.primaryLibrary.contains(videos.ids[0]) ? videos.ids[0] : stock.target
            try await checkLibrary(videos.primaryLibrary, role: "primary", visibleIDs: [visible])
            let beforePeer = try await receipt()

            switchToPeer()
            let peerState = try await received("The peer must receive only the separately authorized same-named MusicVideo.") {
                !musicVideoReads($0, role: "peer").isEmpty
            }
            exactPages(musicVideoReads(peerState, role: "peer"), offsets: [0], ids: [videos.peer], sort: "SortName")
            focusHomeOptions()
            let peerCard = card(videos.peer)
            reach(peerCard, .up, moves: 5)
            XCTAssertFalse(card(videos.target).exists)
            remote.press(.select)
            let peerDetails = app.staticTexts[videos.peerOverview].firstMatch
            XCTAssertTrue(peerDetails.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(app.staticTexts[videos.overview].firstMatch.exists)
            XCTAssertEqual(app.buttons["detail.play"].firstMatch.label, "Resume")
            remote.press(.menu)
            XCTAssertTrue(peerDetails.waitForNonExistence(timeout: 8), app.debugDescription)
            try await waitUntilFocused(peerCard)
            try await checkLibrary(videos.peerLibrary, role: "peer")
            let final = try await receipt()
            XCTAssertEqual(musicVideoReads(final).count, musicVideoReads(beforePeer).count)
            XCTAssertTrue(final.writes.isEmpty)
            XCTAssertTrue(final.transport.allSatisfy { $0.item == videos.target })
            return
        }

        if checksPeople {
            let people = try XCTUnwrap(stock.people)
            XCTAssertEqual(people.ids.count, 17)
            XCTAssertEqual(people.ids.last, people.target)
            XCTAssertNotEqual(people.target, people.peer)
            let toggle = app.switches["home.row.supplement:favoritePeople"].firstMatch
            let heading = app.staticTexts["catalog.shelf.heading.supplement:favoritePeople"].firstMatch
            let appearances = app.staticTexts["Appearances"].firstMatch
            func card(_ id: String) -> XCUIElement { app.buttons["catalog.item.\(id)"].firstMatch }
            func peopleReads(_ state: Receipt, role: String = "primary") -> [Receipt.Query] {
                shelfReads(state, role: role).filter { $0.types == "Person" }
            }
            func exactPeoplePages(_ requests: [Receipt.Query], offsets: [Int], ids: [String]) {
                XCTAssertEqual(requests.map(\.offset), offsets)
                for query in requests {
                    XCTAssertTrue(query.authorized && query.status == 200 && query.limit == 15 && query.total == ids.count
                                  && query.sort == "SortName" && query.direction == "Ascending" && query.recursive == "true")
                    XCTAssertEqual(query.ids, Array(ids.dropFirst(query.offset).prefix(15)))
                }
            }
            func openPerson(_ id: String, name: String, role: String, relatedMovie: String) async throws {
                remote.press(.select)
                let nameLabel = app.staticTexts[name].firstMatch
                XCTAssertTrue(nameLabel.waitForExistence(timeout: 8), app.debugDescription)
                _ = try await received("Person Details and appearances must use the same exact authorized Person ID.") {
                    let requests = $0.people.filter { $0.role == role && $0.person == id && $0.authorized }
                    return requests.contains { $0.event == "details" && $0.ids == [id] }
                        && requests.contains { $0.event == "appearances" && $0.ids == [relatedMovie] }
                }
                reach(card(relatedMovie), .down, moves: 12)
                XCTAssertTrue(appearances.exists, app.debugDescription)
                XCTAssertFalse(app.buttons["detail.play"].firstMatch.exists)
            }

            XCTAssertTrue(anchor.waitForExistence(timeout: 12), app.debugDescription)
            let initial = try await received("The independent authorized Genre row should load before the Favorites master is enabled.") {
                $0.catalog.contains { $0.event == "genreMembers" && $0.role == "primary" && $0.genre == stock.genre && $0.authorized }
            }
            XCTAssertTrue(initial.favorites.isEmpty)
            XCTAssertFalse(heading.exists)
            openEditor()
            reachMaster()
            XCTAssertEqual(master.value as? String, "0")
            XCTAssertFalse(toggle.exists)
            remote.press(.select)
            try await waitUntilFocused(master)
            reach(group, .up, moves: 15)
            XCTAssertEqual(group.value as? String, "Collapsed")
            remote.press(.select)
            reach(toggle, .down, moves: 8, message: "Edit Home must expose the individually disabled Favorite People row.")
            XCTAssertEqual(toggle.value as? String, "0")
            let beforeEnable = try await receipt()
            XCTAssertTrue(peopleReads(beforeEnable).isEmpty)
            remote.press(.select)
            leaveEditor()

            let first = try await received("The explicit Person shelf must fetch exact authorized favorites without substituting media.") {
                !peopleReads($0).isEmpty && sawExactShelves($0)
            }
            exactPeoplePages(peopleReads(first), offsets: [0], ids: people.ids)
            focusHomeOptions()
            reach(card(people.ids[0]), .up, moves: 5)
            reach(card(people.ids[6]), .right, moves: 8)
            exactPeoplePages(peopleReads(try await receipt()), offsets: [0], ids: people.ids)
            remote.press(.right)
            let second = try await received("Favorite People must continue the exact same type and viewer scope at offset 15.") {
                peopleReads($0).contains { $0.offset == 15 }
            }
            exactPeoplePages(peopleReads(second), offsets: [0, 15], ids: people.ids)
            reach(card(people.target), .right, moves: 12)
            XCTAssertFalse(card(people.peer).exists || card(people.nonFavorite).exists)
            try await openPerson(people.target, name: people.name, role: "primary", relatedMovie: stock.target)
            XCTAssertFalse(card(stock.deniedItem).exists)
            try await playExactTitle(id: stock.target, source: stock.source, overview: stock.synopsis,
                                    heading: appearances, card: movie, ticks: stock.ticks)
            remote.press(.menu)
            XCTAssertTrue(appearances.waitForNonExistence(timeout: 8), app.debugDescription)
            try await waitUntilFocused(card(people.target))
            XCTAssertTrue(heading.exists)
            let returned = try await receipt()
            exactPeoplePages(peopleReads(returned), offsets: [0, 15], ids: people.ids)

            app.terminate()
            app.launch()
            XCTAssertTrue(anchor.waitForExistence(timeout: 12), app.debugDescription)
            let restored = try await received("The enabled Favorite People row should reload its own first page after relaunch.") {
                peopleReads($0).count > peopleReads(returned).count
            }
            exactPeoplePages(peopleReads(restored), offsets: [0, 15, 0], ids: people.ids)
            focusHomeOptions()
            reach(card(people.ids[0]), .up, moves: 5)
            XCTAssertTrue(heading.exists)
            try await checkLibrary(stock.primaryFavorites, role: "primary")
            let beforePeer = try await receipt()

            switchToPeer()
            let peerState = try await received("The independent peer should receive only its saved Person.") {
                !peopleReads($0, role: "peer").isEmpty
            }
            exactPeoplePages(peopleReads(peerState, role: "peer"), offsets: [0], ids: [people.peer])
            focusHomeOptions()
            reach(card(people.peer), .up, moves: 5)
            XCTAssertFalse(card(people.target).exists)
            try await openPerson(people.peer, name: people.peerName, role: "peer", relatedMovie: stock.deniedItem)
            XCTAssertFalse(card(stock.target).exists)
            remote.press(.menu)
            XCTAssertTrue(appearances.waitForNonExistence(timeout: 8), app.debugDescription)
            try await waitUntilFocused(card(people.peer))
            try await checkLibrary(stock.peerFavorites, role: "peer")

            let final = try await receipt()
            XCTAssertEqual(final.people.filter { $0.role == "primary" }.count, beforePeer.people.filter { $0.role == "primary" }.count)
            XCTAssertEqual(peopleReads(final).count, peopleReads(beforePeer).count)
            XCTAssertTrue(final.people.allSatisfy { request in
                let primary = request.role == "primary"
                let person = primary ? people.target : people.peer
                let relatedMovie = primary ? stock.target : stock.deniedItem
                return request.authorized && ["primary", "peer"].contains(request.role) && request.person == person
                    && request.ids == [request.event == "details" ? person : relatedMovie]
            })
            XCTAssertTrue(final.transport.allSatisfy { $0.item == stock.target })
            XCTAssertTrue(final.writes.isEmpty)
            return
        }

        if checksEpisodes {
            let episodes = try XCTUnwrap(stock.episodes)
            XCTAssertEqual(episodes.ids.count, 17)
            XCTAssertEqual(episodes.ids.last, episodes.target)
            XCTAssertNotEqual(episodes.target, episodes.peer)
            XCTAssertNotEqual(episodes.source, episodes.peerSource)
            let episodeToggle = app.switches["home.row.supplement:favoriteEpisodes"].firstMatch
            let episodeHeading = app.staticTexts["catalog.shelf.heading.supplement:favoriteEpisodes"].firstMatch
            func card(_ id: String) -> XCUIElement { app.buttons["catalog.item.\(id)"].firstMatch }
            func episodeReads(_ state: Receipt, role: String = "primary") -> [Receipt.Query] {
                shelfReads(state, role: role).filter { $0.types == "Episode" }
            }
            func exactEpisodePages(_ requests: [Receipt.Query], offsets: [Int], ids: [String], sort: String) {
                XCTAssertEqual(requests.map(\.offset), offsets)
                for query in requests {
                    XCTAssertTrue(query.authorized && query.status == 200 && query.limit == 15 && query.total == ids.count
                                  && query.sort == sort && query.direction == "Ascending" && query.recursive == "true")
                    XCTAssertEqual(query.ids, Array(ids.dropFirst(query.offset).prefix(15)))
                }
            }

            XCTAssertTrue(anchor.waitForExistence(timeout: 12), app.debugDescription)
            let initial = try await received("The independent authorized Genre row should load before Favorites is enabled.") {
                $0.catalog.contains { $0.event == "genreMembers" && $0.role == "primary" && $0.genre == stock.genre && $0.authorized }
            }
            XCTAssertTrue(initial.favorites.isEmpty)
            XCTAssertFalse(episodeHeading.exists)
            openEditor()
            reachMaster()
            XCTAssertEqual(master.value as? String, "0")
            XCTAssertFalse(episodeToggle.exists)
            remote.press(.select)
            try await waitUntilFocused(master)
            reach(group, .up, moves: 15)
            XCTAssertEqual(group.value as? String, "Collapsed")
            remote.press(.select)
            reach(episodeToggle, .down, moves: 8, message: "Edit Home must expose the individually disabled Favorite Episodes row.")
            XCTAssertEqual(episodeToggle.value as? String, "0")
            let beforeEnable = try await receipt()
            XCTAssertTrue(episodeReads(beforeEnable).isEmpty)
            remote.press(.select)
            leaveEditor()

            let first = try await received("The explicit Episode shelf should request its own exact Episode-only stock page.") {
                !episodeReads($0).isEmpty && sawExactShelves($0)
            }
            let sort = "DateCreated,SortName"
            exactEpisodePages(episodeReads(first), offsets: [0], ids: episodes.ids, sort: sort)
            XCTAssertTrue(primaryGenre.exists)
            focusHomeOptions()
            reach(card(episodes.ids[0]), .up, moves: 5)
            reach(card(episodes.ids[6]), .right, moves: 8)
            exactEpisodePages(episodeReads(try await receipt()), offsets: [0], ids: episodes.ids, sort: sort)
            remote.press(.right)
            let second = try await received("Favorite Episodes must continue at its own raw offset while retaining the saved shared sort.") {
                episodeReads($0).contains { $0.offset == 15 }
            }
            exactEpisodePages(episodeReads(second), offsets: [0, 15], ids: episodes.ids, sort: sort)
            XCTAssertEqual(shelfReads(second).filter { $0.types != "Episode" }.map(\.offset), [0, 0])
            reach(card(episodes.target), .right, moves: 12)
            XCTAssertFalse(card(episodes.peer).exists || card(episodes.nonFavorite).exists)
            if playsFavoriteEpisode {
                let pick = try XCTUnwrap(stock.episodePlayback)
                let parent = try XCTUnwrap(stock.episodeSeries)
                XCTAssertEqual(episodes.ids[16], episodes.target)
                XCTAssertEqual(episodes.ids[15], pick.sibling)
                let selected = card(episodes.target)
                let name = selected.label
                let verb = pick.mode == "resume" ? "Resume" : "Play"
                let menuAction = app.descendants(matching: .any)[verb].firstMatch
                let synopsis = app.staticTexts[episodes.overview].firstMatch
                XCTAssertEqual(pick.ticks > 0, pick.mode == "resume")

                func itemDetails(_ state: Receipt) -> [Receipt.Event] {
                    // The inherited relay also classifies the standard /Items/Latest list as a detail.
                    state.details.filter { $0.item != "Latest" }
                }
                func attestPages(_ state: Receipt) {
                    exactEpisodePages(episodeReads(state), offsets: [0, 15], ids: episodes.ids, sort: sort)
                    XCTAssertEqual(shelfReads(state).filter { $0.types != "Episode" }.map(\.offset), [0, 0])
                    XCTAssertTrue(shelfReads(state, role: "peer").isEmpty)
                }
                func attestIdle(_ state: Receipt) {
                    XCTAssertTrue(itemDetails(state).isEmpty && state.transport.isEmpty && state.writes.isEmpty)
                    XCTAssertTrue(state.episodeSeries.isEmpty && state.showHierarchy.isEmpty)
                    attestPages(state)
                }
                func openExactMenu() async throws {
                    try await waitUntilFocused(selected)
                    XCTAssertFalse(focused(card(pick.sibling)), app.debugDescription)
                    remote.press(.select, forDuration: 1)
                    XCTAssertTrue(menuAction.waitForExistence(timeout: 8),
                                  "The Apple TV local Favorite Episode card must offer \(verb).")
                    let title = NSPredicate(format: "elementType == %d AND label == %@",
                                            XCUIElement.ElementType.staticText.rawValue, name)
                    let menu = app.collectionViews.containing(title).firstMatch
                    XCTAssertTrue(menu.exists, "The Favorite Episode menu must identify the exact card.\n\(app.debugDescription)")
                    let action = menu.cells.containing(NSPredicate(format: "label == %@", verb)).firstMatch
                    try await waitUntilFocused(action)
                    XCTAssertTrue(menu.descendants(matching: .any)["Go to Series"].firstMatch.exists)
                    XCTAssertTrue(menu.descendants(matching: .any)["Remove from Favorites"].firstMatch.exists)
                }
                attestIdle(try await receipt())
                try await openExactMenu()
                attestIdle(try await receipt())
                remote.press(.menu)
                XCTAssertTrue(menuAction.waitForNonExistence(timeout: 8), app.debugDescription)
                try await waitUntilFocused(selected)
                attestIdle(try await receipt())

                try await openExactMenu()
                remote.press(.select)
                XCTAssertTrue(player.waitForExistence(timeout: 12), app.debugDescription)
                let started = try await received("Only the exact authorized paged Favorite Episode may play.") {
                    $0.details.contains { $0.item == episodes.target && $0.authorized && $0.status == 200 }
                        && $0.transport.contains { $0.event == "progress" && ($0.position ?? 0) > pick.ticks + 5_000_000 }
                }
                let start = try XCTUnwrap(started.transport.first { $0.event == "start" })
                let playbackSession = try XCTUnwrap(start.session)
                XCTAssertEqual(start.position, pick.ticks)
                XCTAssertEqual(start.source, episodes.source)
                XCTAssertEqual(start.method, "DirectPlay")
                XCTAssertTrue(started.transport.contains { $0.event == "stream" && $0.status == 206 })
                remote.press(.menu)
                XCTAssertTrue(player.waitForNonExistence(timeout: 8), app.debugDescription)
                XCTAssertTrue(synopsis.waitForExistence(timeout: 8), app.debugDescription)
                try await waitUntilFocused(app.buttons["detail.play"].firstMatch)
                let stopped = try await received("The selected Favorite Episode must send one accepted Stop for its original.") {
                    $0.transport.contains { $0.event == "stop" && $0.session == playbackSession && $0.status == 204 }
                }
                XCTAssertTrue(stopped.transport.allSatisfy { $0.item == episodes.target && $0.authorized })
                XCTAssertEqual(stopped.transport.filter { ["negotiate", "start", "stop"].contains($0.event) }.map(\.event),
                               ["negotiate", "start", "stop"])
                remote.press(.menu)
                XCTAssertTrue(synopsis.waitForNonExistence(timeout: 8), app.debugDescription)
                try await waitUntilFocused(selected)
                XCTAssertTrue(episodeHeading.exists, app.debugDescription)

                remote.press(.select)
                XCTAssertTrue(synopsis.waitForExistence(timeout: 8), app.debugDescription)
                XCTAssertFalse(player.exists, app.debugDescription)
                remote.press(.menu)
                XCTAssertTrue(synopsis.waitForNonExistence(timeout: 8), app.debugDescription)
                try await waitUntilFocused(selected)
                let returned = try await receipt()
                attestPages(returned)
                // The existing Episode player's Cast and queue use the owning Season and Series after Play.
                let relatedIDs = Set([parent.id, parent.season])
                let allowedIDs = relatedIDs.union([episodes.target])
                let details = itemDetails(returned)
                XCTAssertTrue(details.allSatisfy { allowedIDs.contains($0.item) && $0.authorized && $0.status == 200 })
                XCTAssertEqual(details.filter { relatedIDs.contains($0.item) }.map(\.item).sorted(), relatedIDs.sorted())
                XCTAssertEqual(returned.episodeSeries.map(\.item), [parent.id])
                XCTAssertTrue(returned.episodeSeries.allSatisfy { $0.authorized && $0.status == 200 })
                XCTAssertEqual(returned.showHierarchy.map(\.event).sorted(), ["Episodes", "Seasons"])
                XCTAssertTrue(returned.showHierarchy.allSatisfy { request in
                    request.series == parent.id && request.status == 200 && request.authorized &&
                        (request.event == "Seasons" && request.ids == [parent.season] ||
                         request.event == "Episodes" && request.season == parent.season &&
                            request.ids.contains(episodes.target) && !request.ids.contains(episodes.peer))
                })
                XCTAssertTrue(returned.writes.isEmpty)
                XCTAssertEqual(returned.transport.map(\.event), stopped.transport.map(\.event))
                return
            }
            if checksEpisodeSeries {
                let parent = try XCTUnwrap(stock.episodeSeries)
                XCTAssertEqual(parent.id, stock.actorSeries)
                XCTAssertEqual(parent.peer, stock.peerSeries)
                XCTAssertNotEqual(parent.id, parent.peer)
                let target = card(episodes.target)
                let action = app.descendants(matching: .any)["Go to Series"].firstMatch
                let actionCell = app.cells.containing(NSPredicate(format: "label == %@", "Go to Series")).firstMatch
                func openSeriesMenu() async throws {
                    try await waitUntilFocused(target)
                    remote.press(.select, forDuration: 1)
                    XCTAssertTrue(action.waitForExistence(timeout: 8),
                                  "The Apple TV local Favorite Episode card must offer Go to Series.")
                    XCTAssertTrue(app.descendants(matching: .any)["Remove from Favorites"].firstMatch.exists)
                    reach(actionCell, .down, moves: 6)
                }
                func attestIdle(_ report: Receipt) {
                    XCTAssertTrue(report.episodeSeries.isEmpty)
                    XCTAssertFalse(report.showHierarchy.contains { $0.event == "Seasons" })
                    XCTAssertTrue(report.transport.isEmpty && report.writes.isEmpty)
                    exactEpisodePages(episodeReads(report), offsets: [0, 15], ids: episodes.ids, sort: sort)
                }
                attestIdle(try await receipt())
                try await openSeriesMenu()
                attestIdle(try await receipt())
                remote.press(.menu)
                XCTAssertTrue(action.waitForNonExistence(timeout: 8), app.debugDescription)
                try await waitUntilFocused(target)
                attestIdle(try await receipt())

                try await openSeriesMenu()
                remote.press(.select)
                if parent.denied {
                    let unavailable = app.alerts["Series not found"].firstMatch
                    XCTAssertTrue(unavailable.waitForExistence(timeout: 8), app.debugDescription)
                    let denied = try await receipt()
                    XCTAssertEqual(denied.episodeSeries.map(\.item), [parent.id])
                    XCTAssertEqual(denied.episodeSeries.map(\.status), [403])
                    XCTAssertTrue(denied.episodeSeries.allSatisfy(\.authorized))
                    XCTAssertFalse(denied.showHierarchy.contains { $0.event == "Seasons" })
                    XCTAssertTrue(denied.transport.isEmpty && denied.writes.isEmpty)
                    let ok = unavailable.buttons["OK"].firstMatch
                    XCTAssertTrue(ok.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
                    remote.press(.select)
                    XCTAssertTrue(unavailable.waitForNonExistence(timeout: 8), app.debugDescription)
                } else {
                    let seriesOverview = app.staticTexts[parent.overview].firstMatch
                    XCTAssertTrue(seriesOverview.waitForExistence(timeout: 10), app.debugDescription)
                    XCTAssertTrue(app.staticTexts[parent.name].firstMatch.exists)
                    XCTAssertTrue(card(parent.season).waitForExistence(timeout: 8), app.debugDescription)
                    let opened = try await received("Only the exact authorized parent and its Season may be opened.") {
                        $0.episodeSeries.contains { $0.item == parent.id && $0.authorized && $0.status == 200 }
                            && $0.showHierarchy.contains {
                                $0.event == "Seasons" && $0.series == parent.id && $0.authorized && $0.ids == [parent.season]
                            }
                    }
                    XCTAssertTrue(opened.episodeSeries.allSatisfy { $0.item == parent.id && $0.authorized && $0.status == 200 })
                    XCTAssertTrue(opened.showHierarchy.filter { $0.event == "Seasons" }.allSatisfy { $0.series == parent.id && $0.authorized })
                    XCTAssertTrue(opened.transport.isEmpty && opened.writes.isEmpty)
                    remote.press(.menu)
                    XCTAssertTrue(seriesOverview.waitForNonExistence(timeout: 8), app.debugDescription)
                }
                try await waitUntilFocused(target)
                let back = try await receipt()
                exactEpisodePages(episodeReads(back), offsets: [0, 15], ids: episodes.ids, sort: sort)
                XCTAssertTrue(back.transport.isEmpty && back.writes.isEmpty)
            }
            try await playExactTitle(id: episodes.target, source: episodes.source, overview: episodes.overview,
                                    heading: episodeHeading, card: card(episodes.target), ticks: stock.ticks)
            let returned = try await receipt()
            exactEpisodePages(episodeReads(returned), offsets: [0, 15], ids: episodes.ids, sort: sort)

            if checksEpisodeSeries, stock.episodeSeries?.denied == true {
                XCTAssertEqual(returned.transport.filter { $0.event == "stop" }.map(\.status), [204])
                XCTAssertTrue(returned.writes.isEmpty)
                return
            }

            app.terminate()
            app.launch()
            XCTAssertTrue(anchor.waitForExistence(timeout: 12), app.debugDescription)
            let persisted = try await received("The enabled Episode row and shared sort must survive relaunch.") {
                episodeReads($0).count > episodeReads(returned).count
            }
            exactEpisodePages(episodeReads(persisted), offsets: [0, 15, 0], ids: episodes.ids, sort: sort)
            focusHomeOptions()
            reach(card(episodes.ids[0]), .up, moves: 5)
            XCTAssertTrue(episodeHeading.exists, app.debugDescription)
            reach(series, .up, moves: 5)
            XCTAssertTrue(seriesHeading.exists, app.debugDescription)
            reach(movie, .up, moves: 5)
            XCTAssertTrue(movieHeading.exists, app.debugDescription)
            try await checkLibrary(stock.primaryFavorites, role: "primary", visibleIDs: [episodes.ids[0]])

            switchToPeer()
            let peerState = try await received("The second ordinary viewer must receive only its own exact same-named Episode.") {
                !episodeReads($0, role: "peer").isEmpty
            }
            exactEpisodePages(episodeReads(peerState, role: "peer"), offsets: [0], ids: [episodes.peer], sort: "SortName")
            XCTAssertTrue(shelfReads(peerState, role: "peer").contains { $0.types == "Series" && $0.ids == [stock.peerSeries] })
            focusHomeOptions()
            let peerCard = card(episodes.peer)
            reach(peerCard, .up, moves: 5)
            XCTAssertFalse(card(episodes.target).exists)
            remote.press(.select)
            let peerDetails = app.staticTexts[episodes.peerOverview].firstMatch
            XCTAssertTrue(peerDetails.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(app.staticTexts[episodes.overview].firstMatch.exists)
            XCTAssertEqual(app.buttons["detail.play"].firstMatch.label, "Resume")
            remote.press(.menu)
            XCTAssertTrue(peerDetails.waitForNonExistence(timeout: 8), app.debugDescription)
            try await waitUntilFocused(peerCard)
            try await checkLibrary(stock.peerFavorites, role: "peer")
            let final = try await receipt()
            XCTAssertTrue(final.writes.isEmpty)
            XCTAssertTrue(final.transport.allSatisfy { $0.item == episodes.target })
            if checksEpisodeSeries {
                let stops = final.transport.filter { $0.event == "stop" }
                XCTAssertEqual(stops.map(\.status), [204])
            }
            return
        }

        if pagesRows {
            let pages = try XCTUnwrap(stock.pages)
            let movies = try XCTUnwrap(pages["Movie"]?["name"])
            let shows = try XCTUnwrap(pages["Series"]?["name"])
            XCTAssertEqual(movies.count, 32)
            XCTAssertEqual(shows.count, 19)
            XCTAssertEqual(movies.last, stock.target)
            func card(_ id: String) -> XCUIElement { app.buttons["catalog.item.\(id)"].firstMatch }
            func openMovieRail(movie: String, show: String) {
                focusHomeOptions()
                reach(card(show), .up, moves: 5)
                reach(card(movie), .up, moves: 5)
            }
            func requests(_ state: Receipt, _ kind: String, field: String = "SortName",
                          role: String = "primary") -> [Receipt.Query] {
                shelfReads(state, role: role).filter { $0.types == kind && $0.sort == field }
            }
            func exact(_ queries: [Receipt.Query], _ offsets: [Int], items: [String]) {
                XCTAssertEqual(queries.map(\.offset), offsets)
                for query in queries {
                    XCTAssertTrue(query.authorized && query.status == 200 && query.limit == 15
                                  && query.recursive == "true" && query.direction == "Ascending")
                    XCTAssertEqual(query.total, items.count)
                    XCTAssertEqual(query.ids, Array(items.dropFirst(query.offset).prefix(15)))
                }
            }

            XCTAssertTrue(anchor.waitForExistence(timeout: 12), app.debugDescription)
            let initial = try await received("The independent Genre and both typed Favorites preview rows must load.") {
                !requests($0, "Movie").isEmpty && !requests($0, "Series").isEmpty &&
                    $0.catalog.contains { $0.event == "genreMembers" && $0.role == "primary" && $0.genre == stock.genre && $0.authorized }
            }
            let preview = try XCTUnwrap(requests(initial, "Movie").first)
            XCTAssertTrue([15, 18].contains(preview.limit))
            XCTAssertEqual(preview.offset, 0)
            XCTAssertEqual(preview.ids, Array(movies.prefix(preview.limit)))
            openMovieRail(movie: movies[0], show: shows[0])
            reach(card(movies[preview.limit - 9]), .right, moves: 13)
            let beforeTail = try await receipt()
            XCTAssertEqual(requests(beforeTail, "Movie").map(\.offset), [0])
            XCTAssertEqual(requests(beforeTail, "Series").map(\.offset), [0])
            remote.press(.right)
            let second = try await received("Entering the last eight Favorite Movie cards must request the authorized next stock page.") {
                requests($0, "Movie").contains { $0.offset == 15 } && (!holdsPage || $0.held)
            }
            exact(requests(second, "Movie"), [0, 15], items: movies)
            exact(requests(second, "Series"), [0], items: shows)

            if playsFavoriteMovie {
                let pick = try XCTUnwrap(stock.moviePlayback)
                XCTAssertEqual(movies.firstIndex(of: pick.target), 16)
                XCTAssertNotEqual(pick.target, stock.target)
                let selected = card(pick.target)
                let neighbor = card(movies[17])
                for _ in 0..<16 where !focused(selected) {
                    let movedPastTarget = movies[17...21].contains { focused(card($0)) }
                    remote.press(movedPastTarget ? .left : .right)
                }
                try await waitUntilFocused(selected)
                let name = selected.label
                let verb = pick.mode == "resume" ? "Resume" : "Play"
                let menuAction = app.descendants(matching: .any)[verb].firstMatch
                XCTAssertEqual(pick.ticks > 0, pick.mode == "resume")
                XCTAssertFalse(card(stock.deniedItem).exists)
                func openExactMenu() async throws {
                    try await waitUntilFocused(selected)
                    XCTAssertFalse(focused(neighbor), app.debugDescription)
                    remote.press(.select, forDuration: 1)
                    XCTAssertTrue(menuAction.waitForExistence(timeout: 8),
                                  "The Apple TV local Favorite Movie card must offer \(verb).")
                    let title = NSPredicate(format: "elementType == %d AND label == %@",
                                            XCUIElement.ElementType.staticText.rawValue, name)
                    let menu = app.collectionViews.containing(title).firstMatch
                    XCTAssertTrue(menu.exists, "The Favorite Movie menu must identify the exact focused card.\n\(app.debugDescription)")
                    let action = menu.cells.containing(NSPredicate(format: "label == %@", verb)).firstMatch
                    try await waitUntilFocused(action)
                    XCTAssertTrue(menu.descendants(matching: .any)["Remove from Favorites"].firstMatch.exists)
                }
                func itemDetails(_ state: Receipt) -> [Receipt.Event] {
                    // The relay also classifies the standard /Items/Latest list as a detail.
                    state.details.filter { $0.item != "Latest" }
                }
                func attestIdle(_ state: Receipt) {
                    XCTAssertTrue(itemDetails(state).isEmpty && state.transport.isEmpty && state.writes.isEmpty)
                    exact(requests(state, "Movie"), [0, 15], items: movies)
                    exact(requests(state, "Series"), [0], items: shows)
                }
                attestIdle(try await receipt())
                try await openExactMenu()
                attestIdle(try await receipt())
                remote.press(.menu)
                XCTAssertTrue(menuAction.waitForNonExistence(timeout: 8), app.debugDescription)
                try await waitUntilFocused(selected)
                attestIdle(try await receipt())

                try await openExactMenu()
                remote.press(.select)
                XCTAssertTrue(player.waitForExistence(timeout: 12), app.debugDescription)
                let started = try await received("Only the exact authorized paged Favorite Movie may play.") {
                    $0.details.contains { $0.item == pick.target && $0.authorized && $0.status == 200 }
                        && $0.transport.contains { $0.event == "progress" && ($0.position ?? 0) > pick.ticks + 5_000_000 }
                }
                let start = try XCTUnwrap(started.transport.first { $0.event == "start" })
                let playbackSession = try XCTUnwrap(start.session)
                XCTAssertEqual(start.position, pick.ticks)
                XCTAssertEqual(start.source, pick.source)
                XCTAssertEqual(start.method, "DirectPlay")
                XCTAssertTrue(started.transport.contains { $0.event == "stream" && $0.status == 206 })
                remote.press(.menu)
                XCTAssertTrue(player.waitForNonExistence(timeout: 8), app.debugDescription)
                let synopsis = app.staticTexts[pick.overview].firstMatch
                XCTAssertTrue(synopsis.waitForExistence(timeout: 8), app.debugDescription)
                try await waitUntilFocused(app.buttons["detail.play"].firstMatch)
                let stopped = try await received("The selected Favorite Movie must send one accepted Stop for its original.") {
                    $0.transport.contains { $0.event == "stop" && $0.session == playbackSession && $0.status == 204 }
                }
                XCTAssertTrue(stopped.transport.allSatisfy { $0.item == pick.target && $0.authorized })
                XCTAssertEqual(stopped.transport.filter { ["negotiate", "start", "stop"].contains($0.event) }.map(\.event),
                               ["negotiate", "start", "stop"])
                XCTAssertTrue(itemDetails(stopped).allSatisfy { $0.item == pick.target && $0.authorized && $0.status == 200 })
                XCTAssertTrue(stopped.writes.isEmpty)
                exact(requests(stopped, "Movie"), [0, 15], items: movies)
                exact(requests(stopped, "Series"), [0], items: shows)
                remote.press(.menu)
                XCTAssertTrue(synopsis.waitForNonExistence(timeout: 8), app.debugDescription)
                try await waitUntilFocused(selected)
                XCTAssertTrue(movieHeading.exists, app.debugDescription)

                remote.press(.select)
                XCTAssertTrue(synopsis.waitForExistence(timeout: 8), app.debugDescription)
                XCTAssertFalse(player.exists, app.debugDescription)
                remote.press(.menu)
                XCTAssertTrue(synopsis.waitForNonExistence(timeout: 8), app.debugDescription)
                try await waitUntilFocused(selected)
                let returned = try await receipt()
                exact(requests(returned, "Movie"), [0, 15], items: movies)
                exact(requests(returned, "Series"), [0], items: shows)
                XCTAssertTrue(shelfReads(returned, role: "peer").isEmpty)
                XCTAssertTrue(itemDetails(returned).allSatisfy { $0.item == pick.target && $0.authorized && $0.status == 200 })
                XCTAssertTrue(returned.writes.isEmpty)
                XCTAssertEqual(returned.transport.map(\.event), stopped.transport.map(\.event))
                return
            }

            if holdsPage {
                for _ in 0..<2 { remote.press(.right) }
                let stillHeld = try await receipt()
                XCTAssertEqual(requests(stillHeld, "Movie").map(\.offset), [0, 15])
                reach(card(movies[0]), .left, moves: 12)
                openEditor()
                reachMaster()
                let sort = app.buttons["home.favorites.sort"].firstMatch
                reach(sort, .down, moves: 8)
                remote.press(.select)
                let picker = app.navigationBars["Favorites Row Sorting"].firstMatch
                XCTAssertTrue(picker.waitForExistence(timeout: 8), app.debugDescription)
                reach(app.buttons["Date Added"].firstMatch, .down, moves: 7)
                remote.press(.select)
                XCTAssertTrue(picker.waitForNonExistence(timeout: 8), app.debugDescription)
                let newMovies = try XCTUnwrap(pages["Movie"]?["oldest"])
                let newShows = try XCTUnwrap(pages["Series"]?["oldest"])
                let changed = try await received("Changing the sort must restart both typed shelves at zero with the exact new scope.") {
                    requests($0, "Movie", field: "DateCreated,SortName").count == 1
                        && requests($0, "Series", field: "DateCreated,SortName").count == 1
                }
                XCTAssertGreaterThanOrEqual(changed.heldChunks, 2)
                XCTAssertFalse(changed.released)
                exact(requests(changed, "Movie", field: "DateCreated,SortName"), [0], items: newMovies)
                exact(requests(changed, "Series", field: "DateCreated,SortName"), [0], items: newShows)
                _ = try await receipt(releasing: true)
                _ = try await received("The fixture must release the outstanding genuine Name page.") { $0.released }
                leaveEditor()
                openMovieRail(movie: newMovies[0], show: newShows[0])
                XCTAssertFalse(card(movies[15]).exists, "The canceled Name page must not append to the Date Added shelf.")
                reach(card(newMovies[6]), .right, moves: 8)
                exact(requests(try await receipt(), "Movie", field: "DateCreated,SortName"), [0], items: newMovies)
                remote.press(.right)
                let newPage = try await received("Date Added must retain the real next offset after the former page is released.") {
                    requests($0, "Movie", field: "DateCreated,SortName").contains { $0.offset == 15 }
                }
                exact(requests(newPage, "Movie", field: "DateCreated,SortName"), [0, 15], items: newMovies)
                exact(requests(newPage, "Movie"), [0, 15], items: movies)
                XCTAssertTrue(newPage.transport.isEmpty && newPage.writes.isEmpty)
                switchToPeer()
                let peer = try await received("The peer must load only its own exact default Name favorites.") {
                    requests($0, "Movie", role: "peer").contains { $0.ids == [stock.peerFavorites[0]] }
                        && requests($0, "Series", role: "peer").contains { $0.ids == [stock.peerFavorites[1]] }
                }
                XCTAssertEqual(shelfReads(peer, role: "peer").map(\.offset), [0, 0])
                XCTAssertTrue(shelfReads(peer, role: "peer").allSatisfy { $0.authorized && $0.limit == 15 && $0.status == 200 })
                XCTAssertFalse(card(stock.target).exists)
                return
            }

            reach(card(movies[21]), .right, moves: 18)
            exact(requests(try await receipt(), "Movie"), [0, 15], items: movies)
            remote.press(.right)
            let third = try await received("The third Favorite Movie page must start at 30 and preserve the raw total.") {
                requests($0, "Movie").contains { $0.offset == 30 }
            }
            exact(requests(third, "Movie"), [0, 15, 30], items: movies)
            reach(movie, .right, moves: 12)
            let atEnd = try await receipt()
            exact(requests(atEnd, "Movie"), [0, 15, 30], items: movies)
            exact(requests(atEnd, "Series"), [0], items: shows)
            XCTAssertFalse(card(stock.deniedItem).exists)
            XCTAssertTrue(focused(movie), app.debugDescription)
            try await playExactMovie()
            exact(requests(try await receipt(), "Movie"), [0, 15, 30], items: movies)

            focusHomeOptions()
            reach(card(shows[0]), .up, moves: 5)
            reach(card(shows[6]), .right, moves: 8)
            exact(requests(try await receipt(), "Series"), [0], items: shows)
            remote.press(.right)
            let seriesPage = try await received("Favorite Shows must advance its own authorized cursor independently.") {
                requests($0, "Series").contains { $0.offset == 15 }
            }
            exact(requests(seriesPage, "Series"), [0, 15], items: shows)
            reach(card(shows[18]), .right, moves: 12)
            remote.press(.right)
            let final = try await receipt()
            exact(requests(final, "Series"), [0, 15], items: shows)
            exact(requests(final, "Movie"), [0, 15, 30], items: movies)
            XCTAssertTrue(final.favorites.allSatisfy { $0.event == "shelf" && !$0.ids.contains(stock.anchorID) && !$0.ids.contains(stock.deniedItem) })
            XCTAssertTrue(final.writes.isEmpty)
            return
        }

        if sortsRows {
            let orders = try XCTUnwrap(stock.orders)
            let sort = app.buttons["home.favorites.sort"].firstMatch
            let direction = app.buttons["home.favorites.sort-order"].firstMatch
            let driver = ["Movie": "supplement:favoriteMovies", "Series": "supplement:favoriteShows"]
            func card(_ id: String) -> XCUIElement { app.buttons["catalog.item.\(id)"].firstMatch }
            func displayOrder(_ order: String) throws {
                focusHomeOptions()
                for kind in ["Series", "Movie"] {
                    let expected = try XCTUnwrap(orders[kind]?[order])
                    let cards = expected.map(card)
                    reach(try XCTUnwrap(cards.first), .up, moves: 5)
                    for item in cards { XCTAssertTrue(item.waitForExistence(timeout: 8), app.debugDescription) }
                    let positions = cards.map { $0.frame.minX }
                    XCTAssertEqual(positions, positions.sorted(), "\(kind) must render the actual \(order) order.")
                    XCTAssertEqual(Set(positions).count, cards.count)
                    let shelf = app.staticTexts["catalog.shelf.heading.\(try XCTUnwrap(driver[kind]))"].firstMatch
                    XCTAssertTrue(shelf.exists)
                    XCTAssertTrue(cards.allSatisfy { $0.frame.minY >= shelf.frame.minY })
                }
            }
            func ownsOrder(_ state: Receipt, order: String, field: String, direction: String,
                           after start: Int = 0, agreesWithImplicitDefault: Bool = false) -> Bool {
                let latest = state.favorites.dropFirst(start)
                return ["Movie", "Series"].allSatisfy { kind in
                    latest.contains { query in
                        query.event == "shelf" && query.role == "primary" && query.authorized && query.status == 200
                            && query.limit == 15 && query.recursive == "true" && query.types == kind
                            && query.sort == field && (query.direction ?? (agreesWithImplicitDefault ? "Ascending" : "")) == direction
                            && query.ids == orders[kind]?[order]
                    }
                }
            }
            func choose(_ control: XCUIElement, title: String, choice: String) async throws {
                remote.press(.select)
                let picker = app.navigationBars[title].firstMatch
                XCTAssertTrue(picker.waitForExistence(timeout: 8), app.debugDescription)
                reach(app.buttons[choice].firstMatch, .down, moves: 5)
                remote.press(.select)
                XCTAssertTrue(picker.waitForNonExistence(timeout: 8), app.debugDescription)
                try await waitUntilFocused(control)
                XCTAssertTrue(control.label.contains(choice), app.debugDescription)
            }

            XCTAssertTrue(anchor.waitForExistence(timeout: 12), app.debugDescription)
            let named = try await received("Both saved shelves should show the exact stock Name order.") {
                ownsOrder($0, order: "name", field: "SortName", direction: "Ascending", agreesWithImplicitDefault: true)
            }
            let initialGenreReads = named.catalog.filter {
                $0.event == "genreMembers" && $0.role == "primary" && $0.authorized && $0.genre == stock.genre
            }.count
            XCTAssertGreaterThan(initialGenreReads, 0)
            try displayOrder("name")
            openEditor()
            reachMaster()
            reach(sort, .down, moves: 6, message: "Edit Home must expose the native Favorites Row Sorting control.")
            XCTAssertTrue(sort.label.contains("Name"), app.debugDescription)
            try await choose(sort, title: "Favorites Row Sorting", choice: "Date Added")
            leaveEditor()
            let ascending = try await received("Date Added must fetch both exact ascending stock lists.") {
                ownsOrder($0, order: "oldest", field: "DateCreated,SortName", direction: "Ascending", after: named.favorites.count)
            }
            try displayOrder("oldest")
            openEditor()
            reachMaster()
            reach(direction, .down, moves: 8)
            XCTAssertTrue(direction.label.contains("Ascending"), app.debugDescription)
            try await choose(direction, title: "Sort Order", choice: "Descending")
            leaveEditor()
            let descending = try await received("Changing direction must fetch both exact descending stock lists.") {
                ownsOrder($0, order: "newest", field: "DateCreated,SortName", direction: "Descending", after: ascending.favorites.count)
            }
            XCTAssertEqual(descending.catalog.filter {
                $0.event == "genreMembers" && $0.role == "primary" && $0.authorized && $0.genre == stock.genre
            }.count, initialGenreReads)
            try displayOrder("newest")

            app.terminate()
            app.launch()
            XCTAssertTrue(anchor.waitForExistence(timeout: 12), app.debugDescription)
            _ = try await received("The confirmed sort and direction must survive relaunch for this viewer.") {
                ownsOrder($0, order: "newest", field: "DateCreated,SortName", direction: "Descending", after: descending.favorites.count)
            }
            try displayOrder("newest")
            try await checkLibrary(stock.primaryFavorites, role: "primary")
            focusHomeOptions()
            let firstSeries = try XCTUnwrap(orders["Series"]?["newest"]?.first)
            let firstMovie = try XCTUnwrap(orders["Movie"]?["newest"]?.first)
            reach(card(firstSeries), .up, moves: 5)
            reach(card(firstMovie), .up, moves: 5)
            reach(movie, .right, moves: 4)
            try await playExactMovie()

            switchToPeer()
            let peerState = try await received("The peer should keep the stock Name/Ascending preference for its own favorites.") {
                let queries = shelfReads($0, role: "peer")
                return ["Movie", "Series"].allSatisfy { kind in
                    queries.contains { query in
                        query.authorized && query.status == 200 && query.limit == 15 && query.types == kind
                            && query.recursive == "true" && query.sort == "SortName" && query.direction == "Ascending"
                            && query.ids == [stock.peerFavorites[kind == "Movie" ? 0 : 1]]
                    }
                }
            }
            XCTAssertTrue(peerGenre.exists)
            for id in stock.primaryFavorites { XCTAssertFalse(card(id).exists) }
            XCTAssertTrue(peerState.favorites.allSatisfy { $0.authorized && $0.status == 200 })
            XCTAssertTrue(peerState.favorites.filter { $0.event == "library" }.allSatisfy {
                $0.sort == "SortName" && $0.direction == "Ascending" && $0.limit == 60
            })
            XCTAssertTrue(peerState.catalog.allSatisfy { $0.event != "genreMembers" || $0.authorized })
            XCTAssertTrue(peerState.writes.isEmpty)
            return
        }

        XCTAssertTrue(anchor.waitForExistence(timeout: 12), app.debugDescription)
        let initial = try await received("The independent authorized Genre row should load on the fresh profile.") {
            $0.catalog.contains { $0.event == "genreMembers" && $0.authorized && $0.role == "primary" && $0.genre == stock.genre }
        }
        XCTAssertTrue(initial.favorites.isEmpty)
        XCTAssertFalse(movieHeading.exists || seriesHeading.exists)
        openEditor()
        reachMaster()
        XCTAssertEqual(master.value as? String, "0")
        XCTAssertFalse(group.exists)
        remote.press(.select)
        try await waitUntilFocused(master)
        XCTAssertEqual(master.value as? String, "1")
        reach(group, .up, moves: 15)
        XCTAssertEqual(group.value as? String, "Collapsed")
        let masterOnly = try await receipt()
        XCTAssertTrue(masterOnly.favorites.isEmpty, "The master alone should preserve disabled individual rows.")
        remote.press(.select)
        reach(favoriteMovies, .down, moves: 5)
        XCTAssertEqual(favoriteMovies.value as? String, "0")
        remote.press(.select)
        try await waitUntilFocused(favoriteShows)
        XCTAssertEqual(favoriteShows.value as? String, "0")
        remote.press(.select)
        leaveEditor()

        let enabled = try await received("The two saved Home rows should read the viewer’s exact stock Movie and Series favorites.") {
            sawExactShelves($0)
        }
        assertShelfReads(enabled)
        focusMovieShelf()
        openEditor()
        reachMaster()
        remote.press(.select)
        try await waitUntilFocused(master)
        XCTAssertEqual(master.value as? String, "0")
        XCTAssertFalse(group.waitForExistence(timeout: 2))
        let disabled = try await receipt()
        leaveEditor()
        app.terminate()
        app.launch()
        XCTAssertTrue(anchor.waitForExistence(timeout: 12), app.debugDescription)
        focusHomeOptions()
        XCTAssertTrue(primaryGenre.exists, app.debugDescription)
        XCTAssertFalse(movieHeading.exists || seriesHeading.exists)
        let relaunched = try await receipt()
        XCTAssertEqual(shelfReads(relaunched).count, shelfReads(disabled).count)
        try await checkLibrary(stock.primaryFavorites, role: "primary")
        let afterLibrary = try await receipt()
        XCTAssertEqual(shelfReads(afterLibrary).count, shelfReads(disabled).count)

        openEditor()
        reachMaster()
        XCTAssertEqual(master.value as? String, "0")
        remote.press(.select)
        try await waitUntilFocused(master)
        XCTAssertEqual(master.value as? String, "1")
        leaveEditor()
        let restored = try await received("The saved Favorite Movies and Favorite Shows should reload after re-enabling only the master.") {
            let newReads = Array(shelfReads($0).dropFirst(shelfReads(afterLibrary).count))
            return Set(newReads.compactMap(\.types)) == ["Movie", "Series"]
        }
        assertShelfReads(restored)
        focusMovieShelf()
        try await playExactMovie()

        switchToPeer()
        focusHomeOptions()
        XCTAssertTrue(peerGenre.exists, app.debugDescription)
        XCTAssertFalse(movieHeading.exists || seriesHeading.exists)
        try await checkLibrary(stock.peerFavorites, role: "peer")
        let final = try await receipt()
        XCTAssertTrue(shelfReads(final, role: "peer").isEmpty)
        XCTAssertTrue(final.catalog.contains { $0.event == "genreMembers" && $0.authorized && $0.role == "peer" && $0.genre == stock.peerGenre })
        XCTAssertTrue(final.writes.isEmpty)
    }

    @MainActor
    func testStockJellyfinStudioMasterKeepsTheExactSavedShelf() async throws {
        try await stockJellyfinStudioRow(editsSelection: false)
    }

    @MainActor
    func testStockJellyfinStudioSelectionSavesOnlyItsConfirmedDraft() async throws {
        try await stockJellyfinStudioRow(editsSelection: true)
    }

    @MainActor
    private func stockJellyfinStudioRow(editsSelection: Bool) async throws {
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_TV_STUDIO_ROW_"
        guard let address = environment[prefix + "URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let fixture = environment[prefix + "STOCK"], let key = environment[prefix + "KEY"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin Studio row fixture.")
        }
        struct Stock: Decodable {
            struct Studio: Decodable { let name: String; let id: String }
            let selected: [Studio]
            let authorizedStudios: [Studio]?
            let seriesStudio: String?
            let genre: String
            let peerGenre: String
            let unselected: String
            let denied: String
            let deniedItem: String
            let anchorID: String
            let target: String
            let synopsis: String
            let source: String
            let ticks: Int64
            let peerName: String
        }
        struct Receipt: Decodable {
            struct Query: Decodable {
                let event: String
                let role: String
                let authorized: Bool
                let status: Int
                let studio: String?
                let genre: String?
                let types: String?
                let sort: String?
                let direction: String?
                let recursive: String?
                let limit: Int
                let offset: Int
            }
            struct Event: Decodable {
                let event: String
                let item: String
                let authorized: Bool
                let status: Int
                let position: Int64?
                let source: String?
                let session: String?
                let method: String?
            }
            let catalog: [Query]
            let transport: [Event]
            let writes: [Event]
        }
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func received(_ message: String, _ condition: (Receipt) -> Bool) async throws -> Receipt {
            let timeout = ContinuousClock.now + .seconds(15)
            var current = try await receipt()
            while !condition(current), ContinuousClock.now < timeout {
                try await Task.sleep(for: .milliseconds(150))
                current = try await receipt()
            }
            XCTAssertTrue(condition(current), message)
            return current
        }

        continueAfterFailure = false
        let stock = try JSONDecoder().decode(Stock.self, from: Data(fixture.utf8))
        XCTAssertEqual(Set(stock.selected.map(\.name)), ["Willow Studio", "Cedar Studio"])
        let exactStudio = try XCTUnwrap(stock.selected.first { $0.name == "Willow Studio" })
        var selectedNames = stock.selected.map(\.name)
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        let home = app.tabBars.buttons["Home"].firstMatch
        let settingsTab = app.tabBars.buttons["Settings"].firstMatch
        let options = app.buttons["home.options"].firstMatch
        let editor = app.navigationBars["Edit Home"].firstMatch
        let master = app.switches["home.studios.display"].firstMatch
        let configure = app.buttons["home.studios.settings"].firstMatch
        let studioSettings = app.navigationBars["Studios"].firstMatch
        let selectStudios = app.buttons["home.studios.select"].firstMatch
        let studioLibrary = app.navigationBars[exactStudio.name].firstMatch
        let genre = app.staticTexts["catalog.shelf.heading.home-discovered-genre:\(stock.genre.lowercased())"].firstMatch
        var anchor = app.buttons["catalog.item.\(stock.anchorID)"].firstMatch
        let title = app.buttons["catalog.item.\(stock.target)"].firstMatch
        let details = app.staticTexts.matching(NSPredicate(format: "label == %@", stock.synopsis)).firstMatch
        let player = app.playerCloseControl

        func focused(_ item: XCUIElement) -> Bool {
            guard item.exists, item.frame.intersects(app.frame) else { return false }
            if item.hasFocus || item.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus) {
                return true
            }
            let cell = item.identifier.isEmpty ? app.cells[item.label].firstMatch :
                app.cells.containing(item.elementType, identifier: item.identifier).firstMatch
            return cell.exists && (cell.hasFocus || cell.descendants(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func reach(_ item: XCUIElement, _ direction: XCUIRemote.Button, moves: Int = 20, message: String = "") {
            for _ in 0..<moves where !focused(item) { remote.press(direction) }
            XCTAssertTrue(focused(item), "\(message)\n\(app.debugDescription)")
        }
        func waitUntilFocused(_ item: XCUIElement) async throws {
            let deadline = ContinuousClock.now + .seconds(8)
            while !focused(item), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(120)) }
            XCTAssertTrue(focused(item), app.debugDescription)
        }
        func focusHomeOptions() {
            for _ in 0..<12 where !focused(options) {
                remote.press(.left)
                remote.press(.down)
            }
            XCTAssertTrue(focused(options), app.debugDescription)
        }
        func openEditor() {
            focusHomeOptions()
            remote.press(.select)
            XCTAssertTrue(app.descendants(matching: .any)["Edit Home"].firstMatch.waitForExistence(timeout: 8))
            remote.press(.select)
            XCTAssertTrue(editor.waitForExistence(timeout: 8), app.debugDescription)
        }
        func reachMaster() {
            reach(master, .down, moves: 34, message: "Edit Home must expose the native Display Studio Row switch.")
        }
        func leaveEditor() {
            remote.press(.menu)
            XCTAssertTrue(editor.waitForNonExistence(timeout: 8), app.debugDescription)
        }
        func studioCard(_ studio: String) -> XCUIElement { app.buttons[studio].firstMatch }
        func selectedRail() {
            focusHomeOptions()
            remote.press(.up)
            let cards = selectedNames.map(studioCard)
            XCTAssertTrue(cards.allSatisfy(\.exists), app.debugDescription)
            XCTAssertEqual(cards.sorted { $0.frame.minX < $1.frame.minX }.map(\.label), selectedNames)
            XCTAssertTrue(cards.contains(where: focused), app.debugDescription)
            let studioNames = (stock.authorizedStudios ?? stock.selected).map(\.name) + [stock.unselected]
            XCTAssertTrue(studioNames.filter { !selectedNames.contains($0) }.allSatisfy { !studioCard($0).exists })
            XCTAssertFalse(studioCard(stock.denied).exists)
        }
        func studioQueries(_ state: Receipt) -> [Receipt.Query] {
            state.catalog.filter { ["studioCatalog", "studioMembers", "logos"].contains($0.event) }
        }
        func ownedShelfCatalog(_ query: Receipt.Query) -> Bool {
            query.event == "studioCatalog" && query.role == "primary" && query.authorized && query.status == 200
                && query.types == nil && query.sort == "SortName" && query.direction == "Descending"
                && query.recursive == "true" && query.offset == 0 && query.limit == 200
        }

        XCTAssertTrue(anchor.waitForExistence(timeout: 12), app.debugDescription)
        selectedRail()
        let initial = try await received("The legacy enabled Studio row must keep the saved native order.") {
            $0.catalog.contains(where: ownedShelfCatalog)
        }
        XCTAssertTrue(genre.exists, app.debugDescription)
        XCTAssertTrue(initial.catalog.contains { $0.event == "genreMembers" && $0.genre == stock.genre && $0.authorized })

        if editsSelection {
            let authorized = try XCTUnwrap(stock.authorizedStudios)
            let seriesStudio = try XCTUnwrap(authorized.first { $0.name == stock.seriesStudio })
            let alpine = try XCTUnwrap(authorized.first { $0.name == stock.unselected })
            let cedar = try XCTUnwrap(authorized.first { $0.name == "Cedar Studio" })
            let cancel = app.buttons["home.studios.selection.cancel"].firstMatch
            let save = app.buttons["home.studios.selection.save"].firstMatch
            let bulk = app.buttons["home.studios.selection.all"].firstMatch
            let media = app.segmentedControls["home.studios.selection.media"].firstMatch

            func choice(_ studio: Stock.Studio) -> XCUIElement {
                app.switches["home.studios.choice.\(studio.id)"].firstMatch
            }
            func assertChoice(_ studio: Stock.Studio, _ selected: Bool, message: String = "") {
                let item = choice(studio)
                XCTAssertTrue(item.waitForExistence(timeout: 8), app.debugDescription)
                XCTAssertEqual(item.value as? String, selected ? "1" : "0", message)
            }
            func openPicker() {
                reach(selectStudios, .down, moves: 6)
                remote.press(.select)
                XCTAssertTrue(choice(alpine).waitForExistence(timeout: 8), app.debugDescription)
            }
            func toggle(_ studio: Stock.Studio, direction: XCUIRemote.Button = .down) {
                let item = choice(studio)
                reach(item, direction, moves: 12)
                remote.press(.select)
            }
            func chooseMedia(_ label: String, direction: XCUIRemote.Button) throws {
                let item = media.buttons[label].firstMatch
                let mediaCell = app.cells.containing(.segmentedControl, identifier: "home.studios.selection.media").firstMatch
                func focusedSegment() -> XCUIElement? {
                    media.buttons.allElementsBoundByIndex.first(where: \.hasFocus)
                }
                func hasMediaFocus() -> Bool {
                    focusedSegment() != nil || (mediaCell.exists && mediaCell.hasFocus)
                }
                for _ in 0..<12 where !hasMediaFocus() { remote.press(direction) }
                XCTAssertTrue(hasMediaFocus(), app.debugDescription)
                let ordered = media.buttons.allElementsBoundByIndex.sorted { $0.frame.minX < $1.frame.minX }
                let current = try XCTUnwrap(focusedSegment() ?? ordered.first(where: \.isSelected))
                let currentIndex = try XCTUnwrap(ordered.firstIndex { $0.label == current.label })
                let destination = try XCTUnwrap(ordered.firstIndex { $0.label == label })
                let move: XCUIRemote.Button = destination > currentIndex ? .right : .left
                for _ in 0..<abs(destination - currentIndex) { remote.press(move) }
                XCTAssertTrue(item.wait(for: \.isSelected, toEqual: true, timeout: 5), app.debugDescription)
            }
            func openStudioSettings() {
                openEditor()
                reachMaster()
                reach(configure, .down, moves: 5)
                remote.press(.select)
                XCTAssertTrue(studioSettings.waitForExistence(timeout: 8), app.debugDescription)
            }
            func leavePickerToSettings() async throws {
                XCTAssertTrue(choice(alpine).waitForNonExistence(timeout: 8), app.debugDescription)
                XCTAssertTrue(studioSettings.exists, app.debugDescription)
                try await waitUntilFocused(selectStudios)
            }

            openStudioSettings()
            openPicker()
            assertChoice(alpine, false)
            toggle(alpine)
            assertChoice(alpine, true)
            remote.press(.menu)
            try await leavePickerToSettings()
            openPicker()
            assertChoice(alpine, false, message: "Back from Studio selection must discard an unconfirmed choice.")
            let afterBack = try await receipt()
            XCTAssertEqual(afterBack.catalog.filter(ownedShelfCatalog).count, initial.catalog.filter(ownedShelfCatalog).count)

            try chooseMedia("Movies", direction: .down)
            XCTAssertFalse(choice(seriesStudio).exists)
            reach(bulk, .down, moves: 6)
            XCTAssertTrue(bulk.label.contains("Select All"))
            remote.press(.select)
            assertChoice(alpine, true)
            XCTAssertTrue(bulk.label.contains("Deselect All"))
            try chooseMedia("All Media", direction: .up)
            assertChoice(seriesStudio, true, message: "Select All must include authorized Studios outside the visible Movies filter.")

            try chooseMedia("Movies", direction: .up)
            XCTAssertFalse(choice(seriesStudio).exists)
            reach(bulk, .down, moves: 6)
            remote.press(.select)
            assertChoice(alpine, false)
            try chooseMedia("All Media", direction: .up)
            assertChoice(seriesStudio, false, message: "Deselect All must clear the full authorized Studio list.")
            reach(cancel, .down, moves: 6)
            remote.press(.select)
            try await leavePickerToSettings()
            openPicker()
            assertChoice(alpine, false)
            assertChoice(cedar, true)
            assertChoice(exactStudio, true)
            assertChoice(seriesStudio, false)
            let afterCancel = try await receipt()
            XCTAssertEqual(afterCancel.catalog.filter(ownedShelfCatalog).count, initial.catalog.filter(ownedShelfCatalog).count)

            toggle(alpine)
            toggle(cedar)
            assertChoice(alpine, true)
            assertChoice(cedar, false)
            assertChoice(exactStudio, true)
            assertChoice(seriesStudio, false)
            reach(save, .up, moves: 8)
            remote.press(.select)
            try await leavePickerToSettings()
            remote.press(.menu)
            XCTAssertTrue(studioSettings.waitForNonExistence(timeout: 8), app.debugDescription)
            try await waitUntilFocused(configure)
            leaveEditor()
            selectedNames = authorized.filter { $0.id == alpine.id || $0.id == exactStudio.id }.map(\.name)
            let saved = try await received("Only Save should fetch the newly selected exact Studio shelf.") {
                $0.catalog.filter(ownedShelfCatalog).count > afterCancel.catalog.filter(ownedShelfCatalog).count
            }
            XCTAssertTrue(saved.catalog.contains { $0.event == "studioCatalog" && $0.types == "Movie"
                && $0.role == "primary" && $0.authorized && $0.status == 200 })
            XCTAssertTrue(saved.catalog.contains { $0.event == "studioCatalog" && $0.types == "Series"
                && $0.role == "primary" && $0.authorized && $0.status == 200 })
            selectedRail()
            app.terminate()
            app.launch()
            XCTAssertTrue(anchor.waitForExistence(timeout: 12), app.debugDescription)
        } else {
            openEditor()
            reachMaster()
            XCTAssertEqual(master.value as? String, "1")
            XCTAssertTrue(configure.exists, app.debugDescription)
            remote.press(.select)
            try await waitUntilFocused(master)
            XCTAssertEqual(master.value as? String, "0")
            XCTAssertTrue(configure.waitForNonExistence(timeout: 4), app.debugDescription)
            let disabled = try await receipt()
            leaveEditor()
            app.terminate()
            app.launch()
            XCTAssertTrue(anchor.waitForExistence(timeout: 12), app.debugDescription)
            focusHomeOptions()
            XCTAssertTrue(genre.exists, app.debugDescription)
            XCTAssertFalse(studioCard(exactStudio.name).exists)
            let relaunchedOff = try await receipt()
            XCTAssertEqual(studioQueries(relaunchedOff).count, studioQueries(disabled).count)
            XCTAssertTrue(relaunchedOff.catalog.contains { $0.event == "genreMembers" && $0.genre == stock.genre && $0.authorized })

            openEditor()
            reachMaster()
            XCTAssertEqual(master.value as? String, "0")
            XCTAssertFalse(configure.exists)
            remote.press(.select)
            try await waitUntilFocused(master)
            XCTAssertEqual(master.value as? String, "1")
            reach(configure, .down, moves: 5)
            remote.press(.select)
            XCTAssertTrue(studioSettings.waitForExistence(timeout: 8), app.debugDescription)
            reach(selectStudios, .down, moves: 5)
            remote.press(.select)
            let selectedChoices = stock.selected.map { app.switches["home.studios.choice.\($0.id)"].firstMatch }
            for choice in selectedChoices {
                XCTAssertTrue(choice.waitForExistence(timeout: 8), app.debugDescription)
                XCTAssertEqual(choice.value as? String, "1")
            }
            let deniedChoice = app.switches.matching(NSPredicate(format: "label BEGINSWITH %@", stock.denied)).firstMatch
            XCTAssertFalse(deniedChoice.exists)
            let visibleChoice = try XCTUnwrap(selectedChoices.first)
            reach(visibleChoice, .down, moves: 10)
            remote.press(.menu)
            XCTAssertTrue(visibleChoice.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(studioSettings.exists)
            remote.press(.menu)
            XCTAssertTrue(studioSettings.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(editor.exists)
            try await waitUntilFocused(configure)
            leaveEditor()

            let reenabled = try await received("Re-enabling must reload the original authorized Studio ordering.") {
                $0.catalog.filter(ownedShelfCatalog).count > relaunchedOff.catalog.filter(ownedShelfCatalog).count
            }
            let pickerQueries = reenabled.catalog.filter {
                $0.event == "studioCatalog" && $0.authorized && $0.role == "primary"
            }
            XCTAssertTrue(Set(pickerQueries.compactMap(\.types)).isSuperset(of: ["Movie", "Series"]))
        }

        selectedRail()
        reach(studioCard(exactStudio.name), .right, moves: 3)
        remote.press(.select)
        XCTAssertTrue(studioLibrary.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(title.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["catalog.item.\(stock.deniedItem)"].exists)
        reach(title, .down, moves: 8)
        remote.press(.select)
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        let play = app.buttons["detail.play"].firstMatch
        XCTAssertEqual(play.label, "Resume")
        let detailActions = [play, app.buttons["detail.favorite"].firstMatch,
                             app.buttons["detail.personal-rating"].firstMatch, app.buttons["detail.moreActions"].firstMatch]
        for _ in 0..<6 where !detailActions.contains(where: focused) { remote.press(.down) }
        reach(play, .left, moves: 6)
        remote.press(.select)
        XCTAssertTrue(player.waitForExistence(timeout: 12), app.debugDescription)
        let playing = try await received("The exact Studio title must start at its bookmark and move.") {
            $0.transport.contains { $0.event == "start" } &&
                $0.transport.contains { $0.event == "progress" && ($0.position ?? 0) > stock.ticks + 5_000_000 }
        }
        let start = try XCTUnwrap(playing.transport.first { $0.event == "start" })
        XCTAssertEqual(start.position, stock.ticks)
        XCTAssertEqual(start.source, stock.source)
        XCTAssertEqual(start.method, "DirectPlay")
        let session = try XCTUnwrap(start.session)
        remote.press(.menu)
        XCTAssertTrue(player.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(details.exists)
        remote.press(.menu)
        XCTAssertTrue(details.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(studioLibrary.exists)
        try await waitUntilFocused(title)
        remote.press(.menu)
        XCTAssertTrue(studioLibrary.waitForNonExistence(timeout: 8), app.debugDescription)
        try await waitUntilFocused(studioCard(exactStudio.name))
        let stopped = try await received("Exactly the original Studio title playback session must stop.") {
            $0.transport.contains { $0.event == "stop" && $0.session == session }
        }
        XCTAssertTrue(stopped.transport.allSatisfy { $0.item == stock.target && $0.authorized && (200..<300).contains($0.status) })
        XCTAssertEqual(stopped.transport.filter { ["negotiate", "start", "stop"].contains($0.event) }.map(\.event),
                       ["negotiate", "start", "stop"])
        let memberReads = stopped.catalog.filter { $0.event == "studioMembers" }
        XCTAssertFalse(memberReads.isEmpty)
        XCTAssertTrue(memberReads.allSatisfy {
            $0.role == "primary" && $0.studio == exactStudio.name && $0.authorized && $0.status == 200 && $0.types == "Movie,Series"
        })
        XCTAssertTrue(stopped.writes.isEmpty)

        for _ in 0..<15 where !focused(home) && !focused(settingsTab) { remote.press(.up) }
        reach(settingsTab, .right, moves: 6)
        let accounts = app.buttons["Switch or Add Account"].firstMatch
        if !accounts.waitForExistence(timeout: 2) { remote.press(.select) }
        reach(accounts, .down)
        remote.press(.select)
        let peer = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", stock.peerName)).firstMatch
        XCTAssertTrue(peer.waitForExistence(timeout: 8), app.debugDescription)
        reach(peer, .down, moves: 9)
        remote.press(.select)
        anchor = app.buttons["catalog.item.\(stock.deniedItem)"].firstMatch
        XCTAssertTrue(anchor.waitForExistence(timeout: 12), app.debugDescription)
        if editsSelection {
            focusHomeOptions()
            XCTAssertTrue(selectedNames.allSatisfy { !studioCard($0).exists })
        } else {
            openEditor()
            reachMaster()
            XCTAssertEqual(master.value as? String, "0")
            XCTAssertFalse(configure.exists)
            leaveEditor()
        }
        let final = try await receipt()
        XCTAssertFalse(studioQueries(final).contains { $0.role != "primary" })
        XCTAssertTrue(final.catalog.contains { $0.event == "genreMembers" && $0.role == "peer"
            && $0.genre == stock.peerGenre && $0.authorized })
    }

    @MainActor
    func testStockJellyfinGenreShelfContinuesAtTheFocusedTail() async throws {
        try await stockJellyfinGenrePaging(holdsFirstPage: false)
    }

    @MainActor
    func testStockJellyfinGenreShelfDiscardsHeldPageAfterSortChange() async throws {
        try await stockJellyfinGenrePaging(holdsFirstPage: true)
    }

    @MainActor
    private func stockJellyfinGenrePaging(holdsFirstPage: Bool) async throws {
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_TV_GENRE_SHELF_"
        guard let address = environment[prefix + "URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let fixture = environment[prefix + "STOCK"], let key = environment[prefix + "KEY"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin Genre continuation fixture.")
        }
        struct Stock: Decodable {
            struct Pages: Decodable {
                let nameAscending: [String]
                let dateAscending: [String]
            }
            let genre: String
            let manualLibrary: String
            let movie: String
            let deniedItem: String
            let series: String
            let synopsis: String
            let source: String
            let ticks: Int64
            let anchorID: String
            let pages: Pages
        }
        struct Receipt: Decodable {
            struct Request: Decodable {
                let event: String
                let status: Int
                let authorized: Bool
                let primary: Bool
                let genre: String?
                let parent: String?
                let types: String?
                let excluded: String?
                let recursive: String?
                let sort: String?
                let direction: String?
                let limit: Int
                let start: Int
            }
            struct Event: Decodable {
                let event: String
                let item: String
                let authorized: Bool
                let status: Int
                let position: Int64?
                let source: String?
                let session: String?
                let method: String?
            }
            let genres: [Request]
            let transport: [Event]
            let otherLists: [OtherList]
            let held: Bool
            let heldChunks: Int
            let released: Bool

            struct OtherList: Decodable { let status: Int }
        }
        func receipt(release: Bool = false) async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: release ? "fixture/release" : "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            if release { request.httpMethod = "POST" }
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func received(_ message: String, _ condition: (Receipt) -> Bool) async throws -> Receipt {
            let timeout = ContinuousClock.now + .seconds(15)
            var current = try await receipt()
            while !condition(current), ContinuousClock.now < timeout {
                try await Task.sleep(for: .milliseconds(150))
                current = try await receipt()
            }
            XCTAssertTrue(condition(current), message)
            return current
        }

        continueAfterFailure = false
        let stock = try JSONDecoder().decode(Stock.self, from: Data(fixture.utf8))
        XCTAssertEqual(stock.pages.nameAscending.count, 32)
        XCTAssertEqual(stock.pages.nameAscending[19], stock.movie)
        XCTAssertEqual(stock.pages.dateAscending, Array(stock.pages.nameAscending.reversed()))
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        let home = app.tabBars.buttons["Home"].firstMatch
        let anchor = app.buttons["catalog.item.\(stock.anchorID)"].firstMatch
        let options = app.buttons["home.options"].firstMatch
        let editor = app.navigationBars["Edit Home"].firstMatch
        let master = app.switches["home.genres.discovery"].firstMatch
        let sort = app.buttons["home.genres.sort"].firstMatch
        let rowID = "home-discovered-genre:\(stock.genre.lowercased())"
        let heading = app.staticTexts["catalog.shelf.heading.\(rowID)"].firstMatch
        let details = app.staticTexts.matching(NSPredicate(format: "label == %@", stock.synopsis)).firstMatch
        let player = app.playerCloseControl

        func card(_ id: String) -> XCUIElement { app.buttons["catalog.item.\(id)"].firstMatch }
        func focused(_ item: XCUIElement) -> Bool {
            guard item.exists else { return false }
            if item.hasFocus || item.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus) {
                return true
            }
            let identifier = item.identifier
            let cell = identifier.isEmpty ? app.cells[item.label].firstMatch :
                app.cells.containing(item.elementType, identifier: identifier).firstMatch
            return cell.exists && (cell.hasFocus || cell.descendants(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func reach(_ item: XCUIElement, _ direction: XCUIRemote.Button, moves: Int = 24) {
            for _ in 0..<moves where !focused(item) { remote.press(direction) }
            XCTAssertTrue(focused(item), app.debugDescription)
        }
        func focusAnchor() {
            for _ in 0..<14 where !focused(home) && !focused(anchor) { remote.press(.up) }
            reach(anchor, .down, moves: 6)
        }
        func enterShelf() {
            focusAnchor()
            reach(options, .down, moves: 12)
            remote.press(.up)
            XCTAssertTrue(heading.exists, app.debugDescription)
        }
        func pagingRequests(_ state: Receipt, sort: String) -> [Receipt.Request] {
            state.genres.filter { $0.event == "members" && $0.genre == stock.genre && $0.parent == nil
                && $0.limit == 15 && $0.sort == sort }
        }
        func exactPages(_ requests: [Receipt.Request], expected: [Int]) {
            XCTAssertEqual(requests.map(\.start), expected)
            XCTAssertTrue(requests.allSatisfy {
                $0.authorized && $0.primary && $0.status == 200 && $0.types == "Movie" && $0.excluded == "Episode"
                    && $0.recursive == "true" && $0.direction == "Ascending"
            })
        }
        func manualRequests(_ state: Receipt) -> Int {
            state.genres.filter { $0.event == "members" && $0.genre == stock.genre && $0.parent == stock.manualLibrary }.count
        }
        func exposesDeniedContent() -> Bool {
            guard heading.exists else { return false }
            let top = heading.frame.maxY
            let seriesCards = app.buttons.matching(identifier: "catalog.item.\(stock.series)").allElementsBoundByIndex
            return card(stock.deniedItem).exists || seriesCards.contains { (0...80).contains($0.frame.minY - top) }
        }

        let initial = try await received("The first authorized Genre page should have 15 entries.") {
            !pagingRequests($0, sort: "SortName").isEmpty && manualRequests($0) > 0
        }
        exactPages(pagingRequests(initial, sort: "SortName"), expected: [0])
        enterShelf()
        reach(card(stock.pages.nameAscending[6]), .right, moves: 8)
        let early = try await receipt()
        exactPages(pagingRequests(early, sort: "SortName"), expected: [0])
        XCTAssertFalse(card(stock.movie).exists)
        remote.press(.right)
        let initialContinuation = try await received("Focusing the eighth Genre card should request the exact next stock page.") {
            pagingRequests($0, sort: "SortName").contains { $0.start == 15 } && (!holdsFirstPage || $0.held)
        }
        exactPages(pagingRequests(initialContinuation, sort: "SortName"), expected: [0, 15])
        XCTAssertEqual(manualRequests(initialContinuation), manualRequests(initial))

        if holdsFirstPage {
            for _ in 0..<3 { remote.press(.right) }
            let held = try await receipt()
            exactPages(pagingRequests(held, sort: "SortName"), expected: [0, 15])
            XCTAssertFalse(held.released)

            reach(card(stock.pages.nameAscending[1]), .left, moves: 13)
            remote.press(.left)
            let firstCards = app.buttons.matching(identifier: "catalog.item.\(stock.pages.nameAscending[0])")
            XCTAssertTrue(firstCards.allElementsBoundByIndex.contains(where: focused), app.debugDescription)
            reach(options, .down, moves: 4)
            remote.press(.select)
            XCTAssertTrue(app.descendants(matching: .any)["Edit Home"].firstMatch.waitForExistence(timeout: 8))
            remote.press(.select)
            XCTAssertTrue(editor.waitForExistence(timeout: 8), app.debugDescription)
            reach(master, .down, moves: 28)
            reach(sort, .down, moves: 8)
            remote.press(.select)
            let picker = app.navigationBars["Genres Row Sorting"]
            XCTAssertTrue(picker.waitForExistence(timeout: 8), app.debugDescription)
            let dateAdded = app.buttons["Date Added"].firstMatch
            reach(dateAdded, .down, moves: 7)
            remote.press(.select)
            XCTAssertTrue(picker.waitForNonExistence(timeout: 8), app.debugDescription)
            let changed = try await received("The explicit sort change should restart authorized members at zero.") {
                pagingRequests($0, sort: "DateCreated,SortName").contains { $0.start == 0 }
            }
            exactPages(pagingRequests(changed, sort: "DateCreated,SortName"), expected: [0])
            XCTAssertGreaterThanOrEqual(changed.heldChunks, 2)
            XCTAssertFalse(changed.released)
            _ = try await receipt(release: true)
            _ = try await received("The relay should release the genuine former Name page.") { $0.released }
            remote.press(.menu)
            XCTAssertTrue(editor.waitForNonExistence(timeout: 8), app.debugDescription)
            enterShelf()
            XCTAssertTrue(focused(card(stock.pages.dateAscending[0])), app.debugDescription)
            let staleOnly = card(stock.pages.nameAscending[15])
            XCTAssertFalse(staleOnly.exists, "A held Name result must not append after changing the shelf to Date Added.")
            reach(card(stock.pages.dateAscending[6]), .right, moves: 8)
            exactPages(pagingRequests(try await receipt(), sort: "DateCreated,SortName"), expected: [0])
            remote.press(.right)
            let next = try await received("Date Added should continue at 15 with the same Movies filter.") {
                pagingRequests($0, sort: "DateCreated,SortName").contains { $0.start == 15 }
            }
            exactPages(pagingRequests(next, sort: "DateCreated,SortName"), expected: [0, 15])
            exactPages(pagingRequests(next, sort: "SortName"), expected: [0, 15])
            for item in stock.pages.dateAscending[8...20] {
                remote.press(.right)
                XCTAssertTrue(focused(card(item)), "Date Added order should remain exact across the page boundary.")
            }
            XCTAssertEqual(manualRequests(next), manualRequests(held))
            XCTAssertTrue(next.otherLists.isEmpty && next.transport.isEmpty)
            XCTAssertFalse(exposesDeniedContent())
            return
        }

        reach(card(stock.movie), .right, moves: 17)
        XCTAssertFalse(exposesDeniedContent(), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        let play = app.buttons["detail.play"].firstMatch
        XCTAssertEqual(play.label, "Resume")
        let detailActions = [play, app.buttons["detail.favorite"].firstMatch,
                             app.buttons["detail.personal-rating"].firstMatch, app.buttons["detail.moreActions"].firstMatch]
        for _ in 0..<6 where !detailActions.contains(where: focused) { remote.press(.down) }
        reach(play, .left, moves: 6)
        remote.press(.select)
        XCTAssertTrue(player.waitForExistence(timeout: 12), app.debugDescription)
        let playing = try await received("The later Genre title should start from its saved bookmark and advance.") {
            $0.transport.contains { $0.event == "start" }
                && $0.transport.contains { $0.event == "progress" && ($0.position ?? 0) > stock.ticks + 5_000_000 }
        }
        let start = try XCTUnwrap(playing.transport.first { $0.event == "start" })
        let session = try XCTUnwrap(start.session)
        XCTAssertEqual(start.position, stock.ticks)
        XCTAssertEqual(start.source, stock.source)
        XCTAssertEqual(start.method, "DirectPlay")
        remote.press(.menu)
        XCTAssertTrue(player.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(details.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(card(stock.movie).wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        let stopped = try await received("The same later title must send one accepted Stop.") {
            $0.transport.contains { $0.event == "stop" && $0.session == session }
        }
        XCTAssertEqual(stopped.transport.filter { ["negotiate", "start", "stop"].contains($0.event) }.map(\.event),
                       ["negotiate", "start", "stop"])
        XCTAssertTrue(stopped.transport.allSatisfy { $0.item == stock.movie && $0.authorized && (200..<300).contains($0.status) })
        exactPages(pagingRequests(stopped, sort: "SortName"), expected: [0, 15])
        reach(card(stock.pages.nameAscending[31]), .right, moves: 19)
        for _ in 0..<4 { remote.press(.right) }
        let exhausted = try await receipt()
        exactPages(pagingRequests(exhausted, sort: "SortName"), expected: [0, 15, 30])
        XCTAssertEqual(manualRequests(exhausted), manualRequests(stopped))
        XCTAssertTrue(exhausted.otherLists.isEmpty)
        XCTAssertFalse(exposesDeniedContent())
    }

    @MainActor
    func testStockJellyfinGenreShelfSortPreservesScopeAndExactPlayback() async throws {
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_TV_GENRE_SHELF_"
        guard let address = environment[prefix + "URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let fixture = environment[prefix + "STOCK"], let key = environment[prefix + "KEY"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin Genre sorting fixture.")
        }
        struct Orders: Decodable {
            let nameAscending: [String]
            let addedAscending: [String]
            let addedDescending: [String]
        }
        struct Stock: Decodable {
            let genre: String
            let manualLibrary: String
            let manualOrder: [String]
            let movie: String
            let deniedItem: String
            let synopsis: String
            let source: String
            let ticks: Int64
            let anchorID: String
            let peerName: String
            let orders: Orders
        }
        struct Receipt: Decodable {
            struct Request: Decodable {
                let event: String
                let status: Int
                let authorized: Bool
                let primary: Bool
                let genre: String?
                let parent: String?
                let types: String?
                let excluded: String?
                let recursive: String?
                let sort: String?
                let direction: String?
                let limit: Int
                let start: Int
            }
            struct Event: Decodable {
                let event: String
                let item: String
                let authorized: Bool
                let status: Int
                let position: Int64?
                let source: String?
                let session: String?
                let method: String?
            }
            let genres: [Request]
            let transport: [Event]
            let details: [Event]
            let writes: [Event]
        }
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func received(_ satisfies: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(15)
            var current = try await receipt()
            while !satisfies(current), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                current = try await receipt()
            }
            XCTAssertTrue(satisfies(current), "The authorized stock Genre request should match the selected order.")
            return current
        }

        continueAfterFailure = false
        let stock = try JSONDecoder().decode(Stock.self, from: Data(fixture.utf8))
        XCTAssertNotEqual(stock.orders.nameAscending, stock.orders.addedAscending)
        XCTAssertNotEqual(stock.orders.nameAscending, stock.orders.addedDescending)
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        let home = app.tabBars.buttons["Home"].firstMatch
        let settings = app.tabBars.buttons["Settings"].firstMatch
        let anchor = app.buttons["catalog.item.\(stock.anchorID)"].firstMatch
        let options = app.buttons["home.options"].firstMatch
        let editor = app.navigationBars["Edit Home"].firstMatch
        let discovery = app.switches["home.genres.discovery"].firstMatch
        let sort = app.buttons["home.genres.sort"].firstMatch
        let sortOrder = app.buttons["home.genres.sort-order"].firstMatch
        let rail = app.staticTexts["catalog.shelf.heading.home-discovered-genre:\(stock.genre.lowercased())"].firstMatch
        let manualRail = app.staticTexts["Manual Harbor Shelf"].firstMatch
        let member = app.buttons["catalog.item.\(stock.movie)"].firstMatch
        let details = app.staticTexts.matching(NSPredicate(format: "label == %@", stock.synopsis)).firstMatch
        let player = app.playerCloseControl
        let identifiers = stock.orders.nameAscending.map { "catalog.item.\($0)" }
        let cards = app.buttons.matching(NSPredicate(format: "identifier IN %@", identifiers))

        func focused(_ item: XCUIElement) -> Bool {
            guard item.exists else { return false }
            if item.hasFocus || item.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus) {
                return true
            }
            let identifier = item.identifier
            let cell = identifier.isEmpty ? app.cells[item.label].firstMatch :
                app.cells.containing(item.elementType, identifier: identifier).firstMatch
            return cell.exists && (cell.hasFocus || cell.descendants(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func reach(_ item: XCUIElement, _ direction: XCUIRemote.Button, moves: Int = 24) {
            for _ in 0..<moves where !focused(item) { remote.press(direction) }
            XCTAssertTrue(focused(item), app.debugDescription)
        }
        func focusAnchor() {
            for _ in 0..<12 where !focused(home) && !focused(anchor) { remote.press(.up) }
            reach(anchor, .down, moves: 6)
        }
        func rowCards(_ heading: XCUIElement) -> [XCUIElement] {
            guard heading.exists else { return [] }
            let bottom = heading.frame.maxY
            return cards.allElementsBoundByIndex.filter {
                (0...90).contains($0.frame.minY - bottom)
            }.sorted { $0.frame.minX < $1.frame.minX }
        }
        func order(_ heading: XCUIElement) -> [String] {
            rowCards(heading).map { String($0.identifier.dropFirst("catalog.item.".count)) }
        }
        func focusRail(_ expected: [String]) {
            focusAnchor()
            reach(options, .down, moves: 12)
            remote.press(.up)
            let unambiguous = app.buttons.matching(NSPredicate(
                format: "identifier IN %@", expected.filter { !stock.manualOrder.contains($0) }.map { "catalog.item.\($0)" }
            ))
            for _ in 0..<4 where !unambiguous.allElementsBoundByIndex.contains(where: \.hasFocus) {
                remote.press(.right)
            }
            XCTAssertTrue(unambiguous.allElementsBoundByIndex.contains(where: \.hasFocus), app.debugDescription)
            XCTAssertEqual(order(rail), expected, app.debugDescription)
            XCTAssertFalse(app.buttons["catalog.item.\(stock.deniedItem)"].exists)
        }
        func openEditor() {
            focusAnchor()
            reach(options, .down)
            remote.press(.select)
            let edit = app.descendants(matching: .any)["Edit Home"].firstMatch
            XCTAssertTrue(edit.waitForExistence(timeout: 8), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(editor.waitForExistence(timeout: 8), app.debugDescription)
        }
        func leaveEditor() {
            remote.press(.menu)
            XCTAssertTrue(editor.waitForNonExistence(timeout: 8), app.debugDescription)
        }
        func memberRequest(_ request: Receipt.Request, primary: Bool) -> Bool {
            request.primary == primary && request.event == "members" && request.genre == stock.genre
                && request.parent == nil && request.limit == 15
        }
        func catalogRequest(_ request: Receipt.Request, primary: Bool) -> Bool {
            request.primary == primary && request.event == "catalog" && request.limit == 45
        }
        func verifyOrder(_ field: String, _ direction: String, _ primary: Bool = true) async throws {
            let state = try await received {
                $0.genres.contains { memberRequest($0, primary: primary) && $0.sort == field && $0.direction == direction }
                    && $0.genres.contains { catalogRequest($0, primary: primary) && $0.sort == field && $0.direction == direction }
            }
            let matches = state.genres.filter { memberRequest($0, primary: primary) }
            XCTAssertTrue(matches.allSatisfy {
                $0.authorized && $0.status == 200 && $0.types == "Movie,Series" && $0.excluded == "Episode"
                    && $0.recursive == "true" && $0.start == 0
            })
            XCTAssertTrue(state.genres.filter { catalogRequest($0, primary: primary) }.allSatisfy {
                $0.authorized && $0.status == 200 && $0.types == "Movie,Series" && $0.recursive == "true" && $0.start == 0
            })
            XCTAssertTrue(state.genres.filter { $0.parent == stock.manualLibrary }.allSatisfy {
                $0.authorized && $0.types == "Movie" && $0.sort == "SortName" && $0.direction == "Ascending"
            })
        }
        func choose(_ control: XCUIElement, title: String, value: String) async throws {
            reach(control, .down, moves: 28)
            remote.press(.select)
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 8), app.debugDescription)
            let choice = app.buttons[value].firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 8), app.debugDescription)
            reach(choice, .down, moves: 7)
            remote.press(.select)
            XCTAssertTrue(app.navigationBars[title].waitForNonExistence(timeout: 8), app.debugDescription)
            let deadline = ContinuousClock.now + .seconds(8)
            while !focused(control), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
            XCTAssertTrue(focused(control), app.debugDescription)
            XCTAssertTrue(control.label.contains(value) || control.staticTexts[value].exists, app.debugDescription)
        }

        XCTAssertTrue(anchor.waitForExistence(timeout: 12), app.debugDescription)
        focusRail(stock.orders.nameAscending)
        XCTAssertEqual(order(manualRail), stock.manualOrder)
        try await verifyOrder("SortName", "Ascending")
        openEditor()
        reach(discovery, .down, moves: 28)
        XCTAssertTrue(sort.waitForExistence(timeout: 8),
                      "Edit Home should offer native Genres Row Sorting for discovered video shelves.\n" + app.debugDescription)
        try await choose(sort, title: "Genres Row Sorting", value: "Date Added")
        leaveEditor()
        try await verifyOrder("DateCreated,SortName", "Ascending")
        focusRail(stock.orders.addedAscending)
        XCTAssertEqual(order(manualRail), stock.manualOrder)

        openEditor()
        reach(discovery, .down, moves: 28)
        try await choose(sortOrder, title: "Sort Order", value: "Descending")
        leaveEditor()
        try await verifyOrder("DateCreated,SortName", "Descending")
        focusRail(stock.orders.addedDescending)
        XCTAssertEqual(order(manualRail), stock.manualOrder)
        app.terminate()
        app.launch()
        XCTAssertTrue(anchor.waitForExistence(timeout: 12), app.debugDescription)
        focusRail(stock.orders.addedDescending)
        XCTAssertTrue(focused(member), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        let play = app.buttons["detail.play"].firstMatch
        XCTAssertEqual(play.label, "Resume")
        let detailActions = [play, app.buttons["detail.favorite"].firstMatch,
                             app.buttons["detail.personal-rating"].firstMatch, app.buttons["detail.moreActions"].firstMatch]
        for _ in 0..<6 where !detailActions.contains(where: focused) { remote.press(.down) }
        reach(play, .left, moves: 6)
        remote.press(.select)
        XCTAssertTrue(player.waitForExistence(timeout: 12), app.debugDescription)
        let playing = try await received {
            $0.transport.contains { $0.event == "start" }
                && $0.transport.contains { $0.event == "progress" && ($0.position ?? 0) > stock.ticks + 5_000_000 }
        }
        let start = try XCTUnwrap(playing.transport.first { $0.event == "start" })
        let session = try XCTUnwrap(start.session)
        XCTAssertEqual(start.position, stock.ticks)
        XCTAssertEqual(start.source, stock.source)
        XCTAssertEqual(start.method, "DirectPlay")
        remote.press(.menu)
        XCTAssertTrue(player.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(details.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(member.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        let stopped = try await received { $0.transport.contains { $0.event == "stop" && $0.session == session } }
        XCTAssertEqual(stopped.transport.filter { ["negotiate", "start", "stop"].contains($0.event) }.map(\.event),
                       ["negotiate", "start", "stop"])
        XCTAssertTrue(stopped.transport.allSatisfy { $0.item == stock.movie && $0.authorized && (200..<300).contains($0.status) })
        XCTAssertTrue(stopped.writes.isEmpty)
        XCTAssertFalse(stopped.details.contains { $0.item == stock.deniedItem })

        for _ in 0..<15 where !focused(home) && !focused(settings) { remote.press(.up) }
        reach(settings, .right, moves: 6)
        let accounts = app.buttons["Switch or Add Account"].firstMatch
        if !accounts.waitForExistence(timeout: 2) { remote.press(.select) }
        reach(accounts, .down)
        remote.press(.select)
        let peer = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", stock.peerName)).firstMatch
        XCTAssertTrue(peer.waitForExistence(timeout: 8), app.debugDescription)
        reach(peer, .down, moves: 9)
        remote.press(.select)
        try await verifyOrder("SortName", "Ascending", false)
        focusRail(stock.orders.nameAscending)
        let final = try await receipt()
        XCTAssertTrue(final.genres.filter { memberRequest($0, primary: false) || catalogRequest($0, primary: false) }
            .allSatisfy { $0.sort == "SortName" && $0.direction == "Ascending" })
    }

    @MainActor
    func testStockJellyfinDiscoversOnlyItsAuthorizedGenreShelves() async throws {
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_TV_GENRE_SHELF_"
        guard let address = environment[prefix + "URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let fixture = environment[prefix + "STOCK"], let key = environment[prefix + "KEY"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin Genre shelf fixture.")
        }
        struct Stock: Decodable {
            let genre: String
            let name: String
            let seriesGenre: String
            let restrictedGenre: String
            let manualLibrary: String
            let manualMovie: String
            let movie: String
            let synopsis: String
            let source: String
            let ticks: Int64
            let anchorID: String
            let peerName: String
        }
        struct Receipt: Decodable {
            struct Request: Decodable {
                let event: String
                let status: Int
                let authorized: Bool
                let primary: Bool
                let genre: String?
                let parent: String?
                let types: String?
                let excluded: String?
                let recursive: String?
                let sort: String?
                let direction: String?
                let fields: String?
                let limit: Int
                let start: Int
            }
            struct Event: Decodable {
                let event: String
                let item: String
                let authorized: Bool
                let status: Int
                let position: Int64?
                let source: String?
                let session: String?
                let method: String?
            }
            let genres: [Request]
            let transport: [Event]
            let writes: [Event]
        }
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func received(_ satisfies: (Receipt) -> Bool) async throws -> Receipt {
            let limit = ContinuousClock.now + .seconds(15)
            var current = try await receipt()
            while !satisfies(current), ContinuousClock.now < limit {
                try await Task.sleep(for: .milliseconds(150))
                current = try await receipt()
            }
            XCTAssertTrue(satisfies(current), "The ordinary viewer should reach the exact stock Jellyfin endpoint.")
            return current
        }

        continueAfterFailure = false
        let stock = try JSONDecoder().decode(Stock.self, from: Data(fixture.utf8))
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        let home = app.tabBars.buttons["Home"].firstMatch
        let settings = app.tabBars.buttons["Settings"].firstMatch
        let anchor = app.buttons["catalog.item.\(stock.anchorID)"].firstMatch
        let options = app.buttons["home.options"].firstMatch
        let editor = app.navigationBars["Edit Home"].firstMatch
        let master = app.switches["home.genres.discovery"].firstMatch
        let group = app.buttons["home.rows.group.genresAndStudios"].firstMatch
        let rowID = "home-discovered-genre:\(stock.genre.lowercased())"
        let individual = app.switches["home.row.\(rowID)"].firstMatch
        let aggregate = app.switches["home.row.builtin:genres"].firstMatch
        let manual = app.buttons["catalog.item.\(stock.manualMovie)"].firstMatch
        let member = app.buttons["catalog.item.\(stock.movie)"].firstMatch
        let rail = app.staticTexts["catalog.shelf.heading.\(rowID)"].firstMatch
        let details = app.staticTexts.matching(NSPredicate(format: "label == %@", stock.synopsis)).firstMatch
        let player = app.playerCloseControl

        func focused(_ item: XCUIElement) -> Bool {
            guard item.exists else { return false }
            if item.hasFocus || item.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus) {
                return true
            }
            let identifier = item.identifier
            let cell = identifier.isEmpty ? app.cells[item.label].firstMatch :
                app.cells.containing(item.elementType, identifier: identifier).firstMatch
            return cell.exists && (cell.hasFocus || cell.descendants(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func reach(_ item: XCUIElement, _ direction: XCUIRemote.Button, moves: Int = 24) {
            for _ in 0..<moves where !focused(item) { remote.press(direction) }
            XCTAssertTrue(focused(item), app.debugDescription)
        }
        func focusHome() {
            for _ in 0..<12 where !focused(home) && !focused(anchor) { remote.press(.up) }
            reach(anchor, .down, moves: 6)
        }
        func focusGenreMovie() {
            focusHome()
            reach(manual, .down, moves: 6)
            let occurrences = app.buttons.matching(identifier: "catalog.item.\(stock.manualMovie)")
            for _ in 0..<8 where !focused(member) {
                let focusedOccurrence = occurrences.allElementsBoundByIndex.first(where: \.hasFocus)
                let onGenreShelf = member.exists && focusedOccurrence.map {
                    abs($0.frame.midY - member.frame.midY) < 12
                } == true
                remote.press(onGenreShelf ? .right : .down)
            }
            XCTAssertTrue(focused(member), app.debugDescription)
            XCTAssertTrue(rail.exists, app.debugDescription)
        }
        func openEditor() {
            focusHome()
            reach(options, .down)
            remote.press(.select)
            let edit = app.descendants(matching: .any)["Edit Home"].firstMatch
            XCTAssertTrue(edit.waitForExistence(timeout: 8), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(editor.waitForExistence(timeout: 8), app.debugDescription)
        }
        func leaveEditor() {
            remote.press(.menu)
            XCTAssertTrue(editor.waitForNonExistence(timeout: 8), app.debugDescription)
        }
        func catalogue(_ request: Receipt.Request) -> Bool { request.event == "catalog" && request.limit == 250 }
        func discoveredMembers(_ request: Receipt.Request) -> Bool {
            request.event == "members" && request.genre == stock.genre && request.parent == nil
        }
        func assertCatalog(_ read: Receipt) {
            let listing = read.genres.filter(catalogue)
            XCTAssertFalse(listing.isEmpty)
            XCTAssertTrue(listing.allSatisfy {
                $0.primary && $0.authorized && $0.status == 200 && $0.start == 0 && $0.recursive == "true"
                    && $0.types == "Movie,Series" && $0.sort == "SortName" && $0.direction == "Ascending"
                    && $0.fields?.contains("ItemCounts") == true
            })
        }

        XCTAssertTrue(anchor.waitForExistence(timeout: 12), app.debugDescription)
        focusHome()
        reach(manual, .down, moves: 5)
        XCTAssertFalse(rail.exists)
        let initial = try await receipt()
        XCTAssertFalse(initial.genres.contains(where: catalogue))
        XCTAssertTrue(initial.genres.contains {
            $0.event == "members" && $0.genre == stock.genre && $0.parent == stock.manualLibrary
                && $0.primary && $0.authorized && $0.status == 200 && $0.types == "Movie"
        })

        openEditor()
        XCTAssertTrue(master.waitForExistence(timeout: 8),
                      "Edit Home should offer the ordinary Display Genres Rows opt-in.\n" + app.debugDescription)
        XCTAssertEqual(master.value as? String, "0")
        XCTAssertFalse(individual.exists)
        reach(master, .down)
        remote.press(.select)
        assertCatalog(try await received { $0.genres.contains(where: catalogue) })
        XCTAssertFalse(individual.exists, "New Genre shelves start in the collapsed disabled group.")
        reach(group, .up)
        remote.press(.select)
        XCTAssertTrue(individual.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(individual.label == stock.name || individual.label.hasPrefix(stock.name + ", "), app.debugDescription)
        XCTAssertEqual(individual.value as? String, "0")
        XCTAssertEqual(aggregate.value as? String, "0")
        func genreSwitch(_ name: String) -> XCUIElement {
            app.switches.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", name, name + ", ")).firstMatch
        }
        XCTAssertTrue(genreSwitch(stock.seriesGenre).exists)
        XCTAssertFalse(genreSwitch(stock.restrictedGenre).exists)
        let listed = try await receipt()
        XCTAssertFalse(listed.genres.contains(where: discoveredMembers))
        reach(individual, .down, moves: 10)
        remote.press(.select)
        XCTAssertEqual(individual.value as? String, "1")
        let members = try await received { $0.genres.contains(where: discoveredMembers) }
        XCTAssertTrue(members.genres.filter(discoveredMembers).allSatisfy {
            $0.primary && $0.authorized && $0.status == 200 && $0.start == 0 && $0.limit == 15
                && $0.types == "Movie,Series" && $0.excluded == "Episode" && $0.recursive == "true"
                && $0.sort == "SortName" && $0.direction == "Ascending"
        })
        leaveEditor()
        focusGenreMovie()
        remote.press(.select)
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        let play = app.buttons["detail.play"].firstMatch
        XCTAssertEqual(play.label, "Resume")
        let detailActions = [play, app.buttons["detail.favorite"].firstMatch,
                             app.buttons["detail.personal-rating"].firstMatch, app.buttons["detail.moreActions"].firstMatch]
        for _ in 0..<6 where !detailActions.contains(where: focused) { remote.press(.down) }
        reach(play, .left, moves: 6)
        remote.press(.select)
        XCTAssertTrue(player.waitForExistence(timeout: 12), app.debugDescription)
        let playing = try await received {
            $0.transport.contains { $0.event == "start" } &&
                $0.transport.contains { $0.event == "progress" && ($0.position ?? 0) > stock.ticks + 5_000_000 }
        }
        let start = try XCTUnwrap(playing.transport.first { $0.event == "start" })
        let session = try XCTUnwrap(start.session)
        XCTAssertEqual(start.position, stock.ticks)
        XCTAssertEqual(start.source, stock.source)
        XCTAssertEqual(start.method, "DirectPlay")
        remote.press(.menu)
        XCTAssertTrue(player.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(details.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(member.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        let stopped = try await received { $0.transport.contains { $0.event == "stop" && $0.session == session } }
        XCTAssertEqual(stopped.transport.filter { ["negotiate", "start", "stop"].contains($0.event) }.map(\.event),
                       ["negotiate", "start", "stop"])
        XCTAssertTrue(stopped.transport.allSatisfy { $0.item == stock.movie && $0.authorized && (200..<300).contains($0.status) })
        XCTAssertTrue(stopped.writes.isEmpty)

        app.terminate()
        app.launch()
        XCTAssertTrue(anchor.waitForExistence(timeout: 12), app.debugDescription)
        focusGenreMovie()
        for _ in 0..<12 where !focused(home) && !focused(settings) { remote.press(.up) }
        reach(settings, .right, moves: 6)
        let accounts = app.buttons["Switch or Add Account"].firstMatch
        if !accounts.waitForExistence(timeout: 2) { remote.press(.select) }
        reach(accounts, .down)
        remote.press(.select)
        let peer = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", stock.peerName)).firstMatch
        XCTAssertTrue(peer.waitForExistence(timeout: 8), app.debugDescription)
        reach(peer, .down, moves: 9)
        remote.press(.select)
        XCTAssertTrue(anchor.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(rail.exists)
        openEditor()
        XCTAssertEqual(master.value as? String, "0")
        let final = try await receipt()
        XCTAssertFalse(final.genres.contains { !$0.primary && (catalogue($0) || discoveredMembers($0)) })
        leaveEditor()
    }

    private struct TVHomeRefreshFixture {
        struct Stock: Decodable {
            let old: String
            let new: String
            let healthy: String
            let source: String
            let bookmark: Int64
        }

        struct Receipt: Decodable {
            struct RefreshRead: Decodable, Equatable {
                let status: Int
                let authorized: Bool
                let ids: [String]
                let ticks: [Int64]
            }

            struct Playback: Decodable, Equatable {
                let event: String
                let item: String
                let authorized: Bool
                let status: Int
                let source: String?
                let position: Int64?
                let session: String?
                let method: String?
            }

            struct Write: Decodable, Equatable { let method: String }

            let resume: [RefreshRead]
            let latestReads: Int
            let wrongViewer: Int
            let transport: [Playback]
            let writes: [Write]
            let fixtureDrops: Int
            let pingSuccesses: Int
            let pingDrops: Int
            let pingUnavailable: Int
            let pingDenied: Int
            let heldResumeReads: Int

            var pingRequests: Int { pingSuccesses + pingDrops + pingUnavailable + pingDenied }
        }

        let endpoint: URL
        let key: String
        let stock: Stock

        static func configured() throws -> Self {
            let environment = ProcessInfo.processInfo.environment
            let prefix = "MOONFIN_TV_HOME_REFRESH_"
            guard let stockData = environment[prefix + "STOCK"]?.data(using: .utf8),
                  let endpoint = environment[prefix + "URL"].flatMap(URL.init(string:)), endpoint.host == "127.0.0.1",
                  let key = environment[prefix + "KEY"] else {
                throw XCTSkip("Run the disposable stock Jellyfin TV Home recovery fixture.")
            }
            return .init(endpoint: endpoint, key: key, stock: try JSONDecoder().decode(Stock.self, from: stockData))
        }

        func request(_ action: String) -> URLRequest {
            var request = URLRequest(url: endpoint.appending(path: "fixture/\(action)"))
            request.httpMethod = ["state", "transport-check"].contains(action) ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            return request
        }

        func receipt(_ action: String = "state") async throws -> Receipt {
            let (data, response) = try await URLSession.shared.data(for: request(action))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func received(_ message: String, within duration: Duration = .seconds(15),
                      _ matches: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + duration
            var state = try await receipt()
            while !matches(state), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(160))
                state = try await receipt()
            }
            XCTAssertTrue(matches(state), message)
            return state
        }
    }

    // The pinned Home refresh action is deliberate and keeps the last accepted row through a failed read.
    @MainActor
    func testStockJellyfinTVExplicitHomeRefreshKeepsTheViewerAndResume() async throws {
        let fixture = try TVHomeRefreshFixture.configured()
        continueAfterFailure = false
        let stock = fixture.stock
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        let resume = app.staticTexts["catalog.shelf.heading.builtin:resume"].firstMatch
        let latest = app.staticTexts["catalog.shelf.heading.builtin:latest"].firstMatch
        let healthy = app.buttons["catalog.item.\(stock.healthy)"].firstMatch
        let options = app.buttons["home.options"].firstMatch
        let refresh = app.descendants(matching: .any)["home.refresh"].firstMatch
        let edit = app.descendants(matching: .any)["Edit Home"].firstMatch
        let play = app.buttons["detail.play"].firstMatch
        let details = app.navigationBars["Details"].firstMatch
        let close = app.playerCloseControl
        func inResume(_ id: String) -> XCUIElement? {
            guard resume.exists, latest.exists else { return nil }
            let lower = resume.frame.maxY
            let upper = latest.frame.minY
            return app.buttons.matching(identifier: "catalog.item." + id).allElementsBoundByIndex.first {
                $0.frame.midY > lower && $0.frame.midY < upper
            }
        }
        func focused(_ item: XCUIElement) -> Bool {
            guard item.exists, item.frame.intersects(app.frame) else { return false }
            if item.hasFocus || item.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus) {
                return true
            }
            let cell = app.cells.containing(item.elementType, identifier: item.identifier).firstMatch
            return cell.exists && (cell.hasFocus || cell.descendants(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func expectFocus(_ item: XCUIElement) {
            let focus = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(item) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [focus], timeout: 7), .completed, app.debugDescription)
        }
        func focusOptions() {
            for _ in 0..<10 where !focused(options) {
                remote.press(.left)
                remote.press(.down)
            }
            expectFocus(options)
        }
        func selectRefresh() {
            expectFocus(options)
            remote.press(.select)
            XCTAssertTrue(refresh.waitForExistence(timeout: 8),
                          "Apple TV Home Options needs the deliberate Jellyfin Refresh action.")
            for _ in 0..<4 where !focused(refresh) { remote.press(.down) }
            expectFocus(refresh)
        }
        func waitForResume(_ id: String) async throws -> XCUIElement {
            let deadline = ContinuousClock.now + .seconds(12)
            while inResume(id) == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(180)) }
            return try XCTUnwrap(inResume(id), app.debugDescription)
        }

        XCTAssertTrue(resume.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(latest.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(healthy.exists)
        _ = try await waitForResume(stock.old)
        XCTAssertNil(inResume(stock.new))
        let initial = try await fixture.received("The exact viewer's initial stock bookmark must be loaded.") {
            $0.resume.contains { $0.authorized && $0.status == 200 && $0.ids == [stock.old] && $0.ticks == [stock.bookmark] }
                && $0.latestReads > 0
        }
        XCTAssertTrue(initial.transport.isEmpty && initial.writes.isEmpty)
        focusOptions()
        selectRefresh()
        XCTAssertTrue(edit.exists)
        let mereFocus = try await fixture.receipt()
        XCTAssertEqual(mereFocus.resume, initial.resume)
        XCTAssertEqual(mereFocus.latestReads, initial.latestReads)
        remote.press(.menu)
        XCTAssertTrue(refresh.waitForNonExistence(timeout: 8), app.debugDescription)
        expectFocus(options)
        let cancelled = try await fixture.receipt()
        XCTAssertEqual(cancelled.resume, initial.resume)
        XCTAssertEqual(cancelled.latestReads, initial.latestReads)
        XCTAssertTrue(cancelled.transport.isEmpty && cancelled.writes.isEmpty)

        _ = try await fixture.receipt("fail")
        selectRefresh()
        remote.press(.select)
        XCTAssertTrue(refresh.waitForNonExistence(timeout: 8), app.debugDescription)
        let failed = try await fixture.received("One explicit refresh must issue the same viewer's scoped failed read.") {
            $0.resume.count > cancelled.resume.count && $0.latestReads > cancelled.latestReads
        }
        XCTAssertEqual(failed.resume.dropFirst(cancelled.resume.count).map(\.status), [503])
        XCTAssertTrue(failed.resume.last?.authorized == true)
        XCTAssertNotNil(inResume(stock.old), "A transient failed read must keep the last accepted Resume shelf.")
        XCTAssertNil(inResume(stock.new))
        XCTAssertTrue(healthy.exists)
        XCTAssertLessThan(resume.frame.minY, latest.frame.minY)
        expectFocus(options)
        let replacedOnServer = try await fixture.receipt("recover")
        XCTAssertEqual(replacedOnServer.resume, failed.resume)
        XCTAssertNotNil(inResume(stock.old))
        XCTAssertNil(inResume(stock.new))

        selectRefresh()
        remote.press(.select)
        XCTAssertTrue(refresh.waitForNonExistence(timeout: 8), app.debugDescription)
        let refreshed = try await fixture.received("One explicit refresh must fetch the replacement stock bookmark.") {
            $0.resume.contains { $0.authorized && $0.status == 200 && $0.ids == [stock.new] && $0.ticks == [stock.bookmark] }
                && $0.latestReads > failed.latestReads
        }
        XCTAssertEqual(refreshed.resume.count, failed.resume.count + 1)
        XCTAssertEqual(refreshed.wrongViewer, 0)
        XCTAssertTrue(refreshed.transport.isEmpty && refreshed.writes.isEmpty)
        let newCard = try await waitForResume(stock.new)
        XCTAssertNil(inResume(stock.old))
        XCTAssertTrue(healthy.exists)
        XCTAssertLessThan(resume.frame.minY, latest.frame.minY)
        expectFocus(options)

        for _ in 0..<5 where !focused(newCard) { remote.press(.up) }
        expectFocus(newCard)
        remote.press(.select)
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Home Replacement Bookmark"].firstMatch.exists)
        XCTAssertEqual(play.label, "Resume")
        let afterOpen = try await fixture.receipt()
        XCTAssertTrue(afterOpen.transport.isEmpty)
        let actions = [play, app.buttons["detail.favorite"].firstMatch, app.buttons["detail.moreActions"].firstMatch]
        for _ in 0..<7 where !actions.contains(where: focused) { remote.press(.down) }
        for _ in 0..<6 where !focused(play) { remote.press(.left) }
        expectFocus(play)
        remote.press(.select)
        XCTAssertTrue(close.waitForExistence(timeout: 12), app.debugDescription)
        let playing = try await fixture.received("The refreshed authorized original must advance from its bookmark.") {
            $0.transport.contains { $0.event == "progress" && ($0.position ?? 0) > stock.bookmark + 5_000_000 }
        }
        let start = try XCTUnwrap(playing.transport.first { $0.event == "start" })
        let session = try XCTUnwrap(start.session)
        XCTAssertEqual(start.position, stock.bookmark)
        XCTAssertEqual(start.source, stock.source)
        XCTAssertEqual(start.method, "DirectPlay")
        remote.press(.menu)
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(details.exists)
        let stopped = try await fixture.received("Back must send one accepted Stop on the exact stock session.") {
            $0.transport.contains { $0.event == "stop" && $0.session == session && $0.status == 204 }
        }
        XCTAssertEqual(stopped.transport.filter { ["negotiate", "start", "stop"].contains($0.event) }.map(\.event),
                       ["negotiate", "start", "stop"])
        XCTAssertTrue(stopped.transport.allSatisfy { $0.item == stock.new && $0.authorized && (200..<300).contains($0.status) })
        XCTAssertTrue(stopped.writes.isEmpty)
        remote.press(.menu)
        XCTAssertTrue(details.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertNotNil(inResume(stock.new))
    }

    // home_reachability_reload_test.dart only reloads on the unreachable-to-reachable transition.
    @MainActor
    func testStockJellyfinTVHomeRecoversOnlyWithTheActiveViewerAtHome() async throws {
        let fixture = try TVHomeRefreshFixture.configured()
        let stock = fixture.stock
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        let resume = app.staticTexts["catalog.shelf.heading.builtin:resume"].firstMatch
        let latest = app.staticTexts["catalog.shelf.heading.builtin:latest"].firstMatch
        let healthy = app.buttons["catalog.item.\(stock.healthy)"].firstMatch
        let options = app.buttons["home.options"].firstMatch
        let detailBar = app.navigationBars["Details"].firstMatch
        let play = app.buttons["detail.play"].firstMatch
        let close = app.playerCloseControl

        func inResume(_ id: String) -> XCUIElement? {
            guard resume.exists, latest.exists else { return nil }
            let lower = resume.frame.maxY
            let upper = latest.frame.minY
            return app.buttons.matching(identifier: "catalog.item." + id).allElementsBoundByIndex.first {
                $0.frame.midY > lower && $0.frame.midY < upper
            }
        }
        func focused(_ item: XCUIElement) -> Bool {
            guard item.exists, item.frame.intersects(app.frame) else { return false }
            if item.hasFocus || item.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus) {
                return true
            }
            let cell = app.cells.containing(item.elementType, identifier: item.identifier).firstMatch
            return cell.exists && (cell.hasFocus || cell.descendants(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func expectFocus(_ item: XCUIElement) {
            let focus = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(item) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [focus], timeout: 7), .completed, app.debugDescription)
        }
        func focusOptions() {
            for _ in 0..<10 where !focused(options) {
                remote.press(.left)
                remote.press(.down)
            }
            expectFocus(options)
        }
        func openResume(_ id: String) throws {
            let card = try XCTUnwrap(inResume(id), app.debugDescription)
            for _ in 0..<6 where !focused(card) { remote.press(.up) }
            expectFocus(card)
            remote.press(.select)
            XCTAssertTrue(detailBar.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(close.exists)
        }

        XCTAssertTrue(resume.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(latest.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(healthy.exists)
        XCTAssertNotNil(inResume(stock.old))
        XCTAssertNil(inResume(stock.new))
        focusOptions()
        let beforeLoss = try await fixture.received("The active viewer's initial stock bookmark must be loaded.") {
            $0.resume.contains { $0.authorized && $0.status == 200 && $0.ids == [stock.old] && $0.ticks == [stock.bookmark] }
                && $0.latestReads > 0
        }
        XCTAssertTrue(beforeLoss.transport.isEmpty && beforeLoss.writes.isEmpty)

        let disconnected = try await fixture.receipt("transport-down")
        do {
            _ = try await URLSession.shared.data(for: fixture.request("transport-check"))
            XCTFail("The simulator must observe a genuine connection loss without an HTTP response.")
        } catch let error as URLError {
            XCTAssertTrue([.networkConnectionLost, .cannotConnectToHost, .badServerResponse].contains(error.code))
        }
        let out = try await fixture.received(
            "Foreground Apple TV Home must confirm the genuine transport loss with authenticated probes.", within: .seconds(38)
        ) { $0.pingDrops >= disconnected.pingDrops + 2 }
        XCTAssertGreaterThan(out.fixtureDrops, disconnected.fixtureDrops)
        XCTAssertEqual(out.resume, beforeLoss.resume)
        XCTAssertNotNil(inResume(stock.old))
        expectFocus(options)

        let unavailable = try await fixture.receipt("probe-503")
        let badService = try await fixture.received("Stock transport must return the held HTTP 503 on its next probe.", within: .seconds(14)) {
            $0.pingUnavailable > unavailable.pingUnavailable
        }
        XCTAssertEqual(badService.resume, beforeLoss.resume)
        XCTAssertNotNil(inResume(stock.old))
        XCTAssertNil(inResume(stock.new))

        let denied = try await fixture.receipt("probe-403")
        let badAuthorization = try await fixture.received("A stock-authenticated probe must observe HTTP 403 without reloading Home.",
                                                          within: .seconds(22)) {
            $0.pingDenied > denied.pingDenied
        }
        XCTAssertEqual(badAuthorization.resume, beforeLoss.resume)
        XCTAssertEqual(badAuthorization.wrongViewer, 0)
        XCTAssertNotNil(inResume(stock.old))
        expectFocus(options)

        try openResume(stock.old)
        let offRoot = try await fixture.receipt()
        try await Task.sleep(for: .seconds(22))
        let awayFromRoot = try await fixture.receipt()
        XCTAssertEqual(awayFromRoot.pingRequests, offRoot.pingRequests, "Details must suspend pending Home availability probes.")
        XCTAssertEqual(awayFromRoot.resume, beforeLoss.resume)
        XCTAssertTrue(awayFromRoot.transport.isEmpty)
        remote.press(.menu)
        XCTAssertTrue(detailBar.waitForNonExistence(timeout: 8), app.debugDescription)
        focusOptions()
        let beforeBackground = try await fixture.received("Returning to foreground Home still treats HTTP 403 as inconclusive.") {
            $0.pingDenied > awayFromRoot.pingDenied
        }
        XCTAssertEqual(beforeBackground.resume, beforeLoss.resume)
        remote.press(.home)
        let background = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in app.state != .runningForeground }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [background], timeout: 8), .completed)
        _ = try await fixture.receipt("hold-resume")
        let reachableInBackground = try await fixture.receipt("probe-healthy")
        try await Task.sleep(for: .seconds(32))
        let inactive = try await fixture.receipt()
        XCTAssertEqual(inactive.pingRequests, reachableInBackground.pingRequests, "Inactive Apple TV Home must issue no probes.")
        XCTAssertEqual(inactive.resume, beforeLoss.resume)

        app.activate()
        XCTAssertTrue(resume.waitForExistence(timeout: 8), app.debugDescription)
        let pending = try await fixture.received("A successful foreground probe must start exactly one authenticated Home recovery.") {
            $0.pingSuccesses > inactive.pingSuccesses && $0.heldResumeReads > inactive.heldResumeReads
        }
        XCTAssertEqual(pending.pingSuccesses, inactive.pingSuccesses + 1)
        XCTAssertEqual(pending.heldResumeReads, inactive.heldResumeReads + 1)
        XCTAssertEqual(pending.resume, beforeLoss.resume)
        XCTAssertNotNil(inResume(stock.old))
        XCTAssertNil(inResume(stock.new))
        focusOptions()
        _ = try await fixture.receipt("release-resume")
        let recovered = try await fixture.received("Only the exact active viewer's replacement bookmark may be published.") {
            $0.resume.dropFirst(beforeLoss.resume.count).contains {
                $0.authorized && $0.status == 200 && $0.ids == [stock.new] && $0.ticks == [stock.bookmark]
            }
        }
        XCTAssertEqual(recovered.resume.count, beforeLoss.resume.count + 1)
        XCTAssertEqual(recovered.wrongViewer, 0)
        let newTitleAppeared = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in inResume(stock.new) != nil }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [newTitleAppeared], timeout: 7), .completed)
        XCTAssertNil(inResume(stock.old))
        XCTAssertTrue(healthy.exists)
        XCTAssertLessThan(resume.frame.minY, latest.frame.minY)
        expectFocus(options)

        try openResume(stock.new)
        XCTAssertEqual(play.label, "Resume")
        let actions = [play, app.buttons["detail.favorite"].firstMatch, app.buttons["detail.moreActions"].firstMatch]
        for _ in 0..<7 where !actions.contains(where: focused) { remote.press(.down) }
        for _ in 0..<6 where !focused(play) { remote.press(.left) }
        expectFocus(play)
        remote.press(.select)
        XCTAssertTrue(close.waitForExistence(timeout: 12), app.debugDescription)
        let playing = try await fixture.received("The recovered bookmark must start the exact authorized original.") {
            $0.transport.contains { $0.event == "start" }
        }
        let start = try XCTUnwrap(playing.transport.first { $0.event == "start" })
        let session = try XCTUnwrap(start.session)
        XCTAssertEqual(start.source, stock.source)
        XCTAssertEqual(start.position, stock.bookmark)
        XCTAssertEqual(start.method, "DirectPlay")
        try await Task.sleep(for: .seconds(32))
        let duringPlayback = try await fixture.receipt()
        XCTAssertEqual(duringPlayback.pingRequests, playing.pingRequests, "An active player must issue no Home availability probes.")
        XCTAssertEqual(duringPlayback.resume, recovered.resume)
        XCTAssertTrue(duringPlayback.transport.contains { $0.event == "progress" && ($0.position ?? 0) > stock.bookmark + 100_000_000 })
        remote.press(.menu)
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(detailBar.exists)
        let stopped = try await fixture.received("The exact playback session must send one accepted Stop.") {
            $0.transport.contains { $0.event == "stop" && $0.session == session && $0.status == 204 }
        }
        XCTAssertEqual(stopped.transport.filter { ["negotiate", "start", "stop"].contains($0.event) }.map(\.event),
                       ["negotiate", "start", "stop"])
        XCTAssertTrue(stopped.transport.allSatisfy { $0.item == stock.new && $0.authorized && (200..<300).contains($0.status) })
        XCTAssertTrue(stopped.writes.isEmpty)
        XCTAssertEqual(stopped.wrongViewer, 0)
    }

    // row_see_all_test.dart gives a nonempty single-library Latest row its own trailing library action.
    @MainActor
    func testStockJellyfinLatestSeeAllOpensTheExactLibrary() async throws {
        try await stockJellyfinLatestMovieCards()
    }

    @MainActor
    func testStockJellyfinLatestMovieAddsOnlyTheExactFavorite() async throws {
        try await stockJellyfinLatestMovieCards(addsFavorite: true)
    }

    @MainActor
    func testStockJellyfinMergedLatestKeepsFavoriteActionsLocal() async throws {
        try await stockJellyfinLatestMovieCards(checksMerged: true)
    }

    @MainActor
    func testStockJellyfinLatestMovieContextPlaysOnlyTheExactOriginal() async throws {
        try await stockJellyfinLatestMovieCards(playsFromContext: true)
    }

    @MainActor
    func testStockJellyfinLatestMovieRemovesOnlyTheExactFavorite() async throws {
        try await stockJellyfinLatestMovieCards(removesFavorite: true)
    }

    @MainActor
    private func stockJellyfinLatestMovieCards(addsFavorite: Bool = false, removesFavorite: Bool = false,
                                              checksMerged: Bool = false, playsFromContext: Bool = false) async throws {
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_TV_LATEST_SEE_ALL_"
        guard let stockData = environment[prefix + "STOCK"]?.data(using: .utf8),
              let endpoint = environment[prefix + "URL"].flatMap(URL.init(string:)), endpoint.host == "127.0.0.1",
              let key = environment[prefix + "KEY"] else {
            throw XCTSkip("Run against the disposable stock Jellyfin Latest shelf viewer.")
        }
        struct Library: Decodable {
            let id: String
            let name: String
        }
        struct Stock: Decodable {
            struct Favorite: Decodable {
                let mode: String
                let peerUsername: String
                let peerItem: String
                let deniedItem: String
            }
            let username: String
            let favorite: Favorite?
            let contextPlay: String?
            let library: [String: Library]
            let latestMovies: [String]
            let latestShows: [String]
            let movieIDs: [String]
            let showID: String
            let target: String
            let source: String
            let synopsis: String
            let ticks: Int64
        }
        struct Receipt: Decodable {
            struct Read: Decodable {
                let event: String
                let library: String
                let authorized: Bool
                let status: Int
                let ids: [String]
            }
            struct Event: Decodable {
                let event: String
                let item: String
                let authorized: Bool
                let source: String?
                let position: Int64?
                let session: String?
                let method: String?
                let status: Int
            }
            struct Write: Decodable {
                let method: String
                let status: Int
                let authorized: Bool
                let item: String
            }
            struct FavoriteRead: Decodable {
                let method: String
                let item: String
                let status: Int
                let authorized: Bool
                let favorite: Bool?
                let position: Int64?
                let played: Bool?
            }
            struct FavoriteList: Decodable {
                let authorized: Bool
                let status: Int
                let ids: [String]
            }
            struct Detail: Decodable {
                let item: String
                let status: Int
                let authorized: Bool
            }
            let contextDetails: [Detail]
            let favoriteFlow: [FavoriteRead]
            let favoriteLists: [FavoriteList]
            let catalog: [Read]
            let transport: [Event]
            let writes: [Write]
        }
        func receipt(peer: Bool = false) async throws -> Receipt {
            let address = if peer {
                try XCTUnwrap(environment[prefix + "PEER_URL"].flatMap(URL.init(string:)))
            } else { endpoint }
            let fixtureKey = if peer { try XCTUnwrap(environment[prefix + "PEER_KEY"]) } else { key }
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(fixtureKey, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func received(_ message: String, peer: Bool = false, _ matches: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(15)
            var state = try await receipt(peer: peer)
            while !matches(state), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(160))
                state = try await receipt(peer: peer)
            }
            XCTAssertTrue(matches(state), message)
            return state
        }

        continueAfterFailure = false
        let stock = try JSONDecoder().decode(Stock.self, from: stockData)
        let movies = try XCTUnwrap(stock.library["movies"])
        let shows = try XCTUnwrap(stock.library["shows"])
        let empty = try XCTUnwrap(stock.library["empty"])
        let hidden = try XCTUnwrap(stock.library["private"])
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        let home = app.tabBars.buttons["Home"].firstMatch
        let title = app.staticTexts[stock.synopsis].firstMatch
        let play = app.buttons["detail.play"].firstMatch
        let close = app.playerCloseControl
        let options = app.buttons["home.options"].firstMatch
        let libraries = app.tabBars.buttons["Libraries"].firstMatch
        let settings = app.tabBars.buttons["Settings"].firstMatch
        let add = app.descendants(matching: .any)["Add to Favorites"].firstMatch
        let movieBar = app.navigationBars[movies.name].firstMatch
        let showBar = app.navigationBars[shows.name].firstMatch
        func shelf(_ library: Library) -> XCUIElement {
            app.staticTexts["catalog.shelf.heading.library:\(library.id)"].firstMatch
        }
        func seeAll(_ library: Library) -> XCUIElement {
            app.buttons["home.latest.see-all.\(library.id)"].firstMatch
        }
        func card(_ id: String) -> XCUIElement {
            app.buttons["catalog.item.\(id)"].firstMatch
        }
        func focused(_ item: XCUIElement) -> Bool {
            guard item.exists, item.frame.intersects(app.frame) else { return false }
            if item.hasFocus || item.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus) {
                return true
            }
            let cell = item.identifier.isEmpty ? app.cells[item.label].firstMatch
                : app.cells.containing(item.elementType, identifier: item.identifier).firstMatch
            return cell.exists && (cell.hasFocus || cell.descendants(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func expectFocus(_ item: XCUIElement) {
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(item) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 8), .completed, app.debugDescription)
        }
        func reach(_ item: XCUIElement, direction: XCUIRemote.Button, limit: Int = 8) {
            for _ in 0..<limit where !focused(item) { remote.press(direction) }
            expectFocus(item)
        }
        func focusHomeOptions() {
            for _ in 0..<8 where !focused(options) {
                remote.press(.left)
                remote.press(.down)
            }
            expectFocus(options)
        }
        func latestTail(_ library: Library, ids: [String]) {
            for id in ids.dropFirst() {
                remote.press(.right)
                expectFocus(card(id))
            }
            remote.press(.right)
            expectFocus(seeAll(library))
        }

        func focusTabs() {
            for _ in 0..<16 where ![home, libraries, settings].contains(where: focused) { remote.press(.up) }
        }
        func switchTo(_ username: String) {
            focusTabs()
            reach(settings, direction: .right, limit: 6)
            let accounts = app.buttons["Switch or Add Account"].firstMatch
            if !accounts.waitForExistence(timeout: 2) { remote.press(.select) }
            reach(accounts, direction: .down, limit: 17)
            remote.press(.select)
            let account = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", username)).firstMatch
            XCTAssertTrue(account.waitForExistence(timeout: 8), app.debugDescription)
            reach(account, direction: .down, limit: 12)
            remote.press(.select)
            XCTAssertTrue(app.navigationBars["Home"].firstMatch.waitForExistence(timeout: 12), app.debugDescription)
        }
        func checkFavorites(_ id: String, peer: Bool = false) async throws {
            focusTabs()
            reach(libraries, direction: .right, limit: 6)
            let browser = app.navigationBars["Libraries"].firstMatch
            if !browser.waitForExistence(timeout: 2) { remote.press(.select) }
            XCTAssertTrue(browser.waitForExistence(timeout: 8), app.debugDescription)
            let favoriteLibrary = app.cells["Favorites"].firstMatch
            reach(favoriteLibrary, direction: .down, limit: 18)
            remote.press(.select)
            XCTAssertTrue(app.navigationBars["Favorites"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(card(id).waitForExistence(timeout: 8), app.debugDescription)
            _ = try await received("The ordinary Favorites library must show only the exact active viewer's movie.", peer: peer) {
                $0.favoriteLists.contains { $0.authorized && $0.status == 200 && $0.ids == [id] }
            }
        }

        if checksMerged {
            let favorite = try XCTUnwrap(stock.favorite)
            XCTAssertEqual(favorite.mode, "merged")
            XCTAssertTrue(shelf(movies).waitForExistence(timeout: 12), app.debugDescription)
            switchTo(favorite.peerUsername)
            XCTAssertTrue(card(favorite.peerItem).waitForExistence(timeout: 12), app.debugDescription)
            switchTo(stock.username)
            let other = try await received("The authorized linked movie must reach the merged Latest shelf from its own origin.", peer: true) {
                $0.catalog.contains { $0.event == "latest" && $0.library == hidden.id && $0.authorized
                    && $0.status == 200 && $0.ids.contains(favorite.peerItem) }
            }
            let linked = try XCTUnwrap(other.catalog.last { $0.event == "latest" && $0.library == hidden.id })
            focusHomeOptions()
            reach(card(try XCTUnwrap(linked.ids.first)), direction: .up)
            reach(card(favorite.peerItem), direction: .right, limit: 3)
            remote.press(.select, forDuration: 1)
            XCTAssertFalse(add.waitForExistence(timeout: 3), "A linked Latest card must keep the local Add action unavailable.")
            XCTAssertFalse(app.descendants(matching: .any)["home.latest.play"].firstMatch.exists,
                           "A linked Latest card must keep the local playback action unavailable.")
            XCTAssertFalse(app.descendants(matching: .any)["home.latest.remove-favorite"].firstMatch.exists,
                           "A linked Latest card must keep the local Remove action unavailable.")
            expectFocus(card(favorite.peerItem))
            let primaryState = try await receipt()
            let peerState = try await receipt(peer: true)
            XCTAssertTrue(primaryState.writes.isEmpty && peerState.writes.isEmpty)
            XCTAssertTrue(primaryState.favoriteFlow.isEmpty && peerState.favoriteFlow.isEmpty)
            XCTAssertTrue(primaryState.transport.isEmpty && peerState.transport.isEmpty)
            return
        }

        XCTAssertTrue(shelf(movies).waitForExistence(timeout: 12), app.debugDescription)
        let initial = try await received("The default local Latest preview must load exact stock libraries.") { state in
            [(movies.id, stock.latestMovies), (shows.id, stock.latestShows)].allSatisfy { id, items in
                state.catalog.contains { $0.event == "latest" && $0.library == id
                    && $0.authorized && $0.status == 200 && $0.ids == items }
            }
        }
        XCTAssertFalse(initial.catalog.contains { $0.library == hidden.id || $0.event == "browse" })
        XCTAssertFalse(shelf(empty).exists || seeAll(empty).exists || shelf(hidden).exists || seeAll(hidden).exists)
        XCTAssertTrue(seeAll(movies).waitForExistence(timeout: 8),
                      "The default single-library Latest Movies shelf needs its own trailing See All card.")
        XCTAssertEqual(seeAll(movies).label, "See All in \(movies.name)")
        let firstMovie = card(try XCTUnwrap(stock.latestMovies.first))
        let firstShow = card(try XCTUnwrap(stock.latestShows.first))
        XCTAssertTrue(home.exists)
        focusHomeOptions()
        reach(firstShow, direction: .up)
        reach(firstMovie, direction: .up)
        var expectedPlaybackWrites = 0
        if removesFavorite {
            let favorite = try XCTUnwrap(stock.favorite)
            XCTAssertNotEqual(favorite.peerItem, stock.target)
            XCTAssertFalse(card(favorite.peerItem).exists || card(favorite.deniedItem).exists)
            let selected = card(stock.target)
            let neighbor = card(try XCTUnwrap(stock.movieIDs.first { $0 != stock.target }))
            reach(selected, direction: .right, limit: 2)
            let remove = app.descendants(matching: .any)["Remove from Favorites"].firstMatch
            func openRemoveMenu() {
                expectFocus(selected)
                XCTAssertFalse(neighbor.hasFocus, app.debugDescription)
                remote.press(.select, forDuration: 1)
                XCTAssertTrue(remove.waitForExistence(timeout: 8),
                              "The Apple TV local Latest favorite Movie card must offer Remove from Favorites.")
                let heading = NSPredicate(format: "elementType == %d AND label == %@",
                                          XCUIElement.ElementType.staticText.rawValue, selected.label)
                let menu = app.collectionViews.containing(heading).firstMatch
                XCTAssertTrue(menu.exists, "The context menu must identify the exact focused Movie.\n\(app.debugDescription)")
                let resume = menu.cells.containing(NSPredicate(format: "label == %@", "Resume")).firstMatch
                expectFocus(resume)
                let removeAction = menu.cells.containing(NSPredicate(format: "label == %@", "Remove from Favorites")).firstMatch
                reach(removeAction, direction: .down, limit: 4)
                XCTAssertFalse(add.exists)
            }
            func checkNoRequests(_ report: Receipt) {
                XCTAssertTrue(report.favoriteFlow.isEmpty && report.contextDetails.isEmpty)
                XCTAssertTrue(report.writes.isEmpty && report.transport.isEmpty)
            }
            checkNoRequests(try await receipt())
            openRemoveMenu()
            checkNoRequests(try await receipt())
            remote.press(.menu)
            XCTAssertTrue(remove.waitForNonExistence(timeout: 8), app.debugDescription)
            expectFocus(selected)
            checkNoRequests(try await receipt())

            if favorite.mode == "remove-refused" {
                openRemoveMenu()
                remote.press(.select)
                let alert = app.alerts["Could Not Update Favorites"].firstMatch
                XCTAssertTrue(alert.waitForExistence(timeout: 8), app.debugDescription)
                let refused = try await receipt()
                XCTAssertEqual(refused.favoriteFlow.map(\.method), ["GET", "DELETE"])
                XCTAssertEqual(refused.favoriteFlow.map(\.status), [200, 403])
                XCTAssertEqual(refused.favoriteFlow.compactMap(\.favorite), [true])
                XCTAssertEqual(refused.favoriteFlow.compactMap(\.position), [stock.ticks])
                XCTAssertEqual(refused.favoriteFlow.compactMap(\.played), [false])
                XCTAssertTrue(refused.favoriteFlow.allSatisfy { $0.authorized && $0.item == stock.target })
                XCTAssertTrue(refused.transport.isEmpty)
                XCTAssertTrue(alert.buttons["OK"].firstMatch.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
                remote.press(.select)
                XCTAssertTrue(alert.waitForNonExistence(timeout: 8), app.debugDescription)
                expectFocus(selected)
            }

            openRemoveMenu()
            remote.press(.select)
            let accepted = try await received("The exact Movie must be removed through an authorized fresh read and stock readback.") {
                $0.favoriteFlow.last?.favorite == false
            }
            XCTAssertTrue(remove.waitForNonExistence(timeout: 8), app.debugDescription)
            expectFocus(selected)
            let attempts = favorite.mode == "remove-refused" ? ["GET", "DELETE"] : []
            XCTAssertEqual(accepted.favoriteFlow.map(\.method), attempts + ["GET", "DELETE", "GET"])
            XCTAssertEqual(accepted.favoriteFlow.suffix(3).map(\.favorite), [true, nil, false])
            XCTAssertEqual(accepted.favoriteFlow.suffix(3).compactMap(\.position), [stock.ticks, stock.ticks])
            XCTAssertEqual(accepted.favoriteFlow.suffix(3).compactMap(\.played), [false, false])
            XCTAssertTrue(accepted.favoriteFlow.allSatisfy { $0.authorized && $0.item == stock.target })
            XCTAssertEqual(accepted.writes.filter { (200..<300).contains($0.status) }.map(\.method), ["DELETE"])
            XCTAssertTrue(accepted.writes.allSatisfy { $0.authorized && $0.item == stock.target })
            XCTAssertTrue(accepted.transport.isEmpty)
            expectedPlaybackWrites = accepted.writes.count
        }

        if playsFromContext || removesFavorite {
            let favorite = try XCTUnwrap(stock.favorite)
            let mode = removesFavorite ? "resume" : try XCTUnwrap(stock.contextPlay)
            let verb = mode == "resume" ? "Resume" : "Play"
            XCTAssertEqual(stock.ticks > 0, mode == "resume")
            XCTAssertNotEqual(favorite.peerItem, stock.target)
            XCTAssertFalse(card(favorite.peerItem).exists || card(favorite.deniedItem).exists)
            let selected = card(stock.target)
            let neighbor = card(try XCTUnwrap(stock.movieIDs.first { $0 != stock.target }))
            reach(selected, direction: .right, limit: 2)
            let action = app.descendants(matching: .any)[verb].firstMatch
            func openPlaybackMenu() {
                expectFocus(selected)
                XCTAssertFalse(neighbor.hasFocus, app.debugDescription)
                remote.press(.select, forDuration: 1)
                XCTAssertTrue(action.waitForExistence(timeout: 8),
                              "The Apple TV local Latest Movie card must offer \(verb).")
                let heading = NSPredicate(format: "elementType == %d AND label == %@",
                                          XCUIElement.ElementType.staticText.rawValue, selected.label)
                let menu = app.collectionViews.containing(heading).firstMatch
                XCTAssertTrue(menu.exists, "The context menu must identify the exact focused Movie.\n\(app.debugDescription)")
                let primaryAction = menu.cells.containing(NSPredicate(format: "label == %@", verb)).firstMatch
                expectFocus(primaryAction)
                XCTAssertTrue(add.exists, app.debugDescription)
            }
            let beforePlayback = try await receipt()
            func assertIdle(_ report: Receipt) {
                XCTAssertEqual(report.contextDetails.count, beforePlayback.contextDetails.count)
                XCTAssertEqual(report.writes.count, expectedPlaybackWrites)
                XCTAssertTrue(report.transport.isEmpty)
                XCTAssertFalse(report.catalog.contains { $0.library == hidden.id || $0.event == "browse" })
            }
            if !removesFavorite { XCTAssertTrue(beforePlayback.contextDetails.isEmpty) }
            assertIdle(beforePlayback)
            openPlaybackMenu()
            assertIdle(try await receipt())
            remote.press(.menu)
            XCTAssertTrue(action.waitForNonExistence(timeout: 8), app.debugDescription)
            expectFocus(selected)
            assertIdle(try await receipt())

            openPlaybackMenu()
            remote.press(.select)
            XCTAssertTrue(close.waitForExistence(timeout: 12), app.debugDescription)
            let playing = try await received("The exact authorized Latest Movie must open Details and start the original.") {
                $0.transport.contains { $0.event == "progress" && ($0.position ?? 0) > stock.ticks + 5_000_000 }
                    && $0.contextDetails.contains { $0.item == stock.target && $0.authorized && $0.status == 200 }
            }
            let start = try XCTUnwrap(playing.transport.first { $0.event == "start" })
            let session = try XCTUnwrap(start.session)
            XCTAssertEqual(start.source, stock.source)
            XCTAssertEqual(start.position, stock.ticks)
            XCTAssertEqual(start.method, "DirectPlay")
            XCTAssertTrue(playing.transport.contains { $0.event == "stream" && $0.status == 206 })
            remote.press(.menu)
            XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(title.waitForExistence(timeout: 8), app.debugDescription)
            expectFocus(play)
            let stopped = try await received("The explicit Latest Movie playback sends one accepted Stop.") {
                $0.transport.contains { $0.event == "stop" && $0.session == session }
            }
            let lifecycle = stopped.transport.filter { ["negotiate", "start", "stop"].contains($0.event) }
            XCTAssertEqual(lifecycle.map(\.event), ["negotiate", "start", "stop"])
            XCTAssertEqual(lifecycle.suffix(2).map(\.source), [stock.source, stock.source])
            XCTAssertEqual(lifecycle.last?.status, 204)
            XCTAssertTrue(stopped.transport.allSatisfy { $0.item == stock.target && $0.authorized })
            XCTAssertEqual(stopped.writes.count, expectedPlaybackWrites)
            remote.press(.menu)
            XCTAssertTrue(title.waitForNonExistence(timeout: 8), app.debugDescription)
            expectFocus(selected)

            remote.press(.select)
            XCTAssertTrue(title.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(close.exists)
            let standard = try await receipt()
            XCTAssertEqual(standard.transport.map(\.event), stopped.transport.map(\.event))
            remote.press(.menu)
            XCTAssertTrue(title.waitForNonExistence(timeout: 8), app.debugDescription)
            expectFocus(selected)

            for _ in 0..<stock.latestMovies.count where !focused(seeAll(movies)) { remote.press(.right) }
            expectFocus(seeAll(movies))
            remote.press(.select)
            XCTAssertTrue(movieBar.waitForExistence(timeout: 8), app.debugDescription)
            let browsed = try await received("See All must still open the exact authorized Movie library.") {
                $0.catalog.contains { $0.event == "browse" && $0.library == movies.id && $0.authorized
                    && $0.status == 200 && Set($0.ids) == Set(stock.movieIDs) }
            }
            XCTAssertFalse(browsed.catalog.contains { $0.event == "browse" && $0.library != movies.id })
            remote.press(.menu)
            XCTAssertTrue(movieBar.waitForNonExistence(timeout: 8), app.debugDescription)
            expectFocus(seeAll(movies))
            let final = try await receipt()
            XCTAssertEqual(final.transport.filter { $0.event == "stop" }.map(\.status), [204])
            XCTAssertEqual(final.writes.count, expectedPlaybackWrites)
            XCTAssertTrue(final.contextDetails.allSatisfy { $0.item == stock.target && $0.authorized && $0.status == 200 })
            let peer = try await receipt(peer: true)
            XCTAssertTrue(peer.contextDetails.isEmpty && peer.transport.isEmpty && peer.writes.isEmpty)
            return
        }

        var favoriteWrites = 0
        if addsFavorite {
            let favorite = try XCTUnwrap(stock.favorite)
            XCTAssertNotEqual(favorite.peerItem, stock.target)
            XCTAssertFalse(card(favorite.peerItem).exists || card(favorite.deniedItem).exists)
            let selected = card(stock.target)
            let sibling = card(try XCTUnwrap(stock.movieIDs.first { $0 != stock.target }))
            reach(selected, direction: .right, limit: 2)
            let before = try await receipt()
            func expectSelectedCard() {
                expectFocus(selected)
                XCTAssertFalse(sibling.hasFocus, app.debugDescription)
            }
            func openAddMenu() {
                expectSelectedCard()
                remote.press(.select, forDuration: 1)
                XCTAssertTrue(add.waitForExistence(timeout: 8),
                              "The Apple TV local Latest Movie card must offer Add to Favorites.\n\(app.debugDescription)")
                let heading = NSPredicate(format: "elementType == %d AND label == %@",
                                          XCUIElement.ElementType.staticText.rawValue, selected.label)
                let menu = app.collectionViews.containing(heading).firstMatch
                XCTAssertTrue(menu.exists, "The context menu must identify the exact focused Movie.\n\(app.debugDescription)")
                let action = menu.cells.containing(NSPredicate(format: "label == %@", "Add to Favorites")).firstMatch
                reach(action, direction: .down, limit: 4)
            }
            openAddMenu()
            let opened = try await receipt()
            XCTAssertTrue(opened.favoriteFlow.isEmpty && opened.writes.isEmpty && opened.transport.isEmpty)
            XCTAssertEqual(opened.catalog.count, before.catalog.count)
            remote.press(.menu)
            XCTAssertTrue(add.waitForNonExistence(timeout: 8), app.debugDescription)
            expectSelectedCard()
            let cancelled = try await receipt()
            XCTAssertTrue(cancelled.favoriteFlow.isEmpty && cancelled.writes.isEmpty && cancelled.transport.isEmpty)

            if favorite.mode == "refused" {
                openAddMenu()
                remote.press(.select)
                let alert = app.alerts["Could Not Update Favorites"].firstMatch
                XCTAssertTrue(alert.waitForExistence(timeout: 8), app.debugDescription)
                let refused = try await receipt()
                XCTAssertEqual(refused.favoriteFlow.map(\.method), ["GET", "POST"])
                XCTAssertEqual(refused.favoriteFlow.map(\.status), [200, 403])
                XCTAssertEqual(refused.favoriteFlow.map(\.favorite), [false, nil])
                XCTAssertTrue(refused.favoriteFlow.allSatisfy { $0.authorized && $0.item == stock.target })
                remote.press(.select)
                XCTAssertTrue(alert.waitForNonExistence(timeout: 8), app.debugDescription)
                expectSelectedCard()
            }

            openAddMenu()
            remote.press(.select)
            let accepted = try await received("The exact local Movie must be added with an authorized fresh read and readback.") {
                $0.favoriteFlow.last?.favorite == true
            }
            XCTAssertTrue(add.waitForNonExistence(timeout: 8), app.debugDescription)
            expectSelectedCard()
            let methods = ["GET", "POST", "GET"]
            XCTAssertEqual(accepted.favoriteFlow.map(\.method), favorite.mode == "refused" ? ["GET", "POST"] + methods : methods)
            XCTAssertEqual(accepted.favoriteFlow.suffix(3).map(\.favorite), [false, nil, true])
            XCTAssertTrue(accepted.favoriteFlow.allSatisfy { $0.authorized && $0.item == stock.target })
            XCTAssertEqual(accepted.writes.filter { (200..<300).contains($0.status) }.map(\.method), ["POST"])
            XCTAssertTrue(accepted.writes.allSatisfy { $0.authorized && $0.item == stock.target })
            XCTAssertTrue(accepted.transport.isEmpty)
            favoriteWrites = accepted.writes.count
            reach(firstMovie, direction: .left, limit: 2)
        }
        latestTail(movies, ids: stock.latestMovies)
        let focusedTail = try await receipt()
        XCTAssertTrue(focusedTail.transport.isEmpty)
        remote.press(.select)
        XCTAssertTrue(movieBar.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(showBar.exists)
        let grid = try await received("See All must read only the exact authorized Movies library grid.") { state in
            state.catalog.contains { $0.event == "browse" && $0.library == movies.id && $0.authorized
                && $0.status == 200 && Set($0.ids) == Set(stock.movieIDs) }
        }
        XCTAssertFalse(grid.catalog.contains { $0.event == "browse" && $0.library != movies.id })
        XCTAssertTrue(grid.transport.isEmpty)
        let picked = card(stock.target)
        let other = card(try XCTUnwrap(stock.movieIDs.first { $0 != stock.target }))
        XCTAssertTrue(picked.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(other.exists)
        XCTAssertFalse(card(stock.showID).exists)
        for _ in 0..<8 where !focused(picked) && !focused(other) { remote.press(.down) }
        if focused(other) { remote.press(picked.frame.midX < other.frame.midX ? .left : .right) }
        expectFocus(picked)
        remote.press(.select)
        XCTAssertTrue(title.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(play.label, "Resume")
        if addsFavorite { XCTAssertEqual(app.buttons["detail.favorite"].firstMatch.label, "Remove from Favorites") }
        let openedDetails = try await receipt()
        XCTAssertTrue(openedDetails.transport.isEmpty)
        let actions = [play, app.buttons["detail.favorite"].firstMatch, app.buttons["detail.moreActions"].firstMatch]
        for _ in 0..<7 where !actions.contains(where: focused) { remote.press(.down) }
        reach(play, direction: .left, limit: 6)
        remote.press(.select)
        XCTAssertTrue(close.waitForExistence(timeout: 12), app.debugDescription)
        let playing = try await received("The exact library movie must resume and advance on its saved original.") { state in
            state.transport.contains { $0.event == "progress" && ($0.position ?? 0) > stock.ticks + 5_000_000 }
        }
        let start = try XCTUnwrap(playing.transport.first { $0.event == "start" })
        let session = try XCTUnwrap(start.session)
        XCTAssertEqual(start.source, stock.source)
        XCTAssertEqual(start.position, stock.ticks)
        XCTAssertEqual(start.method, "DirectPlay")
        XCTAssertTrue(playing.transport.contains { $0.event == "stream" && $0.status == 206 })
        remote.press(.menu)
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(title.exists)
        let stopped = try await received("Back must send one accepted Stop for the same exact original.") { state in
            state.transport.contains { $0.event == "stop" && $0.session == session }
        }
        let stop = try XCTUnwrap(stopped.transport.first { $0.event == "stop" })
        XCTAssertEqual(stop.status, 204)
        XCTAssertEqual(stop.source, stock.source)
        XCTAssertEqual(stopped.transport.filter { ["negotiate", "start", "stop"].contains($0.event) }.map(\.event),
                       ["negotiate", "start", "stop"])
        XCTAssertTrue(stopped.transport.allSatisfy { $0.item == stock.target && $0.authorized })
        remote.press(.menu)
        XCTAssertTrue(title.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(movieBar.exists)
        expectFocus(picked)
        remote.press(.menu)
        XCTAssertTrue(movieBar.waitForNonExistence(timeout: 8), app.debugDescription)
        expectFocus(seeAll(movies))

        remote.press(.left)
        expectFocus(card(try XCTUnwrap(stock.latestMovies.last)))
        remote.press(.select)
        XCTAssertTrue(app.navigationBars["Details"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(movieBar.exists || close.exists)
        remote.press(.menu)
        XCTAssertTrue(app.navigationBars["Details"].firstMatch.waitForNonExistence(timeout: 8), app.debugDescription)

        focusHomeOptions()
        reach(firstShow, direction: .up)
        XCTAssertTrue(shelf(shows).exists)
        latestTail(shows, ids: stock.latestShows)
        remote.press(.select)
        XCTAssertTrue(showBar.waitForExistence(timeout: 8), app.debugDescription)
        let end = try await received("The separate Latest TV shelf must open only its own authorized Series grid.") { state in
            state.catalog.contains { $0.event == "browse" && $0.library == shows.id && $0.authorized
                && $0.status == 200 && $0.ids == [stock.showID] }
        }
        XCTAssertTrue(card(stock.showID).exists)
        XCTAssertFalse(picked.exists)
        remote.press(.menu)
        XCTAssertTrue(showBar.waitForNonExistence(timeout: 8), app.debugDescription)
        expectFocus(seeAll(shows))
        XCTAssertEqual(end.writes.count, favoriteWrites)
        XCTAssertEqual(end.transport.filter { $0.event == "stop" }.count, 1)
        XCTAssertFalse(end.catalog.contains { $0.library == hidden.id || ($0.event == "browse" && $0.library == empty.id) })
        XCTAssertFalse(shelf(empty).exists || seeAll(empty).exists || shelf(hidden).exists || seeAll(hidden).exists)
        if addsFavorite {
            let favorite = try XCTUnwrap(stock.favorite)
            try await checkFavorites(stock.target)
            XCTAssertFalse(card(favorite.peerItem).exists || card(favorite.deniedItem).exists)
            remote.press(.menu)
            XCTAssertTrue(app.navigationBars["Favorites"].firstMatch.waitForNonExistence(timeout: 8), app.debugDescription)
            switchTo(favorite.peerUsername)
            try await checkFavorites(favorite.peerItem, peer: true)
            XCTAssertFalse(card(stock.target).exists)
            let peerState = try await receipt(peer: true)
            XCTAssertTrue(peerState.writes.isEmpty && peerState.transport.isEmpty && peerState.favoriteFlow.isEmpty)
            let final = try await receipt()
            XCTAssertEqual(final.writes.count, favoriteWrites)
        }
    }

    @MainActor
    func testStockJellyfinLinkedFavoriteMoviesPageAndOpenThroughTheirOwner() async throws {
        try await stockJellyfinLinkedFavorites(kind: "Movie")
    }

    @MainActor
    func testStockJellyfinLinkedFavoriteSeriesOpenTheirOwnSeasonAndEpisode() async throws {
        try await stockJellyfinLinkedFavorites(kind: "Series")
    }

    @MainActor
    func testStockJellyfinLinkedFavoriteEpisodesOpenTheirOwnDetails() async throws {
        try await stockJellyfinLinkedFavorites(kind: "Episode")
    }

    @MainActor
    private func stockJellyfinLinkedFavorites(kind: String) async throws {
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_TV_LINKED_FAVORITES_"
        guard let scenario = environment[prefix + "CASE"], environment[prefix + "KIND"] == kind,
              let fixture = environment[prefix + "STOCK"],
              let key = environment[prefix + "KEY"],
              let primaryURL = environment[prefix + "PRIMARY_URL"].flatMap(URL.init(string:)),
              let linkedURL = environment[prefix + "LINKED_URL"].flatMap(URL.init(string:)),
              primaryURL.host == "127.0.0.1", linkedURL.host == "127.0.0.1", primaryURL.port != linkedURL.port else {
            throw XCTSkip("Run against two disposable stock Jellyfin Favorite viewers.")
        }

        struct Card: Decodable {
            let id: String
            let name: String
        }
        struct Scope: Decodable {
            let season: String
            let first: String
            let episode: String
            let synopsis: String
        }
        struct Profile: Decodable {
            let server: String
            let username: String
            let favorites: [Card]
            let ordinaryFavorites: [String]
            let target: String
            let synopsis: String
            let ticks: Int64
            let source: String
            let hierarchy: Scope?
            let movieSibling: String?
            let seriesSibling: String?
            let episodeSeries: String?
            let sourceWidth: Int
        }
        struct Receipt: Decodable {
            struct Read: Decodable {
                let types: String?
                let offset: Int
                let limit: Int
                let direction: String?
                let sort: String?
                let recursive: String?
                let status: Int
                let authorized: Bool
                let ids: [String]
            }
            struct Event: Decodable {
                let event: String
                let item: String
                let authorized: Bool
                let status: Int
                let session: String?
                let source: String?
                let position: Int64?
                let method: String?
            }
            struct Hierarchy: Decodable {
                let series: String
                let event: String
                let season: String?
                let status: Int
                let authorized: Bool
                let ids: [String]
            }
            let favorites: [Read]
            let details: [Event]
            let hierarchy: [Hierarchy]
            let transport: [Event]
            let writes: [Event]
        }
        func receipt(_ endpoint: URL) async throws -> Receipt {
            var request = URLRequest(url: endpoint.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func received(_ endpoint: URL, _ message: String, _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let end = ContinuousClock.now + .seconds(12)
            var value = try await receipt(endpoint)
            while !predicate(value), ContinuousClock.now < end {
                try await Task.sleep(for: .milliseconds(150))
                value = try await receipt(endpoint)
            }
            XCTAssertTrue(predicate(value), message)
            return value
        }
        func typedReads(_ value: Receipt) -> [Receipt.Read] {
            value.favorites.filter { $0.types == kind }
        }
        func hasSiblingRead(_ value: Receipt, type: String, id: String?) -> Bool {
            guard let id else { return false }
            return value.favorites.contains {
                $0.types == type && $0.authorized && $0.status == 200 && $0.limit == 15
                    && $0.offset == 0 && $0.ids == [id]
            }
        }
        func initialTypedRows(_ value: Receipt, profile: Profile) -> Bool {
            guard !typedReads(value).isEmpty else { return false }
            return kind != "Episode" || (
                hasSiblingRead(value, type: "Movie", id: profile.movieSibling)
                    && hasSiblingRead(value, type: "Series", id: profile.seriesSibling)
            )
        }
        func expectPages(_ reads: [Receipt.Read], expected: Profile, offsets: [Int]) {
            XCTAssertEqual(reads.map(\.offset), offsets)
            for read in reads {
                XCTAssertTrue(read.authorized && read.status == 200 && read.limit == 15)
                XCTAssertEqual(read.sort, "SortName")
                XCTAssertEqual(read.direction, "Descending")
                XCTAssertEqual(read.recursive, "true")
                XCTAssertEqual(read.ids, Array(expected.favorites.dropFirst(read.offset).prefix(15).map(\.id)))
            }
        }

        continueAfterFailure = false
        let profiles = try JSONDecoder().decode([String: Profile].self, from: Data(fixture.utf8))
        let primary = try XCTUnwrap(profiles["primary"])
        let linked = try XCTUnwrap(profiles["linked"])
        XCTAssertEqual(primary.target, linked.target)
        XCTAssertNotEqual(primary.synopsis, linked.synopsis)
        XCTAssertNotEqual(primary.ticks, linked.ticks)
        if kind == "Series" {
            let primaryScope = try XCTUnwrap(primary.hierarchy)
            let linkedScope = try XCTUnwrap(linked.hierarchy)
            XCTAssertEqual(primaryScope.season, linkedScope.season)
            XCTAssertEqual(primaryScope.episode, linkedScope.episode)
            XCTAssertNotEqual(primaryScope.synopsis, linkedScope.synopsis)
        }
        if kind == "Episode" {
            let parent = try XCTUnwrap(linked.episodeSeries)
            XCTAssertEqual(parent, primary.episodeSeries)
            XCTAssertNotEqual(parent, linked.target)
            XCTAssertNotEqual(parent, linked.seriesSibling)
            XCTAssertEqual(primary.sourceWidth, 160)
            XCTAssertEqual(linked.sourceWidth, 192)
        }
        let ordered = (primary.favorites + linked.favorites).sorted { $0.name > $1.name }
        let selected = try XCTUnwrap(linked.favorites.first { $0.id == linked.target })
        XCTAssertEqual(ordered.firstIndex { $0.name == selected.name }, 28)
        XCTAssertEqual(ordered[0].id, ordered[1].id)
        XCTAssertNotEqual(ordered[0].name, ordered[1].name)

        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        let home = app.tabBars.buttons["Home"].firstMatch
        let libraries = app.tabBars.buttons["Libraries"].firstMatch
        let settings = app.tabBars.buttons["Settings"].firstMatch
        let (row, rowName) = try XCTUnwrap([
            "Movie": ("favoriteMovies", "Favorite Movies"),
            "Series": ("favoriteShows", "Favorite Series"),
            "Episode": ("favoriteEpisodes", "Favorite Episodes"),
        ][kind])
        let header = app.staticTexts["catalog.shelf.heading.supplement:\(row)"].firstMatch
        let options = app.buttons["home.options"].firstMatch
        let confirm = app.buttons["Open on \(linked.server)"].firstMatch
        let player = app.playerCloseControl
        let play = app.buttons["detail.play"].firstMatch
        func card(_ entry: Card) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", entry.name)).firstMatch
        }
        func focused(_ item: XCUIElement) -> Bool {
            guard item.exists, item.frame.intersects(app.frame) else { return false }
            if item.hasFocus || item.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus) {
                return true
            }
            let cell = item.identifier.isEmpty ? app.cells[item.label].firstMatch :
                app.cells.containing(item.elementType, identifier: item.identifier).firstMatch
            return cell.exists && (cell.hasFocus || cell.descendants(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func reach(_ item: XCUIElement, _ direction: XCUIRemote.Button, moves: Int = 12) {
            for _ in 0..<moves where !focused(item) { remote.press(direction) }
            XCTAssertTrue(focused(item), app.debugDescription)
        }
        func focusTabs() {
            for _ in 0..<16 where ![home, libraries, settings].contains(where: focused) { remote.press(.up) }
        }
        func focusHomeOptions() {
            for _ in 0..<12 where !focused(options) {
                remote.press(.left)
                remote.press(.down)
            }
            XCTAssertTrue(focused(options), app.debugDescription)
        }
        func firstCard(_ entry: Card) {
            focusHomeOptions()
            reach(card(entry), .up, moves: 5)
        }
        func traverseRight(through entries: ArraySlice<Card>) {
            for entry in entries {
                remote.press(.right)
                XCTAssertTrue(card(entry).wait(for: \.hasFocus, toEqual: true, timeout: 5), app.debugDescription)
            }
        }
        func switchTo(_ profile: Profile) {
            focusTabs()
            reach(settings, .right, moves: 6)
            let button = app.buttons["Switch or Add Account"].firstMatch
            if !button.waitForExistence(timeout: 2) { remote.press(.select) }
            reach(button, .down)
            remote.press(.select)
            let account = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", profile.username)).firstMatch
            XCTAssertTrue(account.waitForExistence(timeout: 8), app.debugDescription)
            reach(account, .down, moves: 8)
            remote.press(.select)
            if kind == "Episode" {
                XCTAssertTrue(app.navigationBars["Home"].firstMatch.waitForExistence(timeout: 12), app.debugDescription)
                focusHomeOptions()
            }
            XCTAssertTrue(header.waitForExistence(timeout: 12), app.debugDescription)
        }
        func checkOrdinaryLibrary(_ profile: Profile, address: URL, otherAddress: URL) async throws {
            let before = try await receipt(address)
            let otherBefore = try await receipt(otherAddress)
            focusTabs()
            reach(libraries, .right, moves: 6)
            let libraryTab = app.navigationBars["Libraries"].firstMatch
            if !libraryTab.waitForExistence(timeout: 2) { remote.press(.select) }
            XCTAssertTrue(libraryTab.waitForExistence(timeout: 8), app.debugDescription)
            reach(app.buttons["Favorites"].firstMatch, .down, moves: 14)
            remote.press(.select)
            let favoriteLibrary = app.navigationBars["Favorites"].firstMatch
            XCTAssertTrue(favoriteLibrary.waitForExistence(timeout: 8), app.debugDescription)
            let actual = try await received(address, "The ordinary Favorite library must use only the active account.") {
                $0.favorites.dropFirst(before.favorites.count).contains {
                    $0.limit == 60 && $0.authorized && $0.status == 200 && Set($0.ids) == Set(profile.ordinaryFavorites)
                }
            }
            XCTAssertTrue(actual.writes.isEmpty)
            let inactive = try await receipt(otherAddress)
            XCTAssertEqual(inactive.favorites.filter { $0.limit == 60 }.count,
                           otherBefore.favorites.filter { $0.limit == 60 }.count)
            remote.press(.menu)
            XCTAssertTrue(favoriteLibrary.waitForNonExistence(timeout: 8), app.debugDescription)
            focusTabs()
            reach(home, .left, moves: 6)
            if kind == "Episode" {
                if !app.navigationBars["Home"].firstMatch.waitForExistence(timeout: 2) { remote.press(.select) }
                focusHomeOptions()
            } else if !header.waitForExistence(timeout: 2) {
                remote.press(.select)
            }
            XCTAssertTrue(header.waitForExistence(timeout: 8), app.debugDescription)
        }

        let initiallyPrimary = try await received(primaryURL, "The ordinary primary viewer must read their local \(rowName).") {
            initialTypedRows($0, profile: primary)
        }
        expectPages(typedReads(initiallyPrimary), expected: primary, offsets: [0])
        let unopened = try await receipt(linkedURL)
        XCTAssertTrue(unopened.favorites.isEmpty && unopened.details.isEmpty && unopened.hierarchy.isEmpty && unopened.transport.isEmpty)
        if kind == "Episode" { firstCard(primary.favorites[0]) }
        XCTAssertTrue(card(primary.favorites[0]).waitForExistence(timeout: 8), app.debugDescription)

        switchTo(linked)
        let opened = try await received(linkedURL, "Opening the saved linked profile authorizes its own local typed Favorites.") {
            initialTypedRows($0, profile: linked)
        }
        let primaryBeforeSwitch = try await receipt(primaryURL)
        switchTo(primary)
        let back = try await received(primaryURL, "The origin viewer must read its exact Favorites on return.") {
            typedReads($0).count > typedReads(primaryBeforeSwitch).count
        }
        if scenario == "merge-off" {
            firstCard(primary.favorites[0])
            reach(card(primary.favorites[7]), .right)
            let paged = try await received(primaryURL, "Merge Off must still permit the primary viewer's local continuation.") {
                typedReads($0).dropFirst(typedReads(primaryBeforeSwitch).count).contains { $0.offset == 15 }
            }
            expectPages(Array(typedReads(paged).dropFirst(typedReads(primaryBeforeSwitch).count)), expected: primary, offsets: [0, 15])
            XCTAssertFalse(card(linked.favorites[0]).exists)
            let off = try await receipt(linkedURL)
            XCTAssertEqual(typedReads(off).count, typedReads(opened).count)
            if kind == "Episode" {
                XCTAssertEqual(off.favorites.count, opened.favorites.count)
            }
            XCTAssertFalse(off.details.contains { $0.item != "Latest" })
            XCTAssertTrue(off.hierarchy.isEmpty && off.transport.isEmpty && off.writes.isEmpty)
            try await checkOrdinaryLibrary(primary, address: primaryURL, otherAddress: linkedURL)
            return
        }

        let mergedLinked = try await received(linkedURL, "The linked \(rowName) row must read the authorized linked source when Merge is on.") {
            typedReads($0).count > typedReads(opened).count
        }
        expectPages(Array(typedReads(back).dropFirst(typedReads(primaryBeforeSwitch).count)), expected: primary, offsets: [0])
        expectPages(Array(typedReads(mergedLinked).dropFirst(typedReads(opened).count)), expected: linked, offsets: [0])
        var otherRows: [(type: String, identifier: String, linkedID: String)] = []
        if kind != "Movie" {
            otherRows.append(("Movie", "favoriteMovies", try XCTUnwrap(linked.movieSibling)))
        }
        if kind == "Episode" {
            otherRows.append(("Series", "favoriteShows", try XCTUnwrap(linked.seriesSibling)))
            focusTabs()
        }
        for other in otherRows {
            let heading = app.staticTexts["catalog.shelf.heading.supplement:\(other.identifier)"].firstMatch
            XCTAssertTrue(heading.waitForExistence(timeout: 8), app.debugDescription)
            _ = try await received(linkedURL, "The linked \(other.type) row must keep its own typed result.") {
                $0.favorites.dropFirst(opened.favorites.count).contains {
                    $0.types == other.type && $0.authorized && $0.status == 200 && $0.limit == 15
                        && $0.offset == 0 && $0.ids == [other.linkedID]
                }
            }
        }
        firstCard(ordered[0])
        traverseRight(through: ordered[1...6])
        let beforeTailPrimary = try await receipt(primaryURL)
        let beforeTailLinked = try await receipt(linkedURL)
        XCTAssertEqual(typedReads(beforeTailPrimary).count, typedReads(back).count)
        XCTAssertEqual(typedReads(beforeTailLinked).count, typedReads(mergedLinked).count)
        remote.press(.right)
        XCTAssertTrue(card(ordered[7]).wait(for: \.hasFocus, toEqual: true, timeout: 5), app.debugDescription)
        let secondPrimary = try await received(primaryURL, "The primary cursor must advance once at the visible row tail.") {
            typedReads($0).dropFirst(typedReads(primaryBeforeSwitch).count).contains { $0.offset == 15 }
        }
        let secondLinked = try await received(linkedURL, "The linked cursor must advance once at its own raw offset.") {
            typedReads($0).dropFirst(typedReads(opened).count).contains { $0.offset == 15 }
        }
        expectPages(Array(typedReads(secondPrimary).dropFirst(typedReads(primaryBeforeSwitch).count)), expected: primary, offsets: [0, 15])
        expectPages(Array(typedReads(secondLinked).dropFirst(typedReads(opened).count)), expected: linked, offsets: [0, 15])
        for other in otherRows {
            XCTAssertEqual(secondLinked.favorites.filter { $0.types == other.type }.count,
                           beforeTailLinked.favorites.filter { $0.types == other.type }.count)
            XCTAssertEqual(secondPrimary.favorites.filter { $0.types == other.type }.count,
                           beforeTailPrimary.favorites.filter { $0.types == other.type }.count)
        }
        traverseRight(through: ordered[8...28])
        let selectedCard = card(selected)
        XCTAssertTrue(focused(selectedCard), app.debugDescription)
        let beforeCancel = try await receipt(linkedURL)
        remote.press(.select)
        XCTAssertTrue(confirm.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(confirm.hasFocus, app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(selectedCard.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        let cancelled = try await receipt(linkedURL)
        XCTAssertEqual(cancelled.details.count, beforeCancel.details.count)
        XCTAssertEqual(cancelled.hierarchy.count, beforeCancel.hierarchy.count)
        XCTAssertEqual(typedReads(cancelled).count, typedReads(beforeCancel).count)
        XCTAssertTrue(cancelled.transport.isEmpty && cancelled.writes.isEmpty)

        remote.press(.select)
        XCTAssertTrue(confirm.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.select)
        let ownerDetails = app.staticTexts.matching(NSPredicate(format: "label == %@", linked.synopsis)).firstMatch
        XCTAssertTrue(ownerDetails.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.staticTexts[primary.synopsis].exists)
        var playableID = linked.target
        var playbackDetails = ownerDetails
        let seasonHeading = app.staticTexts["Seasons"].firstMatch
        let episodeHeading = app.staticTexts["Episodes"].firstMatch
        if kind == "Episode" {
            XCTAssertFalse(seasonHeading.exists)
            let openedEpisode = try await received(linkedURL, "The linked card must open Episode Details without starting playback.") {
                $0.details.contains { $0.item == linked.target && $0.authorized && $0.status == 200 }
            }
            XCTAssertTrue(openedEpisode.transport.isEmpty)
            XCTAssertFalse(openedEpisode.hierarchy.contains { $0.event == "Seasons" })
        }
        if let hierarchy = linked.hierarchy {
            let season = app.buttons["catalog.item.\(hierarchy.season)"].firstMatch
            XCTAssertTrue(seasonHeading.waitForExistence(timeout: 8), app.debugDescription)
            reach(season, .down, moves: 10)
            remote.press(.select)
            XCTAssertTrue(episodeHeading.waitForExistence(timeout: 8), app.debugDescription)
            let first = app.buttons["catalog.item.\(hierarchy.first)"].firstMatch
            let episode = app.buttons["catalog.item.\(hierarchy.episode)"].firstMatch
            reach(first, .down, moves: 8)
            reach(episode, .right, moves: 3)
            remote.press(.select)
            playableID = hierarchy.episode
            playbackDetails = app.staticTexts.matching(NSPredicate(format: "label == %@", hierarchy.synopsis)).firstMatch
            XCTAssertTrue(playbackDetails.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(app.staticTexts[try XCTUnwrap(primary.hierarchy).synopsis].exists)
            let browsed = try await received(linkedURL, "Linked Season and Episode reads must use the exact authorized Series.") {
                $0.hierarchy.contains {
                    $0.event == "Seasons" && $0.series == linked.target && $0.authorized
                        && $0.status == 200 && $0.ids.contains(hierarchy.season)
                } && $0.hierarchy.contains {
                    $0.event == "Episodes" && $0.series == linked.target && $0.season == hierarchy.season
                        && $0.authorized && $0.status == 200 && $0.ids == [hierarchy.first, hierarchy.episode]
                }
            }
            XCTAssertTrue(browsed.transport.isEmpty)
        }
        XCTAssertEqual(play.label, "Resume")
        let actions = [play, app.buttons["detail.favorite"].firstMatch, app.buttons["detail.moreActions"].firstMatch]
        for _ in 0..<6 where !actions.contains(where: focused) { remote.press(.down) }
        reach(play, .left, moves: 6)
        remote.press(.select)
        XCTAssertTrue(player.waitForExistence(timeout: 12), app.debugDescription)
        let playing = try await received(linkedURL, "The exact linked source must resume and advance.") {
            $0.transport.contains { $0.event == "progress" && ($0.position ?? 0) > linked.ticks + 5_000_000 }
        }
        if kind == "Episode" {
            XCTAssertTrue(playing.transport.contains {
                $0.event == "stream" && $0.item == playableID && $0.authorized && $0.status == 206
            })
        }
        let start = try XCTUnwrap(playing.transport.first { $0.event == "start" })
        XCTAssertEqual(start.item, playableID)
        XCTAssertEqual(start.source, linked.source)
        XCTAssertEqual(start.position, linked.ticks)
        XCTAssertEqual(start.method, "DirectPlay")
        let session = try XCTUnwrap(start.session)
        remote.press(.menu)
        XCTAssertTrue(player.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(playbackDetails.exists)
        let stopped = try await received(linkedURL, "The linked owner must accept exactly one Stop.") {
            $0.transport.contains { $0.event == "stop" && $0.session == session }
        }
        let stop = try XCTUnwrap(stopped.transport.first { $0.event == "stop" })
        XCTAssertEqual(stop.session, session)
        XCTAssertEqual(stop.source, linked.source)
        XCTAssertEqual(stop.status, 204)
        XCTAssertEqual(stopped.transport.filter { ["negotiate", "start", "stop"].contains($0.event) }.map(\.event),
                       ["negotiate", "start", "stop"])
        XCTAssertTrue(stopped.transport.allSatisfy { $0.authorized && $0.item == playableID && (200..<300).contains($0.status) })
        XCTAssertTrue(stopped.details.contains { $0.item == linked.target && $0.authorized && $0.status == 200 })
        XCTAssertTrue(stopped.details.contains { $0.item == playableID && $0.authorized && $0.status == 200 })
        XCTAssertTrue(stopped.writes.isEmpty)
        if linked.hierarchy != nil {
            remote.press(.menu)
            XCTAssertTrue(playbackDetails.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(episodeHeading.waitForExistence(timeout: 8), app.debugDescription)
            remote.press(.menu)
            XCTAssertTrue(episodeHeading.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(seasonHeading.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(ownerDetails.exists)
        }
        remote.press(.menu)
        XCTAssertTrue(ownerDetails.waitForNonExistence(timeout: 8), app.debugDescription)
        if kind == "Episode" { focusHomeOptions() }
        XCTAssertTrue(header.waitForExistence(timeout: 8), app.debugDescription)
        try await checkOrdinaryLibrary(linked, address: linkedURL, otherAddress: primaryURL)
        let inactive = try await receipt(primaryURL)
        XCTAssertFalse(inactive.details.contains { $0.item == primary.target || $0.item == primary.hierarchy?.episode })
        XCTAssertFalse(inactive.hierarchy.contains { $0.series == primary.target })
        XCTAssertTrue(inactive.transport.isEmpty && inactive.writes.isEmpty)

        switchTo(primary)
        firstCard(ordered[0])
        if kind == "Episode" {
            traverseRight(through: ordered[1...28])
        } else {
            reach(selectedCard, .right, moves: 30)
        }
        remote.press(.select)
        XCTAssertTrue(confirm.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(selectedCard.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        try await checkOrdinaryLibrary(primary, address: primaryURL, otherAddress: linkedURL)
        let finalPrimary = try await receipt(primaryURL)
        let finalLinked = try await receipt(linkedURL)
        XCTAssertTrue(finalPrimary.transport.isEmpty && finalPrimary.writes.isEmpty && finalLinked.writes.isEmpty)
        XCTAssertEqual(finalLinked.transport.filter { $0.event == "stop" }.count, 1)
    }

    @MainActor
    func testStockJellyfinLinkedCollectionsKeepTheirAuthorizedOwner() async throws {
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_TV_LINKED_COLLECTIONS_"
        guard let fixture = environment[prefix + "STOCK"], let scenario = environment[prefix + "CASE"],
              let key = environment[prefix + "KEY"],
              let ownerURL = environment[prefix + "OWNER_URL"].flatMap(URL.init(string:)),
              let originURL = environment[prefix + "ORIGIN_URL"].flatMap(URL.init(string:)),
              ownerURL.host == "127.0.0.1", originURL.host == "127.0.0.1", ownerURL.port != originURL.port else {
            throw XCTSkip("Run with two disposable stock Jellyfin linked Collection viewers.")
        }
        struct Profile: Decodable {
            let server: String
            let viewer: String
            let username: String
            let collection: String
            let manual: String
            let anchor: String
            let item: String
            let title: String
            let synopsis: String
            let source: String
            let ticks: Int64
        }
        struct Receipt: Decodable {
            struct Collection: Decodable {
                let parent: String?
                let authorized: Bool
                let status: Int
                let limit: Int
                let start: Int
                let sort: String?
                let direction: String?
                let recursive: String?
            }
            struct Event: Decodable {
                let event: String
                let item: String
                let authorized: Bool
                let status: Int
                let session: String?
                let source: String?
                let position: Int64?
            }
            let collections: [Collection]
            let transport: [Event]
            let details: [Event]
            let writes: [Event]
        }
        func receipt(_ address: URL) async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func received(_ address: URL, _ satisfies: (Receipt) -> Bool) async throws -> Receipt {
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(15)
            var read = try await receipt(address)
            while !satisfies(read), clock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                read = try await receipt(address)
            }
            XCTAssertTrue(satisfies(read), "The exact stock server should acknowledge its ordinary viewer.")
            return read
        }

        continueAfterFailure = false
        let stock = try JSONDecoder().decode([String: Profile].self, from: Data(fixture.utf8))
        let owner = try XCTUnwrap(stock["owner"])
        let origin = try XCTUnwrap(stock["origin"])
        XCTAssertEqual(owner.item, origin.item)
        XCTAssertEqual(owner.collection, origin.collection)
        XCTAssertNotEqual(owner.ticks, origin.ticks)
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        let home = app.tabBars.buttons["Home"].firstMatch
        let settings = app.tabBars.buttons["Settings"].firstMatch
        let options = app.buttons["home.options"].firstMatch
        let editor = app.navigationBars["Edit Home"].firstMatch
        let discovery = app.switches["home.collections.discovery"].firstMatch
        let group = app.buttons["home.rows.group.collections"].firstMatch
        let ownerAccount = ["jellyfin", ownerURL.absoluteString, owner.viewer].joined(separator: "|")
        let foreignID = "home-linked-discovered-collection:\(ownerAccount.utf8.count):\(ownerAccount):\(owner.collection.lowercased())"
        let localID = "home-discovered-collection:\(origin.collection.lowercased())"
        let manualID = "home-custom:10:collection\(origin.manual.utf8.count):\(origin.manual)"
        let foreign = app.switches.matching(NSPredicate(format: "identifier == %@", "home.row.\(foreignID)")).firstMatch
        let local = app.switches["home.row.\(localID)"].firstMatch
        let manual = app.switches["home.row.\(manualID)"].firstMatch
        let manualShelf = app.staticTexts["catalog.shelf.heading.\(manualID)"].firstMatch
        let shelf = app.staticTexts.matching(NSPredicate(format: "identifier == %@", "catalog.shelf.heading.\(foreignID)")).firstMatch
        let anchor = app.buttons["catalog.item.\(origin.anchor)"].firstMatch
        let member = app.buttons["catalog.item.\(owner.item)"].firstMatch
        let details = app.staticTexts.matching(NSPredicate(format: "label == %@", owner.synopsis)).firstMatch
        let player = app.playerCloseControl
        let confirmsOwner = app.buttons["Open on \(owner.server)"].firstMatch

        func focused(_ element: XCUIElement) -> Bool {
            guard element.exists else { return false }
            if element.hasFocus || element.children(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus) {
                return true
            }
            let identifier = element.identifier
            let cell = identifier.isEmpty ? app.cells[element.label].firstMatch :
                app.cells.containing(NSPredicate(format: "identifier == %@", identifier)).firstMatch
            return cell.exists && (cell.hasFocus || cell.descendants(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func reach(_ element: XCUIElement, _ direction: XCUIRemote.Button, _ moves: Int = 16) {
            for _ in 0..<moves where !focused(element) { remote.press(direction) }
            XCTAssertTrue(focused(element), app.debugDescription)
        }
        func openEditor() {
            for _ in 0..<12 where !focused(home) && !focused(anchor) { remote.press(.up) }
            reach(anchor, .down, 6)
            reach(options, .down)
            remote.press(.select)
            let edit = app.descendants(matching: .any)["Edit Home"].firstMatch
            XCTAssertTrue(edit.waitForExistence(timeout: 8), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(editor.waitForExistence(timeout: 8), app.debugDescription)
        }
        func leaveEditor() {
            remote.press(.menu)
            XCTAssertTrue(editor.waitForNonExistence(timeout: 8), app.debugDescription)
        }
        func switchToOrigin() {
            for _ in 0..<12 where !focused(home) && !focused(settings) { remote.press(.up) }
            reach(settings, .right, 6)
            let profileButton = app.buttons["Switch or Add Account"].firstMatch
            if !profileButton.waitForExistence(timeout: 2) { remote.press(.select) }
            reach(profileButton, .down)
            remote.press(.select)
            let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", origin.username)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 8), app.debugDescription)
            reach(row, .down, 6)
            remote.press(.select)
            XCTAssertTrue(manualShelf.waitForExistence(timeout: 12), app.debugDescription)
        }
        func isDiscovery(_ read: Receipt.Collection) -> Bool { read.parent == nil && read.limit == 250 }
        func expectDiscovery(_ read: Receipt) {
            let queries = read.collections.filter(isDiscovery)
            XCTAssertFalse(queries.isEmpty)
            XCTAssertTrue(queries.allSatisfy {
                $0.authorized && $0.status == 200 && $0.start == 0 && $0.recursive == "true" &&
                    $0.sort == "SortName" && $0.direction == "Ascending"
            })
        }

        XCTAssertTrue(manualShelf.waitForExistence(timeout: 12), app.debugDescription)
        openEditor()
        XCTAssertEqual(discovery.value as? String, "0")
        let ownerBeforeDiscovery = try await receipt(ownerURL)
        let originBeforeDiscovery = try await receipt(originURL)
        XCTAssertFalse(ownerBeforeDiscovery.collections.contains(where: isDiscovery))
        XCTAssertTrue(originBeforeDiscovery.collections.isEmpty)
        reach(discovery, .down)
        remote.press(.select)
        let onlyOwner = try await received(ownerURL) { $0.collections.contains(where: isDiscovery) }
        expectDiscovery(onlyOwner)
        let unavailableOrigin = try await receipt(originURL)
        XCTAssertTrue(unavailableOrigin.collections.isEmpty, "A saved profile still needs its ordinary authorization.")
        leaveEditor()

        switchToOrigin()
        openEditor()
        XCTAssertEqual(discovery.value as? String, "0")
        let before = try await receipt(ownerURL)
        reach(discovery, .down)
        remote.press(.select)
        let active = try await received(originURL) { $0.collections.contains(where: isDiscovery) }
        expectDiscovery(active)
        XCTAssertFalse(active.collections.contains { $0.parent == origin.collection })
        reach(group, .up)
        remote.press(.select)
        XCTAssertTrue(local.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(local.value as? String, "0")
        XCTAssertEqual(manual.value as? String, "1")
        if scenario == "merge-off" {
            XCTAssertFalse(foreign.exists)
            let off = try await receipt(ownerURL)
            XCTAssertEqual(off.collections.count, before.collections.count)
            XCTAssertTrue(off.transport.isEmpty && off.writes.isEmpty)
            leaveEditor()
            XCTAssertTrue(manualShelf.exists)
            XCTAssertFalse(shelf.exists)
            return
        }

        XCTAssertTrue(foreign.waitForExistence(timeout: 8),
                      "Edit Home should offer the authorized linked server’s collection separately from the same local ID.\n" + app.debugDescription)
        XCTAssertTrue(foreign.label.contains(owner.server), app.debugDescription)
        XCTAssertEqual(foreign.value as? String, "0")
        let linked = try await received(ownerURL) { $0.collections.filter(isDiscovery).count > before.collections.filter(isDiscovery).count }
        expectDiscovery(linked)
        XCTAssertFalse(linked.collections.contains { $0.parent == owner.collection })
        reach(foreign, .down, 8)
        remote.press(.select)
        XCTAssertEqual(foreign.value as? String, "1")
        XCTAssertEqual(local.value as? String, "0")
        let members = try await received(ownerURL) { $0.collections.contains { $0.parent == owner.collection } }
        XCTAssertTrue(members.collections.filter { $0.parent == owner.collection }.allSatisfy { $0.authorized && $0.status == 200 })
        leaveEditor()
        for _ in 0..<12 where !focused(home) { remote.press(.up) }
        XCTAssertTrue(manualShelf.exists, app.debugDescription)
        reach(member, .down, 12)
        XCTAssertTrue(shelf.exists, app.debugDescription)
        let beforeCancel = try await receipt(ownerURL)
        remote.press(.select)
        XCTAssertTrue(confirmsOwner.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(confirmsOwner.hasFocus, app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(confirmsOwner.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(member.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        let cancelled = try await receipt(ownerURL)
        XCTAssertEqual(cancelled.collections.count, beforeCancel.collections.count)
        XCTAssertEqual(cancelled.details.filter { $0.item == owner.item }.count, beforeCancel.details.filter { $0.item == owner.item }.count)
        XCTAssertTrue(cancelled.transport.isEmpty && cancelled.writes.isEmpty)
        remote.press(.select)
        XCTAssertTrue(confirmsOwner.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(details.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label == %@", origin.synopsis)).firstMatch.exists)
        let play = app.buttons["detail.play"].firstMatch
        XCTAssertEqual(play.label, "Resume")
        let detailActions = [play, app.buttons["detail.favorite"].firstMatch,
                             app.buttons["detail.personal-rating"].firstMatch, app.buttons["detail.moreActions"].firstMatch]
        for _ in 0..<6 where !detailActions.contains(where: focused) { remote.press(.down) }
        reach(play, .left, 6)
        remote.press(.select)
        XCTAssertTrue(player.waitForExistence(timeout: 12), app.debugDescription)
        let playing = try await received(ownerURL) { proof in
            proof.transport.contains { $0.event == "stream" && (200..<300).contains($0.status) }
                && proof.transport.contains { $0.event == "progress" && ($0.position ?? 0) > owner.ticks + 5_000_000 }
        }
        let start = try XCTUnwrap(playing.transport.first { $0.event == "start" })
        let session = try XCTUnwrap(start.session)
        XCTAssertEqual(start.source, owner.source)
        XCTAssertEqual(start.position, owner.ticks)
        remote.press(.menu)
        XCTAssertTrue(player.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        let stopped = try await received(ownerURL) { $0.transport.contains { $0.event == "stop" && $0.session == session } }
        XCTAssertEqual(stopped.transport.filter { ["negotiate", "start", "stop"].contains($0.event) }.map(\.event),
                       ["negotiate", "start", "stop"])
        XCTAssertTrue(stopped.transport.allSatisfy { $0.authorized && $0.item == owner.item && (200..<300).contains($0.status) })
        XCTAssertTrue(stopped.details.contains { $0.item == owner.item && $0.authorized && $0.status == 200 })
        XCTAssertTrue(stopped.writes.isEmpty)
        remote.press(.menu)
        XCTAssertTrue(details.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(manualShelf.exists)
        let unchangedOrigin = try await receipt(originURL)
        XCTAssertTrue(unchangedOrigin.transport.isEmpty && unchangedOrigin.writes.isEmpty)
        XCTAssertFalse(unchangedOrigin.collections.contains { $0.parent == origin.collection })
        XCTAssertFalse(unchangedOrigin.details.contains { $0.item == origin.item })

        app.terminate()
        app.launch()
        XCTAssertTrue(manualShelf.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(shelf.exists, "The owning profile retains its own Home layout.")
        switchToOrigin()
        for _ in 0..<12 where !focused(home) { remote.press(.up) }
        reach(member, .down, 12)
        XCTAssertTrue(shelf.exists, "The linked row reappears after reopening its authorized scope.")
    }

    @MainActor
    func testStockJellyfinMergedHomeUsesTheOwnerOfTheSelectedEpisode() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let ownerURL = environment["MOONFIN_TV_MERGED_HOME_OWNER_URL"].flatMap(URL.init(string:)),
              let originURL = environment["MOONFIN_TV_MERGED_HOME_ORIGIN_URL"].flatMap(URL.init(string:)),
              ownerURL.host == "127.0.0.1", originURL.host == "127.0.0.1", ownerURL.port != originURL.port,
              let key = environment["MOONFIN_TV_MERGED_HOME_KEY"], let fixture = environment["MOONFIN_TV_MERGED_HOME_EPISODES"],
              let scenario = environment["MOONFIN_TV_MERGED_HOME_CASE"] else {
            throw XCTSkip("Run with the two disposable stock Jellyfin Home activity servers.")
        }
        struct Profile: Decodable {
            struct Episode: Decodable {
                let id: String
                let source: String
                let title: String
                let synopsis: String
                let startTicks: Int64
                let action: String
            }
            let server: String
            let username: String
            let episode: Episode
        }
        struct Fixture: Decodable {
            let owner: Profile
            let origin: Profile
        }
        struct Receipt: Decodable {
            struct Event: Decodable {
                let event: String
                let item: String
                let authorized: Bool
                let status: Int
                let position: Int64?
                let source: String?
                let session: String?
            }
            let transport: [Event]
            let edl: [Event]
            let details: [Event]
            let shelves: [Event]
            let writes: [Event]
        }
        func receipt(at url: URL) async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func received(at url: URL, _ condition: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(15)
            var read = try await receipt(at: url)
            while !condition(read), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                read = try await receipt(at: url)
            }
            XCTAssertTrue(condition(read), "The exact stock Jellyfin endpoint should acknowledge the ordinary viewer.")
            return read
        }

        continueAfterFailure = false
        let stock = try JSONDecoder().decode(Fixture.self, from: Data(fixture.utf8))
        let episode = stock.owner.episode
        XCTAssertEqual(stock.origin.episode.id, episode.id, "Both real servers should expose the same stock item ID.")
        XCTAssertNotEqual(stock.origin.episode.startTicks, episode.startTicks)
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        let home = app.descendants(matching: .any)["Home"].firstMatch
        let settings = app.tabBars.buttons["Settings"].firstMatch
        let switchProfile = app.buttons["Switch or Add Account"].firstMatch
        let originProfile = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", stock.origin.username)).firstMatch
        let ownerCard = app.buttons[episode.title].firstMatch
        let originCard = app.buttons[stock.origin.episode.title].firstMatch
        let detail = app.staticTexts[episode.synopsis].firstMatch
        let otherDetail = app.staticTexts[stock.origin.episode.synopsis].firstMatch
        let player = app.playerCloseControl
        let playsOnSelect = scenario == "play-on-select"

        func formControlFocused(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            if control.hasFocus { return true }
            let row = app.cells[control.label].firstMatch
            return row.exists && (row.hasFocus || row.descendants(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus))
        }

        XCTAssertTrue(home.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<6 where !home.hasFocus && !settings.hasFocus { remote.press(.up) }
        for _ in 0..<5 where !settings.hasFocus { remote.press(.right) }
        XCTAssertTrue(settings.hasFocus, app.debugDescription)
        if !switchProfile.waitForExistence(timeout: 2) { remote.press(.select) }
        for _ in 0..<12 where !formControlFocused(switchProfile) { remote.press(.down) }
        XCTAssertTrue(formControlFocused(switchProfile), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(originProfile.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<5 where !formControlFocused(originProfile) { remote.press(.down) }
        XCTAssertTrue(formControlFocused(originProfile), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(ownerCard.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(originCard.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<5 where !ownerCard.hasFocus && !originCard.hasFocus { remote.press(.down) }
        if originCard.hasFocus {
            remote.press(ownerCard.frame.minX > originCard.frame.minX ? .right : .left)
        }
        XCTAssertTrue(ownerCard.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        let shelf = scenario == "next-up" ? "home.federated-next-up" : "home.federated-resume"
        XCTAssertTrue(app.descendants(matching: .any)[shelf].firstMatch.exists, app.debugDescription)

        func attestNoPlayback() async throws {
            let owner = try await receipt(at: ownerURL)
            let origin = try await receipt(at: originURL)
            XCTAssertTrue(owner.transport.isEmpty && origin.transport.isEmpty)
            XCTAssertTrue(owner.writes.isEmpty && origin.writes.isEmpty)
            XCTAssertFalse(player.exists)
        }
        func openContextAction() {
            remote.press(.select, forDuration: 1)
            let identifier = playsOnSelect ? "home.activity.open-details" : "home.activity.play"
            let label = playsOnSelect ? "Go to Details" : episode.action
            let action = app.descendants(matching: .any).matching(
                NSPredicate(format: "identifier == %@ AND label == %@", identifier, label)
            ).firstMatch
            XCTAssertTrue(action.waitForExistence(timeout: 5),
                          "The merged Home episode needs the native contextual \(label) action. \(app.debugDescription)")
            let cell = app.cells.containing(.other, identifier: label).firstMatch
            XCTAssertTrue(cell.wait(for: \.hasFocus, toEqual: true, timeout: 5), app.debugDescription)
        }

        try await attestNoPlayback()
        openContextAction()
        remote.press(.select)
        let verb = playsOnSelect ? "Open" : "Play"
        let confirm = app.buttons["\(verb) on \(stock.owner.server)"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(confirm.hasFocus, app.debugDescription)
        XCTAssertFalse(app.buttons["\(verb) on \(stock.origin.server)"].exists)
        remote.press(.menu)
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(ownerCard.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        try await attestNoPlayback()

        openContextAction()
        remote.press(.select)
        XCTAssertTrue(confirm.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(confirm.hasFocus, app.debugDescription)
        remote.press(.select)
        if playsOnSelect {
            XCTAssertTrue(detail.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertFalse(otherDetail.exists)
            let opened = try await received(at: ownerURL) {
                $0.details.contains { $0.item == episode.id && $0.authorized && $0.status == 200 }
            }
            try await attestNoPlayback()
            XCTAssertTrue(app.buttons["detail.play"].wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
            remote.press(.menu)
            XCTAssertTrue(detail.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(ownerCard.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
            let returned = try await receipt(at: ownerURL)
            XCTAssertEqual(returned.details.filter { $0.item == episode.id }.count,
                           opened.details.filter { $0.item == episode.id }.count)
            try await attestNoPlayback()
            remote.press(.select)
        }

        XCTAssertTrue(player.waitForExistence(timeout: 12), app.debugDescription)
        let playing = try await received(at: ownerURL) { state in
            state.transport.contains { $0.event == "start" }
                && state.transport.contains { $0.event == "stream" && (200..<300).contains($0.status) }
                && state.transport.contains { $0.event == "progress" && ($0.position ?? 0) > episode.startTicks + 5_000_000 }
                && state.edl.contains { $0.item == episode.id && $0.source == episode.source && $0.authorized && $0.status == 200 }
        }
        let start = try XCTUnwrap(playing.transport.first { $0.event == "start" })
        let session = try XCTUnwrap(start.session)
        XCTAssertFalse(session.isEmpty)
        XCTAssertEqual(start.position, episode.startTicks)
        remote.press(.menu)
        XCTAssertTrue(player.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(detail.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(otherDetail.exists)
        XCTAssertTrue(app.buttons["detail.play"].wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(detail.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(ownerCard.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)

        let owner = try await received(at: ownerURL) { $0.transport.contains { $0.event == "stop" && $0.session == session } }
        let lifecycle = owner.transport.filter { ["negotiate", "start", "stop"].contains($0.event) }
        XCTAssertEqual(lifecycle.map(\.event), ["negotiate", "start", "stop"])
        XCTAssertEqual(lifecycle.filter { $0.event != "negotiate" }.map(\.source), [episode.source, episode.source])
        XCTAssertEqual(lifecycle.filter { $0.event != "negotiate" }.map(\.session), [session, session])
        XCTAssertTrue(owner.transport.allSatisfy { $0.item == episode.id && $0.authorized && (200..<300).contains($0.status) })
        XCTAssertTrue(owner.shelves.contains { $0.authorized && $0.status == 200 })
        XCTAssertTrue(owner.writes.isEmpty)
        let origin = try await receipt(at: originURL)
        XCTAssertTrue(origin.shelves.contains { $0.authorized && $0.status == 200 })
        XCTAssertFalse(origin.details.contains { $0.item == episode.id })
        XCTAssertTrue(origin.edl.isEmpty && origin.transport.isEmpty && origin.writes.isEmpty)
    }

    @MainActor
    func testStockJellyfinHomeActivityUsesTheExactEpisodeAndSourceClock() async throws {
        try await stockJellyfinHomeActivity()
    }

    @MainActor
    func testStockJellyfinHomeEpisodeOpensOnlyItsExactSeries() async throws {
        try await stockJellyfinHomeActivity(checksSeries: true)
    }

    @MainActor
    func testStockJellyfinHomeNextUpMarksOnlyFocusedEpisodeWatched() async throws {
        try await stockJellyfinHomeActivity(checksWatched: true)
    }

    @MainActor
    func testStockJellyfinHomeResumeMarksOnlyBookmarkedEpisodeWatched() async throws {
        try await stockJellyfinHomeActivity(checksWatched: true)
    }

    @MainActor
    private func stockJellyfinHomeActivity(checksSeries: Bool = false, checksWatched: Bool = false) async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_TV_HOME_ACTIVITY_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let key = environment["MOONFIN_TV_HOME_ACTIVITY_KEY"],
              let fixture = environment["MOONFIN_TV_HOME_ACTIVITY_EPISODE"],
              let scenario = environment["MOONFIN_TV_HOME_ACTIVITY_CASE"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin Home activity fixture.")
        }
        struct Episode: Decodable {
            struct Parent: Decodable {
                let id: String
                let overview: String
                let season: String
                let denied: Bool
                let decoyID: String
            }
            struct Watched: Decodable {
                let denied: Bool
                let id: String
                let source: String
                let synopsis: String
                let startTicks: Int64
                let neighbor: String?
                let resumeIDs: [String]?
            }
            let parent: Parent?
            let watched: Watched?
            let id: String
            let source: String
            let synopsis: String
            let startTicks: Int64
            let action: String
        }
        struct Receipt: Decodable {
            struct Event: Decodable {
                let event: String
                let item: String
                let authorized: Bool
                let status: Int
                let position: Int64?
                let source: String?
                let session: String?
                let played: Bool?
                let method: String?
            }
            struct ActivityShelf: Decodable {
                let items: [String]
                let authorized: Bool
            }
            struct Hierarchy: Decodable {
                let event: String
                let item: String
                let authorized: Bool
                let status: Int
                let ids: [String]
            }
            let transport: [Event]
            let edl: [Event]
            let details: [Event]
            let parents: [Event]
            let hierarchy: [Hierarchy]
            let writes: [Event]
            let watched: [Event]
            let nextUp: [ActivityShelf]
            let resume: [ActivityShelf]
        }
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func received(_ condition: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(12)
            var read = try await receipt()
            while !condition(read), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                read = try await receipt()
            }
            XCTAssertTrue(condition(read), "Stock Jellyfin should receive the exact authorized episode action.")
            return read
        }

        continueAfterFailure = false
        let episode = try JSONDecoder().decode(Episode.self, from: Data(fixture.utf8))
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        let card = app.buttons["catalog.item.\(episode.id)"].firstMatch
        let synopsis = app.staticTexts[episode.synopsis].firstMatch
        let player = app.playerCloseControl
        let playsOnSelect = scenario == "play-on-select"
        let menuLabel = playsOnSelect ? "Go to Details" : episode.action

        let neighborID = episode.watched?.neighbor
        let neighborCard = neighborID.map { app.buttons["catalog.item.\($0)"].firstMatch }
        for _ in 0..<6 where !card.exists || !card.hasFocus {
            if neighborCard?.hasFocus == true {
                remote.press(episode.watched?.resumeIDs?.first == neighborID ? .right : .left)
            } else {
                remote.press(.down)
            }
        }
        XCTAssertTrue(card.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        let focused = try await receipt()
        XCTAssertTrue(focused.transport.isEmpty, "Browsing to the Home episode must not start playback.")

        if checksWatched {
            let watched = try XCTUnwrap(episode.watched)
            let fromResume = scenario == "resume"
            let shelfID = fromResume ? "builtin:resume" : "builtin:next"
            XCTAssertTrue(app.staticTexts["catalog.shelf.heading.\(shelfID)"].firstMatch.exists, app.debugDescription)
            let nextCard = app.buttons["catalog.item.\(watched.id)"].firstMatch
            XCTAssertFalse(nextCard.exists)
            if fromResume {
                let expected = try XCTUnwrap(watched.resumeIDs)
                XCTAssertTrue(focused.resume.contains { $0.authorized && $0.items == expected })
                XCTAssertTrue(neighborCard?.exists == true)
            } else {
                XCTAssertTrue(focused.nextUp.contains { $0.authorized && $0.items == [episode.id] })
            }
            XCTAssertTrue(focused.watched.isEmpty && focused.edl.isEmpty)
            let action = app.descendants(matching: .any)["Mark Watched"].firstMatch
            let actionCell = app.cells.containing(NSPredicate(format: "label == %@", "Mark Watched")).firstMatch
            func openWatchedMenu() {
                XCTAssertTrue(card.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
                remote.press(.select, forDuration: 1)
                XCTAssertTrue(action.waitForExistence(timeout: 8),
                              "The Apple TV local \(fromResume ? "Continue Watching" : "Next Up") Episode card must offer Mark Watched.")
                for _ in 0..<8 where !actionCell.exists || !actionCell.hasFocus { remote.press(.down) }
                XCTAssertTrue(actionCell.wait(for: \.hasFocus, toEqual: true, timeout: 5), app.debugDescription)
            }
            openWatchedMenu()
            let browsing = try await receipt()
            XCTAssertTrue(browsing.watched.isEmpty && browsing.transport.isEmpty && browsing.edl.isEmpty)
            remote.press(.menu)
            XCTAssertTrue(action.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(card.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
            let cancelled = try await receipt()
            XCTAssertTrue(cancelled.watched.isEmpty && cancelled.transport.isEmpty && cancelled.edl.isEmpty)

            openWatchedMenu()
            remote.press(.select)
            if watched.denied {
                let error = app.alerts["Could Not Update Watched Status"].firstMatch
                XCTAssertTrue(error.waitForExistence(timeout: 8), app.debugDescription)
                let denied = try await received { $0.watched.contains { $0.event == "mark" } }
                XCTAssertEqual(denied.watched.map(\.event), ["read", "mark"])
                XCTAssertEqual(denied.watched.map(\.status), [200, 403])
                XCTAssertTrue(denied.watched.allSatisfy { $0.item == episode.id && $0.authorized })
                if fromResume {
                    XCTAssertEqual(denied.watched.compactMap(\.position), [episode.startTicks])
                    XCTAssertTrue(neighborCard?.exists == true)
                }
                XCTAssertFalse(nextCard.exists || player.exists)
                XCTAssertTrue(denied.transport.isEmpty && denied.edl.isEmpty)
                remote.press(.select)
                XCTAssertTrue(error.waitForNonExistence(timeout: 8), app.debugDescription)
                XCTAssertTrue(card.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
                return
            }
            let focusedAfterMark = fromResume ? try XCTUnwrap(neighborCard) : nextCard
            XCTAssertTrue(focusedAfterMark.wait(for: \.hasFocus, toEqual: true, timeout: 12), app.debugDescription)
            XCTAssertFalse(card.exists || player.exists)
            let marked = try await received { result in
                if let neighborID {
                    return result.resume.contains { $0.authorized && $0.items == [neighborID] }
                        && result.nextUp.contains { $0.authorized && $0.items.contains(watched.id) && !$0.items.contains(episode.id) }
                }
                return result.nextUp.contains { $0.authorized && $0.items == [watched.id] }
            }
            XCTAssertEqual(marked.watched.map(\.event), ["read", "mark", "read"])
            XCTAssertEqual(marked.watched.map(\.status), [200, 200, 200])
            XCTAssertEqual(marked.watched.compactMap(\.played), [false, true])
            XCTAssertTrue(marked.watched.allSatisfy { $0.item == episode.id && $0.authorized })
            XCTAssertTrue(marked.transport.isEmpty && marked.edl.isEmpty)
            if fromResume {
                XCTAssertEqual(marked.watched.compactMap(\.position), [episode.startTicks, 0])
                XCTAssertTrue(nextCard.exists, app.debugDescription)
                remote.press(.select, forDuration: 1)
                let resumeNeighbor = app.cells.containing(NSPredicate(format: "label == %@", "Resume")).firstMatch
                XCTAssertTrue(resumeNeighbor.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
                XCTAssertFalse(action.exists, "The neighboring Movie must keep its ordinary Resume menu.")
                remote.press(.menu)
                XCTAssertTrue(focusedAfterMark.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
                let readback = try await receipt()
                XCTAssertEqual(readback.watched.filter { $0.event != "read" }.map(\.event), ["mark"])
                XCTAssertTrue(readback.transport.isEmpty && readback.edl.isEmpty)
                return
            }

            remote.press(.select, forDuration: 1)
            let successorPlay = app.cells.containing(NSPredicate(format: "label == %@", "Play")).firstMatch
            XCTAssertTrue(successorPlay.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(player.waitForExistence(timeout: 12), app.debugDescription)
            let playing = try await received { state in
                state.transport.contains { $0.event == "start" }
                    && state.transport.contains { $0.event == "progress" && ($0.position ?? 0) > watched.startTicks + 5_000_000 }
            }
            let start = try XCTUnwrap(playing.transport.first { $0.event == "start" })
            XCTAssertEqual(start.position, watched.startTicks)
            XCTAssertEqual(start.method, "DirectPlay")
            remote.press(.menu)
            XCTAssertTrue(player.waitForNonExistence(timeout: 8), app.debugDescription)
            let nextSynopsis = app.staticTexts[watched.synopsis].firstMatch
            XCTAssertTrue(nextSynopsis.waitForExistence(timeout: 8), app.debugDescription)
            remote.press(.menu)
            XCTAssertTrue(nextSynopsis.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(app.staticTexts["catalog.shelf.heading.builtin:resume"].firstMatch.waitForExistence(timeout: 12), app.debugDescription)
            let stopped = try await received { $0.transport.contains { $0.event == "stop" } }
            let lifecycle = stopped.transport.filter { ["negotiate", "start", "stop"].contains($0.event) }
            XCTAssertEqual(lifecycle.map(\.event), ["negotiate", "start", "stop"])
            XCTAssertTrue(stopped.transport.allSatisfy { $0.item == watched.id && $0.authorized && (200..<300).contains($0.status) })
            XCTAssertEqual(lifecycle.suffix(2).map(\.source), [watched.source, watched.source])
            XCTAssertEqual(lifecycle.suffix(2).map(\.session), [start.session, start.session])
            XCTAssertEqual(lifecycle.last?.status, 204)
            XCTAssertTrue(stopped.edl.contains { $0.item == watched.id && $0.source == watched.source && $0.authorized && $0.status == 200 })
            XCTAssertEqual(stopped.watched.filter { $0.event != "read" }.map(\.event), ["mark"])
            return
        }

        if checksSeries {
            let parent = try XCTUnwrap(episode.parent)
            XCTAssertNotEqual(parent.id, parent.decoyID)
            XCTAssertTrue(focused.parents.isEmpty && !focused.hierarchy.contains { $0.event == "Seasons" } && focused.edl.isEmpty && focused.writes.isEmpty)
            let action = app.descendants(matching: .any)["Go to Series"].firstMatch
            let actionCell = app.cells.containing(NSPredicate(format: "label == %@", "Go to Series")).firstMatch
            func openSeriesMenu() {
                XCTAssertTrue(card.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
                remote.press(.select, forDuration: 1)
                XCTAssertTrue(action.waitForExistence(timeout: 8),
                              "The Apple TV local Home Episode card must offer Go to Series.")
                for _ in 0..<8 where !actionCell.exists || !actionCell.hasFocus { remote.press(.down) }
                XCTAssertTrue(actionCell.wait(for: \.hasFocus, toEqual: true, timeout: 5), app.debugDescription)
            }

            openSeriesMenu()
            let menu = try await receipt()
            XCTAssertTrue(menu.parents.isEmpty && !menu.hierarchy.contains { $0.event == "Seasons" } && menu.transport.isEmpty && menu.writes.isEmpty)
            remote.press(.menu)
            XCTAssertTrue(action.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(card.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
            let cancelled = try await receipt()
            XCTAssertTrue(cancelled.parents.isEmpty && !cancelled.hierarchy.contains { $0.event == "Seasons" } && cancelled.transport.isEmpty
                          && cancelled.edl.isEmpty && cancelled.writes.isEmpty)

            openSeriesMenu()
            remote.press(.select)
            if parent.denied {
                let unavailable = app.alerts["Series not found"].firstMatch
                XCTAssertTrue(unavailable.waitForExistence(timeout: 8), app.debugDescription)
                let denied = try await receipt()
                XCTAssertEqual(denied.parents.map(\.item), [parent.id])
                XCTAssertEqual(denied.parents.map(\.status), [403])
                XCTAssertTrue(denied.parents.allSatisfy(\.authorized))
                XCTAssertTrue(!denied.hierarchy.contains { $0.event == "Seasons" } && denied.transport.isEmpty && denied.edl.isEmpty && denied.writes.isEmpty)
                remote.press(.select)
                XCTAssertTrue(unavailable.waitForNonExistence(timeout: 8), app.debugDescription)
            } else {
                let seriesTitle = app.staticTexts[parent.overview].firstMatch
                let season = app.buttons["catalog.item.\(parent.season)"].firstMatch
                XCTAssertTrue(seriesTitle.waitForExistence(timeout: 8), app.debugDescription)
                XCTAssertTrue(app.staticTexts["Seasons"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
                XCTAssertTrue(season.waitForExistence(timeout: 8), app.debugDescription)
                let arrived = try await received {
                    $0.parents.contains { $0.item == parent.id && $0.authorized && $0.status == 200 }
                        && $0.hierarchy.contains {
                            $0.event == "Seasons" && $0.item == parent.id && $0.authorized && $0.status == 200
                                && $0.ids == [parent.season]
                        }
                }
                XCTAssertTrue(arrived.parents.allSatisfy { $0.item == parent.id && $0.authorized && $0.status == 200 })
                XCTAssertTrue(arrived.hierarchy.filter { $0.event == "Seasons" }.allSatisfy { $0.item == parent.id && $0.authorized })
                XCTAssertTrue(arrived.transport.isEmpty && arrived.edl.isEmpty && arrived.writes.isEmpty)
                XCTAssertFalse(synopsis.exists || player.exists)
                remote.press(.menu)
                XCTAssertTrue(seriesTitle.waitForNonExistence(timeout: 8), app.debugDescription)
            }
            XCTAssertTrue(card.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        }

        func openContextAction() -> XCUIElement {
            remote.press(.select, forDuration: 1)
            let identifier = playsOnSelect ? "home.activity.open-details" : "home.activity.play"
            let action = app.descendants(matching: .any).matching(
                NSPredicate(format: "identifier == %@ OR label == %@", identifier, menuLabel)
            ).firstMatch
            XCTAssertTrue(action.waitForExistence(timeout: 5),
                          "The focused Home episode needs the native contextual \(menuLabel) action. \(app.debugDescription)")
            let menuRow = app.cells.containing(.other, identifier: menuLabel).firstMatch
            XCTAssertTrue(menuRow.wait(for: \.hasFocus, toEqual: true, timeout: 5), app.debugDescription)
            return action
        }

        if playsOnSelect {
            _ = openContextAction()
        }
        remote.press(.select)
        XCTAssertTrue(synopsis.waitForExistence(timeout: 10), app.debugDescription)
        let details = try await received { $0.details.contains { $0.item == episode.id && $0.authorized && $0.status == 200 } }
        XCTAssertTrue(details.transport.isEmpty, "The explicit Details action must leave the episode stopped.")
        XCTAssertFalse(player.exists)
        remote.press(.menu)
        XCTAssertTrue(synopsis.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(card.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)

        if !playsOnSelect {
            let offered = openContextAction()
            XCTAssertEqual(offered.label, episode.action)
            remote.press(.menu)
            XCTAssertTrue(offered.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(card.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
            let canceled = try await receipt()
            XCTAssertTrue(canceled.transport.isEmpty, "Backing out of the contextual action must leave playback stopped.")
            _ = openContextAction()
        }
        remote.press(.select)
        XCTAssertTrue(player.waitForExistence(timeout: 12), app.debugDescription)
        let playing = try await received { state in
            state.transport.contains { $0.event == "start" }
                && state.transport.contains { $0.event == "stream" && (200..<300).contains($0.status) }
                && state.transport.contains { $0.event == "progress" && ($0.position ?? 0) > episode.startTicks + 5_000_000 }
                && state.edl.contains { $0.item == episode.id && $0.source == episode.source && $0.authorized && $0.status == 200 }
        }
        let start = try XCTUnwrap(playing.transport.first { $0.event == "start" })
        let session = try XCTUnwrap(start.session)
        XCTAssertFalse(session.isEmpty)
        XCTAssertEqual(start.position, episode.startTicks)

        remote.press(.menu)
        XCTAssertTrue(player.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(synopsis.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["detail.play"].wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(synopsis.waitForNonExistence(timeout: 8), app.debugDescription)
        if checksSeries && scenario == "next-up" {
            // Starting a Next Up episode creates a Continue Watching bookmark.
            let resumeShelf = app.staticTexts["catalog.shelf.heading.builtin:resume"].firstMatch
            XCTAssertTrue(resumeShelf.waitForExistence(timeout: 12), app.debugDescription)
            XCTAssertTrue(card.waitForExistence(timeout: 8), app.debugDescription)
        } else {
            XCTAssertTrue(card.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        }
        let stopped = try await received { $0.transport.contains { $0.event == "stop" && $0.session == session } }
        let lifecycle = stopped.transport.filter { ["negotiate", "start", "stop"].contains($0.event) }
        XCTAssertEqual(lifecycle.map(\.event), ["negotiate", "start", "stop"])
        XCTAssertTrue(stopped.transport.allSatisfy { $0.item == episode.id && $0.authorized && (200..<300).contains($0.status) })
        XCTAssertEqual(lifecycle.filter { $0.event != "negotiate" }.map(\.source), [episode.source, episode.source])
        XCTAssertEqual(lifecycle.filter { $0.event != "negotiate" }.map(\.session), [session, session])
        if checksSeries {
            XCTAssertTrue(stopped.writes.isEmpty)
            XCTAssertEqual(stopped.transport.filter { $0.event == "stop" }.map(\.status), [204])
        }
    }

    @MainActor
    // The Flutter Aya panel routes its focused artwork through the shared horizontal key handler.
    func testStockJellyfinAyaRemoteMovesTheFocusedArtworkAndOpensTheSelectedTitle() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_TV_HOME_AYA_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = environment["MOONFIN_TV_HOME_AYA_KEY"], !key.isEmpty,
              let fixture = environment["MOONFIN_TV_HOME_AYA_STOCK"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin Aya fixture.")
        }
        struct Movie: Decodable {
            let id: String
            let title: String
            let source: String
            let backdrop: String
            let synopsis: String
        }
        struct Stock: Decodable {
            let library: String
            let outside: String
            let bookmark: Int64
            let movies: [Movie]
        }
        struct Receipt: Decodable {
            struct Transport: Decodable {
                let event: String
                let item: String
                let authorized: Bool
                let status: Int
                let source: String?
                let session: String?
                let position: Int64?
            }
            struct Read: Decodable {
                let item: String
                let status: Int
                let authorized: Bool
                let tag: String?
            }
            let transport: [Transport]
            let featured: [Read]
            let artwork: [Read]
            let details: [Read]
        }
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func until(_ condition: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(12)
            var state = try await receipt()
            while !condition(state), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                state = try await receipt()
            }
            XCTAssertTrue(condition(state), "Stock Jellyfin did not receive the expected authorized action.")
            return state
        }

        continueAfterFailure = false
        let stock = try JSONDecoder().decode(Stock.self, from: Data(fixture.utf8))
        XCTAssertEqual(stock.movies.count, 2)
        let first = stock.movies[0]
        let second = stock.movies[1]
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        let artwork = app.buttons["catalog.featured"].firstMatch
        let position = app.staticTexts["home.mediaBar.position"].firstMatch

        func expectArtwork(_ movie: Movie, position index: Int, timeout: TimeInterval = 5) {
            XCTAssertTrue(artwork.wait(for: \.label, toEqual: movie.title, timeout: timeout),
                          "Aya should show the title for the deliberate remote selection.")
            XCTAssertTrue(artwork.hasFocus, app.debugDescription)
            XCTAssertEqual(position.label, "\(index) of 2")
            XCTAssertFalse(app.buttons["detail.play"].exists)
        }
        func expectBackdrop(_ movie: Movie, green: Bool) async throws {
            _ = try await until { state in
                state.artwork.contains { $0.item == movie.id && $0.tag == movie.backdrop && $0.status == 200 && $0.authorized }
            }
            let frame = artwork.frame
            let point = CGPoint(x: frame.minX + frame.width * 0.74, y: frame.minY + frame.height * 0.65)
            func matches(_ pixel: [UInt8]) -> Bool {
                green ? Int(pixel[1]) - Int(pixel[2]) > 30 : Int(pixel[2]) - Int(pixel[1]) > 35
            }
            var pixel = try screenshotColor(in: app, at: point)
            for _ in 0..<12 where !matches(pixel) {
                try await Task.sleep(for: .milliseconds(150))
                pixel = try screenshotColor(in: app, at: point)
            }
            XCTAssertTrue(matches(pixel), "Aya should visibly render the stock backdrop for \(movie.title), sampled \(pixel).")
        }

        XCTAssertTrue(artwork.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<3 where !artwork.hasFocus { remote.press(.down) }
        expectArtwork(first, position: 1)
        // This is the beginning of the artwork rail. Backward navigation leaves this first title selected.
        remote.press(.left)
        expectArtwork(first, position: 1)
        // The pinned artwork handler advances this focus target immediately, even with the timer suspended.
        remote.press(.right)
        expectArtwork(second, position: 2, timeout: 3)
        try await expectBackdrop(second, green: false)
        let focusedAt = ContinuousClock.now
        try await Task.sleep(until: focusedAt + .milliseconds(5600), clock: .continuous)
        expectArtwork(second, position: 2)
        let held = try await receipt()
        XCTAssertTrue(held.transport.isEmpty)

        remote.press(.right)
        expectArtwork(first, position: 1, timeout: 3)
        try await expectBackdrop(first, green: true)
        remote.press(.right)
        expectArtwork(second, position: 2)
        remote.press(.left)
        expectArtwork(first, position: 1)
        remote.press(.right)
        expectArtwork(second, position: 2)

        remote.press(.select)
        let detail = app.staticTexts[second.synopsis].firstMatch
        XCTAssertTrue(detail.waitForExistence(timeout: 10), app.debugDescription)
        let details = try await until { $0.details.contains { $0.item == second.id && $0.status == 200 && $0.authorized } }
        XCTAssertTrue(details.transport.isEmpty, "Select should open Details without starting playback.")
        remote.press(.menu)
        XCTAssertTrue(detail.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(artwork.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        expectArtwork(second, position: 2)
        remote.press(.down)
        XCTAssertFalse(artwork.hasFocus, app.debugDescription)
        remote.press(.up)
        XCTAssertTrue(artwork.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        expectArtwork(second, position: 2)

        remote.press(.playPause)
        XCTAssertTrue(app.playerCloseControl.waitForExistence(timeout: 12), app.debugDescription)
        let playing = try await until { state in
            state.transport.contains { $0.event == "start" && $0.item == second.id && $0.source == second.source }
                && state.transport.contains { $0.event == "stream" && $0.item == second.id && (200..<300).contains($0.status) }
        }
        let start = try XCTUnwrap(playing.transport.first { $0.event == "start" })
        let playSession = try XCTUnwrap(start.session)
        XCTAssertFalse(playSession.isEmpty)
        XCTAssertEqual(start.position, stock.bookmark)
        for _ in 0..<3 where app.playerCloseControl.exists { remote.press(.menu) }
        XCTAssertTrue(app.playerCloseControl.waitForNonExistence(timeout: 8), app.debugDescription)
        let stopped = try await until { $0.transport.contains { $0.event == "stop" && $0.session == playSession } }
        let lifecycle = stopped.transport.filter { ["negotiate", "start", "stop"].contains($0.event) }
        XCTAssertEqual(lifecycle.map(\.event), ["negotiate", "start", "stop"])
        XCTAssertEqual(lifecycle.map(\.item), [second.id, second.id, second.id])
        XCTAssertEqual(lifecycle.filter { $0.event != "negotiate" }.map(\.source), [second.source, second.source])
        XCTAssertEqual(lifecycle.filter { $0.event != "negotiate" }.map(\.session), [playSession, playSession])
        XCTAssertTrue(stopped.transport.allSatisfy { $0.item == second.id && $0.authorized && (200..<300).contains($0.status) })
        XCTAssertTrue(stopped.featured.contains { $0.item == stock.library && $0.authorized && $0.status == 200 })
        XCTAssertFalse(stopped.details.contains { $0.item == stock.outside })
        XCTAssertTrue(detail.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(artwork.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        expectArtwork(second, position: 2)
    }

    @MainActor
    // The Flutter Banner handles the D-pad on the focused artwork without activating a title.
    func testJellyfinHomeBannerKeepsArtworkFocusWhileBrowsingTitles() throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_TV_HOME_BANNER_FIXTURE"] != nil else {
            throw XCTSkip("Run with the disposable Jellyfin Home Banner fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        let artwork = app.buttons["catalog.featured"].firstMatch
        XCTAssertTrue(artwork.waitForExistence(timeout: 12), app.debugDescription)
        let position = app.staticTexts["home.mediaBar.position"].firstMatch
        XCTAssertEqual(position.label, "1 of 2")
        for _ in 0..<3 where !artwork.hasFocus { remote.press(.down) }
        XCTAssertTrue(artwork.hasFocus, app.debugDescription)
        XCTAssertEqual(artwork.label, "Fixture Top Shelf Movie")

        remote.press(.right)
        XCTAssertTrue(artwork.wait(for: \.label, toEqual: "Fixture Warm Arrival", timeout: 5), app.debugDescription)
        XCTAssertTrue(artwork.hasFocus, app.debugDescription)
        XCTAssertEqual(position.label, "2 of 2")
        XCTAssertFalse(app.buttons["detail.play"].exists)
        remote.press(.left)
        XCTAssertTrue(artwork.wait(for: \.label, toEqual: "Fixture Top Shelf Movie", timeout: 5), app.debugDescription)
        XCTAssertTrue(artwork.hasFocus, app.debugDescription)
        XCTAssertEqual(position.label, "1 of 2")
        remote.press(.right)
        remote.press(.select)
        let detail = app.staticTexts["Fixture Warm Arrival verified synopsis"].firstMatch
        XCTAssertTrue(detail.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(detail.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(artwork.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertEqual(artwork.label, "Fixture Warm Arrival")
        remote.press(.down)
        XCTAssertFalse(artwork.hasFocus, app.debugDescription)
        remote.press(.up)
        XCTAssertTrue(artwork.hasFocus, app.debugDescription)
    }

    @MainActor
    func testJellyfinHomeBannerPlayPauseStartsTheFocusedTitle() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_TV_HOME_BANNER_FIXTURE"],
              let baseURL = URL(string: address), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Jellyfin Home Banner fixture.")
        }
        struct Receipt: Decodable {
            struct Event: Decodable, Equatable {
                let event: String
                let item: String
                let source: String
            }

            let playback: [Event]
            let streams: [String]
        }
        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: baseURL.appending(path: "fixture/title-link-state"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func until(_ condition: (Receipt) -> Bool) async throws -> Receipt {
            var state = try await receipt()
            let deadline = ContinuousClock.now + .seconds(8)
            while !condition(state), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                state = try await receipt()
            }
            XCTAssertTrue(condition(state), "Unexpected Jellyfin playback: \(state.playback)")
            return state
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let item = "22222222222222222222222222222222"
        let source = "source-" + item
        app.launch()
        let artwork = app.buttons["catalog.featured"].firstMatch
        XCTAssertTrue(artwork.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<3 where !artwork.hasFocus { remote.press(.down) }
        XCTAssertTrue(artwork.hasFocus, app.debugDescription)
        remote.press(.right)
        XCTAssertTrue(artwork.wait(for: \.label, toEqual: "Fixture Warm Arrival", timeout: 5), app.debugDescription)
        let before = try await receipt()
        remote.press(.playPause)
        XCTAssertTrue(app.playerCloseControl.waitForExistence(timeout: 10), app.debugDescription)
        _ = try await until { state in
            state.playback.dropFirst(before.playback.count).contains(.init(event: "start", item: item, source: source))
                && state.streams.dropFirst(before.streams.count).contains(item)
        }
        for _ in 0..<3 where app.playerCloseControl.exists { remote.press(.menu) }
        XCTAssertTrue(app.playerCloseControl.waitForNonExistence(timeout: 8), app.debugDescription)
        let stopped = try await until {
            $0.playback.dropFirst(before.playback.count).contains(.init(event: "stop", item: item, source: source))
        }
        XCTAssertEqual(Array(stopped.playback.dropFirst(before.playback.count)),
                       ["negotiate", "start", "stop"].map { .init(event: $0, item: item, source: source) })
        XCTAssertTrue(app.staticTexts["Fixture Warm Arrival verified synopsis"].waitForExistence(timeout: 8), app.debugDescription)
    }
}
#endif
