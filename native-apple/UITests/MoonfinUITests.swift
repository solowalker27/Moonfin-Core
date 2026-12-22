import ImageIO
#if os(tvOS)
import Vision
#endif
import XCTest

private func screenshotColor(in app: XCUIApplication, at point: CGPoint) throws -> [UInt8] {
    let data = app.screenshot().pngRepresentation
    let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
    let bitmap = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    let screen = app.frame
    let x = Int((point.x - screen.minX) * CGFloat(bitmap.width) / screen.width)
    let y = Int((point.y - screen.minY) * CGFloat(bitmap.height) / screen.height)
    let sample = try XCTUnwrap(bitmap.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
    var rgba = [UInt8](repeating: 0, count: 4)
    try rgba.withUnsafeMutableBytes { bytes in
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                              bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info))
        context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    }
    return Array(rgba.prefix(3))
}

final class MoonfinUITests: XCTestCase {
    private let movie = "The Silent Coast"
    private let timeout: TimeInterval = 8

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    #if os(iOS)
    // test/ui/setup_wizard_gate_test.dart and setup_wizard_screen_test.dart
    func testSkippingInitialSetupReachesHome() {
        let app = launchDemo(extraArguments: ["--fresh"])
        let skip = element("setup.skip", in: app)
        XCTAssertTrue(skip.waitForExistence(timeout: timeout))
        skip.tap()
        XCTAssertTrue(app.staticTexts["Continue Watching"].waitForExistence(timeout: timeout))
        XCTAssertTrue(destination("Home", in: app).exists)
        XCTAssertFalse(skip.exists)
    }

    // Flutter setup's App Theme step updates its Home preview and persists each choice.
    func testFirstRunThemePreviewPersistsInSettings() {
        let app = launchDemo(extraArguments: ["--fresh"])
        let welcomeContinue = element("setup.continue", in: app)
        XCTAssertTrue(welcomeContinue.waitForExistence(timeout: timeout))
        welcomeContinue.tap()

        let preview = element("setup.appearance.preview", in: app)
        XCTAssertTrue(preview.waitForExistence(timeout: timeout))
        for (id, title) in [("glass", "Glass"), ("8bit_hero", "8-bit Hero"), ("neon_pulse", "Neon Pulse")] {
            let choice = app.buttons["setup.appearance.theme." + id]
            XCTAssertTrue(choice.waitForExistence(timeout: timeout))
            choice.tap()
            XCTAssertEqual(preview.value as? String, title)
        }
        let next = app.buttons["setup.appearance.continue"]
        XCTAssertTrue(next.waitForExistence(timeout: timeout))
        next.tap()
        continueThroughMediaBar(in: app)
        let homeNext = app.buttons["setup.homeRows.continue"]
        XCTAssertTrue(homeNext.waitForExistence(timeout: timeout))
        homeNext.tap()
        finishDetailSetup(in: app)
        XCTAssertTrue(app.staticTexts["Continue Watching"].waitForExistence(timeout: timeout))

        app.terminate()
        let reopened = launchDemo()
        destination("Settings", in: reopened).tap()
        let theme = element("settings.appTheme", in: reopened)
        for _ in 0..<7 where !theme.isHittable { reopened.swipeUp() }
        XCTAssertTrue(theme.exists)
        XCTAssertEqual(theme.value as? String, "Neon Pulse")
        theme.tap()
        let restore = reopened.buttons["Moonfin"].firstMatch
        XCTAssertTrue(restore.waitForExistence(timeout: timeout))
        restore.tap()
    }

    func testSetupHomeRowsPreviewChangesTheRealHomeAndPersistsInSettings() {
        let app = launchDemo(extraArguments: ["--fresh"])
        let welcomeContinue = element("setup.continue", in: app)
        XCTAssertTrue(welcomeContinue.waitForExistence(timeout: timeout))
        welcomeContinue.tap()
        let appearanceContinue = app.buttons["setup.appearance.continue"]
        XCTAssertTrue(appearanceContinue.waitForExistence(timeout: timeout))
        appearanceContinue.tap()
        continueThroughMediaBar(in: app)

        let preview = element("setup.homeRows.preview", in: app)
        XCTAssertTrue(preview.waitForExistence(timeout: timeout))
        for (id, name) in [("v1", "Classic"), ("v2", "Modern"), ("carousel", "Carousel")] {
            let option = app.buttons["setup.homeRows.style.\(id)"]
            XCTAssertTrue(option.waitForExistence(timeout: timeout))
            for _ in 0..<4 where !option.isHittable { app.swipeUp() }
            option.tap()
            XCTAssertEqual(preview.value as? String, name)
        }
        app.buttons["setup.homeRows.continue"].tap()
        finishDetailSetup(in: app)
        XCTAssertTrue(app.staticTexts["Continue Watching"].waitForExistence(timeout: timeout))
        let detailPanel = element("home.carousel.resume", in: app)
        for _ in 0..<5 where !detailPanel.exists { app.swipeUp() }
        XCTAssertTrue(detailPanel.exists)

        app.terminate()
        let reopened = launchDemo()
        destination("Settings", in: reopened).tap()
        let style = element("settings.homeRows", in: reopened)
        for _ in 0..<7 where !style.isHittable { reopened.swipeUp() }
        XCTAssertTrue(style.exists)
        XCTAssertEqual(style.value as? String, "Carousel")
        style.tap()
        let restore = reopened.buttons["settings.homeRows.style.v1"]
        XCTAssertTrue(restore.waitForExistence(timeout: timeout))
        restore.tap()
    }

    func testHomeRowsSkipDiscardsDraftAtAccessibilityTextSize() {
        let app = launchDemo(extraArguments: ["--fresh", "-UIPreferredContentSizeCategoryName",
                                               "UICTContentSizeCategoryAccessibilityXXXL"])
        let welcome = element("setup.continue", in: app)
        XCTAssertTrue(welcome.waitForExistence(timeout: timeout))
        welcome.tap()
        let appearanceContinue = app.buttons["setup.appearance.continue"]
        XCTAssertTrue(appearanceContinue.waitForExistence(timeout: timeout))
        appearanceContinue.tap()
        continueThroughMediaBar(in: app)
        let back = app.buttons["setup.homeRows.back"]
        XCTAssertTrue(back.waitForExistence(timeout: timeout))
        XCTAssertTrue(back.isHittable)
        back.tap()
        let mediaBarBack = app.buttons["setup.mediaBar.back"]
        XCTAssertTrue(mediaBarBack.waitForExistence(timeout: timeout))
        mediaBarBack.tap()
        XCTAssertTrue(appearanceContinue.waitForExistence(timeout: timeout))
        appearanceContinue.tap()
        continueThroughMediaBar(in: app)

        let style = element("setup.homeRows.preview", in: app)
        XCTAssertTrue(style.waitForExistence(timeout: timeout))
        let initial = style.value as? String
        let menu = app.buttons["setup.homeRows.style.menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: timeout))
        XCTAssertTrue(menu.isHittable)
        menu.tap()
        let draft = app.buttons["setup.homeRows.style.\(initial == "Carousel" ? "v1" : "carousel")"]
        let name = initial == "Carousel" ? "Classic" : "Carousel"
        let choice = draft.exists ? draft : app.buttons[name].firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: timeout))
        choice.tap()
        XCTAssertEqual(style.value as? String, name)
        let skip = element("setup.homeRows.skip", in: app)
        XCTAssertTrue(skip.waitForExistence(timeout: timeout))
        XCTAssertTrue(skip.isHittable)
        skip.tap()
        XCTAssertTrue(destination("Home", in: app).waitForExistence(timeout: timeout))
        destination("Settings", in: app).tap()
        let saved = element("settings.homeRows", in: app)
        for _ in 0..<8 where !saved.isHittable { app.swipeUp() }
        XCTAssertTrue(saved.exists)
        XCTAssertEqual(saved.value as? String, initial)
    }

    private func continueThroughMediaBar(in app: XCUIApplication) {
        let next = app.buttons["setup.mediaBar.continue"]
        XCTAssertTrue(next.waitForExistence(timeout: timeout))
        next.tap()
    }

    func testSetupDetailStyleChangesTheTitlePageAndSettingsCanSwitchIt() {
        let app = launchDemo(extraArguments: ["--fresh"])
        for id in ["setup.continue", "setup.appearance.continue", "setup.mediaBar.continue", "setup.homeRows.continue"] {
            let next = app.buttons[id]
            XCTAssertTrue(next.waitForExistence(timeout: timeout))
            next.tap()
        }
        for (id, label) in [("minimalist", "Minimalist"), ("stage", "Stage")] {
            chooseDetailStyle(id, title: label, in: app)
        }
        finishDetailSetup(in: app)
        let featured = app.buttons["catalog.featured"]
        XCTAssertTrue(featured.waitForExistence(timeout: timeout))
        featured.tap()
        let stageTitle = element("detail.style.stage", in: app)
        XCTAssertTrue(stageTitle.waitForExistence(timeout: timeout))
        let play = app.buttons["detail.play"]
        XCTAssertTrue(play.exists)
        if app.frame.width >= 700 {
            XCTAssertLessThan(play.frame.maxX, stageTitle.frame.minX)
        } else {
            XCTAssertLessThan(play.frame.maxY, stageTitle.frame.minY)
        }

        destination("Settings", in: app).tap()
        let preference = element("settings.detailStyle", in: app)
        for _ in 0..<6 where !preference.isHittable { app.swipeUp() }
        XCTAssertTrue(preference.isHittable)
        XCTAssertEqual(preference.value as? String, "Stage")
        preference.tap()
        let minimalist = app.buttons["settings.detailStyle.style.minimalist"]
        XCTAssertTrue(minimalist.waitForExistence(timeout: timeout))
        minimalist.tap()

        destination("Home", in: app).tap()
        if featured.isHittable { featured.tap() }
        XCTAssertTrue(element("detail.style.minimalist", in: app).waitForExistence(timeout: timeout))
        XCTAssertTrue(app.buttons["detail.play"].exists)
        XCTAssertFalse(app.buttons["detail.favorite"].isHittable)
        let more = app.buttons["detail.style.moreInfo"]
        for _ in 0..<4 where !more.isHittable { app.swipeUp() }
        XCTAssertTrue(more.isHittable)
        more.tap()
        XCTAssertTrue(app.buttons["Hide Details"].waitForExistence(timeout: timeout))
        let favorite = app.buttons["detail.favorite"]
        for _ in 0..<4 where !favorite.isHittable { app.swipeUp() }
        XCTAssertTrue(favorite.isHittable)

        destination("Settings", in: app).tap()
        let restore = app.buttons["settings.detailStyle.style.nouveau"]
        if !restore.exists { preference.tap() }
        XCTAssertTrue(restore.waitForExistence(timeout: timeout))
        restore.tap()
    }

    private func finishDetailSetup(in app: XCUIApplication) {
        let finish = app.buttons["setup.detailStyle.continue"]
        XCTAssertTrue(finish.waitForExistence(timeout: timeout))
        finish.tap()
    }

    func testClassicAndPremierePreviewAndUseTheSamePlaybackAndFavorites() {
        let app = launchDemo(extraArguments: ["--fresh"])
        for id in ["setup.continue", "setup.appearance.continue", "setup.mediaBar.continue", "setup.homeRows.continue"] {
            let next = app.buttons[id]
            XCTAssertTrue(next.waitForExistence(timeout: timeout))
            next.tap()
        }
        for (id, name) in [("premiere", "Premiere"), ("classic", "Classic")] {
            chooseDetailStyle(id, title: name, in: app)
        }
        finishDetailSetup(in: app)
        let featured = app.buttons["catalog.featured"]
        XCTAssertTrue(featured.waitForExistence(timeout: timeout))
        featured.tap()
        let classic = element("detail.style.classic", in: app)
        XCTAssertTrue(classic.waitForExistence(timeout: timeout))
        if app.frame.width >= 700 {
            XCTAssertLessThan(classic.frame.midX, app.frame.midX)
        } else {
            XCTAssertEqual(classic.frame.midX, app.frame.midX, accuracy: 20)
        }
        let classicPlay = app.buttons["detail.play"]
        for _ in 0..<4 where !classicPlay.isHittable { app.swipeUp() }
        XCTAssertTrue(classicPlay.isHittable)
        XCTAssertLessThan(classic.frame.maxY, classicPlay.frame.minY)
        openAndCloseNativePlayback(in: app, play: classicPlay)
        let favorite = app.buttons["detail.favorite"]
        for _ in 0..<4 where !favorite.isHittable { app.swipeUp() }
        XCTAssertTrue(favorite.isHittable)
        if favorite.label == "Add to Favorites" { favorite.tap() }
        XCTAssertEqual(favorite.label, "Remove from Favorites")

        destination("Settings", in: app).tap()
        let preference = element("settings.detailStyle", in: app)
        for _ in 0..<7 where !preference.isHittable { app.swipeUp() }
        XCTAssertTrue(preference.isHittable)
        XCTAssertEqual(preference.value as? String, "Classic")
        preference.tap()
        let premiereChoice = app.buttons["settings.detailStyle.style.premiere"]
        XCTAssertTrue(premiereChoice.waitForExistence(timeout: timeout))
        premiereChoice.tap()

        destination("Home", in: app).tap()
        if featured.isHittable { featured.tap() }
        let premiere = element("detail.style.premiere", in: app)
        XCTAssertTrue(premiere.waitForExistence(timeout: timeout))
        let hero = element("detail.premiere.hero", in: app)
        XCTAssertTrue(hero.exists)
        XCTAssertEqual(premiere.frame.midX, hero.frame.midX, accuracy: 15)
        XCTAssertGreaterThan(hero.frame.width, app.frame.width - 50)
        XCTAssertGreaterThanOrEqual(hero.frame.height, app.frame.width >= 700 ? 520 : 360)
        XCTAssertGreaterThan(premiere.frame.midY, hero.frame.midY)
        let premierePlay = app.buttons["detail.play"]
        for _ in 0..<4 where !premierePlay.isHittable { app.swipeUp() }
        XCTAssertTrue(premierePlay.isHittable)
        XCTAssertEqual(favorite.label, "Remove from Favorites")
        openAndCloseNativePlayback(in: app, play: premierePlay)

        destination("Settings", in: app).tap()
        let restore = app.buttons["settings.detailStyle.style.nouveau"]
        if !restore.exists { preference.tap() }
        XCTAssertTrue(restore.waitForExistence(timeout: timeout))
        restore.tap()
    }

    private func openAndCloseNativePlayback(in app: XCUIApplication, play: XCUIElement, inspectPlayback: () -> Void = {}) {
        play.tap()
        XCTAssertTrue(app.buttons["playback.timeline.open"].waitForExistence(timeout: timeout))
        inspectPlayback()
        let close = app.revealPlayerCloseControl()
        XCTAssertTrue(close.waitForExistence(timeout: timeout))
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: timeout))
        XCTAssertTrue(play.waitForExistence(timeout: timeout))
    }

    func testModernKeepsSeasonAndEpisodeTabsAndDirectPlayback() {
        verifyTabbedSeries(style: "modern", title: "Modern")
    }

    func testFrostKeepsEpisodeNavigationAndPlaybackInItsBottomDock() {
        verifyTabbedSeries(style: "frost", title: "Frost")
    }

    private func verifyTabbedSeries(style: String, title: String) {
        let app = launchDemoWithDetailStyle(style, title: title)
        openDemoSeriesFromHome(in: app)
        XCTAssertTrue(element("detail.style.\(style)", in: app).waitForExistence(timeout: timeout))
        let episodes = app.buttons["detail.tabs.episodes"]
        for _ in 0..<5 where !episodes.isHittable { app.swipeUp() }
        XCTAssertTrue(episodes.isHittable)

        if style == "modern" {
            XCTAssertTrue(app.buttons["detail.tabs.seasons"].isSelected)
            XCTAssertTrue(app.buttons["catalog.item.harbor-lights-1"].waitForExistence(timeout: timeout))
        } else {
            XCTAssertTrue(app.buttons["detail.tabs.overview"].isSelected)
            let dock = element("detail.frost.actions", in: app)
            XCTAssertTrue(dock.exists)
            XCTAssertGreaterThan(dock.frame.midY, app.frame.midY)
            XCTAssertTrue(app.buttons["detail.play-container"].isHittable)
        }
        episodes.tap()
        let episode = app.buttons["catalog.item.harbor-lights-night-watch"].firstMatch
        for _ in 0..<5 where !episode.isHittable { app.swipeUp() }
        XCTAssertTrue(episode.isHittable)
        XCTAssertTrue(episodes.isSelected)
        if style == "frost" { XCTAssertTrue(app.buttons["catalog.item.harbor-lights-1"].exists) }
        episode.tap()
        XCTAssertTrue(element("detail.style.\(style)", in: app).waitForExistence(timeout: timeout))
        let play = app.buttons["detail.play"]
        for _ in 0..<5 where !play.isHittable { app.swipeUp() }
        XCTAssertTrue(play.isHittable)
        openAndCloseNativePlayback(in: app, play: play)
    }

    private func launchDemoWithDetailStyle(_ style: String, title: String) -> XCUIApplication {
        let app = launchDemo(extraArguments: ["--fresh"])
        for id in ["setup.continue", "setup.appearance.continue", "setup.mediaBar.continue", "setup.homeRows.continue"] {
            let next = app.buttons[id]
            XCTAssertTrue(next.waitForExistence(timeout: timeout))
            next.tap()
        }
        chooseDetailStyle(style, title: title, in: app)
        finishDetailSetup(in: app)
        return app
    }

    private func chooseDetailStyle(_ style: String, title: String, in app: XCUIApplication) {
        let option = app.buttons["setup.detailStyle.style.\(style)"]
        let setup = app.scrollViews["setup.detailStyle.content"]
        let footer = app.buttons["setup.detailStyle.continue"]
        XCTAssertTrue(footer.waitForExistence(timeout: timeout))
        let statusBar = app.statusBars.firstMatch
        let top = statusBar.exists ? statusBar.frame.maxY : setup.frame.minY
        tapVisibleCenter(of: option, scrolling: setup, top: top + 12, bottom: footer.frame.minY - 16)
        let preview = element("setup.detailStyle.preview", in: app)
        for _ in 0..<4 where !preview.exists { setup.swipeDown() }
        XCTAssertTrue(preview.exists, "The setup preview should remain available after selecting \(title).")
        let updated = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", title), object: preview)
        XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: timeout), .completed, "Could not select \(title).")
    }

    private func openDemoSeriesFromHome(in app: XCUIApplication) {
        let home = app.navigationBars["Home"]
        XCTAssertTrue(home.waitForExistence(timeout: timeout))
        let tabBar = app.tabBars.firstMatch
        let bottom = tabBar.exists && tabBar.frame.midY > app.frame.midY ? tabBar.frame.minY : app.frame.maxY
        tapVisibleCenter(of: app.buttons["catalog.item.harbor-lights"].firstMatch,
                         scrolling: app, top: home.frame.maxY + 12, bottom: bottom - 12)
    }

    // XCTest can report a clipped control as hittable even when its center is behind the footer or tab bar.
    private func tapVisibleCenter(of element: XCUIElement, scrolling scroll: XCUIElement, top: CGFloat, bottom: CGFloat) {
        for _ in 0..<6 {
            if element.exists {
                let center = element.frame.midY
                if center < top {
                    scroll.swipeDown()
                    continue
                }
                if center <= bottom && element.isHittable {
                    element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                    return
                }
            }
            scroll.swipeUp()
        }
        XCTFail("Could not reveal the center of \(element).")
    }

    // Flutter spotlight_section_modal_test.dart dismisses the section before opening a card's title.
    func testSpotlightSectionsDismissAndOpenSeasonAndEpisodeTitles() {
        let app = launchDemoWithDetailStyle("spotlight", title: "Spotlight")
        openDemoSeriesFromHome(in: app)
        let title = element("detail.style.spotlight", in: app)
        XCTAssertTrue(title.waitForExistence(timeout: timeout))
        let seasonsCard = app.buttons["detail.spotlight.card.seasons"]
        for _ in 0..<5 where !seasonsCard.isHittable { app.swipeUp() }
        XCTAssertTrue(seasonsCard.isHittable)
        seasonsCard.tap()
        let section = element("detail.spotlight.section.seasons", in: app)
        XCTAssertTrue(section.waitForExistence(timeout: timeout))
        let close = app.buttons["detail.spotlight.close"]
        XCTAssertTrue(close.isHittable)
        close.tap()
        XCTAssertTrue(section.waitForNonExistence(timeout: timeout))
        XCTAssertTrue(seasonsCard.isHittable)
        seasonsCard.tap()

        let season = app.buttons["catalog.item.harbor-lights-1"]
        XCTAssertTrue(season.waitForExistence(timeout: timeout))
        season.tap()
        XCTAssertTrue(section.waitForNonExistence(timeout: timeout))
        let episodeCard = app.buttons["detail.spotlight.card.episodes"]
        for _ in 0..<5 where !episodeCard.isHittable { app.swipeUp() }
        XCTAssertTrue(episodeCard.isHittable)
        XCTAssertEqual(title.label, "Season 1")
        episodeCard.tap()
        let episode = app.buttons["catalog.item.harbor-lights-night-watch"]
        XCTAssertTrue(episode.waitForExistence(timeout: timeout))
        episode.tap()
        let episodeSheet = element("detail.spotlight.section.episodes", in: app)
        XCTAssertTrue(episodeSheet.waitForNonExistence(timeout: timeout))
        let episodeTitle = app.staticTexts.matching(identifier: "detail.style.spotlight")
            .matching(NSPredicate(format: "label == %@", "Night Watch")).firstMatch
        XCTAssertTrue(episodeTitle.waitForExistence(timeout: timeout))
        let play = app.buttons["detail.play"]
        XCTAssertTrue(play.isHittable)
        openAndCloseNativePlayback(in: app, play: play)
    }

    // Flutter quick_look_detail_content_test.dart covers the drawer and the handoff to full details.
    func testQuickLookKeepsPlaybackAndReplacesThePreviewWithFullDetails() {
        let app = launchDemoWithDetailStyle("quickLook", title: "Quick Look")
        let usesDrawer = app.frame.width >= 700
        if usesDrawer { XCUIDevice.shared.orientation = .landscapeLeft }
        defer { if usesDrawer { XCUIDevice.shared.orientation = .portrait } }

        let featured = app.buttons["catalog.featured"]
        XCTAssertTrue(featured.waitForExistence(timeout: timeout))
        featured.tap()
        let preview = element("detail.style.quickLook", in: app)
        XCTAssertTrue(preview.waitForExistence(timeout: timeout))
        let presentation = element(usesDrawer ? "detail.quickLook.drawer" : "detail.quickLook.sheet", in: app)
        XCTAssertTrue(presentation.exists)
        if usesDrawer {
            let viewport = app.frame
            let drawer = presentation.frame
            let expectedWidth = min(620, max(420, viewport.width * 0.5))
            XCTAssertEqual(drawer.maxX, viewport.maxX, accuracy: 1)
            XCTAssertEqual(drawer.width, expectedWidth, accuracy: 1)
        }

        let play = app.buttons["detail.play"]
        XCTAssertTrue(play.isHittable)
        openAndCloseNativePlayback(in: app, play: play) {
            if usesDrawer {
                XCTAssertFalse(play.isHittable)
            } else {
                XCTAssertTrue(preview.waitForNonExistence(timeout: timeout))
            }
        }
        XCTAssertTrue(preview.exists)
        let close = app.buttons["detail.quickLook.close"]
        XCTAssertTrue(close.isHittable)
        if usesDrawer {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.55)).tap()
        } else {
            close.tap()
        }
        XCTAssertTrue(preview.waitForNonExistence(timeout: timeout))
        XCTAssertTrue(featured.isHittable)

        featured.tap()
        let full = app.buttons["detail.quickLook.fullDetails"]
        XCTAssertTrue(full.waitForExistence(timeout: timeout))
        XCTAssertTrue(full.isHittable)
        full.tap()
        XCTAssertTrue(preview.waitForNonExistence(timeout: timeout))
        XCTAssertTrue(element("detail.style.modern", in: app).waitForExistence(timeout: timeout))
        app.navigationBars["Details"].buttons.firstMatch.tap()
        XCTAssertTrue(featured.waitForExistence(timeout: timeout))
        XCTAssertFalse(preview.exists)
    }

    // Flutter premiere_detail_content_test.dart keeps ratings above the first-screen scroll action.
    func testPremierePutsRatingsOnItsFirstScreenAndOpensTheLowerSections() {
        let app = launchDemoWithDetailStyle("premiere", title: "Premiere")
        let usesLandscape = app.frame.width >= 700
        if usesLandscape { XCUIDevice.shared.orientation = .landscapeLeft }
        defer { if usesLandscape { XCUIDevice.shared.orientation = .portrait } }

        let featured = app.buttons["catalog.featured"]
        XCTAssertTrue(featured.waitForExistence(timeout: timeout))
        featured.tap()
        let ratings = element("detail.premiere.ratings", in: app)
        XCTAssertTrue(ratings.waitForExistence(timeout: timeout))
        let play = app.buttons["detail.play"]
        XCTAssertTrue(play.isHittable)
        XCTAssertLessThan(play.frame.midY, ratings.frame.midY)
        XCTAssertLessThan(ratings.frame.maxY, app.frame.maxY)
        let score = element("detail.premiere.rating.community", in: app)
        XCTAssertEqual(score.value as? String, "8.2 out of 10")
        if usesLandscape {
            let more = app.buttons["detail.premiere.more"]
            XCTAssertTrue(more.isHittable)
            XCTAssertLessThan(ratings.frame.maxY, more.frame.minY)
            more.tap()
            let related = app.buttons["catalog.item.last-observatory"].firstMatch
            XCTAssertTrue(related.waitForExistence(timeout: timeout))
            let reached = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: related)
            XCTAssertEqual(XCTWaiter.wait(for: [reached], timeout: timeout), .completed)
        }
    }

    func testPremiereCanBePreviewedAndSkippedAtTheLargestTextSize() {
        let app = launchDemo(extraArguments: ["--fresh", "-UIPreferredContentSizeCategoryName",
                                               "UICTContentSizeCategoryAccessibilityXXXL"])
        for id in ["setup.continue", "setup.appearance.continue", "setup.mediaBar.continue", "setup.homeRows.continue"] {
            let next = app.buttons[id]
            XCTAssertTrue(next.waitForExistence(timeout: timeout))
            next.tap()
        }
        let preview = element("setup.detailStyle.preview", in: app)
        XCTAssertTrue(preview.waitForExistence(timeout: timeout))
        let initial = preview.value as? String
        let selector = app.buttons["setup.detailStyle.style.menu"]
        XCTAssertTrue(selector.isHittable)
        selector.tap()
        let target = initial == "Premiere" ? "Classic" : "Premiere"
        let choice = app.buttons[target].firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: timeout))
        choice.tap()
        XCTAssertEqual(preview.value as? String, target)
        let skip = element("setup.detailStyle.skip", in: app)
        XCTAssertTrue(skip.waitForExistence(timeout: timeout))
        XCTAssertTrue(skip.isHittable)
        skip.tap()

        destination("Settings", in: app).tap()
        let preference = element("settings.detailStyle", in: app)
        for _ in 0..<8 where !preference.isHittable { app.swipeUp() }
        XCTAssertTrue(preference.exists)
        XCTAssertEqual(preference.value as? String, initial)
    }

    func testFirstRunThemeStepKeepsBackAndSkipAvailableAtAccessibilityTextSize() {
        let app = launchDemo(extraArguments: ["--fresh", "-UIPreferredContentSizeCategoryName",
                                               "UICTContentSizeCategoryAccessibilityXXXL"])
        let welcomeContinue = element("setup.continue", in: app)
        XCTAssertTrue(welcomeContinue.waitForExistence(timeout: timeout))
        welcomeContinue.tap()

        let back = app.buttons["setup.appearance.back"]
        XCTAssertTrue(back.waitForExistence(timeout: timeout))
        XCTAssertTrue(back.isHittable)
        back.tap()
        XCTAssertTrue(welcomeContinue.waitForExistence(timeout: timeout))
        welcomeContinue.tap()

        let skip = app.buttons["setup.appearance.skip"]
        XCTAssertTrue(skip.waitForExistence(timeout: timeout))
        XCTAssertTrue(skip.isHittable)
        skip.tap()
        XCTAssertTrue(destination("Home", in: app).waitForExistence(timeout: timeout))
        XCTAssertFalse(element("setup.appearance.preview", in: app).exists)
    }

    // test/ui/widgets/bottom_nav/bottom_navbar_test.dart and
    // test/ui/widgets/bottom_nav/bottom_nav_model_test.dart
    func testNativeNavigationKeepsPrimaryDestinationsReachable() {
        let app = launchDemo()
        for name in ["Home", "Libraries", "Search", "Settings", "Downloads"] {
            XCTAssertTrue(
                destination(name, in: app).waitForExistence(timeout: timeout),
                "\(name) should be reachable from the native tab bar or sidebar."
            )
        }

        destination("Settings", in: app).tap()
        XCTAssertTrue(element("settings.quickConnect", in: app).waitForExistence(timeout: timeout))
        destination("Home", in: app).tap()
        XCTAssertTrue(app.staticTexts["Continue Watching"].waitForExistence(timeout: timeout))
    }

    // test/ui/library_browse_grid_focus_test.dart and test/ui/navigation/item_destination_test.dart
    func testMoviesLibraryOpensTheSelectedTitle() {
        let app = launchDemo()
        destination("Libraries", in: app).tap()
        let movies = titledElement("Movies", in: app)
        XCTAssertTrue(movies.waitForExistence(timeout: timeout))
        movies.tap()
        openMovie(in: app)
        let play = element("detail.play", in: app)
        XCTAssertTrue(play.waitForExistence(timeout: timeout))
        XCTAssertFalse(play.label.isEmpty)
    }

    // test/ui/widgets/local_search_field_test.dart and test/ui/screens/search/search_late_people_test.dart
    func testTypingInSearchFindsTheTitleAndOpensDetails() {
        let app = launchDemo()
        destination("Search", in: app).tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: timeout))
        field.tap()
        field.typeText("Silent Coast")
        openMovie(in: app)
        XCTAssertTrue(element("detail.play", in: app).waitForExistence(timeout: timeout))
    }


    // test/data/services/voice_search_controller_test.dart and SearchScreen's _applyVoiceSearchResult.
    #if os(iOS)
    func testVoiceSearchPreviewsTranscriptAndSavesOnlyTheFinalSearch() {
        let app = launchDemo(extraArguments: ["--voice-search-fixture", "transcript"])
        destination("Search", in: app).tap()
        let clearHistory = app.buttons["Clear Recent Searches"].firstMatch
        if clearHistory.exists { clearHistory.tap() }
        let start = app.buttons["catalog.search.voice.start"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: timeout), app.debugDescription)
        guard start.exists else { return }
        XCTAssertFalse(app.buttons["catalog.search.voice.stop"].exists)
        start.tap()

        let field = app.searchFields.firstMatch
        let preview = NSPredicate(format: "value == %@", "Silent")
        XCTAssertTrue(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: preview, object: field)], timeout: 5) == .completed)
        XCTAssertTrue(app.buttons["catalog.search.voice.stop"].exists)

        let result = NSPredicate(format: "value == %@", "Silent Coast")
        XCTAssertTrue(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: result, object: field)], timeout: timeout) == .completed)
        XCTAssertTrue(start.waitForExistence(timeout: timeout))
        let clear = field.buttons["Clear text"].firstMatch
        XCTAssertTrue(clear.waitForExistence(timeout: timeout), app.debugDescription)
        clear.tap()

        XCTAssertTrue(app.buttons["Silent Coast"].firstMatch.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertFalse(app.buttons["Silent"].exists)
    }

    func testVoiceSearchIgnoresAnOldTranscriptAfterLeavingSearch() {
        let app = launchDemo(extraArguments: ["--voice-search-fixture", "departure"])
        let search = destination("Search", in: app)
        search.tap()
        let start = app.buttons["catalog.search.voice.start"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: timeout), app.debugDescription)
        guard start.exists else { return }
        start.tap()
        XCTAssertTrue(app.buttons["catalog.search.voice.stop"].waitForExistence(timeout: timeout))
        destination("Home", in: app).tap()
        XCTAssertTrue(app.staticTexts["Continue Watching"].waitForExistence(timeout: timeout))
        search.tap()
        XCTAssertTrue(start.waitForExistence(timeout: timeout))
        XCTAssertFalse(app.buttons["Stale Voice Transcript"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["catalog.search.voice.stop"].exists)
    }

    func testVoiceSearchExplainsDeniedMicrophoneAccess() {
        let app = launchDemo(extraArguments: ["--voice-search-fixture", "denied"])
        destination("Search", in: app).tap()
        let start = app.buttons["catalog.search.voice.start"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: timeout), app.debugDescription)
        guard start.exists else { return }
        XCTAssertFalse(app.staticTexts["Allow microphone access in Settings to use Voice Search."].exists)
        start.tap()
        XCTAssertTrue(app.staticTexts["Allow microphone access in Settings to use Voice Search."].waitForExistence(timeout: timeout))
        XCTAssertTrue(start.exists)
        XCTAssertFalse(app.buttons["catalog.search.voice.stop"].exists)
    }

    func testVoiceSearchExplainsUnavailableOnDeviceRecognition() {
        let app = launchDemo(extraArguments: ["--voice-search-fixture", "unavailable"])
        destination("Search", in: app).tap()
        let start = app.buttons["catalog.search.voice.start"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: timeout), app.debugDescription)
        guard start.exists else { return }
        start.tap()
        XCTAssertTrue(app.staticTexts["On-device Voice Search is unavailable for your language or device."].waitForExistence(timeout: timeout))
        XCTAssertTrue(start.exists)
    }

    func testVoiceSearchReportsWhenItDoesNotFindSpeech() {
        let app = launchDemo(extraArguments: ["--voice-search-fixture", "empty"])
        destination("Search", in: app).tap()
        let start = app.buttons["catalog.search.voice.start"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: timeout), app.debugDescription)
        guard start.exists else { return }
        start.tap()
        XCTAssertTrue(app.staticTexts["No speech detected."].waitForExistence(timeout: timeout))
        XCTAssertTrue(start.exists)
    }

    func testVoiceSearchRequestsSystemMicrophonePermissionOnlyWhenTapped() {
        let app = launchDemo()
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        destination("Search", in: app).tap()
        let start = app.buttons["catalog.search.voice.start"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: timeout), app.debugDescription)
        guard start.exists else { return }
        XCTAssertFalse(system.alerts.firstMatch.exists)

        start.tap()
        let permission = system.alerts.firstMatch
        XCTAssertTrue(permission.waitForExistence(timeout: timeout), system.debugDescription)
        XCTAssertTrue(permission.label.localizedCaseInsensitiveContains("microphone"), permission.debugDescription)
        permission.buttons["kTCCServiceMicrophone-deny-button"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Allow microphone access in Settings to use Voice Search."].waitForExistence(timeout: timeout))
    }
    #endif

    // test/ui/widgets/quick_connect_code_dialog_test.dart
    func testQuickConnectDismissalLeavesSettingsUsable() {
        let app = launchDemo()
        let code = enterQuickConnectCode(in: app)
        element("quickConnect.cancel", in: app).tap()
        XCTAssertTrue(code.waitForNonExistence(timeout: timeout))
        XCTAssertTrue(element("settings.quickConnect", in: app).isHittable)
    }

    func testQuickConnectApprovalReportsSuccessAndClosesCodeEntry() {
        let app = launchDemo()
        let code = enterQuickConnectCode(in: app)
        element("quickConnect.authorize", in: app).tap()
        let success = app.staticTexts["Quick Connect request authorized."]
        XCTAssertTrue(success.waitForExistence(timeout: timeout))
        XCTAssertTrue(code.waitForNonExistence(timeout: timeout))
    }

    // test/ui/screens/downloads/downloads_home_test.dart
    func testDownloadsExplainsAnEmptyDeviceLibrary() {
        let app = launchDemo()
        destination("Downloads", in: app).tap()
        XCTAssertTrue(element("downloads.empty", in: app).waitForExistence(timeout: timeout))
    }

    // test/ui/screens/downloads/downloads_home_test.dart and test/offline/download_catalog_test.dart
    func testDownloadedTitleCanOpenOfflinePlayback() {
        let app = launchDemo()
        openMovie(in: app)
        let download = element("detail.download", in: app)
        XCTAssertTrue(download.waitForExistence(timeout: timeout))
        download.tap()

        let closeQuickLook = app.buttons["detail.quickLook.close"].firstMatch
        let leaveTitle = closeQuickLook.exists ? closeQuickLook : app.navigationBars.buttons["BackButton"].firstMatch
        XCTAssertTrue(leaveTitle.waitForExistence(timeout: timeout), app.debugDescription)
        leaveTitle.tap()

        let downloads = destination("Downloads", in: app)
        for _ in 0..<4 where !downloads.isHittable { app.swipeDown() }
        XCTAssertTrue(downloads.isHittable, app.debugDescription)
        downloads.tap()
        XCTAssertTrue(app.navigationBars["Downloads"].waitForExistence(timeout: timeout), app.debugDescription)

        let saved = app.buttons["downloads.item.silent-coast"].firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: timeout), app.debugDescription)
        saved.tap()

        let information = app.buttons["playback.information.open"]
        XCTAssertTrue(information.waitForExistence(timeout: timeout), app.debugDescription)
        information.tap()
        let container = element("playback.information.container", in: app)
        XCTAssertTrue(container.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertEqual(container.value as? String, "MP4")
        XCTAssertEqual(element("playback.information.method", in: app).value as? String, "Direct Play")
        app.navigationBars["Playback Info"].buttons["Done"].tap()

        let close = app.revealPlayerCloseControl()
        XCTAssertTrue(close.waitForExistence(timeout: timeout), app.debugDescription)
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: timeout))
        XCTAssertTrue(saved.waitForExistence(timeout: timeout), app.debugDescription)
    }

    // test/ui/navigation/playback_launcher_test.dart and player_routes_test.dart
    func testOpeningAndClosingPlaybackReturnsToTheSameTitle() {
        let app = launchDemo()
        openMovie(in: app)
        let play = element("detail.play", in: app)
        XCTAssertTrue(play.waitForExistence(timeout: timeout))
        play.tap()

        let player = app.descendants(matching: .any)["playback-screen"].firstMatch
        XCTAssertTrue(player.waitForExistence(timeout: timeout))
        let close = app.revealPlayerCloseControl()
        XCTAssertTrue(close.waitForExistence(timeout: timeout))
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: timeout))
        XCTAssertTrue(play.waitForExistence(timeout: timeout))
        XCTAssertTrue(app.staticTexts[movie].exists)
    }

    #if os(iOS)
    func testPlayerActionsHideAndReturnWithOnePictureTap() throws {
        let app = launchDemo()
        openMovie(in: app)
        let play = element("detail.play", in: app)
        XCTAssertTrue(play.waitForExistence(timeout: timeout))
        let screen = app.frame
        play.tap()

        let close = UIDevice.current.userInterfaceIdiom == .phone ? app.buttons["Close Button"].firstMatch
            : app.playerCloseControl
        let pause = app.buttons["Pause"].firstMatch
        let information = app.buttons["playback.information.open"]
        let picture = app.coordinate(withNormalizedOffset: CGVector(dx: 0.54, dy: 0.42))
        XCTAssertTrue(information.waitForExistence(timeout: timeout))

        typealias VisibleChrome = (closeFrame: CGRect, informationFrame: CGRect, image: XCUIScreenshot)
        func visibleChrome(withTransport: Bool = false) -> VisibleChrome? {
            guard close.exists, information.exists, !withTransport || pause.exists else { return nil }
            let closeFrame = close.frame
            let image = XCUIScreen.main.screenshot()
            let informationFrame = information.frame
            guard let pixels = image.image.cgImage,
                  app.showsPlaybackControl(in: closeFrame, screenshot: pixels, appBounds: screen),
                  app.showsPlaybackControl(in: informationFrame, screenshot: pixels, appBounds: screen)
            else { return nil }
            return (closeFrame, informationFrame, image)
        }

        func attach(_ image: XCUIScreenshot, as name: String) {
            let attachment = XCTAttachment(screenshot: image)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        var initial = visibleChrome()
        if initial == nil {
            picture.tap()
            let visible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                initial = visibleChrome()
                return initial != nil
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 3), .completed)
        }
        let shown = try XCTUnwrap(initial, "Playing video should draw Close and the Moonfin actions.")
        attach(shown.image, as: "Initial visible Close and Moonfin actions")

        let actionRow = CGRect(x: screen.minX, y: shown.informationFrame.minY,
                               width: screen.width, height: shown.informationFrame.height)
        var idleImage: XCUIScreenshot?
        let hidden = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard !close.isHittable, !information.isHittable, !pause.exists else { return false }
            let image = XCUIScreen.main.screenshot()
            guard let pixels = image.image.cgImage,
                  !app.showsPlaybackControl(in: shown.closeFrame, screenshot: pixels, appBounds: screen),
                  !app.showsPlaybackControl(in: actionRow, screenshot: pixels, appBounds: screen)
            else { return false }
            idleImage = image
            return true
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: timeout), .completed,
                       "The player actions should hide during ordinary playback.")
        attach(try XCTUnwrap(idleImage), as: "Close and Moonfin actions hidden during playback")

        picture.tap()
        var revealed: VisibleChrome?
        let oneTap = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            revealed = visibleChrome(withTransport: true)
            return revealed != nil
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [oneTap], timeout: 3), .completed,
                       "One picture tap should draw Close, the Moonfin actions and native transport.")
        let revealedClose = try XCTUnwrap(revealed)
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: revealedClose.closeFrame.midX - screen.minX,
                                      dy: revealedClose.closeFrame.midY - screen.minY)).tap()
        attach(revealedClose.image, as: "Close and Moonfin actions revealed by one picture tap")
        let details = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: play)
        XCTAssertEqual(XCTWaiter.wait(for: [details], timeout: 4), .completed)
        XCTAssertTrue(app.staticTexts[movie].exists)
    }

    func testFeaturedTitleDetailsOpenAndPlayTheBundledVideo() {
        continueAfterFailure = false
        let app = launchDemo()
        let featured = app.buttons["catalog.featured"]
        XCTAssertTrue(featured.waitForExistence(timeout: timeout), app.debugDescription)
        featured.tap()

        let play = app.buttons["detail.play"]
        XCTAssertTrue(play.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertTrue(app.staticTexts[movie].exists)
        openAndCloseNativePlayback(in: app, play: play) {
            XCTAssertTrue(app.buttons["playback.speed"].waitForExistence(timeout: timeout), app.debugDescription)
        }
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertTrue(app.staticTexts[movie].exists)
    }
    #endif

    private func destination(_ name: String, in app: XCUIApplication) -> XCUIElement {
        let tab = app.tabBars.buttons[name].firstMatch
        return tab.exists ? tab : titledElement(name, in: app)
    }

    private func openMovie(in app: XCUIApplication) {
        let title = titledElement(movie, in: app)
        XCTAssertTrue(title.waitForExistence(timeout: timeout))
        title.tap()
    }

    private func enterQuickConnectCode(in app: XCUIApplication) -> XCUIElement {
        destination("Settings", in: app).tap()
        let quickConnect = element("settings.quickConnect", in: app)
        XCTAssertTrue(quickConnect.waitForExistence(timeout: timeout))
        quickConnect.tap()

        let code = element("quickConnect.code", in: app)
        XCTAssertTrue(code.waitForExistence(timeout: timeout))
        code.tap()
        code.typeText("482177")
        return code
    }
    #elseif os(tvOS)
    @MainActor
    func testAppleTVTopShelfDisplaysThePublishedJellyfinTitleAndOpensIt() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_TV_TOP_SHELF_FIXTURE"],
              let baseURL = URL(string: address), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Run with the dedicated simulator and signed Jellyfin Top Shelf fixture.")
        }
        struct Receipt: Decodable {
            struct Playback: Decodable {
                let event: String
            }

            let topShelfArtwork: [String]
            let details: [String]
            let playback: [Playback]
        }
        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: baseURL.appending(path: "fixture/title-link-state"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        let identifier = "11111111111111111111111111111111"
        let remote = XCUIRemote.shared
        let app = XCUIApplication()
        let system = XCUIApplication(bundleIdentifier: "com.apple.PineBoard")
        let homeScreen = XCUIApplication(bundleIdentifier: "com.apple.HeadBoard")
        continueAfterFailure = false
        app.launch()
        XCTAssertTrue(element("Home", in: app).waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<24 {
            if try await receipt().topShelfArtwork.contains(identifier) { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        let published = try await receipt()
        XCTAssertEqual(Set(published.topShelfArtwork), [identifier])
        XCTAssertTrue(published.details.isEmpty)
        remote.press(.menu)

        try await focusJellyfinTopShelfTile(on: homeScreen, remote: remote)
        let moreInfo = homeScreen.buttons["More Info"].firstMatch
        XCTAssertTrue(moreInfo.waitForExistence(timeout: 8), homeScreen.debugDescription)
        if !moreInfo.hasFocus { remote.press(.down) }
        XCTAssertTrue(moreInfo.hasFocus, homeScreen.debugDescription)
        remote.press(.select)
        let openPrompt = system.buttons["Open"].firstMatch
        if openPrompt.waitForExistence(timeout: 3) {
            if !openPrompt.hasFocus { remote.press(.left) }
            XCTAssertTrue(openPrompt.hasFocus, system.debugDescription)
            remote.press(.select)
        }
        let detail = app.staticTexts["Fixture Top Shelf Movie verified synopsis"]
        XCTAssertTrue(detail.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(element("detail.play", in: app).wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertFalse(app.playerCloseControl.exists, app.debugDescription)
        let selected = try await receipt()
        XCTAssertEqual(Set(selected.details), [identifier])
        XCTAssertTrue(selected.playback.isEmpty)
        remote.press(.menu)
        XCTAssertTrue(detail.waitForNonExistence(timeout: 8), app.debugDescription)
    }

    @MainActor
    // The Flutter Top Shelf extension has separate Play and Display actions.
    func testAppleTVTopShelfPlayOpensOnlyTheExactAuthorizedJellyfinVideo() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_TV_TOP_SHELF_FIXTURE"],
              let baseURL = URL(string: address), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Run on the dedicated Apple TV simulator with the Jellyfin Top Shelf Play fixture.")
        }
        struct Receipt: Decodable {
            struct Event: Decodable, Equatable {
                let event: String
                let item: String
                let source: String
            }

            let links: [String]
            let details: [String]
            let playback: [Event]
            let streams: [String]
            let topShelfArtwork: [String]
            let invalid: [String]
        }
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let system = XCUIApplication(bundleIdentifier: "com.apple.PineBoard")
        let homeScreen = XCUIApplication(bundleIdentifier: "com.apple.HeadBoard")
        let coldID = "11111111111111111111111111111111"
        let warmID = "22222222222222222222222222222222"

        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: baseURL.appending(path: "fixture/title-link-state"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func until(_ condition: (Receipt) -> Bool) async throws -> Receipt {
            var snapshot = try await receipt()
            let deadline = ContinuousClock.now + .seconds(8)
            while !condition(snapshot), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                snapshot = try await receipt()
            }
            XCTAssertTrue(condition(snapshot), "Unexpected Jellyfin activity: \(snapshot.playback)")
            return snapshot
        }
        func acceptSystemOpen() {
            let open = system.buttons["Open"].firstMatch
            if open.waitForExistence(timeout: 2) {
                if !open.hasFocus { remote.press(.left) }
                XCTAssertTrue(open.hasFocus, system.debugDescription)
                remote.press(.select)
            }
        }
        func openLink(_ name: String) async throws {
            var request = URLRequest(url: baseURL.appending(path: "fixture/open/" + name))
            request.httpMethod = "POST"
            let (_, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            acceptSystemOpen()
        }
        func assertPlaying(_ item: String) async throws {
            XCTAssertTrue(app.playerCloseControl.waitForExistence(timeout: 12), app.debugDescription)
            let status = try await until { $0.playback.contains(.init(event: "start", item: item, source: "source-" + item)) }
            XCTAssertEqual(status.playback.last, .init(event: "start", item: item, source: "source-" + item))
            XCTAssertTrue(status.streams.contains(item))
        }
        func closePlayback(to title: String) {
            for _ in 0..<3 where app.playerCloseControl.exists { remote.press(.menu) }
            XCTAssertTrue(app.playerCloseControl.waitForNonExistence(timeout: 8), app.debugDescription)
            let detail = app.staticTexts[title + " verified synopsis"]
            XCTAssertTrue(detail.waitForExistence(timeout: 8), app.debugDescription)
            let play = element("detail.play", in: app)
            XCTAssertTrue(play.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
            remote.press(.menu)
            XCTAssertTrue(detail.waitForNonExistence(timeout: 8), app.debugDescription)
        }

        continueAfterFailure = false
        app.launch()
        XCTAssertTrue(element("Home", in: app).waitForExistence(timeout: 12), app.debugDescription)
        _ = try await until { $0.topShelfArtwork.contains(coldID) }
        remote.press(.menu)
        app.terminate()
        XCTAssertEqual(app.state, .notRunning)
        try await focusJellyfinTopShelfTile(on: homeScreen, remote: remote)
        let playAction = homeScreen.buttons["Play"].firstMatch
        XCTAssertTrue(playAction.waitForExistence(timeout: 8), homeScreen.debugDescription)
        for _ in 0..<3 where !playAction.hasFocus { remote.press(.left) }
        XCTAssertTrue(playAction.hasFocus, homeScreen.debugDescription)
        let actions = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        actions.name = "System Top Shelf Play and More Info actions"
        actions.lifetime = .keepAlways
        add(actions)
        remote.press(.select)
        acceptSystemOpen()
        try await assertPlaying(coldID)

        let active = try await receipt()
        try await openLink("play-while-playing")
        XCTAssertTrue(app.playerCloseControl.exists, app.debugDescription)
        let stillActive = try await receipt()
        XCTAssertEqual(stillActive.playback, active.playback)
        XCTAssertFalse(stillActive.details.contains(warmID))
        closePlayback(to: "Fixture Top Shelf Movie")

        try await openLink("play-warm")
        try await assertPlaying(warmID)
        closePlayback(to: "Fixture Warm Arrival")
        let accepted = try await until {
            $0.playback.contains(.init(event: "stop", item: warmID, source: "source-" + warmID))
        }
        XCTAssertEqual(accepted.playback, [coldID, warmID].flatMap { item in
            ["negotiate", "start", "stop"].map { Receipt.Event(event: $0, item: item, source: "source-" + item) }
        })

        for rejected in ["play-denied", "play-wrong-item", "play-other-viewer", "play-other-server",
                         "play-series", "play-missing-scope", "play-duplicate"] {
            try await openLink(rejected)
            XCTAssertFalse(app.playerCloseControl.exists, app.debugDescription)
        }
        let refused = try await receipt()
        XCTAssertEqual(refused.playback, accepted.playback)
        XCTAssertEqual(Set(refused.streams), [coldID, warmID])
        let refusedDetails = Array(refused.details.dropFirst(accepted.details.count))
        XCTAssertEqual(refusedDetails, ["3", "4", "6"].map { String(repeating: $0, count: 32) })
        XCTAssertTrue(refused.invalid.isEmpty, "\(refused.invalid)")
        XCTAssertEqual(refused.links, ["play-while-playing", "play-warm", "play-denied", "play-wrong-item",
                                       "play-other-viewer", "play-other-server", "play-series",
                                       "play-missing-scope", "play-duplicate"])
    }

    private func focusJellyfinTopShelfTile(on homeScreen: XCUIApplication, remote: XCUIRemote) async throws {
        let appIcon = homeScreen.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ OR label == %@", "org.moonfin.native.tv", "Moonfin"
        )).firstMatch
        XCTAssertTrue(appIcon.waitForExistence(timeout: 8), homeScreen.debugDescription)
        for _ in 0..<5 where !appIcon.hasFocus { remote.press(.right) }
        XCTAssertTrue(appIcon.hasFocus, homeScreen.debugDescription)
        let point = CGPoint(x: homeScreen.frame.midX, y: homeScreen.frame.height * 0.3)
        func hasFixtureArtwork() throws -> Bool {
            let color = try screenshotColor(in: homeScreen, at: point)
            return Int(color[1]) > Int(color[0]) + 60 && Int(color[1]) > Int(color[2]) + 15
        }
        for _ in 0..<20 where try !hasFixtureArtwork() { try await Task.sleep(for: .milliseconds(250)) }
        XCTAssertTrue(try hasFixtureArtwork(), "The Apple TV Home Screen should render the published green fixture artwork.")
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "Jellyfin title rendered by the system Top Shelf"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        remote.press(.up)
        try await Task.sleep(for: .milliseconds(750))
    }

    @MainActor
    // The Flutter Search D-pad tests keep an exact result focused when its group refreshes.
    func testAppleTVCatalogSearchBackRetainsTheExactJellyfinResult() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_TV_CATALOG_SEARCH_FIXTURE"],
              let baseURL = URL(string: address), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Run on the dedicated Apple TV simulator with the Jellyfin catalog Search fixture.")
        }
        struct Receipt: Decodable {
            struct Search: Decodable {
                let term: String
                let viewer: String
            }

            let searches: [Search]
            let details: [String]
            let invalid: [String]
        }
        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: baseURL.appending(path: "fixture/title-link-state"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let term = "arrival"
        let selectedTitle = "Fixture Warm Arrival"
        let field = searchAppleTVCatalog(term, in: app, remote: remote)

        let first = app.buttons["catalog.item.11111111111111111111111111111111"].firstMatch
        let selected = app.buttons["catalog.item.22222222222222222222222222222222"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(selected.exists, app.debugDescription)
        for _ in 0..<8 where !first.hasFocus && !selected.hasFocus { remote.press(.down) }
        if !selected.hasFocus { remote.press(.right) }
        XCTAssertTrue(selected.hasFocus, app.debugDescription)
        remote.press(.select)

        let detail = app.staticTexts[selectedTitle + " verified synopsis"]
        XCTAssertTrue(detail.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Fixture Cold Arrival verified synopsis"].exists)
        remote.press(.menu)
        XCTAssertTrue(detail.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(selected.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertEqual(field.value as? String, term)
        XCTAssertTrue(first.exists, app.debugDescription)

        let activity = try await receipt()
        XCTAssertTrue(activity.searches.contains { $0.term == term && $0.viewer == "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" })
        XCTAssertEqual(Set(activity.details), ["22222222222222222222222222222222"])
        XCTAssertTrue(activity.invalid.isEmpty, "\(activity.invalid)")

        remote.press(.left)
        XCTAssertTrue(first.hasFocus, app.debugDescription)
        remote.press(.select)
        let firstDetail = app.staticTexts["Fixture Cold Arrival verified synopsis"]
        XCTAssertTrue(firstDetail.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(firstDetail.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(first.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertEqual(field.value as? String, term)
        let repeated = try await receipt()
        XCTAssertEqual(Set(repeated.details.dropFirst(activity.details.count)), ["11111111111111111111111111111111"])
        XCTAssertTrue(repeated.invalid.isEmpty, "\(repeated.invalid)")
    }

    @MainActor
    private func openTVWarmArrivalDetails(_ app: XCUIApplication, remote: XCUIRemote) {
        let coldTitle = app.buttons["catalog.item.11111111111111111111111111111111"].firstMatch
        let movie = app.buttons["catalog.item." + "22222222222222222222222222222222"].firstMatch
        _ = searchAppleTVCatalog("arrival", in: app, remote: remote)
        XCTAssertTrue(movie.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<8 where !coldTitle.hasFocus && !movie.hasFocus { remote.press(.down) }
        if !movie.hasFocus { remote.press(.right) }
        XCTAssertTrue(movie.hasFocus, app.debugDescription)
        remote.press(.select)

        let synopsis = app.staticTexts["Fixture Warm Arrival verified synopsis"].firstMatch
        XCTAssertTrue(synopsis.waitForExistence(timeout: 10), app.debugDescription)
    }

    // Nouveau uses the exact server-scoped person ID and remembers the selected credit in its focus row.
    @MainActor
    func testAppleTVCastAndCrewOpensExactPersonAndRestoresCreditFocus() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_TV_CAST_CREDITS_FIXTURE"],
              let baseURL = URL(string: address), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Jellyfin Apple TV cast-credits fixture.")
        }
        struct Receipt: Decodable {
            let details: [String]
            let appearances: [String]
            let invalid: [String]
            let writes: [String]
        }
        func receipt() async throws -> Receipt {
            let (data, response) = try await URLSession.shared.data(from: baseURL.appending(path: "fixture/title-link-state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let titleID = "22222222222222222222222222222222"
        let firstID = "66666666666666666666666666666666"
        let selectedID = "99999999999999999999999999999999"
        openTVWarmArrivalDetails(app, remote: remote)
        let firstCredit = app.buttons["catalog.item." + firstID].firstMatch
        let selectedCredit = app.buttons["catalog.item." + selectedID].firstMatch
        for _ in 0..<12 where !firstCredit.hasFocus && !selectedCredit.hasFocus { remote.press(.down) }
        XCTAssertTrue(firstCredit.hasFocus || selectedCredit.hasFocus, app.debugDescription)
        if !selectedCredit.hasFocus { remote.press(.right) }
        XCTAssertTrue(selectedCredit.hasFocus, app.debugDescription)
        XCTAssertEqual(firstCredit.label, selectedCredit.label)
        let before = try await receipt()
        XCTAssertTrue(before.details.contains(titleID))
        XCTAssertFalse(before.details.contains(firstID) || before.details.contains(selectedID))
        remote.press(.select)

        let selectedBiography = app.staticTexts["Guest Navigator exact verified biography"].firstMatch
        XCTAssertTrue(selectedBiography.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Lead Navigator exact verified biography"].exists)
        let deadline = ContinuousClock.now + .seconds(6)
        var state = try await receipt()
        while !state.appearances.contains(selectedID) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(220))
            state = try await receipt()
        }
        XCTAssertEqual(Set(state.appearances), [selectedID])
        XCTAssertTrue(state.details.contains(selectedID))
        XCTAssertFalse(state.details.contains(firstID))

        remote.press(.menu)
        XCTAssertTrue(selectedBiography.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(selectedCredit.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertFalse(firstCredit.hasFocus)
        let returned = try await receipt()
        XCTAssertEqual(Set(returned.details), [titleID, selectedID])
        XCTAssertTrue(returned.invalid.isEmpty)
        XCTAssertTrue(returned.writes.isEmpty)
    }

    // Nouveau exposes directors in its own reachable Crew row regardless of the actor count.
    @MainActor
    func testAppleTVCastAndCrewReachesDirectorAfterThirtyActorCredits() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_TV_LONG_CAST_CREDITS_FIXTURE"],
              let baseURL = URL(string: address), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Jellyfin long cast-credits fixture.")
        }
        struct Receipt: Decodable {
            let details: [String]
            let invalid: [String]
        }
        func receipt() async throws -> Receipt {
            let (data, response) = try await URLSession.shared.data(from: baseURL.appending(path: "fixture/title-link-state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        openTVWarmArrivalDetails(app, remote: remote)
        let firstCredit = app.buttons["catalog.item.66666666666666666666666666666666"].firstMatch
        let thirtieth = app.buttons["catalog.item.0000000000000000000000000000007f"].firstMatch
        let directorID = "00000000000000000000000000000080"
        let director = app.buttons["catalog.item." + directorID].firstMatch
        for _ in 0..<12 where !firstCredit.hasFocus { remote.press(.down) }
        XCTAssertTrue(firstCredit.hasFocus, app.debugDescription)
        for _ in 0..<32 where !thirtieth.exists || !thirtieth.hasFocus { remote.press(.right) }
        XCTAssertTrue(thirtieth.exists && thirtieth.hasFocus, app.debugDescription)
        remote.press(.right)
        XCTAssertTrue(director.waitForExistence(timeout: 6),
                      "The authorized director must remain reachable after the first thirty actors.")
        XCTAssertTrue(director.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertEqual(director.label, "Fixture Final Director")
        remote.press(.select)
        let biography = app.staticTexts["Final Director exact verified biography"].firstMatch
        XCTAssertTrue(biography.waitForExistence(timeout: 10), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(biography.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(director.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        let state = try await receipt()
        XCTAssertEqual(Set(state.details), ["22222222222222222222222222222222", directorID])
        XCTAssertTrue(state.invalid.isEmpty)
    }

    @MainActor
    // Translates Flutter's search_late_people_test.dart actual-card focus check.
    func testAppleTVCatalogSearchKeepsFocusWhenJellyfinPeopleArriveLate() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_TV_LATE_PEOPLE_FIXTURE"],
              let baseURL = URL(string: address), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Run with the explicitly gated Jellyfin People fixture.")
        }
        struct Receipt: Decodable {
            let peopleRequests: [String]
            let peopleAnswers: [String]
            let details: [String]
            let invalid: [String]
        }
        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: baseURL.appending(path: "fixture/title-link-state"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func releasePeople(for term: String) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            var state = try await receipt()
            while !state.peopleRequests.contains(term), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(120))
                state = try await receipt()
            }
            XCTAssertTrue(state.peopleRequests.contains(term))
            XCTAssertFalse(state.peopleAnswers.contains(term))
            let url = baseURL.appending(path: "fixture/catalog-people/release").appending(queryItems: [
                URLQueryItem(name: "term", value: term)
            ])
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            let (_, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let first = app.buttons["catalog.item.11111111111111111111111111111111"].firstMatch
        let movie = app.buttons["catalog.item.22222222222222222222222222222222"].firstMatch
        let personID = "77777777777777777777777777777777"
        let person = app.buttons["catalog.item." + personID].firstMatch
        let folder = app.buttons["catalog.item.88888888888888888888888888888888"].firstMatch
        let peopleHeading = app.staticTexts["People"].firstMatch

        let movieTerm = "arrival"
        _ = searchAppleTVCatalog(movieTerm, in: app, remote: remote)
        XCTAssertTrue(movie.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<8 where !first.hasFocus && !movie.hasFocus { remote.press(.down) }
        if !movie.hasFocus { remote.press(.right) }
        XCTAssertTrue(movie.hasFocus, app.debugDescription)
        XCTAssertFalse(peopleHeading.exists, app.debugDescription)
        try await releasePeople(for: movieTerm)
        XCTAssertTrue(peopleHeading.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(movie.hasFocus, app.debugDescription)
        remote.press(.down)
        XCTAssertTrue(person.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        app.terminate()

        let folderTerm = "arrival cast"
        let field = searchAppleTVCatalog(folderTerm, in: app, remote: remote)
        XCTAssertTrue(app.staticTexts["Folders"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<8 where !first.hasFocus && !movie.hasFocus { remote.press(.down) }
        if !first.hasFocus { remote.press(.left) }
        XCTAssertTrue(first.hasFocus, app.debugDescription)
        remote.press(.down)
        XCTAssertTrue(folder.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertFalse(peopleHeading.exists, app.debugDescription)
        try await releasePeople(for: folderTerm)
        XCTAssertTrue(peopleHeading.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(folder.hasFocus, app.debugDescription)
        remote.press(.up)
        XCTAssertTrue(person.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        remote.press(.select)
        let biography = app.staticTexts["Fixture Arrival Performer verified biography"].firstMatch
        XCTAssertTrue(biography.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(biography.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(person.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertEqual(field.value as? String, folderTerm)
        let final = try await receipt()
        XCTAssertEqual(Set(final.details), [personID])
        XCTAssertEqual(Set(final.peopleAnswers), [movieTerm, folderTerm])
        XCTAssertTrue(final.invalid.isEmpty, "\(final.invalid)")
    }

    @MainActor
    func testAppleTVCatalogSearchRecallsAndClearsNativeRecentSuggestionsForTheActiveViewer() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_TV_RECENT_SEARCH_FIXTURE"],
              let baseURL = URL(string: address), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Jellyfin keyboard history fixture.")
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let recent = "arrival"
        let otherRecent = "other viewer history"
        let historyHeading = app.staticTexts["Recent Searches"].firstMatch
        let clear = app.buttons["Clear Recent Searches"].firstMatch
        let clearRow = app.cells["Clear Recent Searches"].firstMatch

        struct Receipt: Decodable {
            struct Search: Decodable {
                let term: String
                let viewer: String
            }

            let searches: [Search]
            let invalid: [String]
        }
        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: baseURL.appending(path: "fixture/title-link-state"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func keyboardChoices(_ term: String) -> [XCUIElement] {
            let bodyStart = historyHeading.exists ? historyHeading.frame.minY : app.frame.maxY
            return app.buttons.matching(NSPredicate(format: "label ==[c] %@", term))
                .allElementsBoundByIndex.filter { !$0.frame.isEmpty && $0.frame.midY < bodyStart }
        }

        _ = searchAppleTVCatalog("", in: app, remote: remote)
        XCTAssertTrue(historyHeading.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons[recent].exists, app.debugDescription)
        XCTAssertFalse(keyboardChoices(recent).isEmpty, app.debugDescription)
        XCTAssertTrue(keyboardChoices(otherRecent).isEmpty, app.debugDescription)
        for _ in 0..<7 where !keyboardChoices(recent).contains(where: \.hasFocus) { remote.press(.down) }
        XCTAssertTrue(keyboardChoices(recent).contains(where: \.hasFocus), app.debugDescription)
        remote.press(.select)
        let movie = app.buttons["catalog.item.22222222222222222222222222222222"].firstMatch
        XCTAssertTrue(movie.waitForExistence(timeout: 10), app.debugDescription)
        let recalled = try await receipt()
        XCTAssertTrue(recalled.searches.contains { $0.term == recent && $0.viewer == String(repeating: "a", count: 32) })

        app.terminate()
        _ = searchAppleTVCatalog("arr", in: app, remote: remote)
        XCTAssertTrue(app.descendants(matching: .any)["catalog.search.empty"].firstMatch.waitForExistence(timeout: 8),
                      app.debugDescription)
        XCTAssertTrue(keyboardChoices(recent).isEmpty, app.debugDescription)

        app.terminate()
        _ = searchAppleTVCatalog("", in: app, remote: remote)
        XCTAssertTrue(clear.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<8 where !clear.hasFocus && !(clearRow.exists && clearRow.hasFocus) { remote.press(.down) }
        XCTAssertTrue(clear.hasFocus || (clearRow.exists && clearRow.hasFocus), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Search Your Libraries"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(keyboardChoices(recent).isEmpty, app.debugDescription)

        app.terminate()
        app.launchArguments = ["-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", "jellyfin|\(baseURL.absoluteString)|" + String(repeating: "b", count: 32)]
        _ = searchAppleTVCatalog("", in: app, remote: remote)
        XCTAssertTrue(historyHeading.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(keyboardChoices(otherRecent).isEmpty, app.debugDescription)
        XCTAssertTrue(keyboardChoices(recent).isEmpty, app.debugDescription)
        let final = try await receipt()
        XCTAssertTrue(final.invalid.isEmpty, "\(final.invalid)")
    }

    @MainActor
    func testAppleTVCatalogSearchCompletesOnlyCurrentAuthorizedJellyfinSuggestions() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_TV_TYPED_SEARCH_FIXTURE"],
              let baseURL = URL(string: address), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Jellyfin autocomplete fixture.")
        }

        struct Receipt: Decodable {
            struct Event: Decodable {
                let term: String
                let viewer: String
                let parent: String?
            }

            let searches: [Event]
            let suggestionRequests: [Event]
            let suggestionAnswers: [Event]
            let invalid: [String]
        }

        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: baseURL.appending(path: "fixture/title-link-state"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func until(_ condition: (Receipt) -> Bool) async throws -> Receipt {
            var state = try await receipt()
            let deadline = ContinuousClock.now + .seconds(8)
            while !condition(state), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(120))
                state = try await receipt()
            }
            XCTAssertTrue(condition(state), "Unexpected Jellyfin autocomplete receipt: \(state)")
            return state
        }

        func release(_ term: String, for viewer: String) async throws {
            let url = baseURL.appending(path: "fixture/catalog-suggestions/release").appending(queryItems: [
                URLQueryItem(name: "viewer", value: viewer), URLQueryItem(name: "term", value: term)
            ])
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            let (_, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let viewer = String(repeating: "a", count: 32)
        let otherViewer = String(repeating: "b", count: 32)
        let completion = app.buttons["Orbital Adventure"].firstMatch
        let completionCell = app.cells["Orbital Adventure, Suggestion"].firstMatch
        let enteredTermCell = app.cells["orb, Suggestion"].firstMatch
        let performerCell = app.cells["Orbital Performer, Suggestion"].firstMatch
        let delayed = app.buttons["Arrival Stale Completion"].firstMatch
        let ordinary = app.buttons["Fixture Ordinary Titles"].firstMatch
        let field = searchAppleTVCatalog("orb", in: app, remote: remote)
        XCTAssertTrue(ordinary.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(completion.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label ==[c] %@", "Orbital Adventure")).count, 1)
        XCTAssertFalse(app.buttons["Orbital Song"].exists, app.debugDescription)

        let deletePrefix = String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3)
        field.typeText(deletePrefix + "arr")
        let pending = try await until { $0.suggestionRequests.contains { $0.term == "arr" && $0.viewer == viewer } }
        XCTAssertFalse(pending.suggestionAnswers.contains { $0.term == "arr" })
        XCTAssertFalse(completion.exists, app.debugDescription)
        field.typeText(deletePrefix + "orb")
        XCTAssertTrue(completion.waitForExistence(timeout: 8), app.debugDescription)
        try await release("arr", for: viewer)
        _ = try await until { $0.suggestionAnswers.contains { $0.term == "arr" && $0.viewer == viewer } }
        XCTAssertTrue(completion.exists, app.debugDescription)
        XCTAssertFalse(delayed.exists, app.debugDescription)
        func focused(_ cell: XCUIElement) -> Bool {
            cell.exists && (cell.hasFocus || cell.buttons.allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        for _ in 0..<5 where ![enteredTermCell, completionCell, performerCell].contains(where: focused) {
            remote.press(ordinary.hasFocus ? .up : .down)
        }
        if focused(enteredTermCell) { remote.press(.right) }
        if focused(performerCell) { remote.press(.left) }
        XCTAssertTrue(focused(completionCell), app.debugDescription)
        remote.press(.select)
        let completedTitle = app.buttons["catalog.item." + String(repeating: "9", count: 31) + "1"].firstMatch
        XCTAssertTrue(completedTitle.waitForExistence(timeout: 10), app.debugDescription)
        _ = try await until { $0.searches.contains { $0.term == "Orbital Adventure" && $0.viewer == viewer } }

        app.terminate()
        _ = searchAppleTVCatalog("mon", in: app, remote: remote)
        let oldViewer = try await until { $0.suggestionRequests.contains { $0.term == "mon" && $0.viewer == viewer } }
        XCTAssertFalse(oldViewer.suggestionAnswers.contains { $0.term == "mon" && $0.viewer == viewer })
        switchAppleTVCatalogViewer(to: "Other Viewer", in: app, remote: remote)
        _ = searchAppleTVCatalog("mon", in: app, remote: remote, launch: false)
        let otherCompletion = app.buttons["Other Viewer Monitor"].firstMatch
        XCTAssertTrue(otherCompletion.waitForExistence(timeout: 8), app.debugDescription)
        try await release("mon", for: viewer)
        let final = try await until { $0.suggestionAnswers.contains { $0.term == "mon" && $0.viewer == viewer } }
        XCTAssertFalse(app.buttons["Primary Viewer Monitor"].exists, app.debugDescription)
        XCTAssertTrue(otherCompletion.exists, app.debugDescription)
        XCTAssertTrue(final.suggestionRequests.contains { $0.term == "mon" && $0.viewer == otherViewer })
        XCTAssertTrue(final.suggestionRequests.allSatisfy { $0.parent == nil })
        XCTAssertTrue(final.invalid.isEmpty, "\(final.invalid)")
    }

    @MainActor
    private func switchAppleTVCatalogViewer(to name: String, in app: XCUIApplication, remote: XCUIRemote) {
        let search = app.tabBars.buttons["Search"].firstMatch
        let settings = app.tabBars.buttons["Settings"].firstMatch
        for _ in 0..<8 where !search.hasFocus && !settings.hasFocus { remote.press(.up) }
        if !settings.hasFocus { remote.press(.left) }
        XCTAssertTrue(settings.hasFocus, app.debugDescription)
        let switchAccount = app.buttons["Switch or Add Account"].firstMatch
        if !switchAccount.waitForExistence(timeout: 2) { remote.press(.select) }
        XCTAssertTrue(switchAccount.waitForExistence(timeout: 8), app.debugDescription)
        let accountRow = app.cells["Switch or Add Account"].firstMatch
        for _ in 0..<8 where !switchAccount.hasFocus && !(accountRow.exists && accountRow.hasFocus) {
            remote.press(.down)
        }
        XCTAssertTrue(switchAccount.hasFocus || (accountRow.exists && accountRow.hasFocus), app.debugDescription)
        remote.press(.select)
        let profilePredicate = NSPredicate(format: "label CONTAINS %@", name)
        let profile = app.buttons.matching(profilePredicate).firstMatch
        let profileRow = app.cells.matching(profilePredicate).firstMatch
        XCTAssertTrue(profile.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<6 where !profile.hasFocus && !(profileRow.exists && profileRow.hasFocus) { remote.press(.down) }
        XCTAssertTrue(profile.hasFocus || (profileRow.exists && profileRow.hasFocus), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(profile.waitForNonExistence(timeout: 8), app.debugDescription)
    }

    @MainActor
    // Translates Flutter's audiobook_siblings_test.dart and the exact file-entry Details route.
    func testAppleTVJellyfinAudiobookContinuesOnlyThroughItsAuthorizedSiblingFiles() async throws {
        guard let value = ProcessInfo.processInfo.environment["MOONFIN_TV_JELLYFIN_AUDIOBOOK_SIBLINGS_FIXTURE"],
              let baseURL = URL(string: value), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Run on the dedicated Apple TV simulator with the stock Jellyfin sibling fixture.")
        }
        struct Receipt: Decodable {
            struct Book: Decodable {
                let parent: String
                let ordered: [String]
                let prior: String
                let otherAlbum: String
                let otherBook: String
                let restricted: String
                let episode: String
                let viewer: String
                let chapterTicks: Int64
            }
            struct Lookup: Decodable {
                let viewer: String?
                let parent: String
                let types: String
            }
            struct Event: Decodable {
                let event: String
                let item: String
                let session: String?
                let source: String?
                let viewer: String?
                let position: Int64?
                let status: Int?
            }
            let book: Book
            let lookups: [Lookup]
            let transport: [Event]
        }
        func receipt() async throws -> Receipt {
            let (data, response) = try await URLSession.shared.data(from: baseURL.appending(path: "fixture/state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func waitForReceipt(seconds: Int64, where predicate: (Receipt) -> Bool) async throws -> Receipt {
            var current = try await receipt()
            let deadline = ContinuousClock.now + .seconds(seconds)
            while !predicate(current), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                current = try await receipt()
            }
            return current
        }

        continueAfterFailure = false
        let expected = try await receipt().book
        let first = try XCTUnwrap(expected.ordered.first)
        XCTAssertEqual(expected.ordered.count, 3)
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        _ = searchAppleTVCatalog("Larkspur Part Two", in: app, remote: remote)
        let result = element("catalog.item.\(first)", in: app)
        XCTAssertTrue(result.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<9 where !result.hasFocus { remote.press(.down) }
        XCTAssertTrue(result.hasFocus, app.debugDescription)
        remote.press(.select)
        let opening = app.buttons["Opening File"].firstMatch
        let chosenChapter = app.buttons["The Chosen Chapter"].firstMatch
        XCTAssertTrue(chosenChapter.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<9 where !opening.hasFocus && !chosenChapter.hasFocus { remote.press(.down) }
        if opening.hasFocus { remote.press(.right) }
        XCTAssertTrue(chosenChapter.hasFocus, app.debugDescription)
        remote.press(.select)
        let title = app.staticTexts["playback.audio.title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(title.label, "Larkspur Part Two")
        let active = try await waitForReceipt(seconds: 12) { $0.transport.contains { $0.event == "start" } }
        let initial = try XCTUnwrap(active.transport.first(where: { $0.event == "start" }))
        XCTAssertEqual(initial.item, first)
        XCTAssertEqual(initial.position, expected.chapterTicks)
        XCTAssertEqual(initial.viewer, expected.viewer)

        let rejectsStop = ProcessInfo.processInfo.environment["MOONFIN_TV_JELLYFIN_AUDIOBOOK_SIBLINGS_REJECT_STOP"] == "1"
        if rejectsStop {
            let rejected = try await waitForReceipt(seconds: 20) { $0.transport.contains { $0.event == "stopRejected" } }
            XCTAssertEqual(rejected.transport.map(\.event), ["negotiate", "start", "stopRequested", "stopRejected"])
            XCTAssertTrue(app.staticTexts["Jellyfin couldn’t confirm that the previous audiobook file stopped."].firstMatch
                .waitForExistence(timeout: 8), app.debugDescription)
            let final = try await receipt()
            XCTAssertTrue(final.transport.allSatisfy { $0.item == first && $0.viewer == expected.viewer })
            XCTAssertEqual(final.transport.filter { $0.event == "start" }.count, 1)
        } else {
            let complete = try await waitForReceipt(seconds: 40) { $0.transport.filter { $0.event == "stop" }.count == 3 }
            XCTAssertEqual(complete.lookups.count, 1, "Load only the exact leaf’s parent for the signed-in viewer.")
            let lookup = try XCTUnwrap(complete.lookups.first)
            XCTAssertEqual(lookup.parent, expected.parent)
            XCTAssertEqual(lookup.viewer, expected.viewer)
            XCTAssertEqual(Set(lookup.types.split(separator: ",")), Set(["Audio", "AudioBook"]))
            XCTAssertEqual(complete.transport.map(\.item), expected.ordered.flatMap { Array(repeating: $0, count: 4) })
            XCTAssertEqual(complete.transport.map(\.event), expected.ordered.flatMap { _ in ["negotiate", "start", "stopRequested", "stop"] })
            XCTAssertTrue(complete.transport.allSatisfy { $0.viewer == expected.viewer })
            let forbidden = [expected.prior, expected.otherAlbum, expected.otherBook, expected.restricted, expected.episode]
            XCTAssertTrue(complete.transport.allSatisfy { !forbidden.contains($0.item) })
            let starts = complete.transport.filter { $0.event == "start" }
            let stops = complete.transport.filter { $0.event == "stop" }
            XCTAssertEqual(Set(starts.compactMap(\.session)).count, 3)
            XCTAssertEqual(starts.compactMap(\.session), stops.compactMap(\.session))
            XCTAssertEqual(starts.compactMap(\.source), stops.compactMap(\.source))
            XCTAssertTrue((starts + stops).allSatisfy { (200..<300).contains($0.status ?? 0) })
            XCTAssertEqual(starts.dropFirst().compactMap(\.position), [0, 0])
        }
    }

    @MainActor
    // Flutter chapter_transport_test.dart and the audiobook D-pad chapter handlers preserve the current file.
    func testAppleTVJellyfinAudiobookInlineChapterActionsSeekTheExactPlayingFile() async throws {
        guard let value = ProcessInfo.processInfo.environment["MOONFIN_TV_JELLYFIN_AUDIOBOOK_SIBLINGS_FIXTURE"],
              let baseURL = URL(string: value), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Run with the stock Jellyfin Book fixture and --inline-chapters.")
        }
        struct Receipt: Decodable {
            struct Book: Decodable {
                let ordered: [String]
                let chapterStarts: [Int64]
                let viewer: String
            }
            struct Event: Decodable {
                let event: String
                let item: String
                let source: String?
                let session: String?
                let viewer: String?
                let position: Int64?
                let status: Int?
            }
            let book: Book
            let transport: [Event]
        }
        func receipt() async throws -> Receipt {
            let (data, response) = try await URLSession.shared.data(from: baseURL.appending(path: "fixture/state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func waitForReceipt(seconds: Int64 = 8, where predicate: (Receipt) -> Bool) async throws -> Receipt {
            var current = try await receipt()
            let deadline = ContinuousClock.now + .seconds(seconds)
            while !predicate(current), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
                current = try await receipt()
            }
            return current
        }

        continueAfterFailure = false
        let book = try await receipt().book
        XCTAssertEqual(book.chapterStarts, [0, 120_000_000, 260_000_000])
        let item = try XCTUnwrap(book.ordered.first)
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        _ = searchAppleTVCatalog("Larkspur Part Two", in: app, remote: remote)
        let result = element("catalog.item.\(item)", in: app)
        XCTAssertTrue(result.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<9 where !result.hasFocus { remote.press(.down) }
        XCTAssertTrue(result.hasFocus, app.debugDescription)
        remote.press(.select)
        let firstChapter = app.buttons["Opening File"].firstMatch
        let chosen = app.buttons["The Chosen Chapter"].firstMatch
        XCTAssertTrue(chosen.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<9 where !firstChapter.hasFocus && !chosen.hasFocus { remote.press(.down) }
        if firstChapter.hasFocus { remote.press(.right) }
        XCTAssertTrue(chosen.hasFocus, app.debugDescription)
        remote.press(.select)

        let title = app.staticTexts["playback.audio.title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(title.label, "Larkspur Part Two")
        let current = app.staticTexts["playback.audio.chapter.current"].firstMatch
        XCTAssertTrue(current.wait(for: \.label, toEqual: "The Chosen Chapter", timeout: 6), app.debugDescription)
        let started = try await waitForReceipt { $0.transport.contains { $0.event == "start" } }
        let initial = try XCTUnwrap(started.transport.first { $0.event == "start" })
        XCTAssertEqual(initial.item, item)
        XCTAssertEqual(initial.viewer, book.viewer)
        XCTAssertEqual(initial.position, book.chapterStarts[1])
        XCTAssertEqual(initial.status, 204)

        let previous = "playback.audio.chapter.previous"
        let next = "playback.audio.chapter.next"
        func focused(_ id: String) -> Bool {
            let button = app.buttons[id].firstMatch
            let row = app.cells.containing(.button, identifier: id).firstMatch
            return button.hasFocus || row.hasFocus
        }
        for _ in 0..<5 where !focused(previous) && !focused(next) { remote.press(.down) }
        for _ in 0..<4 where !focused(previous) && !focused(next) { remote.press(.right) }
        for _ in 0..<5 where !focused(previous) && !focused(next) { remote.press(.down) }
        if focused(previous) {
            remote.press(.right)
            if focused(previous) { remote.press(.down) }
        }
        XCTAssertTrue(focused(next), "Focus the inline Next Chapter button with the Siri Remote. \(app.debugDescription)")

        func selectChapter(at ticks: Int64, after events: Int) async throws -> Receipt {
            remote.press(.select)
            let changed = try await waitForReceipt { value in
                value.transport.dropFirst(events).contains { $0.event == "progress" && $0.position == ticks }
            }
            let target = try XCTUnwrap(changed.transport.dropFirst(events).first {
                $0.event == "progress" && $0.position == ticks
            }, "Select must seek the focused chapter action to \(ticks) exact source ticks.")
            XCTAssertEqual(target.item, item)
            XCTAssertEqual(target.viewer, book.viewer)
            XCTAssertEqual(target.session, initial.session)
            XCTAssertEqual(target.source, initial.source)
            XCTAssertEqual(target.status, 204)
            XCTAssertFalse(changed.transport.contains { $0.event == "stop" })
            return changed
        }

        let nextChapter = try await selectChapter(at: book.chapterStarts[2], after: started.transport.count)
        XCTAssertTrue(current.wait(for: \.label, toEqual: "The Final Chapter", timeout: 6), app.debugDescription)
        let advanced = try await waitForReceipt(seconds: 18) { value in
            value.transport.dropFirst(nextChapter.transport.count).contains {
                $0.event == "progress" && ($0.position ?? 0) > book.chapterStarts[2] + 30_000_000
            }
        }
        XCTAssertTrue(advanced.transport.dropFirst(nextChapter.transport.count).contains {
            $0.event == "progress" && ($0.position ?? 0) > book.chapterStarts[2] + 30_000_000
        })

        for _ in 0..<4 where !focused(previous) { remote.press(.up) }
        for _ in 0..<4 where !focused(previous) { remote.press(.left) }
        for _ in 0..<4 where !focused(previous) { remote.press(.down) }
        XCTAssertTrue(focused(previous), app.debugDescription)
        let restarted = try await selectChapter(at: book.chapterStarts[2], after: advanced.transport.count)
        _ = try await selectChapter(at: book.chapterStarts[1], after: restarted.transport.count)
        XCTAssertTrue(current.wait(for: \.label, toEqual: "The Chosen Chapter", timeout: 6), app.debugDescription)

        remote.press(.menu)
        XCTAssertTrue(title.waitForNonExistence(timeout: 8), app.debugDescription)
        let closed = try await waitForReceipt { $0.transport.contains { $0.event == "stop" } }
        XCTAssertEqual(closed.transport.filter { $0.event == "start" }.map(\.item), [item])
        let stops = closed.transport.filter { $0.event == "stop" }
        XCTAssertEqual(stops.map(\.item), [item])
        XCTAssertEqual(stops.first?.source, initial.source)
        XCTAssertEqual(stops.first?.session, initial.session)
        XCTAssertEqual(stops.first?.status, 204)
        XCTAssertTrue(closed.transport.allSatisfy { $0.item == item && $0.viewer == book.viewer })
    }

    @MainActor
    // Flutter's last chapter Next deliberately selects the following queue file.
    func testAppleTVJellyfinAudiobookTerminalNextWaitsForTheSelectedFilesAcceptedStop() async throws {
        try await verifyAppleTVJellyfinAudiobookNextFile(chapterless: false)
    }

    @MainActor
    // Flutter playback_manager.dart advances the queue when the current file has no chapters.
    func testAppleTVJellyfinChapterlessAudiobookNextFileWaitsForTheSelectedFilesAcceptedStop() async throws {
        try await verifyAppleTVJellyfinAudiobookNextFile(chapterless: true)
    }

    @MainActor
    private func verifyAppleTVJellyfinAudiobookNextFile(chapterless: Bool) async throws {
        guard let value = ProcessInfo.processInfo.environment["MOONFIN_TV_JELLYFIN_AUDIOBOOK_SIBLINGS_FIXTURE"],
              let baseURL = URL(string: value), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Run with the stock Jellyfin audiobook terminal Next fixture.")
        }
        struct Receipt: Decodable {
            struct Book: Decodable {
                let ordered: [String]
                let parent: String
                let viewer: String
                let chapterStarts: [Int64]
                let authorizedSiblingCount: Int?
            }
            struct Lookup: Decodable {
                let parent: String
                let viewer: String?
                let authorizedSiblingCount: Int?
            }
            struct Event: Decodable {
                let event: String
                let item: String
                let viewer: String?
                let source: String?
                let session: String?
                let position: Int64?
                let paused: Bool?
                let status: Int?
            }
            let book: Book
            let lookups: [Lookup]
            let transport: [Event]
        }
        func receipt() async throws -> Receipt {
            let (data, response) = try await URLSession.shared.data(from: baseURL.appending(path: "fixture/state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func waitForReceipt(seconds: Int64 = 12, where predicate: (Receipt) -> Bool) async throws -> Receipt {
            var current = try await receipt()
            let deadline = ContinuousClock.now + .seconds(seconds)
            while !predicate(current), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
                current = try await receipt()
            }
            return current
        }

        func releaseFixtureHold(_ path: String) async throws {
            var release = URLRequest(url: baseURL.appending(path: "fixture/\(path)"))
            release.httpMethod = "POST"
            release.setValue(path, forHTTPHeaderField: "X-Moonfin-Fixture")
            let (_, response) = try await URLSession.shared.data(for: release)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        }

        continueAfterFailure = false
        let book = try await receipt().book
        XCTAssertEqual(book.chapterStarts, chapterless ? [] : [0, 120_000_000, 260_000_000])
        let startPosition = chapterless ? 0 : book.chapterStarts[2]
        XCTAssertEqual(book.ordered.count, 3)
        let item = book.ordered[0]
        let successor = book.ordered[1]
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        if chapterless {
            startAppleTVFixtureAudio("Larkspur Part Two", item: item, in: app, remote: remote)
        } else {
            _ = searchAppleTVCatalog("Larkspur Part Two", in: app, remote: remote)
            let result = element("catalog.item.\(item)", in: app)
            XCTAssertTrue(result.waitForExistence(timeout: 12), app.debugDescription)
            for _ in 0..<9 where !result.hasFocus { remote.press(.down) }
            XCTAssertTrue(result.hasFocus, app.debugDescription)
            remote.press(.select)
            let opening = app.buttons["Opening File"].firstMatch
            let middle = app.buttons["The Chosen Chapter"].firstMatch
            let last = app.buttons["The Final Chapter"].firstMatch
            XCTAssertTrue(last.waitForExistence(timeout: 10), app.debugDescription)
            for _ in 0..<9 where !opening.hasFocus && !middle.hasFocus && !last.hasFocus { remote.press(.down) }
            for _ in 0..<2 where !last.hasFocus { remote.press(.right) }
            XCTAssertTrue(last.hasFocus, app.debugDescription)
            remote.press(.select)

        }

        let title = app.staticTexts["playback.audio.title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(title.label, "Larkspur Part Two")
        let chapter = app.staticTexts["playback.audio.chapter.current"].firstMatch
        if chapterless {
            XCTAssertFalse(chapter.exists)
        } else {
            XCTAssertTrue(chapter.wait(for: \.label, toEqual: "The Final Chapter", timeout: 6), app.debugDescription)
        }
        let started = try await waitForReceipt { $0.transport.contains { $0.event == "start" } && !$0.lookups.isEmpty }
        let initial = try XCTUnwrap(started.transport.first { $0.event == "start" })
        XCTAssertEqual(initial.item, item)
        XCTAssertEqual(initial.viewer, book.viewer)
        XCTAssertEqual(initial.position, startPosition)
        XCTAssertEqual(initial.status, 204)
        XCTAssertNotNil(initial.source)
        XCTAssertNotNil(initial.session)
        XCTAssertEqual(started.lookups.map(\.parent), [book.parent])
        XCTAssertEqual(started.lookups.map(\.viewer), [book.viewer])
        XCTAssertFalse(started.transport.contains { $0.item == successor })

        let previous = "playback.audio.chapter.previous"
        let next = chapterless ? "playback.audiobook.file.next" : "playback.audio.chapter.next"
        func focused(_ id: String) -> Bool {
            let button = app.buttons[id].firstMatch
            let cell = app.cells.containing(.button, identifier: id).firstMatch
            return (button.exists && button.hasFocus) || (cell.exists && cell.hasFocus)
        }
        let nextButton = app.buttons[next].firstMatch
        if chapterless {
            XCTAssertFalse(nextButton.exists)
            XCTAssertFalse(app.buttons["playback.audiobook.finish"].exists)
            XCTAssertNil(started.lookups.first?.authorizedSiblingCount)
            try await releaseFixtureHold("release-siblings")
            let verified = try await waitForReceipt { $0.lookups.first?.authorizedSiblingCount != nil }
            XCTAssertEqual(verified.lookups.first?.authorizedSiblingCount, try XCTUnwrap(book.authorizedSiblingCount))
            XCTAssertEqual(verified.lookups.map(\.viewer), [book.viewer])
            XCTAssertFalse(verified.transport.contains { $0.item != item || $0.event == "stopRequested" })
        }
        XCTAssertTrue(nextButton.wait(for: \.isEnabled, toEqual: true, timeout: 8),
                      "Next should be available for a verified audiobook sibling file. \(app.debugDescription)")
        if chapterless {
            XCTAssertEqual(nextButton.label, "Next File")
            XCTAssertFalse(app.buttons["playback.audiobook.finish"].exists)
            XCTAssertFalse(app.buttons["playback.audio.chapter.next"].exists)
        }
        for _ in 0..<8 where !focused(next) && (chapterless || !focused(previous)) { remote.press(.down) }
        if !chapterless && focused(previous) { remote.press(.down) }
        XCTAssertTrue(focused(next), app.debugDescription)
        remote.press(.select)

        let rejectsStop = ProcessInfo.processInfo.environment["MOONFIN_TV_JELLYFIN_AUDIOBOOK_SIBLINGS_REJECT_STOP"] == "1"
        let waiting = try await waitForReceipt { $0.transport.contains { $0.event == "stopRequested" } }
        let request = try XCTUnwrap(waiting.transport.first { $0.event == "stopRequested" })
        XCTAssertEqual(request.item, item)
        XCTAssertEqual(request.session, initial.session)
        XCTAssertGreaterThanOrEqual(request.position ?? -1, startPosition)
        XCTAssertLessThan(request.position ?? 0, 750_000_000)
        XCTAssertFalse(waiting.transport.contains { $0.item == successor || $0.event == "stop" })

        if rejectsStop {
            let refused = try await waitForReceipt { $0.transport.contains { $0.event == "stopRejected" } }
            XCTAssertEqual(refused.transport.filter { $0.event == "stopRejected" }.map(\.item), [item])
            let failure = app.staticTexts["playback.audiobook.next.stop-rejected"].firstMatch
            XCTAssertTrue(failure.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(failure.label, "Jellyfin couldn’t confirm that the previous audiobook file stopped.")
            XCTAssertTrue(focused(next), app.debugDescription)
            XCTAssertEqual(title.label, "Larkspur Part Two")
            let continued = try await waitForReceipt { value in
                value.transport.dropFirst(refused.transport.count).contains {
                    $0.event == "progress" && $0.item == item && $0.session == initial.session
                        && $0.source == initial.source && $0.paused == false && ($0.position ?? 0) > (request.position ?? 0)
                }
            }
            XCTAssertTrue(continued.transport.dropFirst(refused.transport.count).contains {
                $0.event == "progress" && $0.item == item && $0.session == initial.session
                    && $0.source == initial.source && $0.paused == false && ($0.position ?? 0) > (request.position ?? 0)
            })
            XCTAssertEqual(continued.transport.filter { $0.event == "negotiate" || $0.event == "start" }.map(\.item), [item, item])
            XCTAssertFalse(continued.transport.contains { $0.event == "stop" || $0.item == successor })
            remote.press(.select)
            let retried = try await waitForReceipt { $0.transport.filter { $0.event == "stopRejected" }.count == 2 }
            XCTAssertEqual(retried.transport.filter { $0.event == "stopRejected" }.map(\.item), [item, item])
            XCTAssertFalse(retried.transport.contains { $0.event == "stop" || $0.item == successor })
        } else {
            try await Task.sleep(for: .milliseconds(500))
            let held = try await receipt()
            XCTAssertEqual(held.transport.filter { $0.event == "stopRequested" }.map(\.item), [item])
            XCTAssertFalse(held.transport.contains { $0.item != item || $0.event == "stop" })
            XCTAssertEqual(title.label, "Larkspur Part Two")
            try await releaseFixtureHold("release-inline-stop")

            let changed = try await waitForReceipt { value in
                value.transport.contains { $0.event == "start" && $0.item == successor }
            }
            let handoff = changed.transport.filter { ["negotiate", "start", "stopRequested", "stop"].contains($0.event) }
            XCTAssertEqual(handoff.map(\.event), ["negotiate", "start", "stopRequested", "stop", "negotiate", "start"])
            XCTAssertEqual(handoff.map(\.item), [item, item, item, item, successor, successor])
            let stop = try XCTUnwrap(handoff.first { $0.event == "stop" })
            XCTAssertEqual(stop.source, initial.source)
            XCTAssertEqual(stop.session, initial.session)
            XCTAssertEqual(stop.status, 204)
            let nextStart = try XCTUnwrap(handoff.last)
            XCTAssertEqual(nextStart.viewer, book.viewer)
            XCTAssertNotEqual(nextStart.session, initial.session)
            XCTAssertNotEqual(nextStart.source, initial.source)
            XCTAssertEqual(nextStart.position, 0)
            XCTAssertEqual(nextStart.status, 204)
            XCTAssertTrue(title.wait(for: \.label, toEqual: "Larkspur Zulu Part Three", timeout: 5), app.debugDescription)
            remote.press(.menu)
            XCTAssertTrue(title.waitForNonExistence(timeout: 6), app.debugDescription)
            let exited = try await waitForReceipt { $0.transport.contains { $0.event == "stop" && $0.item == successor } }
            XCTAssertEqual(exited.transport.filter { $0.event == "stop" }.map(\.item), [item, successor])
            XCTAssertTrue(exited.transport.allSatisfy { $0.viewer == book.viewer && [item, successor].contains($0.item) })
        }
    }

    @MainActor
    // Flutter chapter_transport_test.dart seeks a lone audiobook to its duration and lets it finish.
    func testAppleTVJellyfinLoneAudiobookFinalNextFinishesTheCurrentFile() async throws {
        guard let value = ProcessInfo.processInfo.environment["MOONFIN_TV_JELLYFIN_AUDIOBOOK_SIBLINGS_FIXTURE"],
              let baseURL = URL(string: value), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Run with the stock Jellyfin audiobook fixture and --inline-chapters --lone-file.")
        }
        struct Receipt: Decodable {
            struct Book: Decodable {
                let ordered: [String]
                let parent: String
                let viewer: String
                let chapterStarts: [Int64]
                let runtimeTicks: Int64
            }
            struct Lookup: Decodable {
                let parent: String
                let viewer: String?
            }
            struct Event: Decodable {
                let event: String
                let item: String
                let viewer: String?
                let source: String?
                let session: String?
                let position: Int64?
                let status: Int?
            }
            let book: Book
            let lookups: [Lookup]
            let transport: [Event]
        }
        func receipt() async throws -> Receipt {
            let (data, response) = try await URLSession.shared.data(from: baseURL.appending(path: "fixture/state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func waitForReceipt(where predicate: (Receipt) -> Bool) async throws -> Receipt {
            var current = try await receipt()
            let deadline = ContinuousClock.now + .seconds(10)
            while !predicate(current), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
                current = try await receipt()
            }
            return current
        }

        continueAfterFailure = false
        let book = try await receipt().book
        XCTAssertEqual(book.ordered.count, 1)
        XCTAssertEqual(book.chapterStarts, [0, 120_000_000, 260_000_000])
        let item = try XCTUnwrap(book.ordered.first)
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        _ = searchAppleTVCatalog("Larkspur Part Two", in: app, remote: remote)
        let result = element("catalog.item.\(item)", in: app)
        XCTAssertTrue(result.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<9 where !result.hasFocus { remote.press(.down) }
        XCTAssertTrue(result.hasFocus, app.debugDescription)
        remote.press(.select)

        let opening = app.buttons["Opening File"].firstMatch
        let middle = app.buttons["The Chosen Chapter"].firstMatch
        let last = app.buttons["The Final Chapter"].firstMatch
        XCTAssertTrue(last.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<9 where !opening.hasFocus && !middle.hasFocus && !last.hasFocus { remote.press(.down) }
        for _ in 0..<2 where !last.hasFocus { remote.press(.right) }
        XCTAssertTrue(last.hasFocus, app.debugDescription)
        remote.press(.select)

        let title = app.staticTexts["playback.audio.title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(title.label, "Larkspur Part Two")
        XCTAssertTrue(app.staticTexts["playback.audio.chapter.current"].firstMatch
            .wait(for: \.label, toEqual: "The Final Chapter", timeout: 6), app.debugDescription)
        let started = try await waitForReceipt { $0.transport.contains { $0.event == "start" } }
        let initial = try XCTUnwrap(started.transport.first { $0.event == "start" })
        XCTAssertEqual(initial.item, item)
        XCTAssertEqual(initial.viewer, book.viewer)
        XCTAssertEqual(initial.position, book.chapterStarts[2])
        XCTAssertEqual(initial.status, 204)
        XCTAssertFalse(started.transport.contains { $0.event == "stopRequested" })

        let previous = "playback.audio.chapter.previous"
        let next = "playback.audio.chapter.next"
        func focused(_ id: String) -> Bool {
            app.buttons[id].firstMatch.hasFocus || app.cells.containing(.button, identifier: id).firstMatch.hasFocus
        }
        XCTAssertTrue(app.buttons[next].firstMatch.wait(for: \.isEnabled, toEqual: true, timeout: 8),
                      "Next must reach the end once the lone file’s authorized queue is known. \(app.debugDescription)")
        let verified = try await receipt()
        XCTAssertEqual(verified.lookups.map(\.parent), [book.parent])
        XCTAssertEqual(verified.lookups.map(\.viewer), [book.viewer])
        for _ in 0..<8 where !focused(previous) && !focused(next) { remote.press(.down) }
        if focused(previous) { remote.press(.down) }
        XCTAssertTrue(focused(next), app.debugDescription)
        remote.press(.select)

        let completed = try await waitForReceipt { $0.transport.contains { $0.event == "stop" } }
        let stopped = try XCTUnwrap(completed.transport.first { $0.event == "stop" })
        XCTAssertEqual(stopped.item, item)
        XCTAssertEqual(stopped.source, initial.source)
        XCTAssertEqual(stopped.session, initial.session)
        XCTAssertEqual(stopped.position, book.runtimeTicks)
        XCTAssertEqual(stopped.status, 204)
        XCTAssertEqual(completed.transport.filter { $0.event == "negotiate" || $0.event == "start" }.map(\.item), [item, item])
        XCTAssertEqual(completed.transport.filter { $0.event == "stopRequested" }.map(\.position), [book.runtimeTicks])
        XCTAssertEqual(completed.transport.filter { $0.event == "stop" }.map(\.item), [item])
        XCTAssertTrue(completed.transport.allSatisfy { $0.item == item && $0.viewer == book.viewer })

        XCTAssertTrue(app.buttons["Play Again"].waitForExistence(timeout: 6), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(element("playback-screen", in: app).waitForNonExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(last.wait(for: \.isEnabled, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertTrue(element("detail.play", in: app).exists, app.debugDescription)
        let returned = try await receipt()
        XCTAssertEqual(returned.transport.filter { $0.event == "stop" }.map(\.item), [item])
    }

    private struct ChapterlessAudiobookReceipt: Decodable {
        struct Book: Decodable {
            let ordered: [String]
            let parent: String
            let viewer: String
            let chapterStarts: [Int64]
            let runtimeTicks: Int64
            let music: String
        }
        struct Lookup: Decodable {
            let parent: String
            let viewer: String?
        }
        struct Event: Decodable {
            let event: String
            let item: String
            let viewer: String?
            let source: String?
            let session: String?
            let position: Int64?
            let status: Int?
            let paused: Bool?
        }
        let book: Book
        let lookups: [Lookup]
        let transport: [Event]
    }

    private func chapterlessAudiobookReceipt() async throws -> ChapterlessAudiobookReceipt {
        guard let value = ProcessInfo.processInfo.environment["MOONFIN_TV_JELLYFIN_CHAPTERLESS_AUDIOBOOK_FIXTURE"],
              let baseURL = URL(string: value), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Apple TV chapterless audiobook and music fixture.")
        }
        let (data, response) = try await URLSession.shared.data(from: baseURL.appending(path: "fixture/state"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        return try JSONDecoder().decode(ChapterlessAudiobookReceipt.self, from: data)
    }

    private func waitForChapterlessAudiobookReceipt(
        where predicate: (ChapterlessAudiobookReceipt) -> Bool
    ) async throws -> ChapterlessAudiobookReceipt {
        var current = try await chapterlessAudiobookReceipt()
        let deadline = ContinuousClock.now + .seconds(10)
        while !predicate(current), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
            current = try await chapterlessAudiobookReceipt()
        }
        return current
    }

    @MainActor
    private func startAppleTVFixtureAudio(
        _ title: String, item: String, in app: XCUIApplication, remote: XCUIRemote
    ) {
        _ = searchAppleTVCatalog(title, in: app, remote: remote)
        let result = element("catalog.item.\(item)", in: app)
        XCTAssertTrue(result.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<9 where !result.hasFocus { remote.press(.down) }
        XCTAssertTrue(result.hasFocus, app.debugDescription)
        remote.press(.select)

        let play = element("detail.play", in: app)
        XCTAssertTrue(play.waitForExistence(timeout: 10), app.debugDescription)
        if !play.hasFocus { remote.press(.down) }
        for _ in 0..<4 where !play.hasFocus { remote.press(.left) }
        XCTAssertTrue(play.hasFocus, app.debugDescription)
        remote.press(.select)

        XCTAssertTrue(element("playback-screen", in: app).waitForExistence(timeout: 10), app.debugDescription)
        let audioTitle = app.staticTexts.matching(NSPredicate(format: "label == %@", title))
        XCTAssertTrue(audioTitle.allElementsBoundByIndex.contains(where: \.isEnabled), app.debugDescription)
    }

    @MainActor
    // Flutter chapter_transport_test.dart seeks a lone item without chapters to its duration.
    func testAppleTVJellyfinChapterlessAudiobookCanFinishAtItsExactDuration() async throws {
        continueAfterFailure = false
        let baseline = try await chapterlessAudiobookReceipt()
        let book = baseline.book
        XCTAssertEqual(book.ordered.count, 1)
        XCTAssertTrue(book.chapterStarts.isEmpty)
        XCTAssertEqual(book.runtimeTicks, 750_000_000)
        let item = try XCTUnwrap(book.ordered.first)
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        startAppleTVFixtureAudio("Larkspur Part Two", item: item, in: app, remote: remote)

        let started = try await waitForChapterlessAudiobookReceipt {
            $0.transport.contains { $0.event == "start" && $0.item == item } && !$0.lookups.isEmpty
        }
        let initial = try XCTUnwrap(started.transport.first { $0.event == "start" && $0.item == item })
        XCTAssertEqual(initial.viewer, book.viewer)
        XCTAssertEqual(initial.position, 0)
        XCTAssertEqual(initial.status, 204)
        XCTAssertNotNil(initial.source)
        XCTAssertNotNil(initial.session)
        XCTAssertEqual(started.lookups.map(\.parent), [book.parent])
        XCTAssertEqual(started.lookups.map(\.viewer), [book.viewer])
        XCTAssertFalse(started.transport.contains { $0.event == "stopRequested" && $0.item == item })
        XCTAssertFalse(app.staticTexts["playback.audio.chapter.current"].exists)
        XCTAssertFalse(app.buttons["playback.audio.chapter.next"].exists)
        XCTAssertFalse(app.buttons["playback.audiobook.file.next"].exists)

        let finishID = "playback.audiobook.finish"
        let finish = app.buttons[finishID].firstMatch
        XCTAssertTrue(finish.wait(for: \.isEnabled, toEqual: true, timeout: 8),
                      "A verified lone audiobook without chapters needs a native Finish action. \(app.debugDescription)")
        XCTAssertEqual(finish.label, "Finish Audiobook")
        let row = app.cells.containing(.button, identifier: finishID).firstMatch
        for _ in 0..<8 where !finish.hasFocus && !row.hasFocus { remote.press(.down) }
        XCTAssertTrue(finish.hasFocus || row.hasFocus, app.debugDescription)
        let beforeSelect = try await chapterlessAudiobookReceipt()
        XCTAssertFalse(beforeSelect.transport.contains { $0.event == "stopRequested" && $0.item == item })
        remote.press(.select)

        let completed = try await waitForChapterlessAudiobookReceipt {
            $0.transport.contains { $0.event == "stop" && $0.item == item }
        }
        let stopped = try XCTUnwrap(completed.transport.first { $0.event == "stop" && $0.item == item })
        XCTAssertEqual(stopped.viewer, initial.viewer)
        XCTAssertEqual(stopped.source, initial.source)
        XCTAssertEqual(stopped.session, initial.session)
        XCTAssertEqual(stopped.position, book.runtimeTicks)
        XCTAssertEqual(stopped.status, 204)
        let bookReports = completed.transport.dropFirst(baseline.transport.count)
        XCTAssertTrue(bookReports.allSatisfy { $0.item == item && $0.viewer == book.viewer })
        XCTAssertEqual(bookReports.filter { $0.event == "negotiate" || $0.event == "start" }.map(\.item), [item, item])
        XCTAssertEqual(bookReports.filter { $0.event == "stopRequested" }.map(\.position), [book.runtimeTicks])
        XCTAssertEqual(bookReports.filter { $0.event == "stop" }.map(\.item), [item])

        XCTAssertTrue(app.buttons["Play Again"].waitForExistence(timeout: 6), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(element("playback-screen", in: app).waitForNonExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(element("detail.play", in: app).wait(for: \.isEnabled, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Larkspur Part Two"].exists, app.debugDescription)
        let returned = try await chapterlessAudiobookReceipt()
        XCTAssertEqual(returned.transport.filter { $0.event == "stop" && $0.item == item }.count, 1)
    }

    @MainActor
    func testAppleTVJellyfinChapterlessAudiobookFinishIsAbsentFromRegularMusic() async throws {
        continueAfterFailure = false
        let book = try await chapterlessAudiobookReceipt().book
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        startAppleTVFixtureAudio("Field Notes In C", item: book.music, in: app, remote: remote)

        let started = try await waitForChapterlessAudiobookReceipt {
            $0.transport.contains { $0.event == "progress" && $0.item == book.music && ($0.position ?? 0) > 0 }
        }
        let initial = try XCTUnwrap(started.transport.first { $0.event == "start" && $0.item == book.music })
        XCTAssertEqual(initial.viewer, book.viewer)
        XCTAssertEqual(initial.status, 204)
        let artist = app.staticTexts["playback.music.artist"].firstMatch
        XCTAssertTrue(artist.wait(for: \.label, toEqual: "Fixture Artist", timeout: 6), app.debugDescription)
        XCTAssertFalse(app.buttons["playback.audiobook.finish"].exists)
        XCTAssertFalse(app.buttons["playback.audio.controls"].exists)
        XCTAssertFalse(app.buttons["playback.audio.bookmark.add-now-playing"].exists)
        XCTAssertFalse(app.buttons["playback.audio.chapter.next"].exists)
        XCTAssertFalse(app.buttons["playback.audiobook.file.next"].exists)
        remote.press(.down)
        remote.press(.playPause)
        let paused = try await waitForChapterlessAudiobookReceipt {
            $0.transport.contains { $0.item == book.music && $0.event == "progress" && $0.paused == true }
        }
        XCTAssertTrue(paused.transport.contains { $0.item == book.music && $0.event == "progress" && $0.paused == true })
        remote.press(.playPause)
        let resumed = try await waitForChapterlessAudiobookReceipt {
            $0.transport.dropFirst(paused.transport.count).contains {
                $0.item == book.music && $0.event == "progress" && $0.paused == false
            }
        }
        XCTAssertTrue(resumed.transport.dropFirst(paused.transport.count).contains {
            $0.item == book.music && $0.event == "progress" && $0.paused == false
        })
        remote.press(.menu)
        XCTAssertTrue(element("playback-screen", in: app).waitForNonExistence(timeout: 6), app.debugDescription)
        let completed = try await waitForChapterlessAudiobookReceipt {
            $0.transport.contains { $0.event == "stop" && $0.item == book.music }
        }
        let stopped = try XCTUnwrap(completed.transport.first { $0.event == "stop" && $0.item == book.music })
        XCTAssertEqual(stopped.session, initial.session)
        XCTAssertEqual(stopped.status, 204)
    }

    private struct AppleTVAudiobookControlsFixture {
        let baseURL: URL

        init() throws {
            guard let value = ProcessInfo.processInfo.environment["MOONFIN_TV_JELLYFIN_AUDIOBOOK_CONTROLS_FIXTURE"],
                  let address = URL(string: value), address.host == "127.0.0.1" else {
                throw XCTSkip("Run with the disposable stock Jellyfin audiobook Controls fixture.")
            }
            baseURL = address
        }

        struct Receipt: Decodable {
            struct Book: Decodable {
                let ordered: [String]
                let viewer: String
                let chapterStarts: [Int64]
                let runtimeTicks: Int64
            }
            struct Event: Decodable {
                let event: String
                let item: String
                let viewer: String?
                let source: String?
                let session: String?
                let position: Int64?
                let status: Int?
                let paused: Bool?
                let receivedNS: Int64?
            }
            struct Lookup: Decodable {
                let viewer: String?
                let authorizedSiblingCount: Int?
            }
            let book: Book
            let lookups: [Lookup]
            let transport: [Event]
        }

        func receipt() async throws -> Receipt {
            let (data, response) = try await URLSession.shared.data(from: baseURL.appending(path: "fixture/state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func waitForReceipt(seconds: Int64 = 10, where predicate: (Receipt) -> Bool) async throws -> Receipt {
            var current = try await receipt()
            let deadline = ContinuousClock.now + .seconds(seconds)
            while !predicate(current), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                current = try await receipt()
            }
            return current
        }
    }

    @MainActor
    // Flutter's AudiobookActionRail opens speed choices and persists the selected playback rate.
    func testAppleTVJellyfinAudiobookControlsChangesSpeedInTheSameFile() async throws {
        let fixture = try AppleTVAudiobookControlsFixture()
        continueAfterFailure = false
        let book = try await fixture.receipt().book
        XCTAssertEqual(book.ordered.count, 1)
        let item = try XCTUnwrap(book.ordered.first)
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        startAppleTVFixtureAudio("Larkspur Part Two", item: item, in: app, remote: remote)
        let before = try await fixture.waitForReceipt { $0.transport.contains { $0.event == "start" } }
        let start = try XCTUnwrap(before.transport.first { $0.event == "start" })
        XCTAssertEqual(start.item, item)
        XCTAssertEqual(start.viewer, book.viewer)
        XCTAssertEqual(start.position, 0)
        XCTAssertEqual(start.status, 204)
        XCTAssertNotNil(start.session)
        XCTAssertNotNil(start.source)

        let controlsID = "playback.audio.controls"
        let controls = app.buttons[controlsID].firstMatch
        let controlsCell = app.cells.containing(.button, identifier: controlsID).firstMatch
        func controlsFocused() -> Bool {
            (controls.exists && controls.hasFocus) || (controlsCell.exists && controlsCell.hasFocus)
        }
        XCTAssertTrue(controls.waitForExistence(timeout: 8), app.debugDescription)
        let rewind = app.buttons["playback.audio.transport.back"].firstMatch
        let playPause = app.buttons["playback.audio.transport.toggle"].firstMatch
        let fastForward = app.buttons["playback.audio.transport.forward"].firstMatch
        for _ in 0..<10 where !controlsFocused() && !rewind.hasFocus && !playPause.hasFocus && !fastForward.hasFocus {
            remote.press(.down)
        }
        if !controlsFocused() {
            for _ in 0..<3 where !rewind.hasFocus { remote.press(.left) }
            XCTAssertTrue(rewind.hasFocus, app.debugDescription)
            remote.press(.down)
        }
        XCTAssertTrue(controlsFocused(), "The Siri Remote needs to reach the Audiobook Controls action. \(app.debugDescription)")
        remote.press(.select)

        let currentRate = app.staticTexts["playback.audio.speed.current"].firstMatch
        XCTAssertTrue(currentRate.waitForExistence(timeout: 6), "Select must open Audiobook Controls. \(app.debugDescription)")
        XCTAssertEqual(currentRate.label, "1×")
        let presets = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "playback.audio.speed."))
        let fast = app.buttons["playback.audio.speed.2"].firstMatch
        XCTAssertTrue(fast.waitForExistence(timeout: 6), app.debugDescription)
        for _ in 0..<10 where !presets.allElementsBoundByIndex.contains(where: \.hasFocus) { remote.press(.down) }
        let firstPreset = app.buttons["playback.audio.speed.0.5"].firstMatch
        let alignedPreset = app.buttons["playback.audio.speed.0.65"].firstMatch
        if !fast.hasFocus {
            for _ in 0..<6 where !alignedPreset.hasFocus && !firstPreset.hasFocus { remote.press(.left) }
            if firstPreset.hasFocus { remote.press(.right) }
            XCTAssertTrue(alignedPreset.hasFocus, app.debugDescription)
            remote.press(.down)
        }
        XCTAssertTrue(fast.hasFocus, "The Siri Remote needs to reach the 2× speed preset. \(app.debugDescription)")
        remote.press(.select)
        XCTAssertTrue(currentRate.wait(for: \.label, toEqual: "2×", timeout: 6), app.debugDescription)

        remote.press(.menu)
        XCTAssertTrue(currentRate.waitForNonExistence(timeout: 6), app.debugDescription)
        let title = app.staticTexts["playback.audio.title"].firstMatch
        XCTAssertTrue(title.wait(for: \.label, toEqual: "Larkspur Part Two", timeout: 6), app.debugDescription)
        let returned = try await fixture.receipt()
        func subsequentProgress(_ state: AppleTVAudiobookControlsFixture.Receipt) -> [AppleTVAudiobookControlsFixture.Receipt.Event] {
            state.transport.dropFirst(returned.transport.count).filter {
                $0.event == "progress" && $0.paused == false
            }
        }
        let progressed = try await fixture.waitForReceipt(seconds: 26) { subsequentProgress($0).count >= 2 }
        let samples = subsequentProgress(progressed)
        XCTAssertGreaterThanOrEqual(samples.count, 2)
        let first = try XCTUnwrap(samples.first)
        let last = try XCTUnwrap(samples.last)
        let elapsedNS = try XCTUnwrap(last.receivedNS) - XCTUnwrap(first.receivedNS)
        let elapsedTicks = try XCTUnwrap(last.position) - XCTUnwrap(first.position)
        XCTAssertGreaterThan(elapsedNS, 0)
        let measuredRate = Double(elapsedTicks) * 100 / Double(elapsedNS)
        XCTAssertTrue((1.5...2.45).contains(measuredRate), "The live source advanced at \(measuredRate)×.")
        XCTAssertTrue(samples.allSatisfy { $0.item == item && $0.viewer == book.viewer && $0.source == start.source && $0.session == start.session })
        XCTAssertEqual(progressed.transport.filter { $0.event == "negotiate" || $0.event == "start" }.map(\.item), [item, item])
        XCTAssertFalse(progressed.transport.contains { $0.event == "stopRequested" })

        remote.press(.menu)
        XCTAssertTrue(element("playback-screen", in: app).waitForNonExistence(timeout: 6), app.debugDescription)
        let stopped = try await fixture.waitForReceipt { $0.transport.contains { $0.event == "stop" } }
        let stop = try XCTUnwrap(stopped.transport.first { $0.event == "stop" })
        XCTAssertEqual(stop.item, item)
        XCTAssertEqual(stop.viewer, book.viewer)
        XCTAssertEqual(stop.source, start.source)
        XCTAssertEqual(stop.session, start.session)
        XCTAssertEqual(stop.status, 204)
    }

    @MainActor
    // Flutter's tvOS audiobook action rail bookmarks the current source position in one Select.
    func testAppleTVJellyfinAudiobookBookmarksTheExactPlayingFileFromNowPlaying() async throws {
        let fixture = try AppleTVAudiobookControlsFixture()
        continueAfterFailure = false
        let book = try await fixture.receipt().book
        let item = try XCTUnwrap(book.ordered.first)
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        startAppleTVFixtureAudio("Larkspur Part Two", item: item, in: app, remote: remote)
        let before = try await fixture.waitForReceipt { $0.transport.contains { $0.event == "start" } }
        let start = try XCTUnwrap(before.transport.first { $0.event == "start" })
        XCTAssertEqual(start.item, item)
        XCTAssertEqual(start.viewer, book.viewer)
        XCTAssertEqual(start.status, 204)
        XCTAssertNotNil(start.session)
        XCTAssertNotNil(start.source)

        func focused(_ buttonID: String) -> Bool {
            let button = app.buttons[buttonID].firstMatch
            let row = app.cells.containing(.button, identifier: buttonID).firstMatch
            return (button.exists && button.hasFocus) || (row.exists && row.hasFocus)
        }
        let quickBookmarkID = "playback.audio.bookmark.add-now-playing"
        let quickBookmark = app.buttons[quickBookmarkID].firstMatch
        XCTAssertTrue(quickBookmark.waitForExistence(timeout: 6),
                      "Now Playing needs the direct Add Bookmark action. \(app.debugDescription)")
        let rewind = app.buttons["playback.audio.transport.back"].firstMatch
        let playPause = app.buttons["playback.audio.transport.toggle"].firstMatch
        let fastForward = app.buttons["playback.audio.transport.forward"].firstMatch
        for _ in 0..<10 where !focused(quickBookmarkID) && !rewind.hasFocus && !playPause.hasFocus && !fastForward.hasFocus {
            remote.press(.down)
        }
        if !focused(quickBookmarkID) {
            for _ in 0..<3 where !rewind.hasFocus { remote.press(.left) }
            XCTAssertTrue(rewind.hasFocus, app.debugDescription)
            for _ in 0..<3 where !focused(quickBookmarkID) { remote.press(.down) }
        }
        XCTAssertTrue(focused(quickBookmarkID), app.debugDescription)

        remote.press(.playPause)
        let paused = try await fixture.waitForReceipt {
            $0.transport.contains { $0.event == "progress" && $0.paused == true && ($0.position ?? 0) > 0 }
        }
        let sample = try XCTUnwrap(paused.transport.last { $0.event == "progress" && $0.paused == true })
        XCTAssertEqual(sample.source, start.source)
        XCTAssertEqual(sample.session, start.session)
        let expectedMilliseconds = try XCTUnwrap(sample.position) / 10_000
        XCTAssertTrue(focused(quickBookmarkID), app.debugDescription)
        remote.press(.select)
        XCTAssertEqual(quickBookmark.value as? String, "Added")

        let title = app.staticTexts["playback.audio.title"].firstMatch
        XCTAssertTrue(title.wait(for: \.label, toEqual: "Larkspur Part Two", timeout: 6), app.debugDescription)
        XCTAssertFalse(app.staticTexts["playback.audio.speed.current"].exists)
        let saved = try await fixture.receipt()
        XCTAssertFalse(saved.transport.contains { $0.event == "stopRequested" || $0.item != item })
        XCTAssertEqual(saved.transport.filter { $0.event == "start" }.count, 1)

        let controlsID = "playback.audio.controls"
        for _ in 0..<4 where !focused(controlsID) { remote.press(.up) }
        XCTAssertTrue(focused(controlsID), app.debugDescription)
        remote.press(.select)
        let places = element("playback.audio.savedPlaces", in: app)
        XCTAssertTrue(places.waitForExistence(timeout: 6), app.debugDescription)
        for _ in 0..<6 where !focused("playback.audio.savedPlaces") && !places.hasFocus { remote.press(.down) }
        XCTAssertTrue(focused("playback.audio.savedPlaces") || places.hasFocus, app.debugDescription)
        remote.press(.select)

        let prefix = "playback.audio.bookmark.jump."
        let bookmarks = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
        let bookmark = bookmarks.firstMatch
        XCTAssertTrue(bookmark.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(bookmarks.count, 1)
        let bookmarkedMilliseconds = try XCTUnwrap(Int64(bookmark.identifier.dropFirst(prefix.count)))
        XCTAssertLessThanOrEqual(abs(bookmarkedMilliseconds - expectedMilliseconds), 100)

        remote.press(.menu)
        XCTAssertTrue(bookmark.waitForNonExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(places.waitForExistence(timeout: 6), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(places.waitForNonExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(title.wait(for: \.label, toEqual: "Larkspur Part Two", timeout: 6), app.debugDescription)
        let returned = try await fixture.receipt()
        XCTAssertEqual(returned.transport.filter { $0.event == "negotiate" || $0.event == "start" }.map(\.item), [item, item])
        XCTAssertFalse(returned.transport.contains { $0.event == "stopRequested" })

        remote.press(.menu)
        XCTAssertTrue(element("playback-screen", in: app).waitForNonExistence(timeout: 6), app.debugDescription)
        let finished = try await fixture.waitForReceipt { $0.transport.contains { $0.event == "stop" } }
        let stop = try XCTUnwrap(finished.transport.first { $0.event == "stop" })
        XCTAssertEqual(stop.item, item)
        XCTAssertEqual(stop.viewer, book.viewer)
        XCTAssertEqual(stop.source, start.source)
        XCTAssertEqual(stop.session, start.session)
        XCTAssertEqual(stop.status, 204)
    }

    @MainActor
    // Flutter's end-of-chapter timer uses the exact source chapter boundary and pauses the active file.
    func testAppleTVJellyfinAudiobookFinalChapterSleepHoldsTheOriginalSourceAtItsEnd() async throws {
        let fixture = try AppleTVAudiobookControlsFixture()
        continueAfterFailure = false
        let book = try await fixture.receipt().book
        XCTAssertEqual(book.chapterStarts, [0, 120_000_000, 260_000_000])
        XCTAssertEqual(book.runtimeTicks, 400_000_000)
        XCTAssertGreaterThan(book.ordered.count, 1)
        let item = try XCTUnwrap(book.ordered.first)
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        _ = searchAppleTVCatalog("Larkspur Part Two", in: app, remote: remote)
        let result = element("catalog.item.\(item)", in: app)
        XCTAssertTrue(result.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<9 where !result.hasFocus { remote.press(.down) }
        XCTAssertTrue(result.hasFocus, app.debugDescription)
        remote.press(.select)

        let opening = app.buttons["Opening File"].firstMatch
        let middle = app.buttons["The Chosen Chapter"].firstMatch
        let last = app.buttons["The Final Chapter"].firstMatch
        XCTAssertTrue(last.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<9 where !opening.hasFocus && !middle.hasFocus && !last.hasFocus { remote.press(.down) }
        for _ in 0..<2 where !last.hasFocus { remote.press(.right) }
        XCTAssertTrue(last.hasFocus, app.debugDescription)
        remote.press(.select)

        let title = app.staticTexts["playback.audio.title"].firstMatch
        XCTAssertTrue(title.wait(for: \.label, toEqual: "Larkspur Part Two", timeout: 8), app.debugDescription)
        let started = try await fixture.waitForReceipt {
            $0.transport.contains { $0.event == "start" } && $0.lookups.first?.authorizedSiblingCount != nil
        }
        XCTAssertEqual(started.lookups.map(\.viewer), [book.viewer])
        XCTAssertEqual(started.lookups.first?.authorizedSiblingCount, 5)
        let start = try XCTUnwrap(started.transport.first { $0.event == "start" })
        XCTAssertEqual(start.viewer, book.viewer)
        XCTAssertEqual(start.item, item)
        XCTAssertEqual(start.position, book.chapterStarts[2])
        XCTAssertEqual(start.status, 204)
        XCTAssertNotNil(start.session)
        XCTAssertNotNil(start.source)
        remote.press(.down)
        remote.press(.playPause)
        let paused = try await fixture.waitForReceipt {
            $0.transport.contains { $0.event == "progress" && $0.paused == true }
        }
        let beforeTimer = try XCTUnwrap(paused.transport.last { $0.event == "progress" && $0.paused == true })
        XCTAssertEqual(beforeTimer.session, start.session)
        XCTAssertLessThan(try XCTUnwrap(beforeTimer.position), book.runtimeTicks - 10_000_000)

        func focused(_ id: String) -> Bool {
            let button = app.buttons[id].firstMatch
            let row = app.cells.containing(.button, identifier: id).firstMatch
            return (button.exists && button.hasFocus) || (row.exists && row.hasFocus)
        }
        let controlsID = "playback.audio.controls"
        let rewindID = "playback.audio.transport.back"
        let playID = "playback.audio.transport.toggle"
        let forwardID = "playback.audio.transport.forward"
        XCTAssertTrue(app.buttons[controlsID].waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<10 where !focused(controlsID) && !focused(rewindID) && !focused(playID) && !focused(forwardID) {
            remote.press(.down)
        }
        if !focused(controlsID) {
            for _ in 0..<3 where !focused(rewindID) { remote.press(.left) }
            XCTAssertTrue(focused(rewindID), app.debugDescription)
            remote.press(.down)
        }
        XCTAssertTrue(focused(controlsID), app.debugDescription)
        remote.press(.select)

        let endOfChapterID = "playback.audio.sleep.chapter"
        let endOfChapter = app.buttons[endOfChapterID].firstMatch
        XCTAssertTrue(endOfChapter.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(endOfChapter.isEnabled, app.debugDescription)
        for _ in 0..<12 where !focused(endOfChapterID) { remote.press(.down) }
        XCTAssertTrue(focused(endOfChapterID), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(app.buttons["Pause Timer"].waitForExistence(timeout: 6), app.debugDescription)

        remote.press(.menu)
        XCTAssertTrue(endOfChapter.waitForNonExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(title.exists, app.debugDescription)
        XCTAssertTrue(app.buttons[playID].wait(for: \.label, toEqual: "Play", timeout: 6), app.debugDescription)
        remote.press(.down)
        remote.press(.playPause)
        let resumed = try await fixture.waitForReceipt {
            $0.transport.dropFirst(paused.transport.count).contains { $0.event == "progress" && $0.paused == false }
        }
        XCTAssertTrue(resumed.transport.dropFirst(paused.transport.count).contains {
            $0.event == "progress" && $0.paused == false && $0.session == start.session
        })

        let expired = app.alerts["Sleep Timer Finished"].firstMatch
        XCTAssertTrue(expired.waitForExistence(timeout: 18), app.debugDescription)
        let boundary = try await fixture.waitForReceipt {
            $0.transport.contains { $0.event == "progress" && $0.paused == true
                && ($0.position ?? 0) >= book.runtimeTicks - 3_000_000 }
        }
        let atEnd = try XCTUnwrap(boundary.transport.last { $0.event == "progress" && $0.paused == true })
        XCTAssertLessThanOrEqual(abs(try XCTUnwrap(atEnd.position) - book.runtimeTicks), 3_000_000)
        XCTAssertEqual(atEnd.session, start.session)
        XCTAssertEqual(atEnd.source, start.source)
        XCTAssertEqual(atEnd.viewer, book.viewer)
        XCTAssertTrue(boundary.transport.allSatisfy { $0.item == item })
        XCTAssertFalse(boundary.transport.contains { $0.event == "stopRequested" })

        let keepPaused = expired.buttons.matching(identifier: "Done")
        func keepPausedFocused() -> Bool {
            keepPaused.allElementsBoundByIndex.contains { $0.exists && $0.hasFocus }
        }
        XCTAssertTrue(keepPaused.firstMatch.exists, app.debugDescription)
        for _ in 0..<5 where !keepPausedFocused() { remote.press(.down) }
        for _ in 0..<5 where !keepPausedFocused() { remote.press(.right) }
        XCTAssertTrue(keepPausedFocused(), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(expired.waitForNonExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(title.exists, app.debugDescription)
        XCTAssertTrue(app.buttons[playID].wait(for: \.label, toEqual: "Play", timeout: 6), app.debugDescription)
        let waiting = try await fixture.receipt()
        XCTAssertEqual(waiting.transport.filter { $0.event == "start" }.map(\.item), [item])
        XCTAssertFalse(waiting.transport.contains { $0.event == "stopRequested" })

        remote.press(.menu)
        XCTAssertTrue(element("playback-screen", in: app).waitForNonExistence(timeout: 6), app.debugDescription)
        let exited = try await fixture.waitForReceipt { $0.transport.contains { $0.event == "stop" } }
        let stopped = try XCTUnwrap(exited.transport.first { $0.event == "stop" })
        XCTAssertEqual(stopped.item, item)
        XCTAssertEqual(stopped.source, start.source)
        XCTAssertEqual(stopped.session, start.session)
        XCTAssertEqual(stopped.status, 204)
        XCTAssertEqual(exited.transport.filter { $0.event == "start" }.map(\.item), [item])
        XCTAssertEqual(exited.transport.filter { $0.event == "stop" }.map(\.item), [item])
    }

    @MainActor
    private func focusAppleTVAudiobookButton(_ id: String, in app: XCUIApplication, remote: XCUIRemote) {
        func focused(_ id: String) -> Bool {
            let button = app.buttons[id].firstMatch
            let row = app.cells.containing(.button, identifier: id).firstMatch
            return (button.exists && button.hasFocus) || (row.exists && row.hasFocus)
        }
        let rewind = "playback.audio.transport.back"
        let playPause = "playback.audio.transport.toggle"
        let forward = "playback.audio.transport.forward"
        XCTAssertTrue(app.buttons[id].waitForExistence(timeout: 6), app.debugDescription)
        if id == "playback.audio.controls",
           focused("playback.audio.note.add-now-playing") || focused("playback.audio.bookmark.add-now-playing") {
            for _ in 0..<3 where !focused(id) { remote.press(.up) }
        }
        for _ in 0..<10 where !focused(id) && !focused(rewind) && !focused(playPause) && !focused(forward) {
            remote.press(.down)
        }
        if !focused(id) {
            for _ in 0..<3 where !focused(rewind) { remote.press(.left) }
            XCTAssertTrue(focused(rewind), app.debugDescription)
            for _ in 0..<4 where !focused(id) { remote.press(.down) }
        }
        XCTAssertTrue(focused(id), app.debugDescription)
    }

    @MainActor
    private func openAppleTVAudiobookSavedPlaces(in app: XCUIApplication, remote: XCUIRemote) {
        focusAppleTVAudiobookButton("playback.audio.controls", in: app, remote: remote)
        remote.press(.select)
        let places = element("playback.audio.savedPlaces", in: app)
        let row = app.cells.containing(.button, identifier: "playback.audio.savedPlaces").firstMatch
        func focused() -> Bool { places.hasFocus || (row.exists && row.hasFocus) }
        XCTAssertTrue(places.waitForExistence(timeout: 6), app.debugDescription)
        for _ in 0..<6 where !focused() { remote.press(.down) }
        XCTAssertTrue(focused(), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(app.buttons["playback.audio.note.add"].firstMatch.waitForExistence(timeout: 6), app.debugDescription)
    }

    @MainActor
    // Flutter pauses while its note editor is open and restores active playback when the editor closes.
    func testAppleTVJellyfinAudiobookExistingNoteEditorPausesAndResumesTheOriginalFile() async throws {
        let fixture = try AppleTVAudiobookControlsFixture()
        continueAfterFailure = false
        let book = try await fixture.receipt().book
        let item = try XCTUnwrap(book.ordered.first)
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        startAppleTVFixtureAudio("Larkspur Part Two", item: item, in: app, remote: remote)
        let began = try await fixture.waitForReceipt { $0.transport.contains { $0.event == "start" && $0.paused == false } }
        let start = try XCTUnwrap(began.transport.first { $0.event == "start" })
        XCTAssertEqual(start.item, item)
        XCTAssertNotNil(start.session)
        XCTAssertNotNil(start.source)
        openAppleTVAudiobookSavedPlaces(in: app, remote: remote)
        let addID = "playback.audio.note.add"
        let add = app.buttons[addID].firstMatch
        let row = app.cells.containing(.button, identifier: addID).firstMatch
        func focused() -> Bool { add.hasFocus || (row.exists && row.hasFocus) }
        for _ in 0..<8 where !focused() { remote.press(.down) }
        XCTAssertTrue(focused(), app.debugDescription)
        remote.press(.select)

        let editor = app.textFields["playback.audio.note.body"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 6), app.debugDescription)
        let editing = try await fixture.waitForReceipt {
            $0.transport.dropFirst(began.transport.count).contains { $0.event == "progress" && $0.paused == true }
        }
        let pause = try XCTUnwrap(editing.transport.last { $0.event == "progress" && $0.paused == true })
        XCTAssertEqual(pause.item, item)
        XCTAssertEqual(pause.source, start.source)
        XCTAssertEqual(pause.session, start.session)
        remote.press(.menu)
        XCTAssertTrue(editor.waitForNonExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(add.waitForExistence(timeout: 6), app.debugDescription)
        let cancelled = try await fixture.waitForReceipt {
            $0.transport.dropFirst(editing.transport.count).contains { $0.event == "progress" && $0.paused == false }
        }
        XCTAssertTrue(cancelled.transport.dropFirst(editing.transport.count).contains {
            $0.event == "progress" && $0.paused == false && $0.item == item
                && $0.session == start.session && $0.source == start.source
        })
        XCTAssertFalse(cancelled.transport.contains { $0.event == "stopRequested" })
        XCTAssertEqual(cancelled.transport.filter { $0.event == "start" }.map(\.item), [item])
    }

    @MainActor
    // Flutter's tvOS audiobook action rail opens the note editor directly over Now Playing.
    func testAppleTVJellyfinAudiobookAddsANoteWithoutLeavingThePlayingFile() async throws {
        let fixture = try AppleTVAudiobookControlsFixture()
        continueAfterFailure = false
        let book = try await fixture.receipt().book
        let item = try XCTUnwrap(book.ordered.first)
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        startAppleTVFixtureAudio("Larkspur Part Two", item: item, in: app, remote: remote)
        let began = try await fixture.waitForReceipt { $0.transport.contains { $0.event == "start" && $0.paused == false } }
        let start = try XCTUnwrap(began.transport.first { $0.event == "start" })
        XCTAssertEqual(start.item, item)
        XCTAssertEqual(start.viewer, book.viewer)
        XCTAssertEqual(start.status, 204)
        XCTAssertNotNil(start.session)
        XCTAssertNotNil(start.source)

        let noteID = "playback.audio.note.add-now-playing"
        let note = app.buttons[noteID].firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 6),
                      "Now Playing needs a direct Add Note action. \(app.debugDescription)")
        let editorID = "playback.audio.note.body"
        let editor = app.textFields[editorID].firstMatch
        let keyboard = app.keyboards.firstMatch
        let save = app.navigationBars["Add note"].buttons["Save"].firstMatch
        func typeNote(_ body: String) {
            let row = app.cells.containing(.textField, identifier: editorID).firstMatch
            func editorFocused() -> Bool { editor.hasFocus || (row.exists && row.hasFocus) }
            XCTAssertTrue(editor.waitForExistence(timeout: 6), app.debugDescription)
            for _ in 0..<6 where !editorFocused() { remote.press(.down) }
            XCTAssertTrue(editorFocused(), app.debugDescription)
            if !keyboard.exists { remote.press(.select) }
            XCTAssertTrue(keyboard.waitForExistence(timeout: 8), app.debugDescription)
            editor.typeText(body)
            remote.press(.menu)
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(editor.value as? String, body)
            XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 6), app.debugDescription)
        }

        focusAppleTVAudiobookButton(noteID, in: app, remote: remote)
        remote.press(.select)
        XCTAssertTrue(editor.waitForExistence(timeout: 6), app.debugDescription)
        let editing = try await fixture.waitForReceipt {
            $0.transport.dropFirst(began.transport.count).contains { $0.event == "progress" && $0.paused == true }
        }
        let pause = try XCTUnwrap(editing.transport.last { $0.event == "progress" && $0.paused == true })
        XCTAssertEqual(pause.item, item)
        XCTAssertEqual(pause.source, start.source)
        XCTAssertEqual(pause.session, start.session)
        typeNote("Unsaved note")
        remote.press(.menu)
        XCTAssertTrue(editor.waitForNonExistence(timeout: 6), app.debugDescription)
        let title = app.staticTexts["playback.audio.title"].firstMatch
        XCTAssertTrue(title.wait(for: \.label, toEqual: "Larkspur Part Two", timeout: 6), app.debugDescription)
        let resumed = try await fixture.waitForReceipt {
            $0.transport.dropFirst(editing.transport.count).contains { $0.event == "progress" && $0.paused == false }
        }
        XCTAssertTrue(resumed.transport.dropFirst(editing.transport.count).contains {
            $0.event == "progress" && $0.paused == false && $0.item == item
                && $0.session == start.session && $0.source == start.source
        })

        focusAppleTVAudiobookButton(noteID, in: app, remote: remote)
        remote.press(.playPause)
        let userPaused = try await fixture.waitForReceipt {
            $0.transport.dropFirst(resumed.transport.count).contains { $0.event == "progress" && $0.paused == true }
        }
        let savedPosition = try XCTUnwrap(userPaused.transport.dropFirst(resumed.transport.count)
            .last { $0.event == "progress" && $0.paused == true })
        XCTAssertEqual(savedPosition.session, start.session)
        XCTAssertEqual(savedPosition.source, start.source)
        remote.press(.select)
        typeNote("Source note")
        for _ in 0..<6 where !save.hasFocus { remote.press(.up) }
        for _ in 0..<5 where !save.hasFocus { remote.press(.right) }
        XCTAssertTrue(save.hasFocus, app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(editor.waitForNonExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(app.buttons["playback.audio.transport.toggle"]
            .wait(for: \.label, toEqual: "Play", timeout: 6), app.debugDescription)

        openAppleTVAudiobookSavedPlaces(in: app, remote: remote)
        let stored = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "playback.audio.note.jump."))
        XCTAssertTrue(stored.firstMatch.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(stored.count, 1)
        XCTAssertTrue(stored.firstMatch.label.contains("Source note"), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Unsaved note"].exists)
        XCTAssertTrue(stored.firstMatch.label.contains(
            Duration.milliseconds(try XCTUnwrap(savedPosition.position) / 10_000).formatted(.time(pattern: .hourMinuteSecond))
        ), app.debugDescription)

        remote.press(.menu)
        XCTAssertTrue(stored.firstMatch.waitForNonExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(element("playback.audio.savedPlaces", in: app).waitForExistence(timeout: 6), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(element("playback.audio.savedPlaces", in: app).waitForNonExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(title.exists, app.debugDescription)
        let returned = try await fixture.receipt()
        XCTAssertFalse(returned.transport.dropFirst(userPaused.transport.count).contains {
            $0.event == "progress" && $0.paused == false
        })
        XCTAssertFalse(returned.transport.contains { $0.event == "stopRequested" || $0.item != item })
        XCTAssertEqual(returned.transport.filter { $0.event == "start" }.map(\.item), [item])

        remote.press(.menu)
        XCTAssertTrue(element("playback-screen", in: app).waitForNonExistence(timeout: 6), app.debugDescription)
        let closed = try await fixture.waitForReceipt { $0.transport.contains { $0.event == "stop" } }
        let stop = try XCTUnwrap(closed.transport.first { $0.event == "stop" })
        XCTAssertEqual(stop.item, item)
        XCTAssertEqual(stop.viewer, book.viewer)
        XCTAssertEqual(stop.source, start.source)
        XCTAssertEqual(stop.session, start.session)
        XCTAssertEqual(stop.status, 204)
    }

    @MainActor
    // Flutter's audiobook transport row uses Select on its centered Pause/Play action.
    func testAppleTVJellyfinAudiobookInlinePauseAndPlayKeepTheSameSource() async throws {
        try await verifyAppleTVJellyfinAudiobookInlinePauseAndPlay(chapterlessPending: false)
    }

    @MainActor
    // Flutter keeps the direct transport available while the audiobook queue is resolving.
    func testAppleTVJellyfinChapterlessAudiobookInlinePauseWorksWhileSiblingsArePending() async throws {
        try await verifyAppleTVJellyfinAudiobookInlinePauseAndPlay(chapterlessPending: true)
    }

    @MainActor
    private func verifyAppleTVJellyfinAudiobookInlinePauseAndPlay(chapterlessPending: Bool) async throws {
        let fixture = try AppleTVAudiobookControlsFixture()
        continueAfterFailure = false
        let book = try await fixture.receipt().book
        let item = try XCTUnwrap(book.ordered.first)
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        startAppleTVFixtureAudio("Larkspur Part Two", item: item, in: app, remote: remote)
        let began = try await fixture.waitForReceipt { receipt in
            receipt.transport.contains { $0.event == "start" && $0.item == item && $0.paused == false }
                && (!chapterlessPending || !receipt.lookups.isEmpty)
        }
        if chapterlessPending {
            XCTAssertTrue(book.chapterStarts.isEmpty)
            XCTAssertEqual(began.lookups.map(\.viewer), [book.viewer])
            XCTAssertNil(began.lookups.first?.authorizedSiblingCount)
            XCTAssertFalse(app.buttons["playback.audiobook.file.next"].exists)
            XCTAssertFalse(app.buttons["playback.audiobook.finish"].exists)
        }
        let started = try XCTUnwrap(began.transport.first { $0.event == "start" })
        XCTAssertEqual(started.item, item)
        XCTAssertEqual(started.viewer, book.viewer)
        XCTAssertEqual(started.status, 204)
        XCTAssertNotNil(started.source)
        XCTAssertNotNil(started.session)

        let backward = app.buttons["playback.audio.transport.back"].firstMatch
        let forward = app.buttons["playback.audio.transport.forward"].firstMatch
        let toggle = app.buttons["playback.audio.transport.toggle"].firstMatch
        func transportFocused() -> Bool { backward.hasFocus || forward.hasFocus || toggle.hasFocus }
        XCTAssertTrue(toggle.wait(for: \.label, toEqual: "Pause", timeout: 8), app.debugDescription)
        for _ in 0..<6 where !transportFocused() { remote.press(.down) }
        if chapterlessPending && !transportFocused() {
            // Try the opposite edge of the native header when its leading control cannot reach transport.
            let close = app.buttons["playback-close"].firstMatch
            for _ in 0..<4 where !close.hasFocus { remote.press(.right) }
            for _ in 0..<6 where !transportFocused() { remote.press(.down) }
        }
        if backward.hasFocus { remote.press(.right) }
        if forward.hasFocus { remote.press(.left) }
        XCTAssertTrue(toggle.hasFocus, "The Siri Remote needs to focus the exact inline Pause button. \(app.debugDescription)")
        remote.press(.select)

        func laterProgress(_ receipt: AppleTVAudiobookControlsFixture.Receipt, since previous: AppleTVAudiobookControlsFixture.Receipt,
                           paused: Bool) -> AppleTVAudiobookControlsFixture.Receipt.Event? {
            receipt.transport.dropFirst(previous.transport.count).first {
                $0.event == "progress" && $0.item == item && $0.viewer == book.viewer && $0.paused == paused
                    && $0.source == started.source && $0.session == started.session
            }
        }
        let paused = try await fixture.waitForReceipt {
            laterProgress($0, since: began, paused: true) != nil
        }
        let pauseAt = try XCTUnwrap(laterProgress(paused, since: began, paused: true),
                                    "Select on the focused Pause control must pause the stock playback session.")
        XCTAssertTrue(toggle.wait(for: \.label, toEqual: "Play", timeout: 6), app.debugDescription)
        XCTAssertTrue(toggle.hasFocus, app.debugDescription)
        XCTAssertFalse(paused.transport.contains { $0.event == "stopRequested" })
        remote.press(.select)

        let resumed = try await fixture.waitForReceipt {
            laterProgress($0, since: paused, paused: false) != nil
        }
        _ = try XCTUnwrap(laterProgress(resumed, since: paused, paused: false))
        XCTAssertTrue(toggle.wait(for: \.label, toEqual: "Pause", timeout: 6), app.debugDescription)
        if chapterlessPending {
            XCTAssertNil(resumed.lookups.first?.authorizedSiblingCount)
            XCTAssertFalse(app.buttons["playback.audiobook.file.next"].exists)
            XCTAssertFalse(app.buttons["playback.audiobook.finish"].exists)
            var release = URLRequest(url: fixture.baseURL.appending(path: "fixture/release-siblings"))
            release.httpMethod = "POST"
            release.setValue("release-siblings", forHTTPHeaderField: "X-Moonfin-Fixture")
            let (_, response) = try await URLSession.shared.data(for: release)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let ready = try await fixture.waitForReceipt { $0.lookups.first?.authorizedSiblingCount != nil }
            XCTAssertEqual(ready.lookups.first?.authorizedSiblingCount, 5)
            XCTAssertTrue(app.buttons["playback.audiobook.file.next"].firstMatch
                .wait(for: \.isEnabled, toEqual: true, timeout: 8), app.debugDescription)
            XCTAssertTrue(toggle.wait(for: \.hasFocus, toEqual: true, timeout: 6), app.debugDescription)
        }
        let advancing = try await fixture.waitForReceipt(seconds: 12) {
            $0.transport.dropFirst(resumed.transport.count).contains {
                $0.event == "progress" && $0.item == item && $0.paused == false
                    && $0.session == started.session && $0.source == started.source
                    && ($0.position ?? 0) > (pauseAt.position ?? 0) + 1_000_000
            }
        }
        XCTAssertTrue(advancing.transport.dropFirst(resumed.transport.count).contains {
            $0.event == "progress" && $0.item == item && $0.paused == false
                && $0.session == started.session && $0.source == started.source
                && ($0.position ?? 0) > (pauseAt.position ?? 0) + 1_000_000
        })
        XCTAssertEqual(advancing.transport.filter { $0.event == "negotiate" || $0.event == "start" }.map(\.item), [item, item])
        XCTAssertFalse(advancing.transport.contains { $0.event == "stopRequested" })

        remote.press(.menu)
        XCTAssertTrue(element("playback-screen", in: app).waitForNonExistence(timeout: 6), app.debugDescription)
        let ended = try await fixture.waitForReceipt { $0.transport.contains { $0.event == "stop" } }
        let stopped = try XCTUnwrap(ended.transport.first { $0.event == "stop" })
        XCTAssertEqual(stopped.item, item)
        XCTAssertEqual(stopped.viewer, book.viewer)
        XCTAssertEqual(stopped.source, started.source)
        XCTAssertEqual(stopped.session, started.session)
        XCTAssertEqual(stopped.status, 204)
    }

    @MainActor
    // Flutter's tvOS bookmark row seeks to the selected bookmark's stored source milliseconds.
    func testAppleTVJellyfinAudiobookSelectsTheExactSavedBookmarkInTheSameSource() async throws {
        let fixture = try AppleTVAudiobookControlsFixture()
        continueAfterFailure = false
        let book = try await fixture.receipt().book
        let item = try XCTUnwrap(book.ordered.first)
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        startAppleTVFixtureAudio("Larkspur Part Two", item: item, in: app, remote: remote)
        let began = try await fixture.waitForReceipt { $0.transport.contains { $0.event == "start" } }
        let start = try XCTUnwrap(began.transport.first { $0.event == "start" })
        XCTAssertEqual(start.item, item)
        XCTAssertEqual(start.viewer, book.viewer)
        XCTAssertEqual(start.status, 204)
        XCTAssertNotNil(start.source)
        XCTAssertNotNil(start.session)

        remote.press(.down)
        remote.press(.playPause)
        let paused = try await fixture.waitForReceipt {
            $0.transport.dropFirst(began.transport.count).contains { $0.event == "progress" && $0.paused == true }
        }
        let sourcePosition = try XCTUnwrap(paused.transport.last { $0.event == "progress" && $0.paused == true })
        XCTAssertEqual(sourcePosition.source, start.source)
        XCTAssertEqual(sourcePosition.session, start.session)
        let pausedTicks = try XCTUnwrap(sourcePosition.position)
        XCTAssertGreaterThan(pausedTicks, 0)
        let nextChapter = try XCTUnwrap(book.chapterStarts.first { $0 > pausedTicks })
        let bookmarkID = "playback.audio.bookmark.add-now-playing"
        focusAppleTVAudiobookButton(bookmarkID, in: app, remote: remote)
        remote.press(.select)
        XCTAssertEqual(app.buttons[bookmarkID].firstMatch.value as? String, "Added")

        let nextID = "playback.audio.chapter.next"
        let next = app.buttons[nextID].firstMatch
        let nextRow = app.cells.containing(.button, identifier: nextID).firstMatch
        func chapterFocused() -> Bool {
            (next.exists && next.hasFocus) || (nextRow.exists && nextRow.hasFocus)
        }
        for _ in 0..<9 where !chapterFocused() { remote.press(.up) }
        XCTAssertTrue(chapterFocused(), app.debugDescription)
        remote.press(.select)
        let moved = try await fixture.waitForReceipt {
            $0.transport.dropFirst(paused.transport.count).contains {
                $0.event == "progress" && $0.position == nextChapter && $0.paused == true
            }
        }
        let anchor = try XCTUnwrap(moved.transport.dropFirst(paused.transport.count).first {
            $0.event == "progress" && $0.position == nextChapter && $0.paused == true
        })
        XCTAssertEqual(anchor.source, start.source)
        XCTAssertEqual(anchor.session, start.session)

        openAppleTVAudiobookSavedPlaces(in: app, remote: remote)
        let prefix = "playback.audio.bookmark.jump."
        let bookmarks = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
        let saved = bookmarks.firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(bookmarks.count, 1)
        let bookmarkMilliseconds = try XCTUnwrap(Int64(saved.identifier.dropFirst(prefix.count)))
        XCTAssertLessThanOrEqual(abs(bookmarkMilliseconds - pausedTicks / 10_000), 100)
        let savedTicks = bookmarkMilliseconds * 10_000
        XCTAssertGreaterThan(nextChapter, savedTicks)
        for _ in 0..<8 where !saved.hasFocus { remote.press(.down) }
        for _ in 0..<4 where !saved.hasFocus { remote.press(.left) }
        XCTAssertTrue(saved.hasFocus, "The Siri Remote needs to focus the exact saved bookmark. \(app.debugDescription)")
        remote.press(.select)

        let returned = try await fixture.waitForReceipt {
            $0.transport.dropFirst(moved.transport.count).contains {
                $0.event == "progress" && $0.position == savedTicks && $0.paused == true
            }
        }
        let sought = try XCTUnwrap(returned.transport.dropFirst(moved.transport.count).first {
            $0.event == "progress" && $0.position == savedTicks && $0.paused == true
        }, "Selecting the saved bookmark must seek to its exact source ticks.")
        XCTAssertEqual(sought.viewer, book.viewer)
        XCTAssertEqual(sought.item, item)
        XCTAssertEqual(sought.source, start.source)
        XCTAssertEqual(sought.session, start.session)
        XCTAssertTrue(saved.waitForNonExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(app.staticTexts["playback.audio.title"]
            .firstMatch.wait(for: \.label, toEqual: "Larkspur Part Two", timeout: 6), app.debugDescription)
        XCTAssertTrue(app.buttons["playback.audio.transport.toggle"]
            .wait(for: \.label, toEqual: "Play", timeout: 6), app.debugDescription)
        XCTAssertEqual(returned.transport.filter { $0.event == "negotiate" || $0.event == "start" }.map(\.item), [item, item])
        XCTAssertFalse(returned.transport.contains { $0.event == "stopRequested" })

        remote.press(.menu)
        XCTAssertTrue(element("playback-screen", in: app).waitForNonExistence(timeout: 6), app.debugDescription)
        let ended = try await fixture.waitForReceipt { $0.transport.contains { $0.event == "stop" } }
        let stopped = try XCTUnwrap(ended.transport.first { $0.event == "stop" })
        XCTAssertEqual(stopped.item, item)
        XCTAssertEqual(stopped.viewer, book.viewer)
        XCTAssertEqual(stopped.source, start.source)
        XCTAssertEqual(stopped.session, start.session)
        XCTAssertEqual(stopped.status, 204)
    }

    @MainActor
    // Flutter's tvOS saved-note action edits the selected record at its original source position.
    func testAppleTVJellyfinAudiobookEditsTheExactSavedNoteWithoutReplacingPlayback() async throws {
        let fixture = try AppleTVAudiobookControlsFixture()
        continueAfterFailure = false
        let book = try await fixture.receipt().book
        let item = try XCTUnwrap(book.ordered.first)
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        startAppleTVFixtureAudio("Larkspur Part Two", item: item, in: app, remote: remote)
        let began = try await fixture.waitForReceipt {
            $0.transport.contains { $0.event == "start" && $0.item == item && $0.paused == false }
        }
        let start = try XCTUnwrap(began.transport.first { $0.event == "start" })
        XCTAssertEqual(start.viewer, book.viewer)
        XCTAssertEqual(start.item, item)
        XCTAssertEqual(start.status, 204)
        XCTAssertNotNil(start.session)
        XCTAssertNotNil(start.source)
        openAppleTVAudiobookSavedPlaces(in: app, remote: remote)

        let targetID = "playback.audio.note.jump.fixture-edit-target"
        let target = app.buttons[targetID].firstMatch
        let control = app.buttons["playback.audio.note.jump.fixture-edit-control"].firstMatch
        let editorID = "playback.audio.note.body"
        let editor = app.textFields[editorID].firstMatch
        let toolbar = app.navigationBars["Edit note"]
        let save = toolbar.buttons["Save"].firstMatch
        let capturedTime = element("playback.audio.note.position", in: app)

        func verifyCapturedTime() {
            XCTAssertTrue(capturedTime.waitForExistence(timeout: 6),
                          "The editor needs to display this saved note’s source position. \(app.debugDescription)")
            let time = "0:00:12"
            XCTAssertTrue(capturedTime.label.contains(time) || capturedTime.value as? String == time
                || capturedTime.staticTexts[time].exists, app.debugDescription)
        }

        func sourceProgress(after prior: AppleTVAudiobookControlsFixture.Receipt, paused: Bool) async throws
            -> AppleTVAudiobookControlsFixture.Receipt {
            func hasProgress(_ value: AppleTVAudiobookControlsFixture.Receipt) -> Bool {
                value.transport.dropFirst(prior.transport.count).contains {
                    $0.event == "progress" && $0.paused == paused && $0.item == item
                        && $0.viewer == book.viewer && $0.session == start.session && $0.source == start.source
                }
            }
            let state = try await fixture.waitForReceipt(where: hasProgress)
            XCTAssertTrue(hasProgress(state), "The editor must preserve the exact active source and its playing state.")
            XCTAssertFalse(state.transport.contains { $0.event == "stopRequested" || $0.item != item })
            return state
        }
        func openExactEditor() {
            XCTAssertTrue(target.waitForExistence(timeout: 6), app.debugDescription)
            let row = app.cells.containing(.button, identifier: targetID).firstMatch
            let actions = row.descendants(matching: .any).containing(.image, identifier: "ellipsis.circle")
            func actionsFocused() -> Bool { actions.allElementsBoundByIndex.contains { $0.exists && $0.hasFocus } }
            func targetFocused() -> Bool { target.hasFocus || (row.exists && row.hasFocus) || actionsFocused() }
            for _ in 0..<10 where !targetFocused() { remote.press(.down) }
            for _ in 0..<7 where !targetFocused() { remote.press(.up) }
            XCTAssertTrue(targetFocused(), app.debugDescription)
            for _ in 0..<4 where !actionsFocused() { remote.press(.right) }
            XCTAssertTrue(actionsFocused(), "The Siri Remote needs to reach the selected note’s Edit action. \(app.debugDescription)")
            remote.press(.select)

            let edit = element("Edit note", in: app)
            let editRows = app.cells.containing(.other, identifier: "Edit note")
            let editButtons = app.buttons.matching(identifier: "Edit note")
            func editFocused() -> Bool {
                (edit.exists && edit.hasFocus)
                    || editRows.allElementsBoundByIndex.contains { $0.exists && $0.hasFocus }
                    || editButtons.allElementsBoundByIndex.contains { $0.exists && $0.hasFocus }
            }
            XCTAssertTrue(edit.waitForExistence(timeout: 6), app.debugDescription)
            for _ in 0..<6 where !editFocused() { remote.press(.down) }
            XCTAssertTrue(editFocused(), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(editor.waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertEqual(editor.value as? String, "Original note")
        }
        func replaceNote(with text: String) {
            let row = app.cells.containing(.textField, identifier: editorID).firstMatch
            func editorFocused() -> Bool { editor.hasFocus || (row.exists && row.hasFocus) }
            for _ in 0..<6 where !editorFocused() { remote.press(.down) }
            XCTAssertTrue(editorFocused(), app.debugDescription)
            remote.press(.select)
            let keyboard = app.keyboards.firstMatch
            XCTAssertTrue(keyboard.waitForExistence(timeout: 8), app.debugDescription)
            editor.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Original note".count) + text)
            remote.press(.menu)
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(editor.value as? String, text)
            XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 6), app.debugDescription)
        }

        openExactEditor()
        let editing = try await sourceProgress(after: began, paused: true)
        let livePosition = try XCTUnwrap(editing.transport.last { $0.event == "progress" && $0.paused == true }?.position)
        XCTAssertGreaterThan(abs(livePosition - 120_000_000), 5_000_000)
        verifyCapturedTime()
        replaceNote(with: "Discard change")
        remote.press(.menu)
        XCTAssertTrue(editor.waitForNonExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(target.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(target.label.contains("Original note"))
        XCTAssertTrue(control.label.contains("Unrelated note"))
        let cancelled = try await sourceProgress(after: editing, paused: false)

        openExactEditor()
        let editingAgain = try await sourceProgress(after: cancelled, paused: true)
        verifyCapturedTime()
        replaceNote(with: "Confirmed edit")
        for _ in 0..<6 where !save.hasFocus { remote.press(.up) }
        for _ in 0..<5 where !save.hasFocus { remote.press(.right) }
        XCTAssertTrue(save.hasFocus, app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(editor.waitForNonExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(target.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(target.label.contains("Confirmed edit"), app.debugDescription)
        XCTAssertTrue(control.label.contains("Unrelated note"), app.debugDescription)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "playback.audio.note.jump.")).count, 2)
        _ = try await sourceProgress(after: editingAgain, paused: false)

        remote.press(.menu)
        XCTAssertTrue(target.waitForNonExistence(timeout: 6), app.debugDescription)
        let places = element("playback.audio.savedPlaces", in: app)
        XCTAssertTrue(places.waitForExistence(timeout: 6), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(places.waitForNonExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(app.staticTexts["playback.audio.title"]
            .firstMatch.wait(for: \.label, toEqual: "Larkspur Part Two", timeout: 6), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(element("playback-screen", in: app).waitForNonExistence(timeout: 6), app.debugDescription)
        let finished = try await fixture.waitForReceipt { $0.transport.contains { $0.event == "stop" } }
        let stop = try XCTUnwrap(finished.transport.first { $0.event == "stop" })
        XCTAssertEqual(stop.item, item)
        XCTAssertEqual(stop.source, start.source)
        XCTAssertEqual(stop.session, start.session)
        XCTAssertEqual(stop.viewer, book.viewer)
        XCTAssertEqual(stop.status, 204)
        XCTAssertEqual(finished.transport.filter { $0.event == "negotiate" || $0.event == "start" }.map(\.item), [item, item])
    }

    @MainActor
    // Flutter chapter_transport_test.dart keeps the active file when selecting a chapter.
    func testAppleTVJellyfinAudiobookChaptersOpenCancelAndSeekInTheSamePlayer() async throws {
        guard let value = ProcessInfo.processInfo.environment["MOONFIN_TV_JELLYFIN_AUDIOBOOK_DETAIL_FIXTURE"],
              let baseURL = URL(string: value), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Apple TV audiobook Details fixture.")
        }
        struct Receipt: Decodable {
            struct Event: Decodable {
                let event: String
                let item: String
                let source: String?
                let session: String?
                let position: Int64
                let paused: Bool
            }
            let events: [Event]
            let streams: Int
        }
        func receipt() async throws -> Receipt {
            let (data, response) = try await URLSession.shared.data(from: baseURL.appending(path: "_fixture/audio-transport"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func waitForReceipt(where predicate: (Receipt) -> Bool) async throws -> Receipt {
            var current = try await receipt()
            let deadline = ContinuousClock.now + .seconds(8)
            while !predicate(current), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                current = try await receipt()
            }
            return current
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        let book = element("catalog.item.fixture-audiobook", in: app)
        XCTAssertTrue(book.waitForExistence(timeout: 15), app.debugDescription)
        for _ in 0..<8 where !book.hasFocus { remote.press(.down) }
        XCTAssertTrue(book.hasFocus, app.debugDescription)
        remote.press(.select)

        let play = element("detail.play", in: app)
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        if !play.hasFocus { remote.press(.down) }
        for _ in 0..<4 where !play.hasFocus { remote.press(.left) }
        XCTAssertTrue(play.hasFocus, app.debugDescription)
        remote.press(.select)

        let title = app.staticTexts["playback.audio.title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(title.label, "The Evening Train")
        let started = try await waitForReceipt { $0.streams > 0 && $0.events.contains { $0.event == "Playing" } }
        let start = try XCTUnwrap(started.events.first { $0.event == "Playing" })
        XCTAssertEqual(start.position, 35_000_000)
        XCTAssertEqual(start.item, "fixture-audiobook")
        XCTAssertEqual(start.source, "narration")
        XCTAssertEqual(start.session, "audiobook-session")

        let chapters = element("playback.timeline.open", in: app)
        let arrival = element("playback.timeline.chapter.2", in: app)
        func selectChapters() {
            XCTAssertTrue(chapters.waitForExistence(timeout: 5), app.debugDescription)
            for _ in 0..<3 where !chapters.hasFocus { remote.press(.up) }
            for _ in 0..<5 where !chapters.hasFocus { remote.press(.left) }
            for _ in 0..<8 where !chapters.hasFocus { remote.press(.down) }
            XCTAssertTrue(chapters.hasFocus, app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(arrival.waitForExistence(timeout: 6), "Select must open the chapter list. \(app.debugDescription)")
        }

        selectChapters()
        let opened = try await waitForReceipt { $0.events.last?.paused == true }
        XCTAssertTrue(opened.events.last?.paused == true)
        remote.press(.menu)
        XCTAssertTrue(arrival.waitForNonExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(title.exists, app.debugDescription)
        XCTAssertTrue(chapters.wait(for: \.hasFocus, toEqual: true, timeout: 6), app.debugDescription)
        let cancelled = try await waitForReceipt { $0.events.count > opened.events.count && $0.events.last?.paused == false }
        XCTAssertGreaterThan(cancelled.events.count, opened.events.count)
        XCTAssertTrue(cancelled.events.last?.paused == false)
        XCTAssertFalse(cancelled.events.contains { $0.event == "Stopped" || $0.position >= 260_000_000 })

        selectChapters()
        let arrivalRow = app.cells.containing(.button, identifier: "playback.timeline.chapter.2").firstMatch
        for _ in 0..<12 where !arrivalRow.hasFocus && !arrival.hasFocus { remote.press(.down) }
        XCTAssertTrue(arrivalRow.hasFocus || arrival.hasFocus, app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(arrival.waitForNonExistence(timeout: 6), app.debugDescription)
        let current = app.staticTexts["playback.audio.chapter.current"].firstMatch
        XCTAssertTrue(current.wait(for: \.label, toEqual: "Arrival", timeout: 6), app.debugDescription)

        let sought = try await waitForReceipt { receipt in
            receipt.events.contains { $0.event == "Progress" && $0.position >= 260_000_000 && !$0.paused }
        }
        XCTAssertEqual(sought.events.filter { $0.event == "Playing" }.count, 1)
        XCTAssertFalse(sought.events.contains { $0.event == "Stopped" })
        XCTAssertEqual(sought.events.filter { $0.event == "Progress" && $0.position == 260_000_000 && $0.paused }.count, 1)
        XCTAssertTrue(sought.events.contains { $0.event == "Progress" && $0.position >= 260_000_000 && !$0.paused })
        XCTAssertTrue(sought.events.allSatisfy { $0.item == start.item && $0.source == start.source && $0.session == start.session })

        remote.press(.menu)
        XCTAssertTrue(title.waitForNonExistence(timeout: 8), app.debugDescription)
        let closed = try await waitForReceipt { $0.events.contains { $0.event == "Stopped" } }
        XCTAssertEqual(closed.events.filter { $0.event == "Stopped" }.count, 1)
        XCTAssertTrue(closed.events.allSatisfy { $0.item == start.item && $0.source == start.source && $0.session == start.session })
    }

    @MainActor
    // Translates Flutter Detail's playFromChapter(item, startPosition, mediaSourceId) path.
    func testAppleTVStartsTheExactJellyfinAudiobookChapterFromDetails() async throws {
        guard let value = ProcessInfo.processInfo.environment["MOONFIN_TV_JELLYFIN_AUDIOBOOK_DETAIL_FIXTURE"],
              let baseURL = URL(string: value), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Apple TV audiobook Details fixture.")
        }
        struct Receipt: Decodable {
            struct Event: Decodable {
                let event: String
                let item: String
                let source: String?
                let session: String?
                let position: Int64
            }
            let events: [Event]
            let streams: Int
        }
        func receipt() async throws -> Receipt {
            let (data, response) = try await URLSession.shared.data(from: baseURL.appending(path: "_fixture/audio-transport"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func waitForReceipt(where predicate: (Receipt) -> Bool) async throws -> Receipt {
            var current = try await receipt()
            let deadline = ContinuousClock.now + .seconds(12)
            while !predicate(current), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                current = try await receipt()
            }
            return current
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        let book = element("catalog.item.fixture-audiobook", in: app)
        XCTAssertTrue(book.waitForExistence(timeout: 15), app.debugDescription)
        for _ in 0..<8 where !book.hasFocus { remote.press(.down) }
        XCTAssertTrue(book.hasFocus, app.debugDescription)
        remote.press(.select)

        let opening = app.buttons["Opening"].firstMatch
        let journey = app.buttons["Night Journey"].firstMatch
        XCTAssertTrue(journey.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(journey.value as? String, "0:12")
        for _ in 0..<9 where !opening.hasFocus && !journey.hasFocus { remote.press(.down) }
        if opening.hasFocus { remote.press(.right) }
        XCTAssertTrue(journey.hasFocus, app.debugDescription)
        let before = try await receipt()
        XCTAssertTrue(before.events.isEmpty)
        remote.press(.select)

        let title = app.staticTexts["playback.audio.title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(title.label, "The Evening Train")
        let current = app.staticTexts["playback.audio.chapter.current"].firstMatch
        XCTAssertTrue(current.wait(for: \.label, toEqual: "Night Journey", timeout: 8), app.debugDescription)
        let started = try await waitForReceipt { $0.streams > 0 && $0.events.contains { $0.event == "Playing" } }
        let starts = started.events.filter { $0.event == "Playing" }
        XCTAssertEqual(starts.count, 1)
        XCTAssertEqual(starts.first?.position, 120_000_000)
        XCTAssertEqual(starts.first?.source, "narration")
        XCTAssertEqual(starts.first?.session, "audiobook-session")
        XCTAssertFalse(started.events.contains { $0.event == "Stopped" })

        remote.press(.menu)
        XCTAssertTrue(title.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(journey.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(journey.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        let closed = try await waitForReceipt { $0.events.contains { $0.event == "Stopped" } }
        XCTAssertEqual(closed.events.filter { $0.event == "Stopped" }.count, 1)
        XCTAssertTrue(closed.events.allSatisfy { $0.item == "fixture-audiobook" && $0.source == "narration" && $0.session == "audiobook-session" })
    }

    private struct TVPlaylistEvent: Decodable {
        let event: String
        let item: String
        let ticks: Int64?
        let offset: Int?
        let members: [String]?
        let source: String?
        let session: String?
        let paused: Bool?
        let route: String?
    }

    private func tvPlaylistReceipt(_ baseURL: URL) async throws -> [TVPlaylistEvent] {
        struct Receipt: Decodable { let events: [TVPlaylistEvent] }
        let (data, response) = try await URLSession.shared.data(from: baseURL.appending(path: "episode-browser-state"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        return try JSONDecoder().decode(Receipt.self, from: data).events
    }

    private func hasTVPlaylistFocus(_ control: XCUIElement) -> Bool {
        control.exists && (control.hasFocus || control.otherElements.firstMatch.exists && control.otherElements.firstMatch.hasFocus)
    }

    @MainActor
    @discardableResult
    private func openTVRoadTripPlaylist(_ app: XCUIApplication, remote: XCUIRemote) -> XCUIElement {
        openTVSavedTitleList("Playlists", named: "Road Trip Playlist", in: app, remote: remote)
    }

    @MainActor
    private func openTVSavedTitleList(_ name: String, named selectedName: String, in app: XCUIApplication,
                                      remote: XCUIRemote) -> XCUIElement {
        app.launch()
        let libraries = element("Libraries", in: app)
        XCTAssertTrue(libraries.waitForExistence(timeout: 15), app.debugDescription)
        for _ in 0..<6 where !hasTVPlaylistFocus(libraries) && !hasTVPlaylistFocus(element("Home", in: app)) { remote.press(.up) }
        if !hasTVPlaylistFocus(libraries) { remote.press(.right) }
        XCTAssertTrue(hasTVPlaylistFocus(libraries), app.debugDescription)
        remote.press(.select)
        let savedList = element(name, in: app)
        XCTAssertTrue(savedList.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<18 where !hasTVPlaylistFocus(savedList) { remote.press(.down) }
        XCTAssertTrue(hasTVPlaylistFocus(savedList), app.debugDescription)
        remote.press(.select)
        let selected = element(selectedName, in: app)
        XCTAssertTrue(selected.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<6 where !hasTVPlaylistFocus(selected) { remote.press(.down) }
        XCTAssertTrue(hasTVPlaylistFocus(selected), app.debugDescription)
        remote.press(.select)

        return selected
    }

    // Pinned BoxSet Details opens a release-ordered member on its authorized server.
    @MainActor
    func testAppleTVJellyfinCollectionOpensExactOrderedMemberAndRestoresFocus() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_TV_JELLYFIN_COLLECTION_DETAILS_FIXTURE"],
              let baseURL = URL(string: address), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Apple TV Jellyfin Collection Details fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let collection = openTVSavedTitleList("Collections", named: "Cinema Duology", in: app, remote: remote)
        let details = app.navigationBars["Details"]
        XCTAssertTrue(details.waitForExistence(timeout: 8), "Opening the selected collection must keep its Details on the stack.")
        XCTAssertTrue(app.staticTexts["The verified Cinema Duology synopsis."].waitForExistence(timeout: 8), app.debugDescription)
        let first = app.buttons["catalog.item.11111111111111111111111111111111"].firstMatch
        let selectedID = "22222222222222222222222222222222"
        let second = app.buttons["catalog.item." + selectedID].firstMatch
        for _ in 0..<12 where !hasTVPlaylistFocus(first) && !hasTVPlaylistFocus(second) { remote.press(.down) }
        if !hasTVPlaylistFocus(first) && hasTVPlaylistFocus(second) { remote.press(.left) }
        XCTAssertTrue(hasTVPlaylistFocus(first), app.debugDescription)
        XCTAssertEqual(first.label, "First Voyage")
        remote.press(.right)
        XCTAssertTrue(hasTVPlaylistFocus(second), app.debugDescription)
        XCTAssertEqual(second.label, "Second Voyage")

        let before = try await tvPlaylistReceipt(baseURL)
        XCTAssertEqual(Set(before.filter { $0.event == "collection-members" }.map(\.item)), ["cinema-duology"])
        XCTAssertTrue(before.filter { $0.event == "member-details" }.isEmpty)
        remote.press(.select)
        let memberSynopsis = app.staticTexts["The verified Second Voyage synopsis."].firstMatch
        XCTAssertTrue(memberSynopsis.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.staticTexts["The verified First Voyage synopsis."].exists)

        remote.press(.menu)
        XCTAssertTrue(memberSynopsis.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(second.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertTrue(details.exists)
        remote.press(.menu)
        XCTAssertTrue(app.navigationBars["Collections"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(collection.exists && hasTVPlaylistFocus(collection), app.debugDescription)
        XCTAssertFalse(details.exists)
        let events = try await tvPlaylistReceipt(baseURL)
        XCTAssertEqual(Set(events.filter { $0.event == "collection-details" }.map(\.item)), ["cinema-duology"])
        XCTAssertEqual(Set(events.filter { $0.event == "collection-members" }.map(\.item)), ["cinema-duology"])
        XCTAssertEqual(Set(events.filter { $0.event == "member-details" }.map(\.item)), [selectedID])
        XCTAssertFalse(events.contains { ["negotiate", "stream", "start", "stop"].contains($0.event) })
    }

    // Translate Classic BoxSet Details' release comparator to Siri Remote movement in the native rail.
    @MainActor
    func testAppleTVJellyfinCollectionRemoteFollowsReleaseOrderAndReturnsToExactMember() async throws {
        guard let value = ProcessInfo.processInfo.environment["MOONFIN_TV_JELLYFIN_COLLECTION_CHRONOLOGY_FIXTURE"],
              let baseURL = URL(string: value), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Run with the Jellyfin Collection Details fixture in chronology mode.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let collection = openTVSavedTitleList("Collections", named: "Cinema Duology", in: app, remote: remote)
        XCTAssertTrue(app.staticTexts["The verified Cinema Duology synopsis."].waitForExistence(timeout: 8), app.debugDescription)
        let earliestID = "11111111111111111111111111111111"
        let secondID = "22222222222222222222222222222222"
        let earliest = app.buttons["catalog.item." + earliestID].firstMatch
        let second = app.buttons["catalog.item." + secondID].firstMatch
        XCTAssertTrue(second.waitForExistence(timeout: 8))
        XCTAssertTrue(earliest.waitForExistence(timeout: 8), "Show the earliest title even when it sorts past the first server page.")
        XCTAssertLessThan(earliest.frame.midX, second.frame.midX, "Release date leads alphabetical title order.")
        for _ in 0..<12 where !hasTVPlaylistFocus(earliest) && !hasTVPlaylistFocus(second) { remote.press(.down) }
        if !hasTVPlaylistFocus(earliest) && hasTVPlaylistFocus(second) { remote.press(.left) }
        XCTAssertTrue(hasTVPlaylistFocus(earliest), app.debugDescription)
        XCTAssertEqual(earliest.label, "Zulu First Voyage")
        remote.press(.right)
        XCTAssertTrue(hasTVPlaylistFocus(second), app.debugDescription)
        XCTAssertEqual(second.label, "Alpha Second Voyage")

        remote.press(.select)
        let synopsis = app.staticTexts["The verified Second Voyage synopsis."].firstMatch
        XCTAssertTrue(synopsis.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(synopsis.waitForNonExistence(timeout: 8))
        XCTAssertTrue(second.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(app.navigationBars["Collections"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(hasTVPlaylistFocus(collection), app.debugDescription)

        let events = try await tvPlaylistReceipt(baseURL)
        let pages = events.filter { $0.event == "collection-members" }
        XCTAssertEqual(Set(pages.map(\.item)), ["cinema-duology"])
        XCTAssertEqual(Set(pages.compactMap(\.offset)), [0, 60])
        XCTAssertTrue(pages.contains { $0.offset == 60 && $0.members?.contains(earliestID) == true })
        XCTAssertEqual(Set(events.filter { $0.event == "collection-details" }.map(\.item)), ["cinema-duology"])
        XCTAssertEqual(Set(events.filter { $0.event == "member-details" }.map(\.item)), [secondID])
        XCTAssertFalse(events.contains { ["negotiate", "stream", "start", "stop"].contains($0.event) })
    }

    // Pinned BoxSet Play uses the flattened authorized queue and resumes its first partial item.
    @MainActor
    func testAppleTVJellyfinCollectionPlaysAuthorizedQueueAndRestoresActionFocus() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let value = environment["MOONFIN_TV_JELLYFIN_PLAYLIST_FIXTURE"],
              let baseURL = URL(string: value), baseURL.host == "127.0.0.1",
              let mode = environment["MOONFIN_TV_JELLYFIN_COLLECTION_PLAYBACK_MODE"] else {
            throw XCTSkip("Run with the disposable Apple TV Jellyfin Collection playback fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let selected = openTVSavedTitleList("Collections", named: "Cinema Duology", in: app, remote: remote)
        XCTAssertTrue(app.staticTexts["The verified Cinema Duology synopsis."].waitForExistence(timeout: 8))
        let play = app.buttons["detail.play-container"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 8), "Jellyfin Apple TV Box Set Details needs a primary Play or Resume action.")
        let resumes = mode == "resume"
        let orderMode = environment["MOONFIN_TV_JELLYFIN_COLLECTION_ORDER_MODE"]
        let usesSavedOrder = orderMode == "saved"
        XCTAssertTrue(play.wait(for: \.label, toEqual: resumes ? "Resume" : "Play", timeout: 8), app.debugDescription)
        for _ in 0..<5 where !hasTVPlaylistFocus(play) { remote.press(.down) }
        for _ in 0..<5 where !hasTVPlaylistFocus(play) { remote.press(.left) }
        XCTAssertTrue(hasTVPlaylistFocus(play), app.debugDescription)
        let before = try await tvPlaylistReceipt(baseURL)
        XCTAssertFalse(before.contains { ["negotiate", "stream", "start", "progress", "stop"].contains($0.event) })

        remote.press(.select)
        let close = app.playerCloseControl
        XCTAssertTrue(close.waitForExistence(timeout: 12), app.debugDescription)
        let opening = "11111111111111111111111111111111"
        let episode = "22222222222222222222222222222222"
        let closing = "33333333333333333333333333333333"
        let audio = "55555555555555555555555555555555"
        let expected = usesSavedOrder ? closing : resumes ? episode : opening
        let startTicks: Int64 = resumes ? 80_000_000 : 0
        func awaitReceipt(_ predicate: ([TVPlaylistEvent]) -> Bool) async throws -> [TVPlaylistEvent] {
            let deadline = ContinuousClock.now + .seconds(12)
            var events = try await tvPlaylistReceipt(baseURL)
            while !predicate(events) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(250))
                events = try await tvPlaylistReceipt(baseURL)
            }
            return events
        }
        let playing = try await awaitReceipt { $0.contains { $0.event == "progress" && ($0.ticks ?? 0) > startTicks } }
        XCTAssertTrue(playing.contains { $0.event == "progress" && $0.item == expected && ($0.ticks ?? 0) > startTicks })
        XCTAssertEqual(playing.filter { $0.event == "start" }.map(\.item), [expected])
        XCTAssertEqual(playing.first { $0.event == "start" }?.ticks, startTicks)
        let stream = try XCTUnwrap(playing.first { $0.event == "stream" })
        XCTAssertEqual(stream.source, String(repeating: usesSavedOrder ? "c" : resumes ? "b" : "a", count: 32))
        XCTAssertEqual(stream.session, "session-" + expected)

        let queue = openTVPlaylistPlaybackQueue(app, remote: remote)
        let next = usesSavedOrder ? [episode, opening, audio] : resumes ? [closing, audio] : [episode, closing, audio]
        let pending = next.map { id in
            app.buttons["playback.queue.item." + id].firstMatch
        }
        for row in pending { XCTAssertTrue(row.exists, app.debugDescription) }
        XCTAssertEqual(pending.map(\.frame.midY), pending.map(\.frame.midY).sorted())
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "playback.queue.item.")).count,
                       pending.count)
        let inspected = try await tvPlaylistReceipt(baseURL)
        XCTAssertEqual(inspected.filter { $0.event == "negotiate" }.map(\.item), [expected])
        XCTAssertFalse(inspected.contains { ["stopping", "stop"].contains($0.event) })

        remote.press(.menu)
        XCTAssertTrue(queue.waitForNonExistence(timeout: 8), app.debugDescription)
        for _ in 0..<3 {
            if close.waitForNonExistence(timeout: 2) { break }
            remote.press(.menu)
        }
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(play.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(app.navigationBars["Collections"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(hasTVPlaylistFocus(selected), app.debugDescription)
        let events = try await awaitReceipt { $0.contains { $0.event == "stop" } }
        XCTAssertEqual(events.filter { $0.event == "negotiate" }.map(\.item), [expected])
        XCTAssertEqual(events.filter { $0.event == "stop" }.map(\.item), [expected])
        XCTAssertEqual(Set(events.filter { $0.event == "stream" }.map(\.item)), [expected])
        if orderMode != nil {
            let reads = events.filter { $0.event == "collection-order" }
            XCTAssertEqual(Set(reads.map(\.item)), ["cinema-duology"])
            XCTAssertEqual(Set(reads.compactMap(\.route)), ["/scope/Moonfin/Collections/cinema-duology/Order"])
        }
        XCTAssertEqual(Set(events.filter { ["collection-playable", "collection-server-order"].contains($0.event) }.map(\.item)),
                       ["cinema-duology"])
        if !usesSavedOrder {
            XCTAssertEqual(Set(events.filter { $0.event == "collection-series" }.map(\.item)), ["44444444444444444444444444444444"])
        }
    }

    // The pinned Box Set Playlist Sort dialog reorders the full playable index and restores focus.
    @MainActor
    func testAppleTVJellyfinCollectionPlaylistSortUsesTheWholeIndexAndThenPlaysThatOrder() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_TV_JELLYFIN_COLLECTION_SORT"] == "1",
              let value = environment["MOONFIN_TV_JELLYFIN_PLAYLIST_FIXTURE"], let baseURL = URL(string: value),
              baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Run with the authorized Apple TV Collection playlist sort fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let collection = openTVSavedTitleList("Collections", named: "Cinema Duology", in: app, remote: remote)
        let showOrder = app.buttons["detail.collection-playlist"]
        XCTAssertTrue(showOrder.waitForExistence(timeout: 8), "Collection Details needs a Siri Remote Playlist Order action.")
        let play = app.buttons["detail.play-container"].firstMatch
        func move(to target: XCUIElement, using direction: XCUIRemote.Button, count: Int = 6) {
            for _ in 0..<count where !hasTVPlaylistFocus(target) { remote.press(direction) }
            XCTAssertTrue(hasTVPlaylistFocus(target), app.debugDescription)
        }
        func row(_ id: String) -> XCUIElement {
            app.descendants(matching: .any)["detail.collection-playlist.item." + id].firstMatch
        }
        func choose(_ sort: String, using direction: XCUIRemote.Button = .down) {
            let matches = app.buttons.matching(identifier: "detail.collection-sort." + sort)
            let option = matches.firstMatch
            XCTAssertTrue(option.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<6 where !matches.allElementsBoundByIndex.contains(where: hasTVPlaylistFocus) {
                remote.press(direction)
            }
            XCTAssertTrue(matches.allElementsBoundByIndex.contains(where: hasTVPlaylistFocus), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(option.wait(for: \.isSelected, toEqual: true, timeout: 8), app.debugDescription)
        }
        func waitForStart() async throws -> [TVPlaylistEvent] {
            let deadline = ContinuousClock.now + .seconds(12)
            var events = try await tvPlaylistReceipt(baseURL)
            while !events.contains(where: { $0.event == "progress" && ($0.ticks ?? 0) > 0 }),
                  ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(250))
                events = try await tvPlaylistReceipt(baseURL)
            }
            return events
        }

        let opening = "11111111111111111111111111111111"
        let episode = "22222222222222222222222222222222"
        let closing = "33333333333333333333333333333333"
        let latest = String(format: "%032llx", 260 as Int64)
        for _ in 0..<4 where !hasTVPlaylistFocus(play) { remote.press(.down) }
        for _ in 0..<4 where !hasTVPlaylistFocus(play) { remote.press(.left) }
        XCTAssertTrue(hasTVPlaylistFocus(play), app.debugDescription)
        move(to: showOrder, using: .right)
        remote.press(.select)
        let server = app.buttons["detail.collection-sort.server"].firstMatch
        XCTAssertTrue(server.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(row(closing).waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(server.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(showOrder.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(row(closing).waitForExistence(timeout: 8), app.debugDescription)

        choose("server")
        XCTAssertTrue(row(opening).waitForExistence(timeout: 8))
        XCTAssertLessThan(row(opening).frame.midY, row(episode).frame.midY)
        choose("title")
        XCTAssertTrue(row(closing).waitForExistence(timeout: 8))
        XCTAssertLessThan(row(closing).frame.midY, row("55555555555555555555555555555555").frame.midY)
        choose("releaseDescending")
        XCTAssertTrue(row(latest).waitForExistence(timeout: 8), "A release from the second page must move to the front.")
        XCTAssertGreaterThan(row(latest).frame.width, 0)
        XCTAssertLessThan(row(latest).frame.midY, app.frame.maxY)
        XCTAssertEqual(row(latest).label, "Zeta Latest Filing")
        choose("releaseAscending", using: .up)
        XCTAssertTrue(row(episode).waitForExistence(timeout: 8))
        XCTAssertLessThan(row(episode).frame.midY, row(closing).frame.midY)

        let sorted = try await tvPlaylistReceipt(baseURL)
        let pages = sorted.filter { $0.event == "collection-playable" }
        XCTAssertEqual(Set(pages.map(\.item)), ["cinema-duology"])
        XCTAssertEqual(Set(pages.compactMap(\.offset)), [0, 60])
        XCTAssertTrue(pages.contains { $0.offset == 60 && $0.members?.contains(latest) == true })
        XCTAssertFalse(sorted.contains { ["collection-order-write", "negotiate", "stream", "start", "stop"].contains($0.event) })
        remote.press(.menu)
        XCTAssertTrue(server.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(showOrder.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)

        move(to: play, using: .left)
        remote.press(.select)
        let close = app.playerCloseControl
        XCTAssertTrue(close.waitForExistence(timeout: 12), app.debugDescription)
        let playing = try await waitForStart()
        let started = try XCTUnwrap(playing.first { $0.event == "start" })
        XCTAssertEqual(started.item, episode)
        XCTAssertEqual(started.ticks, 0)
        XCTAssertTrue(playing.contains { $0.event == "stream" && $0.item == episode
            && $0.source == String(repeating: "b", count: 32) && $0.session == "session-" + episode })
        let queue = openTVPlaylistPlaybackQueue(app, remote: remote)
        let next = app.buttons["playback.queue.item." + closing].firstMatch
        let afterNext = app.buttons["playback.queue.item." + opening].firstMatch
        XCTAssertTrue(next.exists && afterNext.exists, app.debugDescription)
        XCTAssertLessThan(next.frame.midY, afterNext.frame.midY)
        remote.press(.menu)
        XCTAssertTrue(queue.waitForNonExistence(timeout: 8), app.debugDescription)
        for _ in 0..<3 {
            if close.waitForNonExistence(timeout: 2) { break }
            remote.press(.menu)
        }
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(play.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(app.navigationBars["Collections"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(hasTVPlaylistFocus(collection), app.debugDescription)
        let ended = try await tvPlaylistReceipt(baseURL)
        XCTAssertEqual(ended.filter { $0.event == "negotiate" }.map(\.item), [episode])
        XCTAssertEqual(ended.filter { $0.event == "stop" }.map(\.item), [episode])
        XCTAssertFalse(ended.contains { $0.event == "collection-order-write" })
    }

    // The pinned Playlist row starts at that index in the entire displayed queue.
    @MainActor
    func testAppleTVJellyfinCollectionPlaylistStartsTheExactFocusedEpisodeAndRestoresItsRow() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let mode = environment["MOONFIN_TV_JELLYFIN_COLLECTION_ROW_MODE"],
              let value = environment["MOONFIN_TV_JELLYFIN_PLAYLIST_FIXTURE"], let baseURL = URL(string: value),
              baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated Apple TV Collection playlist row fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let collection = openTVSavedTitleList("Collections", named: "Cinema Duology", in: app, remote: remote)
        let play = app.buttons["detail.play-container"].firstMatch
        let showOrder = app.buttons["detail.collection-playlist"].firstMatch
        XCTAssertTrue(showOrder.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<4 where !hasTVPlaylistFocus(play) { remote.press(.down) }
        for _ in 0..<4 where !hasTVPlaylistFocus(play) { remote.press(.left) }
        XCTAssertTrue(hasTVPlaylistFocus(play), app.debugDescription)
        for _ in 0..<6 where !hasTVPlaylistFocus(showOrder) { remote.press(.right) }
        XCTAssertTrue(hasTVPlaylistFocus(showOrder), app.debugDescription)
        remote.press(.select)

        let titleOptions = app.buttons.matching(identifier: "detail.collection-sort.title")
        let title = titleOptions.firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<6 where !titleOptions.allElementsBoundByIndex.contains(where: hasTVPlaylistFocus) { remote.press(.down) }
        XCTAssertTrue(titleOptions.allElementsBoundByIndex.contains(where: hasTVPlaylistFocus), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(title.wait(for: \.isSelected, toEqual: true, timeout: 8), app.debugDescription)

        let episode = "22222222222222222222222222222222"
        let opening = "11111111111111111111111111111111"
        let rows = app.descendants(matching: .any).matching(identifier: "detail.collection-playlist.item." + episode)
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<10 where !rows.allElementsBoundByIndex.contains(where: hasTVPlaylistFocus) { remote.press(.down) }
        XCTAssertTrue(rows.allElementsBoundByIndex.contains(where: hasTVPlaylistFocus), app.debugDescription)
        let before = try await tvPlaylistReceipt(baseURL)
        XCTAssertFalse(before.contains { ["negotiate", "stream", "start", "stop"].contains($0.event) })
        if mode == "revoked" {
            var revoke = URLRequest(url: baseURL.appending(path: "collection-playlist-fixture/revoke-nested"))
            revoke.httpMethod = "POST"
            revoke.setValue("revoke-nested", forHTTPHeaderField: "X-Moonfin-Fixture")
            let (_, response) = try await URLSession.shared.data(for: revoke)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        }
        remote.press(.select)

        let close = app.playerCloseControl
        if mode == "revoked" {
            let unavailable = app.alerts["Playback Unavailable"]
            XCTAssertTrue(unavailable.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(close.exists, app.debugDescription)
            XCTAssertTrue(title.exists, app.debugDescription)
            let denied = try await tvPlaylistReceipt(baseURL)
            let refreshed = try XCTUnwrap(denied.last { $0.event == "collection-playable" })
            XCTAssertFalse(refreshed.members?.contains(episode) ?? true)
            XCTAssertFalse(denied.contains { ["negotiate", "stream", "start", "stop"].contains($0.event) })
            return
        }

        XCTAssertTrue(close.waitForExistence(timeout: 10), "Select must start the exact focused Episode in the sorted playlist.")
        XCTAssertFalse(title.exists, app.debugDescription)
        func waitForEvents(where predicate: ([TVPlaylistEvent]) -> Bool) async throws -> [TVPlaylistEvent] {
            let deadline = ContinuousClock.now + .seconds(12)
            var current = try await tvPlaylistReceipt(baseURL)
            while !predicate(current), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(250))
                current = try await tvPlaylistReceipt(baseURL)
            }
            return current
        }
        let playing = try await waitForEvents { $0.contains { $0.event == "start" } }
        XCTAssertEqual(playing.filter { $0.event == "negotiate" }.map(\.item), [episode])
        let started = try XCTUnwrap(playing.first { $0.event == "start" })
        XCTAssertEqual(started.item, episode)
        XCTAssertEqual(started.ticks, 0)
        XCTAssertEqual(started.source, String(repeating: "b", count: 32))
        XCTAssertEqual(started.session, "session-" + episode)
        XCTAssertTrue(playing.contains { $0.event == "stream" && $0.item == episode && $0.source == started.source })

        let queue = openTVPlaylistPlaybackQueue(app, remote: remote)
        XCTAssertTrue(app.buttons["Previous: Hidden Soundtrack"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["playback.queue.item." + opening].firstMatch.exists, app.debugDescription)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "playback.queue.item.")).count, 1)
        remote.press(.menu)
        XCTAssertTrue(queue.waitForNonExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(title.wait(for: \.isSelected, toEqual: true, timeout: 8), app.debugDescription)
        let focusDeadline = ContinuousClock.now + .seconds(8)
        while !rows.allElementsBoundByIndex.contains(where: hasTVPlaylistFocus), ContinuousClock.now < focusDeadline {
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(rows.allElementsBoundByIndex.contains(where: hasTVPlaylistFocus), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(title.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(showOrder.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(app.navigationBars["Collections"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(hasTVPlaylistFocus(collection), app.debugDescription)

        let completed = try await waitForEvents { $0.contains { $0.event == "stop" } }
        XCTAssertEqual(completed.filter { $0.event == "negotiate" }.map(\.item), [episode])
        XCTAssertEqual(completed.filter { $0.event == "stop" }.map(\.item), [episode])
        XCTAssertEqual(Set(completed.filter { $0.event == "stream" }.map(\.item)), [episode])
        let stopped = try XCTUnwrap(completed.first { $0.event == "stop" })
        XCTAssertEqual(stopped.source, started.source)
        XCTAssertEqual(stopped.session, started.session)
    }

    // Translate pinned BoxSet Shuffle's top-level and single-loaded-row recursive membership rules.
    @MainActor
    func testAppleTVJellyfinCollectionShufflesOnlyItsAuthorizedPlayableCandidates() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let value = environment["MOONFIN_TV_JELLYFIN_PLAYLIST_FIXTURE"],
              let baseURL = URL(string: value), baseURL.host == "127.0.0.1",
              let mode = environment["MOONFIN_TV_JELLYFIN_COLLECTION_SHUFFLE_MODE"] else {
            throw XCTSkip("Run with the disposable Apple TV Jellyfin Collection Shuffle fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let selected = openTVSavedTitleList("Collections", named: "Cinema Duology", in: app, remote: remote)
        let fallback = mode == "recursive-fallback"
        let visibleMember = fallback ? "44444444444444444444444444444444" : "11111111111111111111111111111111"
        XCTAssertTrue(app.buttons["catalog.item." + visibleMember].waitForExistence(timeout: 8), app.debugDescription)
        let play = app.buttons["detail.play-container"].firstMatch
        let shuffle = app.buttons["Shuffle"].firstMatch
        XCTAssertTrue(shuffle.waitForExistence(timeout: 8), "The selected Box Set should offer Shuffle.")
        for _ in 0..<4 where !hasTVPlaylistFocus(play) && !hasTVPlaylistFocus(shuffle) { remote.press(.down) }
        for _ in 0..<4 where !hasTVPlaylistFocus(shuffle) { remote.press(.right) }
        XCTAssertTrue(hasTVPlaylistFocus(shuffle), app.debugDescription)
        let before = try await tvPlaylistReceipt(baseURL)
        XCTAssertFalse(before.contains { ["negotiate", "stream", "start", "stop"].contains($0.event) })
        remote.press(.select)

        let close = app.playerCloseControl
        XCTAssertTrue(close.waitForExistence(timeout: 12), app.debugDescription)
        func until(_ predicate: ([TVPlaylistEvent]) -> Bool) async throws -> [TVPlaylistEvent] {
            let deadline = ContinuousClock.now + .seconds(12)
            var events = try await tvPlaylistReceipt(baseURL)
            while !predicate(events) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(250))
                events = try await tvPlaylistReceipt(baseURL)
            }
            return events
        }
        let playing = try await until { $0.contains { $0.event == "progress" && ($0.ticks ?? 0) > 0 } }
        let start = try XCTUnwrap(playing.first { $0.event == "start" })
        let opening = "11111111111111111111111111111111"
        let episode = "22222222222222222222222222222222"
        let closing = "33333333333333333333333333333333"
        let titles = fallback ? [episode: "Nested Episode", closing: "Second Nested Episode"]
                              : [opening: "Zulu Opening Movie", closing: "Alpha Closing Video"]
        let title = try XCTUnwrap(titles[start.item], "Shuffle must start an authorized playable member.")
        let pending = try XCTUnwrap(titles.keys.first { $0 != start.item })
        XCTAssertEqual(start.ticks, 0)
        XCTAssertTrue(playing.contains { $0.event == "progress" && $0.item == start.item && ($0.ticks ?? 0) > 0 })
        let stream = try XCTUnwrap(playing.first { $0.event == "stream" })
        let sourceCharacter = try XCTUnwrap([opening: "a", episode: "b", closing: "c"][start.item])
        XCTAssertEqual(stream.source, String(repeating: sourceCharacter, count: 32))
        XCTAssertEqual(stream.session, "session-" + start.item)

        let queue = openTVPlaylistPlaybackQueue(app, remote: remote)
        XCTAssertTrue(app.staticTexts[title].exists, app.debugDescription)
        XCTAssertTrue(app.buttons["playback.queue.item." + pending].exists, app.debugDescription)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "playback.queue.item.")).count, 1)
        let inspected = try await tvPlaylistReceipt(baseURL)
        let shuffleRequests = Array(inspected.dropFirst(before.count))
        XCTAssertEqual(shuffleRequests.filter { $0.event == "collection-server-order" }.map(\.item),
                       fallback ? [] : ["cinema-duology"])
        XCTAssertEqual(shuffleRequests.filter { $0.event == "collection-playable" }.map(\.item),
                       fallback ? ["cinema-duology"] : [])
        XCTAssertFalse(shuffleRequests.contains { $0.event == "collection-series" })
        XCTAssertFalse(inspected.contains { ["stopping", "stop"].contains($0.event) })
        XCTAssertEqual(inspected.filter { $0.event == "negotiate" }.map(\.item), [start.item])

        remote.press(.menu)
        XCTAssertTrue(queue.waitForNonExistence(timeout: 8), app.debugDescription)
        for _ in 0..<3 {
            if close.waitForNonExistence(timeout: 2) { break }
            remote.press(.menu)
        }
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(shuffle.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(app.navigationBars["Collections"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(hasTVPlaylistFocus(selected), app.debugDescription)
        let events = try await until { $0.contains { $0.event == "stop" } }
        XCTAssertEqual(events.filter { $0.event == "negotiate" }.map(\.item), [start.item])
        XCTAssertEqual(events.filter { $0.event == "start" }.map(\.item), [start.item])
        XCTAssertEqual(events.filter { $0.event == "stop" }.map(\.item), [start.item])
        XCTAssertEqual(Set(events.filter { $0.event == "stream" }.map(\.item)), [start.item])
    }

    // Nouveau selected playable artwork launches its exact Movie/Video from the flattened Box Set queue.
    @MainActor
    func testAppleTVJellyfinCollectionPlayPauseStartsTheFocusedVideoAndRestoresCard() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let value = environment["MOONFIN_TV_JELLYFIN_PLAYLIST_FIXTURE"],
              let baseURL = URL(string: value), baseURL.host == "127.0.0.1",
              environment["MOONFIN_TV_JELLYFIN_COLLECTION_PLAYBACK_MODE"] == "selected-member" else {
            throw XCTSkip("Run with the disposable Apple TV Jellyfin Collection selected member fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let collection = openTVSavedTitleList("Collections", named: "Cinema Duology", in: app, remote: remote)
        let synopsis = app.staticTexts["The verified Cinema Duology synopsis."]
        XCTAssertTrue(synopsis.waitForExistence(timeout: 8), app.debugDescription)
        let videoID = "33333333333333333333333333333333"
        let card = app.buttons["catalog.item." + videoID].firstMatch
        let series = app.buttons["catalog.item.44444444444444444444444444444444"].firstMatch
        let openingMovie = app.buttons["catalog.item.11111111111111111111111111111111"].firstMatch
        let members = [card, series, openingMovie]
        XCTAssertTrue(card.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<12 where !members.contains(where: hasTVPlaylistFocus) { remote.press(.down) }
        for _ in 0..<3 where !hasTVPlaylistFocus(card) {
            guard let focused = members.first(where: hasTVPlaylistFocus) else { break }
            remote.press(focused.frame.midX > card.frame.midX ? .left : .right)
        }
        XCTAssertTrue(hasTVPlaylistFocus(card), app.debugDescription)

        let close = app.playerCloseControl
        remote.press(.right)
        XCTAssertTrue(hasTVPlaylistFocus(series), app.debugDescription)
        remote.press(.playPause)
        XCTAssertFalse(close.waitForExistence(timeout: 2), "Play/Pause on the Series container leaves Details open.")
        remote.press(.left)
        XCTAssertTrue(hasTVPlaylistFocus(card), app.debugDescription)
        remote.press(.select)
        let memberSynopsis = app.staticTexts["The verified selected video synopsis."]
        XCTAssertTrue(memberSynopsis.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(close.exists)
        remote.press(.menu)
        XCTAssertTrue(card.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        let beforePlayback = try await tvPlaylistReceipt(baseURL)
        XCTAssertFalse(beforePlayback.contains { ["negotiate", "stream", "start", "stop"].contains($0.event) })

        remote.press(.playPause)
        XCTAssertTrue(close.waitForExistence(timeout: 12), "Play/Pause should start the focused Box Set Video.")
        func until(_ predicate: ([TVPlaylistEvent]) -> Bool) async throws -> [TVPlaylistEvent] {
            let deadline = ContinuousClock.now + .seconds(12)
            var events = try await tvPlaylistReceipt(baseURL)
            while !predicate(events) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(250))
                events = try await tvPlaylistReceipt(baseURL)
            }
            return events
        }
        let opening: Int64 = 110_000_000
        let started = try await until { $0.contains { $0.event == "progress" && ($0.ticks ?? 0) > opening } }
        XCTAssertTrue(started.contains { $0.event == "progress" && $0.item == videoID && ($0.ticks ?? 0) > opening })
        XCTAssertEqual(started.filter { $0.event == "start" }.map(\.item), [videoID])
        XCTAssertEqual(started.first { $0.event == "start" }?.ticks, opening)
        let stream = try XCTUnwrap(started.first { $0.event == "stream" })
        XCTAssertEqual(stream.source, String(repeating: "c", count: 32))
        XCTAssertEqual(stream.session, "session-" + videoID)

        let queue = openTVPlaylistPlaybackQueue(app, remote: remote)
        XCTAssertTrue(app.staticTexts["Alpha Closing Video"].exists, app.debugDescription)
        XCTAssertTrue(app.buttons["playback.queue.item.55555555555555555555555555555555"].exists, app.debugDescription)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "playback.queue.item.")).count, 1)
        let inspected = try await tvPlaylistReceipt(baseURL)
        XCTAssertEqual(inspected.filter { $0.event == "negotiate" }.map(\.item), [videoID])
        XCTAssertFalse(inspected.contains { ["stopping", "stop"].contains($0.event) })

        remote.press(.menu)
        XCTAssertTrue(queue.waitForNonExistence(timeout: 8), app.debugDescription)
        for _ in 0..<3 {
            if close.waitForNonExistence(timeout: 2) { break }
            remote.press(.menu)
        }
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(synopsis.exists, app.debugDescription)
        XCTAssertTrue(card.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(app.navigationBars["Collections"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(hasTVPlaylistFocus(collection), app.debugDescription)

        let stopped = try await until { $0.contains { $0.event == "stop" } }
        XCTAssertEqual(stopped.filter { $0.event == "negotiate" }.map(\.item), [videoID])
        XCTAssertEqual(Set(stopped.filter { $0.event == "stream" }.map(\.item)), [videoID])
        XCTAssertEqual(stopped.filter { $0.event == "stop" }.map(\.item), [videoID])
        XCTAssertEqual(Set(stopped.dropFirst(beforePlayback.count)
            .filter { ["collection-server-order", "collection-playable"].contains($0.event) }.map(\.item)), ["cinema-duology"])
    }

    // Pinned playFromQueue stops the old item before selecting the next authorized media type.
    @MainActor
    func testAppleTVJellyfinCollectionQueueWaitsForVideoStopBeforeOpeningAudio() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let value = environment["MOONFIN_TV_JELLYFIN_PLAYLIST_FIXTURE"],
              let baseURL = URL(string: value), baseURL.host == "127.0.0.1",
              let stopMode = environment["MOONFIN_TV_JELLYFIN_COLLECTION_MIXED_STOP"] else {
            throw XCTSkip("Run with the disposable mixed-media Jellyfin Collection fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let collection = openTVSavedTitleList("Collections", named: "Cinema Duology", in: app, remote: remote)
        let video = "11111111111111111111111111111111"
        let audio = "22222222222222222222222222222222"
        let laterVideo = "33333333333333333333333333333333"
        let videoSource = String(repeating: "a", count: 32)
        let audioSource = String(repeating: "b", count: 32)
        let videoSession = "session-" + video
        let audioSession = "session-" + audio
        let card = app.buttons["catalog.item." + video].firstMatch
        let cards = [card, app.buttons["catalog.item." + audio].firstMatch, app.buttons["catalog.item." + laterVideo].firstMatch]
        XCTAssertTrue(card.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<8 where !cards.contains(where: hasTVPlaylistFocus) { remote.press(.down) }
        for _ in 0..<4 where !hasTVPlaylistFocus(card) {
            guard let focused = cards.first(where: hasTVPlaylistFocus) else { break }
            remote.press(focused.frame.midX > card.frame.midX ? .left : .right)
        }
        XCTAssertTrue(hasTVPlaylistFocus(card), app.debugDescription)
        let close = app.playerCloseControl
        func waitForReceipt(_ predicate: ([TVPlaylistEvent]) -> Bool) async throws -> [TVPlaylistEvent] {
            let deadline = ContinuousClock.now + .seconds(15)
            var events = try await tvPlaylistReceipt(baseURL)
            while !predicate(events) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(250))
                events = try await tvPlaylistReceipt(baseURL)
            }
            return events
        }
        let before = try await tvPlaylistReceipt(baseURL)
        XCTAssertFalse(before.contains { ["negotiate", "stream", "start", "stop"].contains($0.event) })
        remote.press(.playPause)
        XCTAssertTrue(close.waitForExistence(timeout: 12), app.debugDescription)
        let playing = try await waitForReceipt {
            $0.contains { $0.event == "progress" && $0.item == video && ($0.ticks ?? 0) > 0 }
        }
        XCTAssertEqual(playing.filter { $0.event == "start" }.map(\.item), [video])
        let initial = try XCTUnwrap(playing.first { $0.event == "start" })
        XCTAssertEqual(initial.source, videoSource)
        XCTAssertEqual(initial.session, videoSession)

        let videoQueue = openTVPlaylistPlaybackQueue(app, remote: remote)
        let audioRow = app.buttons["playback.queue.item." + audio].firstMatch
        let laterRow = app.buttons["playback.queue.item." + laterVideo].firstMatch
        XCTAssertTrue(audioRow.exists && laterRow.exists, app.debugDescription)
        XCTAssertLessThan(audioRow.frame.midY, laterRow.frame.midY)
        func audioRowIsFocused() -> Bool {
            audioRow.hasFocus || app.cells.containing(.button, identifier: audioRow.identifier)
                .allElementsBoundByIndex.contains(where: \.hasFocus)
        }
        for _ in 0..<6 where !audioRowIsFocused() { remote.press(.down) }
        XCTAssertTrue(audioRowIsFocused(), app.debugDescription)
        let inspected = try await tvPlaylistReceipt(baseURL)
        XCTAssertFalse(inspected.contains { $0.item == audio && ["negotiate", "stream", "start"].contains($0.event) })
        XCTAssertFalse(inspected.contains { $0.event == "stopping" })
        remote.press(.select)
        XCTAssertTrue(videoQueue.waitForNonExistence(timeout: 8), app.debugDescription)

        let rejects = stopMode == "reject"
        let requestEvent = rejects ? "stop-rejected" : "stopping"
        let waiting = try await waitForReceipt { $0.contains { $0.event == requestEvent && $0.item == video } }
        let requested = try XCTUnwrap(waiting.first { $0.event == "stopping" && $0.item == video })
        XCTAssertEqual(requested.source, videoSource)
        XCTAssertEqual(requested.session, videoSession)
        try await Task.sleep(for: .seconds(2))
        let held = try await tvPlaylistReceipt(baseURL)
        XCTAssertEqual(held.filter { $0.event == "negotiate" }.map(\.item), [video])
        XCTAssertFalse(held.contains { $0.event == "stop" })
        XCTAssertFalse(held.contains { $0.item == audio && ["stream", "start"].contains($0.event) })

        if rejects {
            let alert = app.alerts["Playback Unavailable"]
            XCTAssertTrue(alert.waitForExistence(timeout: 8), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(alert.waitForNonExistence(timeout: 8), app.debugDescription)
            let stoppedAt = try XCTUnwrap(requested.ticks)
            let continued = try await waitForReceipt {
                $0.dropFirst(waiting.count).contains {
                    $0.event == "progress" && $0.item == video && $0.source == videoSource
                        && $0.session == videoSession && $0.paused == false && ($0.ticks ?? 0) > stoppedAt
                }
            }
            XCTAssertTrue(continued.dropFirst(waiting.count).contains {
                $0.event == "progress" && $0.item == video && $0.source == videoSource
                    && $0.session == videoSession && $0.paused == false && ($0.ticks ?? 0) > stoppedAt
            })
            XCTAssertTrue(app.staticTexts["Opening Camera Roll"].exists)
            XCTAssertTrue(close.exists)
        } else {
            var release = URLRequest(url: baseURL.appending(path: "next-up-fixture/release"))
            release.httpMethod = "POST"
            release.setValue("release-next-up", forHTTPHeaderField: "X-Moonfin-Fixture")
            let (_, response) = try await URLSession.shared.data(for: release)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let switched = try await waitForReceipt {
                $0.contains { $0.event == "progress" && $0.item == audio && ($0.ticks ?? 0) > 0 }
            }
            let accepted = try XCTUnwrap(switched.firstIndex { $0.event == "stop" && $0.item == video })
            let negotiated = try XCTUnwrap(switched.firstIndex { $0.event == "negotiate" && $0.item == audio })
            let received = try XCTUnwrap(switched.firstIndex { $0.event == "stream" && $0.item == audio })
            let started = try XCTUnwrap(switched.firstIndex { $0.event == "start" && $0.item == audio })
            XCTAssertLessThan(accepted, negotiated)
            XCTAssertLessThan(negotiated, received)
            XCTAssertLessThan(received, started)
            XCTAssertEqual(switched[accepted].source, videoSource)
            XCTAssertEqual(switched[accepted].session, videoSession)
            XCTAssertEqual(switched[received].source, audioSource)
            XCTAssertEqual(switched[received].session, audioSession)
            XCTAssertEqual(switched[received].route, "/scope/Audio/" + audio + "/stream")
            XCTAssertEqual(switched[started].ticks, 0)
            XCTAssertEqual(switched[started].source, audioSource)
            XCTAssertEqual(switched[started].session, audioSession)
            XCTAssertTrue(app.staticTexts["playback.music.artist"].firstMatch.wait(
                for: \.label, toEqual: "Fixture Quartet", timeout: 8), app.debugDescription)

            let audioQueue = openTVCollectionAudioQueue(app, remote: remote)
            XCTAssertTrue(app.staticTexts["Harbor Soundtrack"].exists)
            XCTAssertTrue(app.buttons["Previous: Opening Camera Roll"].exists)
            XCTAssertFalse(audioRow.exists)
            XCTAssertTrue(laterRow.exists)
            let inspectedAudio = try await tvPlaylistReceipt(baseURL)
            XCTAssertEqual(inspectedAudio.filter { $0.event == "negotiate" }.map(\.item), [video, audio])
            XCTAssertEqual(inspectedAudio.filter { $0.event == "stop" }.map(\.item), [video])
            remote.press(.menu)
            XCTAssertTrue(audioQueue.waitForNonExistence(timeout: 8), app.debugDescription)
        }

        for _ in 0..<3 {
            if close.waitForNonExistence(timeout: 2) { break }
            remote.press(.menu)
        }
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(card.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(app.navigationBars["Collections"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(hasTVPlaylistFocus(collection), app.debugDescription)
        let exited = try await waitForReceipt { $0.contains { $0.event == "stop" && $0.item == (rejects ? video : audio) } }
        XCTAssertEqual(exited.filter { $0.event == "negotiate" }.map(\.item), rejects ? [video] : [video, audio])
        XCTAssertEqual(exited.filter { $0.event == "stop" }.map(\.item), rejects ? [video] : [video, audio])
        XCTAssertEqual(Set(exited.filter { $0.event == "stream" }.map(\.item)), rejects ? [video] : [video, audio])
    }

    @MainActor
    private func openTVCollectionAudioQueue(_ app: XCUIApplication, remote: XCUIRemote) -> XCUIElement {
        let queueButton = app.buttons["playback.queue"].firstMatch
        XCTAssertTrue(queueButton.waitForExistence(timeout: 8), app.debugDescription)
        let header = [app.buttons["playback.information.open"].firstMatch,
                      app.buttons["playback.lyrics"].firstMatch, queueButton, app.playerCloseControl]
        for direction in [XCUIRemote.Button.up, .up, .right, .up, .up, .left, .up, .left, .up, .right, .up]
        where !header.contains(where: hasTVPlaylistFocus) {
            remote.press(direction)
        }
        for _ in 0..<5 where !hasTVPlaylistFocus(queueButton) {
            guard let focused = header.first(where: hasTVPlaylistFocus) else { break }
            remote.press(focused.frame.midX > queueButton.frame.midX ? .left : .right)
        }
        XCTAssertTrue(hasTVPlaylistFocus(queueButton), app.debugDescription)
        remote.press(.select)
        let queue = app.navigationBars["Playback Queue"]
        XCTAssertTrue(queue.waitForExistence(timeout: 8), app.debugDescription)
        return queue
    }

    // The selected Video waits for the exact Stop from the active regular Box Set Audio.
    @MainActor
    func testAppleTVJellyfinCollectionQueueWaitsForAudioStopBeforeOpeningVideo() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let value = environment["MOONFIN_TV_JELLYFIN_PLAYLIST_FIXTURE"],
              let baseURL = URL(string: value), baseURL.host == "127.0.0.1",
              let stopMode = environment["MOONFIN_TV_JELLYFIN_COLLECTION_AUDIO_STOP"] else {
            throw XCTSkip("Run with the disposable Audio-first Jellyfin Collection fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let collection = openTVSavedTitleList("Collections", named: "Cinema Duology", in: app, remote: remote)
        let play = app.buttons["detail.play-container"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<5 where !hasTVPlaylistFocus(play) { remote.press(.down) }
        for _ in 0..<5 where !hasTVPlaylistFocus(play) { remote.press(.left) }
        XCTAssertTrue(hasTVPlaylistFocus(play), app.debugDescription)
        remote.press(.select)

        let close = app.playerCloseControl
        let video = "11111111111111111111111111111111"
        let audio = "22222222222222222222222222222222"
        let otherVideo = "33333333333333333333333333333333"
        let audioSource = String(repeating: "b", count: 32)
        let videoSource = String(repeating: "a", count: 32)
        let audioSession = "session-" + audio
        let videoSession = "session-" + video
        func waitForReceipt(_ predicate: ([TVPlaylistEvent]) -> Bool) async throws -> [TVPlaylistEvent] {
            let deadline = ContinuousClock.now + .seconds(15)
            var events = try await tvPlaylistReceipt(baseURL)
            while !predicate(events) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(250))
                events = try await tvPlaylistReceipt(baseURL)
            }
            return events
        }
        XCTAssertTrue(close.waitForExistence(timeout: 12), app.debugDescription)
        let playing = try await waitForReceipt {
            $0.contains { $0.event == "progress" && $0.item == audio && ($0.ticks ?? 0) > 0 }
        }
        XCTAssertEqual(playing.filter { $0.event == "start" }.map(\.item), [audio])
        XCTAssertTrue(playing.contains { $0.event == "stream" && $0.item == audio && $0.source == audioSource
            && $0.session == audioSession && $0.route == "/scope/Audio/" + audio + "/stream" })
        let artist = app.staticTexts["playback.music.artist"].firstMatch
        XCTAssertTrue(artist.wait(for: \.label, toEqual: "Fixture Quartet", timeout: 8), app.debugDescription)

        let audioQueue = openTVCollectionAudioQueue(app, remote: remote)
        let videoRow = app.buttons["playback.queue.item." + video].firstMatch
        let otherRow = app.buttons["playback.queue.item." + otherVideo].firstMatch
        XCTAssertTrue(videoRow.exists && otherRow.exists, app.debugDescription)
        XCTAssertLessThan(videoRow.frame.midY, otherRow.frame.midY)
        func videoRowIsFocused() -> Bool {
            videoRow.hasFocus || app.cells.containing(.button, identifier: videoRow.identifier)
                .allElementsBoundByIndex.contains(where: \.hasFocus)
        }
        for _ in 0..<6 where !videoRowIsFocused() { remote.press(.down) }
        XCTAssertTrue(videoRowIsFocused(), app.debugDescription)
        let inspected = try await tvPlaylistReceipt(baseURL)
        XCTAssertFalse(inspected.contains { $0.event == "stopping" })
        XCTAssertEqual(inspected.filter { $0.event == "negotiate" }.map(\.item), [audio])
        remote.press(.select)
        XCTAssertTrue(audioQueue.waitForNonExistence(timeout: 8), app.debugDescription)

        let rejects = stopMode == "reject"
        let stopEvent = rejects ? "stop-rejected" : "stopping"
        let waiting = try await waitForReceipt { $0.contains { $0.event == stopEvent && $0.item == audio } }
        let requested = try XCTUnwrap(waiting.first { $0.event == "stopping" && $0.item == audio })
        XCTAssertEqual(requested.source, audioSource)
        XCTAssertEqual(requested.session, audioSession)
        try await Task.sleep(for: .seconds(2))
        let held = try await tvPlaylistReceipt(baseURL)
        XCTAssertEqual(held.filter { $0.event == "negotiate" }.map(\.item), [audio],
                       "An unaccepted Audio Stop must keep the selected Video unnegotiated.")
        XCTAssertFalse(held.contains { $0.event == "stop" })
        XCTAssertFalse(held.contains { $0.item == video && ["stream", "start"].contains($0.event) })

        if rejects {
            let alert = app.alerts["Playback Unavailable"]
            XCTAssertTrue(alert.waitForExistence(timeout: 8), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(alert.waitForNonExistence(timeout: 8), app.debugDescription)
            let stoppedAt = try XCTUnwrap(requested.ticks)
            let continued = try await waitForReceipt {
                $0.dropFirst(waiting.count).contains {
                    $0.event == "progress" && $0.item == audio && $0.source == audioSource
                        && $0.session == audioSession && $0.paused == false && ($0.ticks ?? 0) > stoppedAt
                }
            }
            XCTAssertTrue(continued.dropFirst(waiting.count).contains {
                $0.event == "progress" && $0.item == audio && $0.source == audioSource
                    && $0.session == audioSession && $0.paused == false && ($0.ticks ?? 0) > stoppedAt
            })
            XCTAssertTrue(artist.exists)
        } else {
            var release = URLRequest(url: baseURL.appending(path: "next-up-fixture/release"))
            release.httpMethod = "POST"
            release.setValue("release-next-up", forHTTPHeaderField: "X-Moonfin-Fixture")
            let (_, response) = try await URLSession.shared.data(for: release)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let switched = try await waitForReceipt {
                $0.contains { $0.event == "progress" && $0.item == video && ($0.ticks ?? 0) > 0 }
            }
            let accepted = try XCTUnwrap(switched.firstIndex { $0.event == "stop" && $0.item == audio })
            let negotiated = try XCTUnwrap(switched.firstIndex { $0.event == "negotiate" && $0.item == video })
            let received = try XCTUnwrap(switched.firstIndex { $0.event == "stream" && $0.item == video })
            let started = try XCTUnwrap(switched.firstIndex { $0.event == "start" && $0.item == video })
            XCTAssertLessThan(accepted, negotiated)
            XCTAssertLessThan(negotiated, received)
            XCTAssertLessThan(received, started)
            XCTAssertEqual(switched[accepted].source, audioSource)
            XCTAssertEqual(switched[accepted].session, audioSession)
            XCTAssertEqual(switched[received].route, "/scope/Videos/" + video + "/stream")
            XCTAssertEqual(switched[started].source, videoSource)
            XCTAssertEqual(switched[started].session, videoSession)
            XCTAssertEqual(switched[started].ticks, 0)

            let videoQueue = openTVPlaylistPlaybackQueue(app, remote: remote)
            XCTAssertTrue(app.staticTexts["Opening Camera Roll"].exists)
            XCTAssertTrue(app.buttons["Previous: Harbor Soundtrack"].exists)
            XCTAssertFalse(videoRow.exists)
            XCTAssertTrue(otherRow.exists)
            let inspectedVideo = try await tvPlaylistReceipt(baseURL)
            XCTAssertEqual(inspectedVideo.filter { $0.event == "negotiate" }.map(\.item), [audio, video])
            XCTAssertEqual(inspectedVideo.filter { $0.event == "stop" }.map(\.item), [audio])
            remote.press(.menu)
            XCTAssertTrue(videoQueue.waitForNonExistence(timeout: 8), app.debugDescription)
        }

        remote.press(.menu)
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(play.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(app.navigationBars["Collections"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(hasTVPlaylistFocus(collection), app.debugDescription)
        let exited = try await waitForReceipt { $0.contains { $0.event == "stop" && $0.item == (rejects ? audio : video) } }
        XCTAssertEqual(exited.filter { $0.event == "negotiate" }.map(\.item), rejects ? [audio] : [audio, video])
        XCTAssertEqual(exited.filter { $0.event == "stop" }.map(\.item), rejects ? [audio] : [audio, video])
        XCTAssertEqual(Set(exited.filter { $0.event == "stream" }.map(\.item)), rejects ? [audio] : [audio, video])
    }

    // A naturally completed Box Set track must wait for its terminal Stop before advancing.
    @MainActor
    func testAppleTVJellyfinCollectionNaturalAudioCompletionWaitsForAcceptedStop() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let value = environment["MOONFIN_TV_JELLYFIN_PLAYLIST_FIXTURE"],
              let baseURL = URL(string: value), baseURL.host == "127.0.0.1",
              let stopMode = environment["MOONFIN_TV_JELLYFIN_COLLECTION_COMPLETION_STOP"] else {
            throw XCTSkip("Run with the disposable short Audio Box Set completion fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let collection = openTVSavedTitleList("Collections", named: "Cinema Duology", in: app, remote: remote)
        let play = app.buttons["detail.play-container"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<5 where !hasTVPlaylistFocus(play) { remote.press(.down) }
        for _ in 0..<5 where !hasTVPlaylistFocus(play) { remote.press(.left) }
        XCTAssertTrue(hasTVPlaylistFocus(play), app.debugDescription)
        remote.press(.select)

        let close = app.playerCloseControl
        let audio = "22222222222222222222222222222222"
        let video = "11111111111111111111111111111111"
        let audioSource = String(repeating: "b", count: 32)
        let videoSource = String(repeating: "a", count: 32)
        let audioSession = "session-" + audio
        let videoSession = "session-" + video
        func waitForReceipt(_ predicate: ([TVPlaylistEvent]) -> Bool) async throws -> [TVPlaylistEvent] {
            let deadline = ContinuousClock.now + .seconds(16)
            var events = try await tvPlaylistReceipt(baseURL)
            while !predicate(events) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(250))
                events = try await tvPlaylistReceipt(baseURL)
            }
            return events
        }
        XCTAssertTrue(close.waitForExistence(timeout: 12), app.debugDescription)
        let started = try await waitForReceipt { $0.contains { $0.event == "start" && $0.item == audio } }
        let audioStart = try XCTUnwrap(started.first { $0.event == "start" && $0.item == audio })
        XCTAssertEqual(audioStart.ticks, 0)
        XCTAssertEqual(audioStart.source, audioSource)
        XCTAssertEqual(audioStart.session, audioSession)
        XCTAssertTrue(started.contains { $0.event == "stream" && $0.item == audio && $0.source == audioSource
            && $0.session == audioSession && $0.route == "/scope/Audio/" + audio + "/stream" })

        let rejects = stopMode == "reject"
        let stopEvent = rejects ? "stop-rejected" : "stopping"
        let ended = try await waitForReceipt { $0.contains { $0.event == stopEvent && $0.item == audio } }
        let requested = try XCTUnwrap(ended.first { $0.event == "stopping" && $0.item == audio })
        XCTAssertEqual(requested.source, audioSource)
        XCTAssertEqual(requested.session, audioSession)
        XCTAssertEqual(Double(try XCTUnwrap(requested.ticks)) / 10_000_000, 8, accuracy: 0.25)
        try await Task.sleep(for: .seconds(2))
        let waiting = try await tvPlaylistReceipt(baseURL)
        XCTAssertEqual(waiting.filter { $0.event == "negotiate" }.map(\.item), [audio],
                       "An unaccepted terminal Audio Stop must leave the following Video unnegotiated.")
        XCTAssertEqual(waiting.filter { $0.event == "start" }.map(\.item), [audio])
        XCTAssertFalse(waiting.contains { $0.event == "stop" })
        XCTAssertFalse(waiting.contains { $0.item == video && $0.event == "stream" })

        if rejects {
            let alert = app.alerts["Playback Unavailable"]
            XCTAssertTrue(alert.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(alert.buttons["Close Player"].exists, app.debugDescription)
            XCTAssertTrue(alert.staticTexts["Jellyfin couldn’t confirm that the current title stopped."].exists,
                          app.debugDescription)
            remote.press(.menu)
        } else {
            XCTAssertTrue(app.buttons["Play Again"].exists, app.debugDescription)
            var release = URLRequest(url: baseURL.appending(path: "next-up-fixture/release"))
            release.httpMethod = "POST"
            release.setValue("release-next-up", forHTTPHeaderField: "X-Moonfin-Fixture")
            let (_, response) = try await URLSession.shared.data(for: release)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let advanced = try await waitForReceipt {
                $0.contains { $0.event == "progress" && $0.item == video && ($0.ticks ?? 0) > 0 }
            }
            let stopped = try XCTUnwrap(advanced.firstIndex { $0.event == "stop" && $0.item == audio })
            let negotiated = try XCTUnwrap(advanced.firstIndex { $0.event == "negotiate" && $0.item == video })
            let streamed = try XCTUnwrap(advanced.firstIndex { $0.event == "stream" && $0.item == video })
            let began = try XCTUnwrap(advanced.firstIndex { $0.event == "start" && $0.item == video })
            XCTAssertLessThan(stopped, negotiated)
            XCTAssertLessThan(negotiated, streamed)
            XCTAssertLessThan(streamed, began)
            XCTAssertEqual(advanced[stopped].source, audioSource)
            XCTAssertEqual(advanced[stopped].session, audioSession)
            XCTAssertEqual(advanced[streamed].route, "/scope/Videos/" + video + "/stream")
            XCTAssertEqual(advanced[began].source, videoSource)
            XCTAssertEqual(advanced[began].session, videoSession)
            XCTAssertEqual(advanced[began].ticks, 0)
            remote.press(.menu)
        }
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(play.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(app.navigationBars["Collections"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(hasTVPlaylistFocus(collection), app.debugDescription)

        let final = try await waitForReceipt { rejects || $0.contains { $0.event == "stop" && $0.item == video } }
        XCTAssertEqual(final.filter { $0.event == "negotiate" }.map(\.item), rejects ? [audio] : [audio, video])
        XCTAssertEqual(final.filter { $0.event == "stop" }.map(\.item), rejects ? [] : [audio, video])
        XCTAssertEqual(final.filter { $0.event == "stopping" }.map(\.item), rejects ? [audio] : [audio, video])
    }

    // Pinned item_detail_screen.dart _AlbumActions and playlist_sort_filter_test.dart.
    @MainActor
    func testAppleTVJellyfinPlaylistKeepsDetailsAndPlaysItsFirstTitle() async throws {
        guard let value = ProcessInfo.processInfo.environment["MOONFIN_TV_JELLYFIN_PLAYLIST_FIXTURE"],
              let baseURL = URL(string: value), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Apple TV Jellyfin playlist fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let selected = openTVRoadTripPlaylist(app, remote: remote)

        let details = app.navigationBars["Details"]
        XCTAssertTrue(details.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(details.exists, "Opening an exact saved playlist must keep its Details screen.")
        let playlistTitle = app.staticTexts["Road Trip Playlist"].firstMatch
        XCTAssertTrue(playlistTitle.waitForExistence(timeout: 8), app.debugDescription)
        let play = app.buttons["detail.play-container"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<5 where !hasTVPlaylistFocus(play) { remote.press(.down) }
        for _ in 0..<5 where !hasTVPlaylistFocus(play) { remote.press(.left) }
        XCTAssertTrue(hasTVPlaylistFocus(play), app.debugDescription)
        let before = try await tvPlaylistReceipt(baseURL)
        XCTAssertEqual(Set(before.filter { $0.event == "playlist" }.map(\.item)), ["road-trip"])
        XCTAssertFalse(before.contains { ["negotiate", "stream", "start", "progress", "stop"].contains($0.event) })
        XCTAssertTrue(details.exists, "Loading playlist entries must preserve the selected Details route.")

        remote.press(.select)
        let close = app.playerCloseControl
        XCTAssertTrue(close.waitForExistence(timeout: 12), app.debugDescription)
        let expected = "11111111111111111111111111111111"
        let playingDeadline = ContinuousClock.now + .seconds(12)
        var events = try await tvPlaylistReceipt(baseURL)
        while !events.contains(where: { $0.event == "progress" && ($0.ticks ?? 0) > 0 }) && ContinuousClock.now < playingDeadline {
            try await Task.sleep(for: .milliseconds(250))
            events = try await tvPlaylistReceipt(baseURL)
        }
        XCTAssertTrue(events.contains { $0.event == "progress" && $0.item == expected && ($0.ticks ?? 0) > 0 })
        XCTAssertEqual(events.filter { $0.event == "start" }.map(\.item), [expected])
        XCTAssertEqual(events.first { $0.event == "start" }?.ticks, 0)

        remote.press(.menu)
        XCTAssertTrue(close.waitForNonExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(playlistTitle.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(details.exists)
        XCTAssertTrue(play.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        let stopDeadline = ContinuousClock.now + .seconds(8)
        events = try await tvPlaylistReceipt(baseURL)
        while !events.contains(where: { $0.event == "stop" && $0.item == expected }) && ContinuousClock.now < stopDeadline {
            try await Task.sleep(for: .milliseconds(200))
            events = try await tvPlaylistReceipt(baseURL)
        }
        XCTAssertEqual(Set(events.filter { $0.event == "stream" }.map(\.item)), [expected])
        XCTAssertEqual(events.filter { $0.event == "negotiate" }.map(\.item), [expected])
        XCTAssertEqual(events.filter { $0.event == "stop" }.map(\.item), [expected])
        XCTAssertEqual(Set(events.filter { $0.event == "playlist" }.map(\.item)), ["road-trip"])

        remote.press(.menu)
        XCTAssertTrue(app.navigationBars["Playlists"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(details.exists)
        XCTAssertTrue(hasTVPlaylistFocus(selected), app.debugDescription)
        let returned = try await tvPlaylistReceipt(baseURL)
        XCTAssertEqual(returned.filter { $0.event == "negotiate" }.map(\.item), [expected])
    }

    // Pinned item_detail_screen.dart _AlbumActions shuffles a copy of all displayed tracks.
    @MainActor
    func testAppleTVJellyfinPlaylistShufflePlaysOneTitleAndRestoresFocus() async throws {
        guard let value = ProcessInfo.processInfo.environment["MOONFIN_TV_JELLYFIN_PLAYLIST_FIXTURE"],
              let baseURL = URL(string: value), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Apple TV Jellyfin playlist fixture in watched-prefix mode.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        openTVRoadTripPlaylist(app, remote: remote)
        let details = app.navigationBars["Details"]
        XCTAssertTrue(details.waitForExistence(timeout: 10), app.debugDescription)
        let firstID = "11111111111111111111111111111111"
        let watchedID = "22222222222222222222222222222222"
        let expectedTitles = [firstID: "Opening Film", watchedID: "Coast Film"]
        XCTAssertTrue(app.buttons["detail.play-container"].firstMatch.waitForExistence(timeout: 8))
        let playlistTitle = app.staticTexts["Road Trip Playlist"].firstMatch
        XCTAssertTrue(playlistTitle.exists)
        let shuffle = app.buttons["Shuffle"].firstMatch
        XCTAssertTrue(shuffle.waitForExistence(timeout: 8), "Ordinary Jellyfin Playlist Details should offer Shuffle.")
        if !hasTVPlaylistFocus(app.buttons["detail.play-container"].firstMatch) && !hasTVPlaylistFocus(shuffle) {
            remote.press(.down)
        }
        for _ in 0..<4 where !hasTVPlaylistFocus(shuffle) { remote.press(.right) }
        XCTAssertTrue(hasTVPlaylistFocus(shuffle), app.debugDescription)
        let before = try await tvPlaylistReceipt(baseURL)
        XCTAssertEqual(Set(before.filter { $0.event == "playlist" }.map(\.item)), ["road-trip"])
        XCTAssertFalse(before.contains { ["negotiate", "stream", "start", "progress", "stop"].contains($0.event) })

        remote.press(.select)
        let close = app.playerCloseControl
        XCTAssertTrue(close.waitForExistence(timeout: 12), app.debugDescription)
        let playingDeadline = ContinuousClock.now + .seconds(15)
        var events = try await tvPlaylistReceipt(baseURL)
        while !events.contains(where: { $0.event == "progress" && ($0.ticks ?? 0) > 0 }) && ContinuousClock.now < playingDeadline {
            try await Task.sleep(for: .milliseconds(250))
            events = try await tvPlaylistReceipt(baseURL)
        }
        let starts = events.filter { $0.event == "start" }
        let nowPlaying = try XCTUnwrap(starts.first)
        XCTAssertEqual(starts.count, 1)
        XCTAssertEqual(nowPlaying.ticks, 0)
        XCTAssertTrue(events.contains { $0.event == "progress" && $0.item == nowPlaying.item && ($0.ticks ?? 0) > 0 })
        XCTAssertNotNil(expectedTitles[nowPlaying.item])

        remote.press(.menu)
        XCTAssertTrue(close.waitForNonExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(details.exists)
        XCTAssertTrue(playlistTitle.exists)
        XCTAssertTrue(shuffle.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        let stopDeadline = ContinuousClock.now + .seconds(8)
        events = try await tvPlaylistReceipt(baseURL)
        while !events.contains(where: { $0.event == "stop" }) && ContinuousClock.now < stopDeadline {
            try await Task.sleep(for: .milliseconds(200))
            events = try await tvPlaylistReceipt(baseURL)
        }
        XCTAssertEqual(Set(events.filter { $0.event == "stream" }.map(\.item)), [nowPlaying.item])
        XCTAssertEqual(events.filter { $0.event == "negotiate" }.map(\.item), [nowPlaying.item])
        XCTAssertEqual(events.filter { $0.event == "stop" }.map(\.item), [nowPlaying.item])
        XCTAssertEqual(Set(events.filter { $0.event == "playlist" }.map(\.item)), ["road-trip"])
    }

    @MainActor
    func testAppleTVJellyfinPlaylistQueueOpensFromTransportAndBackKeepsPlayback() async throws {
        guard let value = ProcessInfo.processInfo.environment["MOONFIN_TV_JELLYFIN_PLAYLIST_FIXTURE"],
              let baseURL = URL(string: value), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Apple TV Jellyfin playlist fixture in watched-prefix mode.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        openTVRoadTripPlaylist(app, remote: remote)
        let play = app.buttons["detail.play-container"].firstMatch
        let shuffle = app.buttons["Shuffle"].firstMatch
        XCTAssertTrue(shuffle.waitForExistence(timeout: 8), app.debugDescription)
        if !hasTVPlaylistFocus(play) && !hasTVPlaylistFocus(shuffle) { remote.press(.down) }
        for _ in 0..<4 where !hasTVPlaylistFocus(shuffle) { remote.press(.right) }
        XCTAssertTrue(hasTVPlaylistFocus(shuffle), app.debugDescription)
        remote.press(.select)

        let close = app.playerCloseControl
        XCTAssertTrue(close.waitForExistence(timeout: 12), app.debugDescription)
        let playingDeadline = ContinuousClock.now + .seconds(15)
        var events = try await tvPlaylistReceipt(baseURL)
        while !events.contains(where: { $0.event == "progress" && ($0.ticks ?? 0) > 0 }) && ContinuousClock.now < playingDeadline {
            try await Task.sleep(for: .milliseconds(250))
            events = try await tvPlaylistReceipt(baseURL)
        }
        let nowPlaying = try XCTUnwrap(events.first { $0.event == "start" }?.item)
        let titles = ["11111111111111111111111111111111": "Opening Film", "22222222222222222222222222222222": "Coast Film"]
        let currentTitle = try XCTUnwrap(titles[nowPlaying])
        let next = try XCTUnwrap(titles.keys.first { $0 != nowPlaying })
        let playingAt = try XCTUnwrap(events.last { $0.event == "progress" && ($0.ticks ?? 0) > 0 }?.ticks)

        let queue = openTVPlaylistPlaybackQueue(app, remote: remote)
        XCTAssertTrue(app.staticTexts[currentTitle].exists, app.debugDescription)
        XCTAssertTrue(app.buttons["playback.queue.item." + next].exists, app.debugDescription)
        XCTAssertFalse(app.buttons["playback.queue.item." + nowPlaying].exists)
        XCTAssertFalse(app.buttons["playback.queue.item.33333333333333333333333333333333"].exists)
        let inspected = try await tvPlaylistReceipt(baseURL)
        XCTAssertEqual(inspected.filter { $0.event == "negotiate" }.map(\.item), [nowPlaying])
        XCTAssertEqual(inspected.filter { $0.event == "start" }.map(\.item), [nowPlaying])
        XCTAssertFalse(inspected.contains { ["stopping", "stop"].contains($0.event) })

        remote.press(.menu)
        XCTAssertTrue(queue.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(close.exists, app.debugDescription)
        let resumedDeadline = ContinuousClock.now + .seconds(15)
        events = try await tvPlaylistReceipt(baseURL)
        while !events.contains(where: { $0.event == "progress" && $0.item == nowPlaying && ($0.ticks ?? 0) > playingAt })
            && ContinuousClock.now < resumedDeadline {
            try await Task.sleep(for: .milliseconds(250))
            events = try await tvPlaylistReceipt(baseURL)
        }
        XCTAssertTrue(events.contains { $0.event == "progress" && $0.item == nowPlaying && ($0.ticks ?? 0) > playingAt })
        XCTAssertEqual(events.filter { $0.event == "negotiate" }.map(\.item), [nowPlaying])
        XCTAssertEqual(events.filter { $0.event == "start" }.map(\.item), [nowPlaying])
        XCTAssertFalse(events.contains { ["stopping", "stop"].contains($0.event) })

        for _ in 0..<3 {
            if close.waitForNonExistence(timeout: 2) { break }
            remote.press(.menu)
        }
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(shuffle.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        let stopDeadline = ContinuousClock.now + .seconds(8)
        events = try await tvPlaylistReceipt(baseURL)
        while !events.contains(where: { $0.event == "stop" }) && ContinuousClock.now < stopDeadline {
            try await Task.sleep(for: .milliseconds(200))
            events = try await tvPlaylistReceipt(baseURL)
        }
        XCTAssertEqual(events.filter { $0.event == "stop" }.map(\.item), [nowPlaying])
        XCTAssertEqual(Set(events.filter { $0.event == "stream" }.map(\.item)), [nowPlaying])
        XCTAssertEqual(Set(events.filter { $0.event == "playlist" }.map(\.item)), ["road-trip"])
    }

    @MainActor
    private func openTVPlaylistPlaybackQueue(_ app: XCUIApplication, remote: XCUIRemote) -> XCUIElement {
        let options = app.cells["Playback Options"].firstMatch
        let speed = app.cells["Playback Speed"].firstMatch
        if !speed.exists { remote.press(.up) }
        XCTAssertTrue(speed.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(options.waitForExistence(timeout: 6), "The playlist Queue must be reachable through the native playback options.")
        XCTAssertFalse(app.buttons["playback.queue"].exists, "The unavailable floating Queue button should not be duplicated.")
        let transport = [app.cells["Episodes"].firstMatch, options, speed, app.cells["AVAudibleSettings"].firstMatch,
                         app.cells["AVLegibleSettings"].firstMatch]
        if !transport.contains(where: { $0.exists && $0.hasFocus }) { remote.press(.up) }
        if !transport.contains(where: { $0.exists && $0.hasFocus }) { remote.press(.down) }
        for _ in 0..<6 where !options.hasFocus {
            guard let focused = transport.first(where: { $0.exists && $0.hasFocus }) else { break }
            remote.press(focused.frame.midX < options.frame.midX ? .right : .left)
        }
        XCTAssertTrue(options.hasFocus, app.debugDescription)
        remote.press(.select)

        let queueChoices = app.cells.containing(.staticText, identifier: "Playback Queue")
        XCTAssertTrue(queueChoices.firstMatch.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(app.cells["Playback Timeline"].exists, app.debugDescription)
        for _ in 0..<6 where !queueChoices.allElementsBoundByIndex.contains(where: \.hasFocus) { remote.press(.down) }
        XCTAssertTrue(queueChoices.allElementsBoundByIndex.contains(where: \.hasFocus), app.debugDescription)
        remote.press(.select)

        let queue = app.navigationBars["Playback Queue"]
        XCTAssertTrue(queue.waitForExistence(timeout: 8), app.debugDescription)
        return queue
    }

    // The pinned Flutter playback manager stops the current session before a manual queue jump.
    @MainActor
    func testAppleTVJellyfinPlaylistQueueSelectionWaitsForAcceptedStop() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let value = environment["MOONFIN_TV_JELLYFIN_PLAYLIST_FIXTURE"],
              let baseURL = URL(string: value), baseURL.host == "127.0.0.1",
              let stopMode = environment["MOONFIN_TV_JELLYFIN_PLAYLIST_QUEUE_STOP"] else {
            throw XCTSkip("Run with the disposable Apple TV Jellyfin playlist fixture in a queue Stop mode.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        openTVRoadTripPlaylist(app, remote: remote)
        let play = app.buttons["detail.play-container"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<5 where !hasTVPlaylistFocus(play) { remote.press(.down) }
        for _ in 0..<5 where !hasTVPlaylistFocus(play) { remote.press(.left) }
        XCTAssertTrue(hasTVPlaylistFocus(play), app.debugDescription)
        remote.press(.select)

        let close = app.playerCloseControl
        let first = "11111111111111111111111111111111"
        let selected = "22222222222222222222222222222222"
        func waitForEvent(_ name: String, item: String, waitSeconds: Int = 12) async throws -> [TVPlaylistEvent] {
            let deadline = ContinuousClock.now + .seconds(waitSeconds)
            var events = try await tvPlaylistReceipt(baseURL)
            while !events.contains(where: { $0.event == name && $0.item == item }) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
                events = try await tvPlaylistReceipt(baseURL)
            }
            XCTAssertTrue(events.contains { $0.event == name && $0.item == item }, name)
            return events
        }
        XCTAssertTrue(close.waitForExistence(timeout: 12), app.debugDescription)
        let started = try await waitForEvent("start", item: first)
        XCTAssertEqual(started.filter { $0.event == "negotiate" }.map(\.item), [first])

        _ = openTVPlaylistPlaybackQueue(app, remote: remote)
        let pending = app.buttons["playback.queue.item." + selected].firstMatch
        XCTAssertTrue(pending.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(pending.label, "Coast Film")
        func selectedRowHasFocus() -> Bool {
            pending.hasFocus || app.cells.containing(.button, identifier: pending.identifier)
                .allElementsBoundByIndex.contains(where: \.hasFocus)
        }
        for _ in 0..<5 where !selectedRowHasFocus() { remote.press(.down) }
        XCTAssertTrue(selectedRowHasFocus(), app.debugDescription)
        let inspected = try await tvPlaylistReceipt(baseURL)
        XCTAssertEqual(inspected.filter { $0.event == "negotiate" }.map(\.item), [first])
        XCTAssertFalse(inspected.contains { $0.event == "stopping" })
        remote.press(.select)

        _ = try await waitForEvent(stopMode == "reject" ? "stop-rejected" : "stopping", item: first)
        try await Task.sleep(for: .seconds(2))
        let awaitingStop = try await tvPlaylistReceipt(baseURL)
        XCTAssertEqual(awaitingStop.filter { $0.event == "stopping" }.map(\.item), [first])
        XCTAssertEqual(awaitingStop.filter { $0.event == "negotiate" }.map(\.item), [first],
                       "Selecting a queue row must wait for Jellyfin to accept the old Stop.")
        XCTAssertFalse(awaitingStop.contains { $0.event == "stop" })
        XCTAssertFalse(awaitingStop.contains { $0.item == selected && ["stream", "start"].contains($0.event) })

        if stopMode == "reject" {
            let error = app.alerts["Playback Unavailable"]
            XCTAssertTrue(error.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(close.exists)
            let refused = try await tvPlaylistReceipt(baseURL)
            XCTAssertEqual(refused.filter { $0.event == "stop-rejected" }.map(\.item), [first])
            XCTAssertEqual(refused.filter { $0.event == "start" }.map(\.item), [first])
            let refusedPosition = try XCTUnwrap(refused.last { $0.event == "stop-rejected" }?.ticks)
            remote.press(.select)
            XCTAssertTrue(error.waitForNonExistence(timeout: 8), app.debugDescription)
            let deadline = ContinuousClock.now + .seconds(15)
            var resumed = try await tvPlaylistReceipt(baseURL)
            while !resumed.contains(where: { $0.event == "progress" && $0.item == first && ($0.ticks ?? 0) > refusedPosition })
                && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(250))
                resumed = try await tvPlaylistReceipt(baseURL)
            }
            XCTAssertTrue(resumed.contains { $0.event == "progress" && $0.item == first && ($0.ticks ?? 0) > refusedPosition })
            XCTAssertEqual(resumed.filter { $0.event == "negotiate" }.map(\.item), [first])
            XCTAssertEqual(resumed.filter { $0.event == "start" }.map(\.item), [first])
            return
        }

        var release = URLRequest(url: baseURL.appending(path: "next-up-fixture/release"))
        release.httpMethod = "POST"
        release.setValue("release-next-up", forHTTPHeaderField: "X-Moonfin-Fixture")
        let (_, response) = try await URLSession.shared.data(for: release)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        var events = try await waitForEvent("start", item: selected)
        let accepted = try XCTUnwrap(events.firstIndex { $0.event == "stop" && $0.item == first })
        let successor = try XCTUnwrap(events.firstIndex { $0.event == "negotiate" && $0.item == selected })
        XCTAssertLessThan(accepted, successor)
        XCTAssertEqual(events.filter { $0.event == "negotiate" }.map(\.item), [first, selected])
        XCTAssertEqual(events.filter { $0.event == "start" }.map(\.item), [first, selected])
        XCTAssertEqual(Set(events.filter { $0.event == "stream" }.map(\.item)), [first, selected])

        for _ in 0..<3 {
            if close.waitForNonExistence(timeout: 2) { break }
            remote.press(.menu)
        }
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(play.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        events = try await waitForEvent("stop", item: selected)
        XCTAssertEqual(events.filter { $0.event == "stop" }.map(\.item), [first, selected])
        XCTAssertEqual(Set(events.filter { $0.event == "playlist" }.map(\.item)), ["road-trip"])
    }

    @MainActor
    // Flutter audio_player_screen.dart presents the current track's artist and album under the artwork.
    func testAppleTVJellyfinMusicShowsTheExactCurrentTracksArtistAndAlbum() async throws {
        guard let value = ProcessInfo.processInfo.environment["MOONFIN_TV_JELLYFIN_MUSIC_CREDITS_FIXTURE"],
              let baseURL = URL(string: value), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable stock Jellyfin Music fixture.")
        }
        struct Receipt: Decodable {
            struct Track: Decodable {
                let id: String
                let title: String
                let artist: String
                let album: String
            }
            struct Music: Decodable {
                let viewer: String
                let tracks: [Track]
            }
            struct Event: Decodable {
                let event: String
                let item: String
                let viewer: String?
                let source: String?
                let session: String?
                let position: Int64?
                let paused: Bool?
                let status: Int?
            }
            let music: Music
            let transport: [Event]
        }
        func receipt() async throws -> Receipt {
            let (data, response) = try await URLSession.shared.data(from: baseURL.appending(path: "fixture/state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func waitForReceipt(where predicate: (Receipt) -> Bool) async throws -> Receipt {
            var current = try await receipt()
            let deadline = ContinuousClock.now + .seconds(12)
            while !predicate(current), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                current = try await receipt()
            }
            return current
        }
        continueAfterFailure = false
        let expected = try await receipt().music
        XCTAssertEqual(expected.tracks.count, 2)
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let player = element("playback-close", in: app)
        let artist = app.staticTexts["playback.music.artist"].firstMatch
        let album = app.staticTexts["playback.music.album"].firstMatch

        for (index, track) in expected.tracks.enumerated() {
            let field = searchAppleTVCatalog("", in: app, remote: remote, launch: index == 0)
            if let query = field.value as? String, !query.isEmpty, query != field.placeholderValue {
                field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: query.count))
            }
            field.typeText(track.title)
            XCTAssertEqual(field.value as? String, track.title)
            let result = element("catalog.item.\(track.id)", in: app)
            XCTAssertTrue(result.waitForExistence(timeout: 12), app.debugDescription)
            for _ in 0..<9 where !result.hasFocus { remote.press(.down) }
            XCTAssertTrue(result.hasFocus, app.debugDescription)
            remote.press(.select)
            let play = element("detail.play", in: app)
            XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
            if !play.hasFocus { remote.press(.down) }
            for _ in 0..<4 where !play.hasFocus { remote.press(.left) }
            XCTAssertTrue(play.hasFocus, app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(player.waitForExistence(timeout: 8), app.debugDescription)
            let title = app.staticTexts.matching(NSPredicate(format: "label == %@", track.title))
            XCTAssertTrue(title.allElementsBoundByIndex.contains(where: \.isEnabled), app.debugDescription)
            let advancing = try await waitForReceipt { value in
                value.transport.contains { $0.item == track.id && $0.event == "progress" && ($0.position ?? 0) > 0 }
            }
            let start = try XCTUnwrap(advancing.transport.first { $0.item == track.id && $0.event == "start" })
            XCTAssertEqual(start.viewer, expected.viewer)
            XCTAssertTrue((200..<300).contains(start.status ?? 0))
            XCTAssertTrue(artist.waitForExistence(timeout: 5), "Show the current track’s artist. \(app.debugDescription)")
            XCTAssertEqual(artist.label, track.artist)
            XCTAssertTrue(album.exists, app.debugDescription)
            XCTAssertEqual(album.label, track.album)
            XCTAssertFalse(app.staticTexts["playback.audio.chapter.current"].exists)

            if index == 0 {
                remote.press(.down)
                remote.press(.playPause)
                let paused = try await waitForReceipt { value in
                    value.transport.contains { $0.item == track.id && $0.event == "progress" && $0.paused == true }
                }
                XCTAssertTrue(paused.transport.contains { $0.item == track.id && $0.event == "progress" && $0.paused == true })
                XCTAssertEqual(artist.label, track.artist)
                XCTAssertEqual(album.label, track.album)
                remote.press(.playPause)
                let resumed = try await waitForReceipt { value in
                    value.transport.dropFirst(paused.transport.count).contains {
                        $0.item == track.id && $0.event == "progress" && $0.paused == false
                    }
                }
                XCTAssertTrue(resumed.transport.dropFirst(paused.transport.count).contains {
                    $0.item == track.id && $0.event == "progress" && $0.paused == false
                })
            }

            remote.press(.menu)
            XCTAssertTrue(player.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(artist.exists)
            XCTAssertFalse(album.exists)
            XCTAssertTrue(play.waitForExistence(timeout: 6), app.debugDescription)
            let closed = try await waitForReceipt { value in
                value.transport.contains { $0.item == track.id && $0.event == "stop" }
            }
            let stop = try XCTUnwrap(closed.transport.first { $0.item == track.id && $0.event == "stop" })
            XCTAssertEqual(stop.source, start.source)
            XCTAssertEqual(stop.session, start.session)
            XCTAssertTrue((200..<300).contains(stop.status ?? 0))
            if index == 0 { remote.press(.menu) }
        }

        let final = try await receipt()
        XCTAssertEqual(final.transport.filter { $0.event == "start" }.map(\.item), expected.tracks.map(\.id))
        XCTAssertEqual(final.transport.filter { $0.event == "stop" }.map(\.item), expected.tracks.map(\.id))
        XCTAssertTrue(final.transport.allSatisfy { $0.viewer == expected.viewer })
    }

    @MainActor
    // Flutter Music's Lyrics dock action follows the active track and its source clock.
    func testAppleTVJellyfinMusicLyricsFollowTheAuthorizedTrackAndReturnToPlaying() async throws {
        guard let value = ProcessInfo.processInfo.environment["MOONFIN_TV_JELLYFIN_MUSIC_CREDITS_FIXTURE"],
              let baseURL = URL(string: value), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Run with the stock Jellyfin Music fixture and --lyrics.")
        }
        struct Receipt: Decodable {
            struct Track: Decodable {
                let id: String
                let title: String
                let lines: [String]
            }
            struct Music: Decodable {
                let viewer: String
                let tracks: [Track]
            }
            struct Lookup: Decodable {
                let item: String
                let viewer: String?
                let status: Int
            }
            struct Event: Decodable {
                let event: String
                let item: String
                let viewer: String?
                let source: String?
                let session: String?
                let position: Int64?
                let paused: Bool?
                let status: Int?
            }
            let music: Music
            let lyricLookups: [Lookup]
            let transport: [Event]
        }
        func receipt() async throws -> Receipt {
            let (data, response) = try await URLSession.shared.data(from: baseURL.appending(path: "fixture/state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func waitForReceipt(where predicate: (Receipt) -> Bool) async throws -> Receipt {
            var current = try await receipt()
            let deadline = ContinuousClock.now + .seconds(15)
            while !predicate(current), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                current = try await receipt()
            }
            return current
        }

        continueAfterFailure = false
        let music = try await receipt().music
        XCTAssertEqual(music.tracks.count, 2)
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let player = element("playback-close", in: app)
        let lyrics = app.buttons["playback.lyrics"].firstMatch
        func line(_ text: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", text)).firstMatch
        }

        for (index, track) in music.tracks.enumerated() {
            let search = searchAppleTVCatalog("", in: app, remote: remote, launch: index == 0)
            if let old = search.value as? String, !old.isEmpty, old != search.placeholderValue {
                search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count))
            }
            search.typeText(track.title)
            XCTAssertEqual(search.value as? String, track.title)
            let result = element("catalog.item.\(track.id)", in: app)
            XCTAssertTrue(result.waitForExistence(timeout: 12), app.debugDescription)
            for _ in 0..<9 where !result.hasFocus { remote.press(.down) }
            XCTAssertTrue(result.hasFocus, app.debugDescription)
            remote.press(.select)
            let play = element("detail.play", in: app)
            XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
            if !play.hasFocus { remote.press(.down) }
            for _ in 0..<4 where !play.hasFocus { remote.press(.left) }
            XCTAssertTrue(play.hasFocus, app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(player.waitForExistence(timeout: 8), app.debugDescription)

            let before = try await waitForReceipt { receipt in
                receipt.transport.contains { $0.item == track.id && $0.event == "progress" && ($0.position ?? 0) > 0 }
            }
            let start = try XCTUnwrap(before.transport.first { $0.item == track.id && $0.event == "start" })
            XCTAssertEqual(start.viewer, music.viewer)
            XCTAssertEqual(start.status, 204)
            let clock = try XCTUnwrap(before.transport.last { $0.item == track.id && $0.event == "progress" }?.position)
            XCTAssertGreaterThan(clock, 0)
            XCTAssertTrue(lyrics.waitForExistence(timeout: 5), app.debugDescription)
            for _ in 0..<3 where !lyrics.hasFocus { remote.press(.up) }
            for _ in 0..<4 where !lyrics.hasFocus { remote.press(.left) }
            for _ in 0..<4 where !lyrics.hasFocus { remote.press(.right) }
            XCTAssertTrue(lyrics.hasFocus, app.debugDescription)
            remote.press(.select)

            let expectedLine = try XCTUnwrap(track.lines.first)
            XCTAssertTrue(line(expectedLine).waitForExistence(timeout: 8), "Select must open this track’s Lyrics. \(app.debugDescription)")
            for other in music.tracks where other.id != track.id {
                XCTAssertFalse(line(try XCTUnwrap(other.lines.first)).exists)
            }
            let visible = try await waitForReceipt { receipt in
                receipt.transport.contains {
                    $0.item == track.id && $0.event == "progress" && $0.paused == false && ($0.position ?? 0) > clock
                }
            }
            XCTAssertTrue(visible.transport.contains {
                $0.item == track.id && $0.event == "progress" && $0.paused == false && ($0.position ?? 0) > clock
            })
            XCTAssertEqual(visible.lyricLookups.map(\.item), Array(music.tracks.prefix(index + 1)).map(\.id))
            XCTAssertTrue(visible.lyricLookups.allSatisfy { $0.viewer == music.viewer && $0.status == 200 })
            XCTAssertEqual(visible.transport.filter { $0.item == track.id && $0.event == "start" }.count, 1)
            XCTAssertFalse(visible.transport.contains { $0.item == track.id && $0.event == "stop" })

            remote.press(.menu)
            XCTAssertTrue(line(expectedLine).waitForNonExistence(timeout: 6), app.debugDescription)
            XCTAssertTrue(player.exists, app.debugDescription)
            XCTAssertTrue(lyrics.wait(for: \.hasFocus, toEqual: true, timeout: 6), app.debugDescription)

            if index == 0 {
                remote.press(.down)
                remote.press(.playPause)
                let paused = try await waitForReceipt { value in
                    value.transport.contains { $0.item == track.id && $0.event == "progress" && $0.paused == true }
                }
                XCTAssertTrue(paused.transport.contains { $0.item == track.id && $0.event == "progress" && $0.paused == true })
                remote.press(.playPause)
                let resumed = try await waitForReceipt { value in
                    value.transport.dropFirst(paused.transport.count).contains {
                        $0.item == track.id && $0.event == "progress" && $0.paused == false
                    }
                }
                XCTAssertTrue(resumed.transport.dropFirst(paused.transport.count).contains {
                    $0.item == track.id && $0.event == "progress" && $0.paused == false
                })
            }

            remote.press(.menu)
            XCTAssertTrue(player.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(play.waitForExistence(timeout: 6), app.debugDescription)
            let closed = try await waitForReceipt { receipt in
                receipt.transport.contains { $0.item == track.id && $0.event == "stop" }
            }
            let stop = try XCTUnwrap(closed.transport.first { $0.item == track.id && $0.event == "stop" })
            XCTAssertEqual(stop.viewer, music.viewer)
            XCTAssertEqual(stop.source, start.source)
            XCTAssertEqual(stop.session, start.session)
            XCTAssertEqual(stop.status, 204)
            if index == 0 { remote.press(.menu) }
        }

        let final = try await receipt()
        XCTAssertEqual(final.lyricLookups.map(\.item), music.tracks.map(\.id))
        XCTAssertEqual(final.transport.filter { $0.event == "start" }.map(\.item), music.tracks.map(\.id))
        XCTAssertEqual(final.transport.filter { $0.event == "stop" }.map(\.item), music.tracks.map(\.id))
        XCTAssertTrue(final.transport.allSatisfy { $0.viewer == music.viewer })
    }

    func testAppleTVJellyfinMusicShowsCurrentArtworkAndKeepsRemoteTransport() async throws {
        guard let value = ProcessInfo.processInfo.environment["MOONFIN_TV_JELLYFIN_MUSIC_FIXTURE"],
              let baseURL = URL(string: value), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Apple TV Jellyfin Music fixture.")
        }
        struct Receipt: Decodable {
            struct Event: Decodable {
                let event: String
                let item: String
                let source: String?
                let session: String?
                let position: Int64
                let paused: Bool
            }
            let events: [Event]
            let streams: Int
        }
        func receipt() async throws -> Receipt {
            let (data, response) = try await URLSession.shared.data(from: baseURL.appending(path: "_fixture/audio-transport"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func waitForReceipt(where predicate: (Receipt) -> Bool) async throws -> Receipt {
            var current = try await receipt()
            let deadline = ContinuousClock.now + .seconds(15)
            while !predicate(current), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                current = try await receipt()
            }
            return current
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        let song = element("catalog.item.fixture-audiobook", in: app)
        XCTAssertTrue(song.waitForExistence(timeout: 15), app.debugDescription)
        for _ in 0..<8 where !song.hasFocus { remote.press(.down) }
        XCTAssertTrue(song.hasFocus, app.debugDescription)
        remote.press(.select)
        let play = element("detail.play", in: app)
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        if !play.hasFocus { remote.press(.down) }
        for _ in 0..<4 where !play.hasFocus { remote.press(.left) }
        XCTAssertTrue(play.hasFocus, app.debugDescription)
        remote.press(.select)
        let playing = try await waitForReceipt { $0.streams > 0 && $0.events.contains { $0.event == "Playing" } }
        XCTAssertGreaterThan(playing.streams, 0)
        XCTAssertEqual(playing.events.first(where: { $0.event == "Playing" })?.session, "audiobook-session")

        let cover = app.images["playback.audio.cover"].firstMatch
        XCTAssertTrue(cover.waitForExistence(timeout: 8), "The active Apple TV Music player should show the current track’s cover art. \(app.debugDescription)")
        let titledElements = app.staticTexts.matching(NSPredicate(format: "label == %@", "The Music Fixture"))
        XCTAssertTrue(titledElements.allElementsBoundByIndex.contains(where: \.isEnabled), app.debugDescription)
        let elapsed = app.staticTexts["Elapsed Time Scrubbing Marker"].firstMatch
        XCTAssertTrue(elapsed.waitForExistence(timeout: 8), app.debugDescription)
        let advancingClock = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            elapsed.label.split(separator: ":").compactMap { Int($0) }.contains { $0 > 0 }
        }, object: nil)
        await fulfillment(of: [advancingClock], timeout: 8)
        XCTAssertFalse(app.buttons["playback.audio.controls"].exists)
        XCTAssertFalse(app.staticTexts["playback.audio.chapter.current"].exists)
        remote.press(.down)
        remote.press(.playPause)
        let paused = try await waitForReceipt { $0.events.dropFirst(playing.events.count).contains { $0.event == "Progress" && $0.paused } }
        let pausedMark = try XCTUnwrap(paused.events.last(where: { $0.event == "Progress" && $0.paused }), app.debugDescription)
        let pausedTime = elapsed.label
        try await Task.sleep(for: .milliseconds(1300))
        XCTAssertEqual(elapsed.label, pausedTime)
        XCTAssertGreaterThan(pausedMark.position, 0)

        remote.press(.playPause)
        let resumed = try await waitForReceipt { $0.events.dropFirst(paused.events.count).contains { $0.event == "Progress" && !$0.paused } }
        XCTAssertTrue(resumed.events.dropFirst(paused.events.count).contains { $0.event == "Progress" && !$0.paused })
        remote.press(.menu)
        XCTAssertTrue(cover.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        let stopped = try await waitForReceipt { $0.events.contains { $0.event == "Stopped" } }
        XCTAssertEqual(stopped.events.filter { $0.event == "Playing" }.count, 1)
        XCTAssertEqual(stopped.events.filter { $0.event == "Stopped" }.count, 1)
        XCTAssertTrue(stopped.events.allSatisfy { $0.item == "fixture-audiobook" && $0.source == "narration" && $0.session == "audiobook-session" })
        var pauseTransitions: [Bool] = []
        for event in stopped.events where event.event != "Stopped" && event.paused != pauseTransitions.last {
            pauseTransitions.append(event.paused)
        }
        XCTAssertEqual(pauseTransitions, [false, true, false])
    }

    @MainActor
    func testAppleTVQuickConnectBackCancelsAndOnlyRetrySignsIn() async throws {
        guard let value = ProcessInfo.processInfo.environment["MOONFIN_TV_QUICK_CONNECT_FIXTURE"],
              let baseURL = URL(string: value), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable stock Jellyfin Quick Connect fixture.")
        }
        struct Receipt: Decodable {
            struct Redemption: Decodable, Equatable {
                let challenge: Int
                let status: Int
            }
            let polls: [Int]
            let approvals: [Int]
            let redemptions: [Redemption]
            let passwordRequests: Int
            let approvedViewerLoaded: Bool
        }
        func receipt() async throws -> Receipt {
            let (data, response) = try await URLSession.shared.data(from: baseURL.appending(path: "fixture/state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func approve(_ code: String) async throws {
            var request = URLRequest(url: baseURL.appending(path: "fixture/approve"))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(["code": code])
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            XCTAssertTrue(try JSONDecoder().decode(Bool.self, from: data))
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let settings = app.tabBars.buttons["Settings"].firstMatch
        let addAccount = app.buttons["Switch or Add Account"].firstMatch
        let signInForm = app.navigationBars["Connect to a Server"].firstMatch
        let address = app.textFields["login.address"].firstMatch
        let recent = element("login.recentJellyfinServers", in: app)
        let quickConnect = element("login.quickConnect", in: app)
        let challenge = app.staticTexts["login.quickConnectCode"].firstMatch

        func focused(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            if control.hasFocus { return true }
            let row = app.cells[control.label].firstMatch
            return row.exists && (row.hasFocus || row.descendants(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func focusDown(_ control: XCUIElement, limit: Int = 12) {
            for _ in 0..<limit where !focused(control) { remote.press(.down) }
            XCTAssertTrue(focused(control), app.debugDescription)
        }
        func shownCode() -> String {
            XCTAssertTrue(challenge.waitForExistence(timeout: 12), app.debugDescription)
            let code = challenge.label.filter { !$0.isWhitespace }
            XCTAssertTrue(code.count == 6 && code.allSatisfy { $0.isASCII && $0.isNumber })
            return code
        }

        app.launch()
        let home = element("Home", in: app)
        XCTAssertTrue(home.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<6 where !home.hasFocus && !settings.hasFocus { remote.press(.up) }
        for _ in 0..<5 where !settings.hasFocus { remote.press(.right) }
        XCTAssertTrue(settings.hasFocus, app.debugDescription)
        if !addAccount.waitForExistence(timeout: 2) { remote.press(.select) }
        XCTAssertTrue(addAccount.waitForExistence(timeout: 8), app.debugDescription)
        focusDown(addAccount)
        remote.press(.select)
        XCTAssertTrue(signInForm.waitForExistence(timeout: 8), app.debugDescription)
        focusDown(recent)
        remote.press(.select)
        let savedURL = baseURL.absoluteString
        let choice = app.otherElements[savedURL].firstMatch
        let rows = app.cells.containing(.other, identifier: savedURL)
        XCTAssertTrue(choice.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<5 where !rows.allElementsBoundByIndex.contains(where: \.hasFocus) { remote.press(.down) }
        XCTAssertTrue(rows.allElementsBoundByIndex.contains(where: \.hasFocus), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(choice.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(address.value as? String, savedURL)
        focusDown(quickConnect)
        remote.press(.select)
        let first = shownCode()
        let pending = try await receipt()
        XCTAssertEqual(pending.polls.count, 1)
        XCTAssertTrue(pending.redemptions.isEmpty)

        remote.press(.menu)
        XCTAssertTrue(challenge.waitForNonExistence(timeout: 8), "One Back must close the Quick Connect request.")
        XCTAssertTrue(signInForm.exists, "One Back must leave the selected server's sign-in form open.")
        XCTAssertEqual(address.value as? String, savedURL)
        XCTAssertTrue(focused(quickConnect), app.debugDescription)
        let afterBack = try await receipt()
        try await approve(first)
        try await Task.sleep(for: .milliseconds(2400))
        let cancelled = try await receipt()
        XCTAssertEqual(cancelled.polls, afterBack.polls)
        XCTAssertTrue(cancelled.redemptions.isEmpty)
        XCTAssertFalse(cancelled.approvedViewerLoaded)

        remote.press(.select)
        let retry = shownCode()
        XCTAssertTrue(retry != first, "Quick Connect must start a new request on retry.")
        let waiting = try await receipt()
        XCTAssertEqual(waiting.polls.count, 2)
        XCTAssertTrue(waiting.redemptions.isEmpty)
        try await approve(retry)
        XCTAssertTrue(signInForm.waitForNonExistence(timeout: 12), app.debugDescription)
        var approved = try await receipt()
        let deadline = ContinuousClock.now + .seconds(10)
        while !approved.approvedViewerLoaded, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(120))
            approved = try await receipt()
        }
        XCTAssertEqual(approved.approvals, [1, 2])
        XCTAssertEqual(approved.redemptions, [.init(challenge: 2, status: 200)])
        XCTAssertTrue(approved.approvedViewerLoaded)
        XCTAssertEqual(approved.passwordRequests, 0)
        try await Task.sleep(for: .milliseconds(2400))
        let settled = try await receipt()
        XCTAssertEqual(settled.polls.count, 2, "Presenting and dismissing Quick Connect must not create another request.")
        XCTAssertEqual(settled.redemptions, approved.redemptions)
    }

    @MainActor
    func testAppleTVRecallsAnExactJellyfinServerWithoutSigningInUntilRequested() async throws {
        try await exerciseAppleTVJellyfinSignIn(recallUsername: false)
    }

    @MainActor
    func testAppleTVRecallsJellyfinUsernameOnlyForTheExactServer() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_TV_REMEMBERED_JELLYFIN_USER_FIXTURE"] == "1" else {
            throw XCTSkip("Run with the disposable saved Jellyfin username fixture.")
        }
        try await exerciseAppleTVJellyfinSignIn(recallUsername: true)
    }

    @MainActor
    private func exerciseAppleTVJellyfinSignIn(recallUsername: Bool) async throws {
        guard let value = ProcessInfo.processInfo.environment["MOONFIN_TV_RECENT_SERVER_FIXTURE"],
              let baseURL = URL(string: value), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Jellyfin server recall fixture.")
        }
        struct Receipt: Decodable {
            struct Auth: Decodable, Equatable {
                let scope: String
                let accepted: Bool
            }
            struct View: Decodable, Equatable {
                let scope: String
                let id: String
            }
            let authentication: [Auth]
            let views: [View]
        }
        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: baseURL.appending(path: "fixture/state"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let east = baseURL.appending(path: "east").absoluteString
        let west = baseURL.appending(path: "west").absoluteString
        let unrelated = baseURL.appending(path: "unrelated").absoluteString
        let settings = app.tabBars.buttons["Settings"].firstMatch
        let switchAccount = app.buttons["Switch or Add Account"].firstMatch
        let signInForm = app.navigationBars["Connect to a Server"].firstMatch
        let address = app.textFields["login.address"].firstMatch
        let recent = element("login.recentJellyfinServers", in: app)
        let rememberedUsers = element("login.rememberedJellyfinUsers", in: app)

        func focused(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            if control.hasFocus { return true }
            func rowFocused(_ row: XCUIElement) -> Bool {
                row.exists && (row.hasFocus || row.descendants(matching: .other).allElementsBoundByIndex.contains(where: \.hasFocus))
            }
            let label = control.label
            if !label.isEmpty && rowFocused(app.cells[label].firstMatch) { return true }
            let identifier = control.identifier
            return !identifier.isEmpty && app.cells.containing(.any, identifier: identifier)
                .allElementsBoundByIndex.contains(where: rowFocused)
        }
        func focusDown(_ control: XCUIElement, limit: Int = 12) {
            for _ in 0..<limit where !focused(control) { remote.press(.down) }
            XCTAssertTrue(focused(control), app.debugDescription)
        }
        func focusUp(_ control: XCUIElement, limit: Int = 12) {
            for _ in 0..<limit where !focused(control) { remote.press(.up) }
            XCTAssertTrue(focused(control), app.debugDescription)
        }
        func chooseMenuItem(_ title: String) {
            let item = app.otherElements[title].firstMatch
            let rows = app.cells.containing(.other, identifier: title)
            XCTAssertTrue(item.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<5 where !rows.allElementsBoundByIndex.contains(where: \.hasFocus) { remote.press(.down) }
            XCTAssertTrue(rows.allElementsBoundByIndex.contains(where: \.hasFocus), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(item.waitForNonExistence(timeout: 8), app.debugDescription)
        }
        func openKeyboard(for control: XCUIElement) {
            focusDown(control)
            remote.press(.select)
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        }
        func returnFromKeyboard() {
            remote.press(.menu)
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(signInForm.exists, app.debugDescription)
        }
        func openSignIn() {
            let home = element("Home", in: app)
            XCTAssertTrue(home.waitForExistence(timeout: 12), app.debugDescription)
            for _ in 0..<6 where !home.hasFocus && !settings.hasFocus { remote.press(.up) }
            for _ in 0..<5 where !settings.hasFocus { remote.press(.right) }
            XCTAssertTrue(settings.hasFocus, app.debugDescription)
            if !switchAccount.waitForExistence(timeout: 2) { remote.press(.select) }
            XCTAssertTrue(switchAccount.waitForExistence(timeout: 8), app.debugDescription)
            focusDown(switchAccount)
            remote.press(.select)
            XCTAssertTrue(signInForm.waitForExistence(timeout: 8), app.debugDescription)
        }

        app.launch()
        openSignIn()
        XCTAssertTrue(address.exists, app.debugDescription)
        if recallUsername { XCTAssertFalse(rememberedUsers.exists, app.debugDescription) }
        openKeyboard(for: address)
        returnFromKeyboard()

        XCTAssertTrue(recent.waitForExistence(timeout: 8), app.debugDescription)
        focusDown(recent)
        remote.press(.select)
        let westChoice = app.otherElements[west].firstMatch
        let westRows = app.cells.containing(.other, identifier: west)
        XCTAssertTrue(westChoice.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(app.otherElements.matching(NSPredicate(format: "label == %@", west)).count, 1)
        XCTAssertTrue(app.otherElements[east].exists, app.debugDescription)
        XCTAssertFalse(app.otherElements[unrelated].exists, app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(westChoice.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(signInForm.exists)
        XCTAssertNotEqual(address.value as? String, west)

        XCTAssertTrue(focused(recent), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(westChoice.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<5 where !westRows.allElementsBoundByIndex.contains(where: \.hasFocus) { remote.press(.down) }
        XCTAssertTrue(westRows.allElementsBoundByIndex.contains(where: \.hasFocus), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(westChoice.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(address.value as? String, west)
        let before = try await receipt()
        XCTAssertTrue(before.authentication.isEmpty)

        if !focused(address) { remote.press(.up) }
        openKeyboard(for: address)
        address.typeText("/")
        returnFromKeyboard()
        XCTAssertEqual(address.value as? String, west + "/")

        let username = app.textFields["login.username"].firstMatch
        let password = app.secureTextFields["login.password"].firstMatch
        let westUser = "Remote Fixture Viewer"
        let eastUser = "East Saved Viewer"
        if recallUsername {
            XCTAssertTrue(rememberedUsers.waitForExistence(timeout: 8), app.debugDescription)
            openKeyboard(for: password)
            password.typeText("fixture-only-password")
            returnFromKeyboard()
            let typedPassword = try XCTUnwrap(password.value as? String)
            XCTAssertFalse(typedPassword.isEmpty)

            focusUp(rememberedUsers)
            remote.press(.select)
            let westChoice = app.otherElements[westUser].firstMatch
            XCTAssertTrue(westChoice.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(app.otherElements.matching(NSPredicate(format: "label == %@", westUser)).count, 1)
            XCTAssertTrue(app.otherElements["West Saved Viewer"].exists, app.debugDescription)
            XCTAssertFalse(app.otherElements[eastUser].exists, app.debugDescription)
            XCTAssertFalse(app.otherElements["Other Provider Username"].exists, app.debugDescription)
            remote.press(.menu)
            XCTAssertTrue(westChoice.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(focused(rememberedUsers), app.debugDescription)
            XCTAssertNotEqual(username.value as? String, westUser)
            remote.press(.select)
            chooseMenuItem(westUser)
            XCTAssertEqual(username.value as? String, westUser)
            XCTAssertEqual(password.value as? String, typedPassword)

            focusUp(recent)
            remote.press(.select)
            chooseMenuItem(east)
            XCTAssertEqual(address.value as? String, east)
            XCTAssertNotEqual(username.value as? String, westUser)
            focusDown(rememberedUsers)
            remote.press(.select)
            let eastChoice = app.otherElements[eastUser].firstMatch
            XCTAssertTrue(eastChoice.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(app.otherElements[westUser].exists, app.debugDescription)
            chooseMenuItem(eastUser)
            XCTAssertEqual(username.value as? String, eastUser)
            XCTAssertEqual(password.value as? String, typedPassword)

            focusUp(address)
            openKeyboard(for: address)
            address.typeText("x")
            returnFromKeyboard()
            XCTAssertEqual(address.value as? String, east + "x")
            XCTAssertNotEqual(username.value as? String, eastUser)
            XCTAssertFalse(rememberedUsers.exists, app.debugDescription)
            focusDown(recent)
            remote.press(.select)
            chooseMenuItem(west)
            focusDown(rememberedUsers)
            remote.press(.select)
            chooseMenuItem(westUser)
            focusUp(username)
            openKeyboard(for: username)
            username.typeText("!\u{8}")
            returnFromKeyboard()
            XCTAssertEqual(username.value as? String, westUser)
            XCTAssertEqual(password.value as? String, typedPassword)
            let beforeSignIn = try await receipt()
            XCTAssertTrue(beforeSignIn.authentication.isEmpty)
        } else {
            openKeyboard(for: username)
            username.typeText(westUser)
            returnFromKeyboard()
            openKeyboard(for: password)
            password.typeText("fixture-only-password")
            returnFromKeyboard()
        }
        let button = element("login.signIn", in: app)
        focusDown(button)
        remote.press(.select)
        XCTAssertTrue(signInForm.waitForNonExistence(timeout: 10), app.debugDescription)
        let expected = Receipt.View(scope: "west", id: String(repeating: "c", count: 32))
        var final = try await receipt()
        let deadline = ContinuousClock.now + .seconds(8)
        while !final.views.contains(expected), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(120))
            final = try await receipt()
        }
        XCTAssertEqual(final.authentication, [.init(scope: "west", accepted: true)])
        XCTAssertTrue(final.views.contains(expected), "The exact signed-in Jellyfin viewer should load its library.")

        openSignIn()
        remote.press(.menu)
        XCTAssertTrue(signInForm.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(switchAccount.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(focused(switchAccount), app.debugDescription)
        let afterBack = try await receipt()
        XCTAssertEqual(afterBack.authentication, final.authentication)
    }

    @MainActor
    private func searchAppleTVCatalog(_ term: String, in app: XCUIApplication, remote: XCUIRemote,
                                      launch: Bool = true) -> XCUIElement {
        if launch { app.launch() }
        let home = element("Home", in: app)
        let searchTab = app.tabBars.buttons["Search"].firstMatch
        XCTAssertTrue(home.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<5 where !home.hasFocus && !searchTab.hasFocus { remote.press(.up) }
        for _ in 0..<5 where !searchTab.hasFocus { remote.press(.right) }
        XCTAssertTrue(searchTab.hasFocus, app.debugDescription)
        let field = app.searchFields.firstMatch
        if !field.waitForExistence(timeout: 2) { remote.press(.select) }
        XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.down)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        if !term.isEmpty {
            field.typeText(term)
            XCTAssertEqual(field.value as? String, term)
        }
        return field
    }

    func testAppleTVTitleLinksOpenExactDetailsColdAndWarmForTheSelectedViewer() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_TV_TITLE_LINK_FIXTURE"],
              let baseURL = URL(string: address), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Run on the Apple TV simulator seeded with the Jellyfin title-link fixture.")
        }
        struct Receipt: Decodable {
            let links: [String]
            let details: [String]
            let invalid: [String]
            let writes: [String]
        }
        let remote = XCUIRemote.shared
        let system = XCUIApplication(bundleIdentifier: "com.apple.PineBoard")
        let openPrompt = system.buttons["Open"].firstMatch
        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: baseURL.appending(path: "fixture/title-link-state"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func open(_ name: String) async throws {
            var request = URLRequest(url: baseURL.appending(path: "fixture/open/" + name))
            request.httpMethod = "POST"
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200,
                           "The Apple TV system should deliver the registered title link. " + String(decoding: data, as: UTF8.self))
            if openPrompt.waitForExistence(timeout: 3) {
                if !openPrompt.hasFocus { remote.press(.left) }
                XCTAssertTrue(openPrompt.hasFocus, system.debugDescription)
                remote.press(.select)
            }
        }

        let app = XCUIApplication()
        let cold = app.staticTexts["Fixture Cold Arrival verified synopsis"]
        let warm = app.staticTexts["Fixture Warm Arrival verified synopsis"]
        let library = app.cells["Title Link Library"].firstMatch
        let details = app.navigationBars["Details"]
        let play = app.buttons["detail.play"].firstMatch
        let coldID = "11111111111111111111111111111111"
        let warmID = "22222222222222222222222222222222"
        let deniedID = "33333333333333333333333333333333"
        let wrongID = "44444444444444444444444444444444"
        app.terminate()
        XCTAssertEqual(app.state, .notRunning)
        try await open("cold")
        XCTAssertTrue(cold.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(details.exists)
        XCTAssertTrue(play.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(details.waitForNonExistence(timeout: 8))
        XCTAssertEqual(app.state, .runningForeground)

        let home = element("Home", in: app)
        let libraries = element("Libraries", in: app)
        for _ in 0..<6 where !home.hasFocus && !libraries.hasFocus { remote.press(.up) }
        if !libraries.hasFocus { remote.press(.right) }
        XCTAssertTrue(libraries.hasFocus, app.debugDescription)
        if !library.waitForExistence(timeout: 2) { remote.press(.select) }
        XCTAssertTrue(library.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<5 where !library.hasFocus { remote.press(.down) }
        XCTAssertTrue(library.hasFocus, app.debugDescription)
        XCTAssertEqual(app.state, .runningForeground)

        try await open("warm")
        XCTAssertTrue(warm.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(details.exists)
        XCTAssertTrue(play.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(details.waitForNonExistence(timeout: 8))
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertTrue(library.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        let accepted = try await receipt()
        XCTAssertEqual(Set(accepted.details), [coldID, warmID])

        for name in ["wrong-viewer", "wrong-server", "invalid", "denied", "wrong-item"] {
            try await open(name)
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertFalse(details.exists, app.debugDescription)
            XCTAssertTrue(library.hasFocus, app.debugDescription)
        }
        for _ in 0..<16 {
            if try await receipt().details.contains(wrongID) { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let refused = try await receipt()
        XCTAssertEqual(Array(refused.details.dropFirst(accepted.details.count)), [deniedID, wrongID])
        XCTAssertTrue(refused.invalid.isEmpty)
        XCTAssertTrue(refused.writes.isEmpty)

        app.terminate()
        app.launch()
        XCTAssertTrue(home.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(details.exists)
        let ordinary = try await receipt()
        XCTAssertEqual(ordinary.details, refused.details)
    }

    // The pinned Flutter Settings panel pops one destination and returns focus to its opener.
    func testAppleTVSettingsRemoteRestoresFocusThroughMediaBarLeafAndPersistsSelection() throws {
        guard let value = ProcessInfo.processInfo.environment["MOONFIN_JELLYFIN_TV_TIMELINE_URL"],
              let address = URL(string: value), address.host == "127.0.0.1", address.port != nil else {
            throw XCTSkip("Run with the isolated signed Apple TV Jellyfin Settings fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let account = "jellyfin|\(address.appending(path: "scope").absoluteString)|fixture"
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", account, "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()
        defer { app.terminate() }

        func focused(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            let focusHost = control.otherElements.firstMatch
            return control.hasFocus || (focusHost.exists && focusHost.hasFocus)
                || app.cells.containing(.button, identifier: control.identifier).allElementsBoundByIndex.contains(where: \.hasFocus)
        }
        func move(_ direction: XCUIRemote.Button, to control: XCUIElement, attempts: Int) {
            for _ in 0..<attempts where !focused(control) { remote.press(direction) }
            XCTAssertTrue(focused(control), app.debugDescription)
        }

        XCTAssertTrue(element("catalog.featured", in: app).waitForExistence(timeout: timeout))
        let home = element("Home", in: app)
        let settings = element("Settings", in: app)
        move(.up, to: home, attempts: 5)
        move(.right, to: settings, attempts: 6)
        let mediaBar = element("settings.mediaBar", in: app)
        if !app.navigationBars["Settings"].exists { remote.press(.select) }
        move(.down, to: mediaBar, attempts: 22)
        remote.press(.select)

        let moonfin = element("settings.mediaBar.mode.moonfin", in: app)
        let gallery = element("settings.mediaBar.mode.gallery", in: app)
        XCTAssertTrue(moonfin.waitForExistence(timeout: timeout), app.debugDescription)
        let originalMode = moonfin.isSelected ? moonfin : gallery
        let changedMode = moonfin.isSelected ? gallery : moonfin
        XCTAssertTrue(originalMode.isSelected, app.debugDescription)
        move(.down, to: changedMode, attempts: 6)
        // Directional focus alone leaves the original value selected.
        XCTAssertFalse(changedMode.isSelected)
        remote.press(.select)
        XCTAssertTrue(changedMode.isSelected)

        let sources = element("settings.mediaBar.sources", in: app)
        move(.down, to: sources, attempts: 10)
        remote.press(.select)
        let source = element("settings.mediaBar.source", in: app)
        XCTAssertTrue(source.waitForExistence(timeout: timeout), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(source.waitForNonExistence(timeout: timeout), app.debugDescription)
        let returnedToSources = focused(sources)
        remote.press(.menu)
        XCTAssertTrue(moonfin.waitForNonExistence(timeout: timeout), app.debugDescription)
        let returnedToMediaBar = focused(mediaBar)

        XCTAssertTrue(mediaBar.exists, app.debugDescription)
        if !returnedToMediaBar { move(.down, to: mediaBar, attempts: 22) }
        remote.press(.select)
        XCTAssertTrue(changedMode.waitForExistence(timeout: timeout))
        XCTAssertTrue(changedMode.isSelected, app.debugDescription)
        XCTAssertTrue(returnedToSources, "Back from the Sources leaf should focus its original row.")
        XCTAssertTrue(returnedToMediaBar, "Back from the Media Bar category should focus its original Settings row.")
    }

    // The Flutter TV Settings index exposes Top Shelf and opens its Settings destination.
    func testAppleTVRemoteCanFindAndChangeTopShelfFromSettingsSearch() throws {
        guard let value = ProcessInfo.processInfo.environment["MOONFIN_JELLYFIN_TV_TIMELINE_URL"],
              let address = URL(string: value), address.host == "127.0.0.1", address.port != nil else {
            throw XCTSkip("Run with the isolated signed Apple TV Jellyfin Settings fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let account = "jellyfin|\(address.appending(path: "scope").absoluteString)|fixture"
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", account, "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()
        defer { app.terminate() }

        func focused(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            return control.hasFocus || app.cells.containing(.button, identifier: control.identifier)
                .allElementsBoundByIndex.contains(where: \.hasFocus)
        }

        XCTAssertTrue(element("catalog.featured", in: app).waitForExistence(timeout: timeout))
        let home = element("Home", in: app)
        for _ in 0..<5 where !home.hasFocus { remote.press(.up) }
        XCTAssertTrue(home.hasFocus, app.debugDescription)
        let settings = element("Settings", in: app)
        for _ in 0..<6 where !settings.hasFocus { remote.press(.right) }
        XCTAssertTrue(settings.hasFocus, app.debugDescription)
        if !app.navigationBars["Settings"].exists { remote.press(.select) }

        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: timeout), app.debugDescription)
        remote.press(.down)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: timeout), app.debugDescription)
        search.typeText("Top Shelf")
        XCTAssertEqual(search.value as? String, "Top Shelf")
        let result = element("settings.search.result.top-shelf", in: app)
        XCTAssertTrue(result.waitForExistence(timeout: timeout), app.debugDescription)
        for _ in 0..<6 where !focused(result) { remote.press(.down) }
        XCTAssertTrue(focused(result), app.debugDescription)
        remote.press(.select)

        let banner = app.cells["App Banner"].firstMatch
        let latest = app.cells["Latest Media"].firstMatch
        XCTAssertTrue(latest.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertTrue(banner.exists, app.debugDescription)
        let latestFirst = app.buttons["Latest Media"].firstMatch.isSelected
        let selected = app.buttons[latestFirst ? "Latest Media" : "App Banner"].firstMatch
        let other = latestFirst ? banner : latest
        let changed = app.buttons[latestFirst ? "App Banner" : "Latest Media"].firstMatch
        let direction: XCUIRemote.Button = latestFirst ? .down : .up
        XCTAssertTrue(selected.isSelected, app.debugDescription)
        for _ in 0..<3 where !other.hasFocus { remote.press(direction) }
        XCTAssertTrue(other.hasFocus, app.debugDescription)
        XCTAssertTrue(selected.isSelected)
        remote.press(.select)
        XCTAssertTrue(changed.isSelected, app.debugDescription)
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "Jellyfin Top Shelf setting changed from \(selected.label) to \(changed.label)"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        remote.press(.menu)
        XCTAssertTrue(latest.waitForNonExistence(timeout: timeout), app.debugDescription)
        XCTAssertTrue(search.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertFalse(result.exists)
    }

    // The Flutter playback Settings index opens Skip Back Length from its exact result.
    func testAppleTVSettingsSearchFocusesAndChangesSkipBackLength() throws {
        guard let value = ProcessInfo.processInfo.environment["MOONFIN_JELLYFIN_TV_TIMELINE_URL"],
              let address = URL(string: value), address.host == "127.0.0.1", address.port != nil else {
            throw XCTSkip("Run with the isolated signed Apple TV Jellyfin Settings fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let account = "jellyfin|\(address.appending(path: "scope").absoluteString)|fixture"
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", account, "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()
        defer { app.terminate() }

        func focused(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            return control.hasFocus || app.cells.containing(.button, identifier: control.identifier)
                .allElementsBoundByIndex.contains(where: \.hasFocus)
        }

        XCTAssertTrue(element("catalog.featured", in: app).waitForExistence(timeout: timeout))
        let home = element("Home", in: app)
        for _ in 0..<5 where !home.hasFocus { remote.press(.up) }
        XCTAssertTrue(home.hasFocus, app.debugDescription)
        let settings = element("Settings", in: app)
        for _ in 0..<6 where !settings.hasFocus { remote.press(.right) }
        XCTAssertTrue(settings.hasFocus, app.debugDescription)
        if !app.navigationBars["Settings"].exists { remote.press(.select) }

        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: timeout), app.debugDescription)
        remote.press(.down)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: timeout), app.debugDescription)
        search.typeText("Skip Back Length")
        XCTAssertEqual(search.value as? String, "Skip Back Length")
        let result = element("settings.search.result.skip-back", in: app)
        XCTAssertTrue(result.waitForExistence(timeout: timeout), app.debugDescription)
        for _ in 0..<6 where !focused(result) { remote.press(.down) }
        XCTAssertTrue(focused(result), app.debugDescription)
        remote.press(.select)

        let tenSeconds = app.buttons["settings.playback.skipBack.10"].firstMatch
        let fifteenSeconds = app.buttons["settings.playback.skipBack.15"].firstMatch
        XCTAssertTrue(tenSeconds.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertTrue(fifteenSeconds.exists, app.debugDescription)
        let tenWasSelected = tenSeconds.isSelected
        let selected = tenWasSelected ? tenSeconds : fifteenSeconds
        let other = tenWasSelected ? fifteenSeconds : tenSeconds
        XCTAssertTrue(selected.isSelected, app.debugDescription)
        XCTAssertTrue(focused(selected), "The result should initially focus the saved Skip Back Length. \(app.debugDescription)")

        remote.press(tenWasSelected ? .down : .up)
        XCTAssertTrue(focused(other), app.debugDescription)
        XCTAssertTrue(selected.isSelected)
        remote.press(.select)
        XCTAssertTrue(other.isSelected, app.debugDescription)
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "Siri Remote changed Skip Back Length from \(selected.label) to \(other.label)"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        remote.press(.menu)
        XCTAssertTrue(tenSeconds.waitForNonExistence(timeout: timeout), app.debugDescription)
        XCTAssertTrue(search.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertFalse(result.exists)
    }

    // context_action_play_test.dart keeps normal Select in Details and starts the focused item from its menu.
    @MainActor
    func testAppleTVJellyfinMovieLibraryContextStartsTheExactGridOrListMovie() async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard let address = fixture["MOONFIN_BROWSE_SEARCH_URL"],
              let url = URL(string: address), url.host == "127.0.0.1",
              let key = fixture["MOONFIN_BROWSE_SEARCH_KEY"],
              let libraryID = fixture["MOONFIN_BROWSE_SEARCH_OWNED"],
              let resumeID = fixture["MOONFIN_BROWSE_SEARCH_RESUME"],
              let playID = fixture["MOONFIN_BROWSE_SEARCH_FRESH"],
              let outsideID = fixture["MOONFIN_BROWSE_SEARCH_DECOY"],
              let resumeSource = fixture["MOONFIN_BROWSE_SEARCH_RESUME_SOURCE"],
              let playSource = fixture["MOONFIN_BROWSE_SEARCH_FRESH_SOURCE"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin Apple TV library playback fixture.")
        }
        struct Receipt: Decodable {
            struct Event: Decodable, Equatable {
                let event: String
                let item: String
                let authorized: Bool
                let position: Int64?
                let source: String?
                let session: String?
                let status: Int
            }
            let transport: [Event]
            let wrongViewer: Int
            let serverSearches: Int
            let outsidePages: Int
        }
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func waitForReceipt(_ ready: ([Receipt.Event]) -> Bool) async throws -> [Receipt.Event] {
            let deadline = ContinuousClock.now + .seconds(18)
            var events = try await receipt().transport
            while !ready(events), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
                events = try await receipt().transport
            }
            XCTAssertTrue(ready(events), "\(events)")
            return events
        }

        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        func focused(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            let host = control.otherElements.firstMatch
            return control.hasFocus || (host.exists && host.hasFocus)
        }
        func expectFocus(_ control: XCUIElement) {
            let predicate = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(control) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [predicate], timeout: timeout), .completed, app.debugDescription)
        }
        let home = element("Home", in: app)
        let libraries = element("Libraries", in: app)
        XCTAssertTrue(libraries.waitForExistence(timeout: timeout), app.debugDescription)
        for _ in 0..<5 where !home.hasFocus && !libraries.hasFocus { remote.press(.up) }
        if !libraries.hasFocus { remote.press(.right) }
        XCTAssertTrue(libraries.hasFocus, app.debugDescription)
        let library = app.cells["Playback Archive"].firstMatch
        let libraryLink = element("catalog.library.\(libraryID)", in: app)
        if !library.waitForExistence(timeout: 2) { remote.press(.select) }
        XCTAssertTrue(library.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertTrue(libraryLink.exists)
        for _ in 0..<6 where !focused(library) && !focused(libraryLink) { remote.press(.down) }
        XCTAssertTrue(focused(library) || focused(libraryLink), app.debugDescription)
        remote.press(.select)

        let libraryBar = app.navigationBars["Playback Archive"]
        let resumeCard = element("catalog.item.\(resumeID)", in: app)
        let freshCard = element("catalog.item.\(playID)", in: app)
        let outside = element("catalog.item.\(outsideID)", in: app)
        let search = app.textFields["catalog.library.search"].firstMatch
        let genres = element("catalog.genres", in: app)
        let options = element("catalog.view-options", in: app)
        let jump = element("catalog.alphabet.jump", in: app)
        let query = "Amber"
        func headerFocused() -> Bool { [search, genres, options, jump].contains(where: focused) }
        for _ in 0..<5 where !headerFocused() { remote.press(.up) }
        for _ in 0..<5 where !focused(search) { remote.press(.right) }
        XCTAssertTrue(focused(search), app.debugDescription)
        remote.press(.select)
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: timeout), app.debugDescription)
        search.typeText(query)
        remote.press(.menu)
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: timeout), app.debugDescription)
        XCTAssertTrue(resumeCard.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertTrue(freshCard.exists)
        XCTAssertFalse(outside.exists)

        let close = app.playerCloseControl
        let details = app.navigationBars["Details"]
        let bodyPlay = element("detail.play", in: app)
        for _ in 0..<6 where !focused(resumeCard) && !focused(freshCard) { remote.press(.down) }
        if focused(freshCard) { remote.press(.left) }
        XCTAssertTrue(focused(resumeCard), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(bodyPlay.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertTrue(details.exists)
        XCTAssertTrue(app.staticTexts["Amber Matinee"].exists)
        XCTAssertFalse(close.exists)
        remote.press(.menu)
        XCTAssertTrue(details.waitForNonExistence(timeout: timeout), app.debugDescription)
        expectFocus(resumeCard)
        XCTAssertEqual(search.value as? String, query)
        let beforeMenu = try await receipt()
        XCTAssertTrue(beforeMenu.transport.isEmpty)

        func openAction(_ label: String, on card: XCUIElement) -> XCUIElement {
            XCTAssertTrue(focused(card), app.debugDescription)
            remote.press(.select, forDuration: 1)
            let action = element(label, in: app)
            XCTAssertTrue(action.waitForExistence(timeout: timeout),
                          "The library card needs its native contextual \(label) action. \(app.debugDescription)")
            XCTAssertFalse(details.exists, "Holding Select opens an action on the card itself.")
            return action
        }
        func selectAction(_ label: String, _ action: XCUIElement) {
            let row = app.cells.containing(.other, identifier: label).firstMatch
            func actionFocused() -> Bool { focused(action) || (row.exists && row.hasFocus) }
            for _ in 0..<5 where !actionFocused() { remote.press(.down) }
            XCTAssertTrue(actionFocused(), app.debugDescription)
            remote.press(.select)
        }
        let cancelResume = openAction("Resume", on: resumeCard)
        remote.press(.menu)
        XCTAssertTrue(cancelResume.waitForNonExistence(timeout: timeout), app.debugDescription)
        expectFocus(resumeCard)
        XCTAssertEqual(search.value as? String, query)
        XCTAssertFalse(close.exists)
        let afterCancel = try await receipt()
        XCTAssertEqual(afterCancel.transport, beforeMenu.transport, "Dismissing context must not negotiate or start playback.")

        func verifyPlayback(_ id: String, source: String, opening: Int64, card: XCUIElement, after count: Int) async throws -> [Receipt.Event] {
            XCTAssertTrue(close.waitForExistence(timeout: 12), app.debugDescription)
            let started = try await waitForReceipt { events in
                events.dropFirst(count).contains { $0.event == "progress" && ($0.position ?? 0) > opening }
            }
            let events = started.dropFirst(count)
            XCTAssertEqual(events.filter { $0.event == "negotiate" }.map(\.item), [id])
            let start = try XCTUnwrap(events.first { $0.event == "start" })
            XCTAssertEqual(start.position, opening)
            XCTAssertEqual(start.item, id)
            XCTAssertEqual(start.source, source)
            XCTAssertEqual(start.status, 204)
            XCTAssertNotNil(start.session)
            XCTAssertTrue(events.contains { $0.event == "stream" && $0.item == id && (200..<300).contains($0.status) })
            remote.press(.menu)
            XCTAssertTrue(close.waitForNonExistence(timeout: timeout), app.debugDescription)
            XCTAssertTrue(libraryBar.exists)
            XCTAssertFalse(details.exists)
            expectFocus(card)
            XCTAssertEqual(search.value as? String, query)
            let ended = try await waitForReceipt { events in
                events.dropFirst(count).contains { $0.event == "stop" }
            }
            let stopped = try XCTUnwrap(ended.dropFirst(count).first { $0.event == "stop" })
            XCTAssertEqual(stopped.session, start.session)
            XCTAssertEqual(stopped.item, id)
            XCTAssertEqual(stopped.source, source)
            XCTAssertEqual(stopped.status, 204)
            XCTAssertTrue(ended.dropFirst(count).allSatisfy { $0.item == id && $0.authorized })
            return ended
        }

        selectAction("Resume", openAction("Resume", on: resumeCard))
        let grid = try await verifyPlayback(resumeID, source: resumeSource, opening: 180_000_000,
                                            card: resumeCard, after: 0)

        for _ in 0..<6 where !headerFocused() { remote.press(.up) }
        for _ in 0..<3 where !focused(options) && focused(search) { remote.press(.left) }
        for _ in 0..<3 where !focused(options) { remote.press(.right) }
        XCTAssertTrue(focused(options), app.debugDescription)
        remote.press(.select)
        let list = element("List", in: app)
        XCTAssertTrue(list.waitForExistence(timeout: timeout), app.debugDescription)
        selectAction("List", list)
        XCTAssertTrue(freshCard.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertGreaterThan(freshCard.frame.width, resumeCard.frame.height * 2)
        XCTAssertEqual(search.value as? String, query)
        for _ in 0..<7 where !focused(freshCard) { remote.press(.down) }
        XCTAssertTrue(focused(freshCard), app.debugDescription)
        selectAction("Play", openAction("Play", on: freshCard))
        _ = try await verifyPlayback(playID, source: playSource, opening: 0, card: freshCard, after: grid.count)
        let final = try await receipt()
        XCTAssertEqual(final.transport.filter { $0.event == "start" }.map(\.item), [resumeID, playID])
        XCTAssertEqual(final.transport.filter { $0.event == "stop" }.map(\.item), [resumeID, playID])
        XCTAssertEqual(final.serverSearches, 0)
        XCTAssertEqual(final.outsidePages, 0)
        XCTAssertEqual(final.wrongViewer, 0)
    }

    // The reference defaults untyped/mixed and home-video libraries to separate direct directories.
    @MainActor
    func testAppleTVJellyfinMixedAndHomeVideosDefaultToFoldersAndSaveOwnFlatOverrides() async throws {
        struct Library {
            let name: String
            let id: String
            let folderID: String
            let rootID: String
            let nestedID: String

            init?(fixture: [String: String], kind: String, name: String) {
                let prefix = "MOONFIN_BROWSE_SEARCH_PREFERENCE_\(kind)_"
                guard let id = fixture[prefix + "LIBRARY"], let folder = fixture[prefix + "FOLDER"],
                      let root = fixture[prefix + "TITLE"], let nested = fixture[prefix + "NESTED_TITLE"] else {
                    return nil
                }
                self.name = name
                self.id = id
                folderID = folder
                rootID = root
                nestedID = nested
            }
        }
        let fixture = ProcessInfo.processInfo.environment
        guard let address = fixture["MOONFIN_BROWSE_SEARCH_URL"],
              let url = URL(string: address), url.host == "127.0.0.1",
              let key = fixture["MOONFIN_BROWSE_SEARCH_KEY"],
              let mixed = Library(fixture: fixture, kind: "MIXED", name: "Mixed Archive"),
              let homeVideos = Library(fixture: fixture, kind: "HOME", name: "Home Archive") else {
            throw XCTSkip("Run with the disposable stock Mixed and Home Videos Apple TV fixture.")
        }
        struct Receipt: Decodable {
            struct Page: Decodable {
                let parent: String
                let recursive: String
                let startindex: String
                let limit: String
                let sortby: String
                let sortorder: String
                let includeitemtypes: String
                let excludeitemtypes: String
                let collapseboxsetitems: String
            }
            let pages: [Page]
            let serverSearches: Int
            let wrongViewer: Int
        }
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        func focused(_ item: XCUIElement) -> Bool {
            guard item.exists else { return false }
            let host = item.otherElements.firstMatch
            return item.hasFocus || (host.exists && host.hasFocus)
        }
        let home = element("Home", in: app)
        let libraries = element("Libraries", in: app)
        func row(_ library: Library) -> XCUIElement { app.cells[library.name].firstMatch }
        func item(_ id: String) -> XCUIElement { element("catalog.item.\(id)", in: app) }
        func openLibraries() {
            XCTAssertTrue(libraries.waitForExistence(timeout: timeout), app.debugDescription)
            for _ in 0..<5 where !home.hasFocus && !libraries.hasFocus { remote.press(.up) }
            if !libraries.hasFocus { remote.press(.right) }
            XCTAssertTrue(libraries.hasFocus, app.debugDescription)
            if !row(mixed).waitForExistence(timeout: 2) { remote.press(.select) }
            XCTAssertTrue(row(mixed).waitForExistence(timeout: timeout), app.debugDescription)
        }
        func enter(_ library: Library) {
            let target = row(library)
            let link = element("catalog.library.\(library.id)", in: app)
            XCTAssertTrue(target.waitForExistence(timeout: timeout), app.debugDescription)
            XCTAssertTrue(link.exists, app.debugDescription)
            for _ in 0..<7 where !focused(target) && !focused(link) { remote.press(.down) }
            for _ in 0..<7 where !focused(target) && !focused(link) { remote.press(.up) }
            XCTAssertTrue(focused(target) || focused(link), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(app.navigationBars[library.name].waitForExistence(timeout: timeout), app.debugDescription)
            XCTAssertTrue(item(library.rootID).waitForExistence(timeout: timeout), app.debugDescription)
        }

        let search = app.textFields["catalog.library.search"].firstMatch
        let keyboard = app.keyboards.firstMatch
        let genres = element("catalog.genres", in: app)
        let options = element("catalog.view-options", in: app)
        let jump = element("catalog.alphabet.jump", in: app)
        let sort = element("Sort By", in: app)
        let folderChoice = element("Folder View", in: app)
        func headerFocused() -> Bool { [search, options, genres, jump].contains(where: focused) }
        func focusOptions() {
            for _ in 0..<6 where !headerFocused() { remote.press(.up) }
            for _ in 0..<3 where !focused(options) && (focused(jump) || focused(search)) { remote.press(.left) }
            for _ in 0..<3 where !focused(options) { remote.press(.right) }
            XCTAssertTrue(focused(options), app.debugDescription)
        }
        func openFolderChoice() {
            focusOptions()
            remote.press(.select)
            XCTAssertTrue(sort.waitForExistence(timeout: timeout), app.debugDescription)
            let row = app.cells.containing(.other, identifier: "Folder View").firstMatch
            func choiceFocused() -> Bool { focused(folderChoice) || (row.exists && row.hasFocus) }
            for _ in 0..<15 where !choiceFocused() { remote.press(.down) }
            XCTAssertTrue(choiceFocused(),
                          "Mixed and Home Videos need the native Folder View switch in Apple TV View Options. \(app.debugDescription)")
        }
        func checkedFolderChoice() -> Bool {
            app.otherElements.matching(NSPredicate(format: "label == %@", "Folder View"))
                .allElementsBoundByIndex.contains(where: \.isSelected)
        }
        func dismissOptions() {
            if !sort.waitForNonExistence(timeout: 2) { remote.press(.menu) }
            XCTAssertTrue(sort.waitForNonExistence(timeout: timeout), app.debugDescription)
        }
        func leave(_ library: Library) {
            focusOptions()
            remote.press(.menu)
            XCTAssertTrue(row(library).waitForExistence(timeout: timeout), app.debugDescription)
        }
        func expectDirect(_ library: Library) {
            let folder = item(library.folderID)
            let root = item(library.rootID)
            XCTAssertTrue(folder.waitForExistence(timeout: timeout), app.debugDescription)
            XCTAssertTrue(root.exists)
            XCTAssertFalse(item(library.nestedID).exists)
            let pair = [folder.identifier, root.identifier]
            let visible = app.buttons.matching(NSPredicate(format: "identifier IN %@", pair))
            XCTAssertEqual(visible.allElementsBoundByIndex.map(\.identifier), pair)
            XCTAssertFalse(jump.exists)
        }
        func expectFlat(_ library: Library) {
            XCTAssertTrue(item(library.nestedID).waitForExistence(timeout: timeout), app.debugDescription)
            XCTAssertTrue(item(library.rootID).exists)
            XCTAssertFalse(item(library.folderID).exists)
            XCTAssertTrue(jump.exists)
        }
        func enterSearch(_ text: String) {
            for _ in 0..<6 where !headerFocused() { remote.press(.up) }
            for _ in 0..<5 where !focused(search) { remote.press(.right) }
            XCTAssertTrue(focused(search), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(keyboard.waitForExistence(timeout: timeout), app.debugDescription)
            search.typeText(text)
            remote.press(.menu)
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: timeout), app.debugDescription)
        }

        openLibraries()
        enter(mixed)
        openFolderChoice()
        XCTAssertTrue(checkedFolderChoice(), "A new Mixed library opens with Folder View enabled.")
        dismissOptions()
        expectDirect(mixed)
        let mixedFolder = item(mixed.folderID)
        let query = "Zulu Mixed Folder"
        enterSearch(query)
        XCTAssertEqual(search.value as? String, query)
        XCTAssertFalse(item(mixed.rootID).exists)
        for _ in 0..<6 where !focused(mixedFolder) { remote.press(.down) }
        XCTAssertTrue(focused(mixedFolder), app.debugDescription)
        remote.press(.select)
        let child = app.navigationBars[query]
        XCTAssertTrue(child.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertTrue(item(mixed.nestedID).waitForExistence(timeout: timeout), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(child.waitForNonExistence(timeout: timeout), app.debugDescription)
        XCTAssertEqual(search.value as? String, query)
        let back = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(mixedFolder) }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [back], timeout: timeout), .completed, app.debugDescription)
        enterSearch(String(repeating: XCUIKeyboardKey.delete.rawValue, count: query.count))
        expectDirect(mixed)

        openFolderChoice()
        XCTAssertTrue(checkedFolderChoice())
        remote.press(.select)
        dismissOptions()
        expectFlat(mixed)
        leave(mixed)

        enter(homeVideos)
        openFolderChoice()
        XCTAssertTrue(checkedFolderChoice(), "Home Videos defaults to folders independently of Mixed.")
        dismissOptions()
        expectDirect(homeVideos)
        openFolderChoice()
        remote.press(.select)
        dismissOptions()
        expectFlat(homeVideos)

        app.terminate()
        app.launch()
        openLibraries()
        enter(mixed)
        expectFlat(mixed)
        openFolderChoice()
        XCTAssertFalse(checkedFolderChoice())
        dismissOptions()
        leave(mixed)
        enter(homeVideos)
        expectFlat(homeVideos)
        openFolderChoice()
        XCTAssertFalse(checkedFolderChoice())
        remote.press(.select)
        dismissOptions()
        expectDirect(homeVideos)
        leave(homeVideos)
        enter(mixed)
        expectFlat(mixed)

        let final = try await receipt()
        let directories = "Folder,CollectionFolder,UserView,PhotoAlbum"
        func verifyRoot(_ parent: String, directCount: Int, flatCount: Int) {
            let pages = final.pages.filter { $0.parent == parent }
            let flat = pages.filter { $0.recursive == "true" }
            let direct = pages.filter { $0.recursive == "false" }
            XCTAssertEqual(flat.count, flatCount)
            XCTAssertEqual(direct.count, directCount * 2)
            XCTAssertEqual(direct.filter { $0.includeitemtypes == directories }.count, directCount)
            XCTAssertEqual(direct.filter { $0.excludeitemtypes == directories && $0.limit == "60" }.count, directCount)
            XCTAssertTrue(flat.allSatisfy { $0.includeitemtypes.isEmpty && $0.excludeitemtypes == directories })
            XCTAssertTrue(pages.allSatisfy {
                $0.sortby == "SortName" && $0.sortorder == "Ascending" && $0.collapseboxsetitems == "false"
            })
        }
        verifyRoot("mixed_library", directCount: 1, flatCount: 3)
        verifyRoot("home_library", directCount: 2, flatCount: 2)
        let childPages = final.pages.filter { $0.parent == "mixed_folder" }
        XCTAssertEqual(childPages.count, 2)
        XCTAssertTrue(childPages.allSatisfy { $0.recursive == "false" && $0.sortby == "SortName" })
        XCTAssertEqual(Set(final.pages.map(\.parent)), Set(["mixed_library", "mixed_folder", "home_library"]))
        XCTAssertEqual(final.serverSearches, 0)
        XCTAssertEqual(final.wrongViewer, 0)
    }

    // The reference folder sort tests switch one Movies library between flat and direct folder browsing.
    @MainActor
    func testAppleTVJellyfinMoviesFolderViewPersistsOnlyInItsOwnLibrary() async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard let address = fixture["MOONFIN_BROWSE_SEARCH_URL"],
              let url = URL(string: address), url.host == "127.0.0.1",
              let key = fixture["MOONFIN_BROWSE_SEARCH_KEY"],
              let movieID = fixture["MOONFIN_BROWSE_SEARCH_PREFERENCE_MOVIE_LIBRARY"],
              let folderID = fixture["MOONFIN_BROWSE_SEARCH_PREFERENCE_MOVIE_FOLDER"],
              let nestedID = fixture["MOONFIN_BROWSE_SEARCH_PREFERENCE_MOVIE_TITLE"],
              let rootID = fixture["MOONFIN_BROWSE_SEARCH_PREFERENCE_MOVIE_ROOT_TITLE"],
              let peerID = fixture["MOONFIN_BROWSE_SEARCH_PREFERENCE_PEER_MOVIE_LIBRARY"],
              let peerFolderID = fixture["MOONFIN_BROWSE_SEARCH_PREFERENCE_PEER_MOVIE_FOLDER"],
              let peerTitleID = fixture["MOONFIN_BROWSE_SEARCH_PREFERENCE_PEER_MOVIE_TITLE"] else {
            throw XCTSkip("Run with the disposable stock Apple TV Folder View fixture.")
        }
        struct Receipt: Decodable {
            struct Page: Decodable {
                let parent: String
                let recursive: String
                let startindex: String
                let sortby: String
                let sortorder: String
                let includeitemtypes: String
                let excludeitemtypes: String
                let collapseboxsetitems: String
            }
            let pages: [Page]
            let serverSearches: Int
            let wrongViewer: Int
        }
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        func focused(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            let host = control.otherElements.firstMatch
            return control.hasFocus || (host.exists && host.hasFocus)
        }

        let home = element("Home", in: app)
        let libraries = element("Libraries", in: app)
        let movieLibrary = app.cells["Movie Archive"].firstMatch
        func openLibraries() {
            XCTAssertTrue(libraries.waitForExistence(timeout: timeout), app.debugDescription)
            for _ in 0..<5 where !home.hasFocus && !libraries.hasFocus { remote.press(.up) }
            if !libraries.hasFocus { remote.press(.right) }
            XCTAssertTrue(libraries.hasFocus, app.debugDescription)
            if !movieLibrary.waitForExistence(timeout: 2) { remote.press(.select) }
            XCTAssertTrue(movieLibrary.waitForExistence(timeout: timeout), app.debugDescription)
        }
        func enterLibrary(_ name: String, id: String) {
            let row = app.cells[name].firstMatch
            let link = element("catalog.library.\(id)", in: app)
            XCTAssertTrue(row.waitForExistence(timeout: timeout), app.debugDescription)
            XCTAssertTrue(link.exists, app.debugDescription)
            for _ in 0..<8 where !focused(row) && !focused(link) { remote.press(.down) }
            for _ in 0..<8 where !focused(row) && !focused(link) { remote.press(.up) }
            XCTAssertTrue(focused(row) || focused(link), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: timeout), app.debugDescription)
        }
        openLibraries()
        enterLibrary("Movie Archive", id: movieID)

        func title(_ id: String) -> XCUIElement { element("catalog.item.\(id)", in: app) }
        let root = title(rootID)
        let folder = title(folderID)
        let nested = title(nestedID)
        let search = app.textFields["catalog.library.search"].firstMatch
        let options = element("catalog.view-options", in: app)
        let genres = element("catalog.genres", in: app)
        let jump = element("catalog.alphabet.jump", in: app)
        let sort = element("Sort By", in: app)
        let folderChoice = element("Folder View", in: app)
        func headerFocused() -> Bool { [search, options, genres, jump].contains(where: focused) }
        func openOptions() {
            for _ in 0..<6 where !headerFocused() { remote.press(.up) }
            for _ in 0..<3 where !focused(options) && (focused(jump) || focused(search)) { remote.press(.left) }
            for _ in 0..<3 where !focused(options) { remote.press(.right) }
            XCTAssertTrue(focused(options), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(sort.waitForExistence(timeout: timeout), app.debugDescription)
        }
        func focusFolderChoice() {
            let row = app.cells.containing(.other, identifier: "Folder View").firstMatch
            func choiceFocused() -> Bool { focused(folderChoice) || (row.exists && row.hasFocus) }
            for _ in 0..<15 where !choiceFocused() { remote.press(.down) }
            XCTAssertTrue(choiceFocused(),
                          "Apple TV Movies View Options needs the native Folder View toggle. \(app.debugDescription)")
        }
        func checkedFolderChoice() -> Bool {
            app.otherElements.matching(NSPredicate(format: "label == %@", "Folder View"))
                .allElementsBoundByIndex.contains(where: \.isSelected)
        }
        func closeOptions() {
            if !sort.waitForNonExistence(timeout: 2) { remote.press(.menu) }
            XCTAssertTrue(sort.waitForNonExistence(timeout: timeout), app.debugDescription)
        }
        XCTAssertTrue(root.waitForExistence(timeout: timeout), app.debugDescription)
        let initiallyFlat = nested.exists && !folder.exists
        let initialAlphabet = jump.exists
        let initial = try await receipt()
        openOptions()
        focusFolderChoice()
        XCTAssertFalse(checkedFolderChoice(), app.debugDescription)
        XCTAssertTrue(initiallyFlat, "The default Movies view shows nested movies in its flat list.")
        XCTAssertTrue(initialAlphabet)
        let firstRoot = try XCTUnwrap(initial.pages.last)
        XCTAssertEqual(firstRoot.parent, "movie_library")
        XCTAssertEqual(firstRoot.recursive, "true")
        XCTAssertEqual(firstRoot.includeitemtypes, "Movie")
        XCTAssertEqual(firstRoot.excludeitemtypes, "BoxSet")
        remote.press(.select)
        closeOptions()

        XCTAssertTrue(folder.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertTrue(root.exists)
        XCTAssertFalse(nested.exists)
        let visiblePair = app.buttons.matching(NSPredicate(format: "identifier IN %@", [folder.identifier, root.identifier]))
        XCTAssertEqual(visiblePair.allElementsBoundByIndex.map(\.identifier), [folder.identifier, root.identifier])
        XCTAssertFalse(jump.exists, "Directory-first ordering supplies the exact root folder without a title jump.")

        for _ in 0..<6 where !headerFocused() { remote.press(.up) }
        for _ in 0..<5 where !focused(search) { remote.press(.right) }
        XCTAssertTrue(focused(search), app.debugDescription)
        remote.press(.select)
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: timeout), app.debugDescription)
        search.typeText("Workprints")
        remote.press(.menu)
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: timeout), app.debugDescription)
        XCTAssertEqual(search.value as? String, "Workprints")
        XCTAssertFalse(root.exists)
        for _ in 0..<6 where !focused(folder) { remote.press(.down) }
        XCTAssertTrue(focused(folder), app.debugDescription)
        remote.press(.select)
        let child = app.navigationBars["Zulu Workprints"]
        XCTAssertTrue(child.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertTrue(nested.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertFalse(root.exists)
        remote.press(.menu)
        XCTAssertTrue(child.waitForNonExistence(timeout: timeout), app.debugDescription)
        XCTAssertTrue(app.navigationBars["Movie Archive"].exists)
        XCTAssertEqual(search.value as? String, "Workprints")
        let backFocus = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(folder) }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [backFocus], timeout: timeout), .completed, app.debugDescription)

        app.terminate()
        app.launch()
        openLibraries()
        enterLibrary("Movie Archive", id: movieID)
        XCTAssertTrue(folder.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertTrue(root.exists)
        XCTAssertFalse(nested.exists)
        openOptions()
        focusFolderChoice()
        XCTAssertTrue(checkedFolderChoice(), "Folder View remembers the exact library after relaunch.")
        remote.press(.menu)
        XCTAssertTrue(sort.waitForNonExistence(timeout: timeout), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(movieLibrary.waitForExistence(timeout: timeout), app.debugDescription)

        enterLibrary("Peer Movie Archive", id: peerID)
        XCTAssertTrue(title(peerTitleID).waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertFalse(title(peerFolderID).exists)
        openOptions()
        focusFolderChoice()
        XCTAssertFalse(checkedFolderChoice(), "A separate Movies library starts flat for the same viewer.")
        remote.press(.menu)
        XCTAssertTrue(sort.waitForNonExistence(timeout: timeout), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(movieLibrary.waitForExistence(timeout: timeout), app.debugDescription)

        enterLibrary("Movie Archive", id: movieID)
        XCTAssertTrue(folder.waitForExistence(timeout: timeout), app.debugDescription)
        openOptions()
        focusFolderChoice()
        XCTAssertTrue(checkedFolderChoice())
        remote.press(.select)
        closeOptions()
        XCTAssertTrue(nested.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertFalse(folder.exists)
        XCTAssertTrue(jump.exists)

        let final = try await receipt()
        let directories = "Folder,CollectionFolder,UserView,PhotoAlbum"
        let primary = final.pages.filter { $0.parent == "movie_library" }
        let recursive = primary.filter { $0.recursive == "true" }
        XCTAssertEqual(recursive.count, 2)
        XCTAssertTrue(recursive.allSatisfy { $0.includeitemtypes == "Movie" && $0.excludeitemtypes == "BoxSet" })
        let direct = primary.filter { $0.recursive == "false" }
        XCTAssertEqual(direct.filter { $0.includeitemtypes == directories }.count, 3)
        XCTAssertEqual(direct.filter { $0.excludeitemtypes == directories }.count, 3)
        XCTAssertTrue(primary.allSatisfy { $0.sortby == "SortName" && $0.sortorder == "Ascending" && $0.collapseboxsetitems == "false" })
        let childPages = final.pages.filter { $0.parent == "movie_folder" }
        XCTAssertEqual(childPages.count, 2)
        XCTAssertTrue(childPages.allSatisfy { $0.recursive == "false" })
        let peer = final.pages.filter { $0.parent == "peer_movie_library" }
        XCTAssertEqual(peer.count, 1)
        XCTAssertEqual(peer.first?.recursive, "true")
        XCTAssertEqual(peer.first?.includeitemtypes, "Movie")
        XCTAssertEqual(peer.first?.excludeitemtypes, "BoxSet")
        XCTAssertEqual(Set(final.pages.map(\.parent)), Set(["movie_library", "movie_folder", "peer_movie_library"]))
        XCTAssertEqual(final.serverSearches, 0)
        XCTAssertEqual(final.wrongViewer, 0)
    }

    // The reference TV FolderBrowseScreen keeps direct child directories ahead of paged media.
    @MainActor
    func testAppleTVJellyfinPlainFolderOpensDirectPagesAndRestoresParentFocus() async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard let address = fixture["MOONFIN_BROWSE_SEARCH_URL"],
              let url = URL(string: address), url.host == "127.0.0.1",
              let key = fixture["MOONFIN_BROWSE_SEARCH_KEY"],
              let libraryID = fixture["MOONFIN_BROWSE_SEARCH_FOLDER_LIBRARY"],
              let folderID = fixture["MOONFIN_BROWSE_SEARCH_FOLDER_TARGET"],
              let nestedID = fixture["MOONFIN_BROWSE_SEARCH_FOLDER_NESTED"],
              let otherID = fixture["MOONFIN_BROWSE_SEARCH_FOLDER_OTHER"],
              let firstID = fixture["MOONFIN_BROWSE_SEARCH_FOLDER_FIRST"],
              let lastID = fixture["MOONFIN_BROWSE_SEARCH_FOLDER_LAST"],
              let insideID = fixture["MOONFIN_BROWSE_SEARCH_FOLDER_INSIDE"] else {
            throw XCTSkip("Run with the disposable stock Apple TV Jellyfin folder fixture.")
        }
        struct Receipt: Decodable {
            struct Page: Decodable {
                let parent: String
                let recursive: String
                let startindex: String
                let limit: String
                let sortby: String
                let sortorder: String
                let includeitemtypes: String
                let excludeitemtypes: String
            }
            let pages: [Page]
            let serverSearches: Int
            let wrongViewer: Int
        }
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        func focused(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            let host = control.otherElements.firstMatch
            return control.hasFocus || (host.exists && host.hasFocus)
                || app.cells.containing(.button, identifier: control.identifier).allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.containing(.other, identifier: control.identifier).allElementsBoundByIndex.contains(where: \.hasFocus)
        }
        func expectFocus(_ control: XCUIElement) {
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(control) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: timeout), .completed, app.debugDescription)
        }
        let home = element("Home", in: app)
        let libraries = element("Libraries", in: app)
        XCTAssertTrue(libraries.waitForExistence(timeout: timeout), app.debugDescription)
        for _ in 0..<5 where !home.hasFocus && !libraries.hasFocus { remote.press(.up) }
        if !libraries.hasFocus { remote.press(.right) }
        XCTAssertTrue(libraries.hasFocus, app.debugDescription)
        let library = app.cells["Field Library"].firstMatch
        let libraryLink = element("catalog.library.\(libraryID)", in: app)
        if !library.waitForExistence(timeout: 2) { remote.press(.select) }
        XCTAssertTrue(library.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertTrue(libraryLink.exists, app.debugDescription)
        for _ in 0..<6 where !focused(library) && !focused(libraryLink) { remote.press(.down) }
        XCTAssertTrue(focused(library) || focused(libraryLink), app.debugDescription)
        remote.press(.select)

        let libraryBar = app.navigationBars["Field Library"]
        let folder = element("catalog.item.\(folderID)", in: app)
        let other = element("catalog.item.\(otherID)", in: app)
        let search = app.textFields["catalog.library.search"].firstMatch
        let genres = element("catalog.genres", in: app)
        let options = element("catalog.view-options", in: app)
        let jump = element("catalog.alphabet.jump", in: app)
        XCTAssertTrue(folder.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertTrue(other.exists)
        XCTAssertTrue(search.waitForExistence(timeout: timeout), app.debugDescription)
        for _ in 0..<5 where !focused(search) && !focused(genres) && !focused(options) && !focused(jump) { remote.press(.up) }
        for _ in 0..<5 where !focused(search) { remote.press(.right) }
        XCTAssertTrue(focused(search), app.debugDescription)
        remote.press(.select)
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: timeout), app.debugDescription)
        search.typeText("Field Notes")
        remote.press(.menu)
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: timeout), app.debugDescription)
        XCTAssertTrue(libraryBar.exists)
        XCTAssertEqual(search.value as? String, "Field Notes")
        XCTAssertFalse(other.exists)
        for _ in 0..<5 where !focused(folder) { remote.press(.down) }
        XCTAssertTrue(focused(folder), app.debugDescription)
        remote.press(.select)

        let folderBar = app.navigationBars["Field Notes"]
        let directory = element("catalog.item.\(nestedID)", in: app)
        let first = element("catalog.item.\(firstID)", in: app)
        let last = element("catalog.item.\(lastID)", in: app)
        let inside = element("catalog.item.\(insideID)", in: app)
        XCTAssertTrue(folderBar.waitForExistence(timeout: timeout),
                      "Select on a plain Apple TV Jellyfin folder must open its own browse page. \(app.debugDescription)")
        XCTAssertTrue(directory.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertTrue(first.exists, app.debugDescription)
        XCTAssertLessThan(directory.frame.midY, first.frame.midY)
        XCTAssertFalse(inside.exists)
        XCTAssertFalse(last.exists)
        expectFocus(directory)

        remote.press(.select)
        let nestedBar = app.navigationBars["Zulu Workbook"]
        XCTAssertTrue(nestedBar.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertTrue(inside.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertFalse(first.exists)
        remote.press(.menu)
        XCTAssertTrue(nestedBar.waitForNonExistence(timeout: timeout), app.debugDescription)
        XCTAssertTrue(folderBar.exists)
        expectFocus(directory)

        let loadMore = element("Load More", in: app)
        for _ in 0..<68 where !focused(loadMore) { remote.press(.down) }
        XCTAssertTrue(focused(loadMore), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(last.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertFalse(loadMore.exists)
        remote.press(.menu)
        XCTAssertTrue(folderBar.waitForNonExistence(timeout: timeout), app.debugDescription)
        XCTAssertTrue(libraryBar.exists)
        XCTAssertEqual(search.value as? String, "Field Notes")
        expectFocus(folder)
        XCTAssertFalse(other.exists)

        let final = try await receipt()
        XCTAssertEqual(final.serverSearches, 0)
        XCTAssertEqual(final.wrongViewer, 0)
        XCTAssertTrue(final.pages.contains { $0.parent == "library" })
        XCTAssertFalse(final.pages.contains { $0.parent == "other" })
        let childPages = final.pages.filter { ["target", "nested"].contains($0.parent) }
        XCTAssertTrue(childPages.allSatisfy { $0.recursive == "false" && $0.sortby == "SortName" && $0.sortorder == "Ascending" })
        let types = Set(["Folder", "CollectionFolder", "UserView", "PhotoAlbum"])
        let directories = childPages.filter { !$0.includeitemtypes.isEmpty }
        XCTAssertEqual(Set(directories.map(\.parent)), Set(["target", "nested"]))
        XCTAssertEqual(directories.count, 2)
        XCTAssertTrue(directories.allSatisfy { Set($0.includeitemtypes.components(separatedBy: ",")) == types })
        let pages = childPages.filter { !$0.excludeitemtypes.isEmpty }
        XCTAssertEqual(pages.filter { $0.parent == "target" }.map(\.startindex), ["0", "60"])
        XCTAssertEqual(pages.filter { $0.parent == "nested" }.map(\.startindex), ["0"])
        XCTAssertTrue(pages.allSatisfy { $0.limit == "60" && Set($0.excludeitemtypes.components(separatedBy: ",")) == types })
    }

    // library_browse_search_test.dart and the TV LocalSearchField search the current paged library.
    @MainActor
    func testAppleTVJellyfinLibrarySearchKeepsItsExactFilteredPagesAndResultOnBack() async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard let address = fixture["MOONFIN_BROWSE_SEARCH_URL"],
              let url = URL(string: address), url.host == "127.0.0.1",
              let key = fixture["MOONFIN_BROWSE_SEARCH_KEY"],
              let libraryID = fixture["MOONFIN_BROWSE_SEARCH_OWNED"],
              let firstID = fixture["MOONFIN_BROWSE_SEARCH_FIRST"],
              let resultID = fixture["MOONFIN_BROWSE_SEARCH_LATE"],
              let excludedID = fixture["MOONFIN_BROWSE_SEARCH_EXCLUDED"],
              let outsideID = fixture["MOONFIN_BROWSE_SEARCH_DECOY"] else {
            throw XCTSkip("Run with the disposable Apple TV selected-library search fixture.")
        }
        struct Receipt: Decodable {
            struct Page: Decodable {
                let startindex: String
                let limit: String
                let sortby: String
                let sortorder: String
                let years: String
            }
            let letterPages: [Page]
            let heldPages: Int
            let outsidePages: Int
            let serverSearches: Int
            let wrongViewer: Int
        }
        func receipt(release: Bool = false) async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: release ? "fixture/release" : "fixture/state"))
            request.httpMethod = release ? "POST" : "GET"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        func focused(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            let host = control.otherElements.firstMatch
            return control.hasFocus || (host.exists && host.hasFocus)
        }
        let home = element("Home", in: app)
        let libraries = element("Libraries", in: app)
        XCTAssertTrue(libraries.waitForExistence(timeout: timeout), app.debugDescription)
        for _ in 0..<5 where !home.hasFocus && !libraries.hasFocus { remote.press(.up) }
        if !libraries.hasFocus { remote.press(.right) }
        XCTAssertTrue(libraries.hasFocus, app.debugDescription)
        let library = app.cells["Owned Archive"].firstMatch
        let libraryLink = element("catalog.library.\(libraryID)", in: app)
        if !library.waitForExistence(timeout: 2) { remote.press(.select) }
        XCTAssertTrue(library.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertTrue(libraryLink.exists)
        for _ in 0..<6 where !library.hasFocus && !libraryLink.hasFocus { remote.press(.down) }
        XCTAssertTrue(library.hasFocus || libraryLink.hasFocus, app.debugDescription)
        remote.press(.select)

        let libraryBar = app.navigationBars["Owned Archive"]
        let first = element("catalog.item.\(firstID)", in: app)
        let result = element("catalog.item.\(resultID)", in: app)
        let outside = element("catalog.item.\(outsideID)", in: app)
        let excluded = element("catalog.item.\(excludedID)", in: app)
        let jump = element("catalog.alphabet.jump", in: app)
        let search = app.textFields["catalog.library.search"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertTrue(libraryBar.exists)
        XCTAssertTrue(jump.exists)
        XCTAssertFalse(result.exists)
        let initial = try await receipt()
        XCTAssertEqual(initial.letterPages.map(\.startindex), ["0"])
        XCTAssertTrue(search.waitForExistence(timeout: timeout),
                      "The selected Apple TV library must expose its own searchable field. \(app.debugDescription)")

        let genres = element("catalog.genres", in: app)
        let options = element("catalog.view-options", in: app)
        let keyboard = app.keyboards.firstMatch
        func enter(_ text: String) {
            for _ in 0..<5 where !focused(search) && !focused(options) && !focused(genres) && !focused(jump) {
                remote.press(.up)
            }
            for _ in 0..<5 where !focused(search) { remote.press(.right) }
            XCTAssertTrue(focused(search), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(keyboard.waitForExistence(timeout: timeout), app.debugDescription)
            search.typeText(text)
            remote.press(.menu)
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: timeout), app.debugDescription)
            XCTAssertTrue(libraryBar.exists, "Keyboard Back must stay in the selected library.")
        }
        enter("ENTRY 000")
        XCTAssertEqual(search.value as? String, "ENTRY 000")
        XCTAssertTrue(first.waitForExistence(timeout: timeout), app.debugDescription)
        let holdDeadline = ContinuousClock.now + .seconds(7)
        var holding = try await receipt()
        while holding.heldPages == 0, ContinuousClock.now < holdDeadline {
            try await Task.sleep(for: .milliseconds(150))
            holding = try await receipt()
        }
        XCTAssertEqual(holding.heldPages, 1, "A query must retrieve the next page without manual scrolling.")

        enter(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "ENTRY 000".count) + "alias")
        XCTAssertEqual(search.value as? String, "alias")
        _ = try await receipt(release: true)
        XCTAssertTrue(result.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertEqual(result.label, "Late Archive Feature")
        XCTAssertFalse(first.exists)
        XCTAssertFalse(excluded.exists)
        XCTAssertFalse(outside.exists)
        XCTAssertFalse(jump.exists)
        let completed = try await receipt()
        let offsets = completed.letterPages.map(\.startindex)
        XCTAssertEqual(Set(offsets), Set(["0", "60", "120"]))
        XCTAssertEqual(offsets.filter { $0 == "0" }.count, 1)
        XCTAssertEqual(offsets.filter { $0 == "120" }.count, 1)
        // The keyboard replacement can pass through empty text, canceling and retrying the held page once.
        XCTAssertLessThanOrEqual(offsets.filter { $0 == "60" }.count, 2)

        for _ in 0..<6 where !focused(result) { remote.press(.down) }
        XCTAssertTrue(focused(result), app.debugDescription)
        remote.press(.select)
        let play = element("detail.play", in: app)
        XCTAssertTrue(play.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Late Archive Feature"].exists, app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(play.waitForNonExistence(timeout: timeout), app.debugDescription)
        XCTAssertTrue(libraryBar.exists)
        XCTAssertTrue(result.waitForExistence(timeout: timeout), app.debugDescription)
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(result) }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: timeout), .completed,
                       "One Back must restore the same focused, scoped result. \(app.debugDescription)")
        XCTAssertEqual(search.value as? String, "alias")
        XCTAssertFalse(first.exists)
        XCTAssertFalse(outside.exists)

        enter(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "alias".count))
        XCTAssertTrue(first.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertTrue(jump.exists)
        let final = try await receipt()
        XCTAssertEqual(final.letterPages.map(\.startindex), offsets, "Back and clear reuse the current library pages.")
        XCTAssertTrue(final.letterPages.allSatisfy {
            $0.limit == "60" && $0.sortby == "SortName" && $0.sortorder == "Ascending" && $0.years == "2025"
        })
        XCTAssertEqual(final.outsidePages, 0)
        XCTAssertEqual(final.serverSearches, 0)
        XCTAssertEqual(final.wrongViewer, 0)
    }

    // test/data/viewmodels/library_browse_filters_test.dart clears every criterion in the current scope.
    @MainActor
    func testAppleTVJellyfinClearFiltersRecoversAnEmptyLibraryAndRestoresItsAlphabet() async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard let address = fixture["MOONFIN_BROWSE_SEARCH_URL"],
              let url = URL(string: address), url.host == "127.0.0.1",
              let key = fixture["MOONFIN_BROWSE_SEARCH_KEY"],
              let libraryID = fixture["MOONFIN_BROWSE_SEARCH_TV_CLEAR_SELECTED"],
              let firstID = fixture["MOONFIN_BROWSE_SEARCH_TV_CLEAR_FIRST"],
              let taggedID = fixture["MOONFIN_BROWSE_SEARCH_TV_CLEAR_TAGGED"],
              let lastID = fixture["MOONFIN_BROWSE_SEARCH_TV_CLEAR_LAST"],
              let decoyID = fixture["MOONFIN_BROWSE_SEARCH_TV_CLEAR_DECOY"],
              let tag = fixture["MOONFIN_BROWSE_SEARCH_TV_CLEAR_TAG"] else {
            throw XCTSkip("Run with the disposable stock Apple TV Clear Filters fixture.")
        }
        struct Receipt: Decodable {
            struct Page: Decodable {
                let parent: String
                let startindex: String
                let sortby: String
                let sortorder: String
                let filters: String
                let years: String
                let tags: String
            }
            let pages: [Page]
            let serverSearches: Int
            let wrongViewer: Int
        }
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        func focused(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            let host = control.otherElements.firstMatch
            return control.hasFocus || (host.exists && host.hasFocus)
        }
        func menuItemFocused(_ name: String) -> Bool {
            let item = element(name, in: app)
            let rows = app.cells.containing(.other, identifier: name)
            return focused(item) || rows.allElementsBoundByIndex.contains(where: \.hasFocus)
        }

        let libraries = element("Libraries", in: app)
        let home = element("Home", in: app)
        XCTAssertTrue(libraries.waitForExistence(timeout: timeout), app.debugDescription)
        for _ in 0..<5 where !home.hasFocus && !libraries.hasFocus { remote.press(.up) }
        if !libraries.hasFocus { remote.press(.right) }
        XCTAssertTrue(libraries.hasFocus, app.debugDescription)
        let library = app.cells["Filter Archive"].firstMatch
        let libraryLink = element("catalog.library.\(libraryID)", in: app)
        func openLibrary() {
            XCTAssertTrue(library.waitForExistence(timeout: timeout), app.debugDescription)
            XCTAssertTrue(libraryLink.exists)
            for _ in 0..<6 where !library.hasFocus && !libraryLink.hasFocus { remote.press(.down) }
            XCTAssertTrue(library.hasFocus || libraryLink.hasFocus, app.debugDescription)
            remote.press(.select)
        }
        if !library.waitForExistence(timeout: 2) { remote.press(.select) }
        openLibrary()

        let first = element("catalog.item.\(firstID)", in: app)
        let tagged = element("catalog.item.\(taggedID)", in: app)
        let last = element("catalog.item.\(lastID)", in: app)
        let options = element("catalog.view-options", in: app)
        let genres = element("catalog.genres", in: app)
        let jump = element("catalog.alphabet.jump", in: app)
        let sortMenu = element("Sort By", in: app)
        func openViewOptions() {
            for _ in 0..<5 where !focused(options) && !focused(genres) && !focused(jump) { remote.press(.up) }
            if focused(jump) { remote.press(.left) }
            for _ in 0..<2 where !focused(options) { remote.press(.right) }
            XCTAssertTrue(focused(options), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(sortMenu.waitForExistence(timeout: timeout), app.debugDescription)
        }
        XCTAssertTrue(first.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertFalse(tagged.exists)
        XCTAssertFalse(last.exists)
        XCTAssertTrue(jump.exists)
        openViewOptions()
        for _ in 0..<18 where !menuItemFocused("Tags") { remote.press(.down) }
        XCTAssertTrue(menuItemFocused("Tags"), app.debugDescription)
        remote.press(.select)
        let tagRow = element(tag, in: app)
        XCTAssertTrue(tagRow.waitForExistence(timeout: timeout), app.debugDescription)
        for _ in 0..<6 where !menuItemFocused(tag) { remote.press(.down) }
        XCTAssertTrue(menuItemFocused(tag), app.debugDescription)
        remote.press(.select)
        for _ in 0..<2 where tagRow.exists || sortMenu.exists { remote.press(.menu) }

        let empty = app.staticTexts["No Titles"].firstMatch
        XCTAssertTrue(empty.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertFalse(first.exists)
        let filtered = try await receipt()
        let combination = try XCTUnwrap(filtered.pages.last)
        XCTAssertEqual(combination.parent, "selected")
        XCTAssertEqual(combination.years, "2024")
        XCTAssertEqual(combination.tags, tag)
        XCTAssertEqual(combination.sortby, "SortName")
        XCTAssertEqual(combination.sortorder, "Ascending")
        openViewOptions()

        let clear = element("catalog.clear-filters", in: app)
        let clearLabel = element("Clear Filters", in: app)
        func clearFocused() -> Bool { focused(clear) || menuItemFocused("Clear Filters") }
        for _ in 0..<20 where !clearFocused() { remote.press(.down) }
        XCTAssertTrue(clearFocused(),
                      "The empty combination must have one Clear Filters action in View Options. \(app.debugDescription)")
        remote.press(.select)
        XCTAssertTrue(empty.waitForNonExistence(timeout: timeout), app.debugDescription)
        XCTAssertTrue(first.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertTrue(tagged.exists)
        XCTAssertTrue(last.exists)
        XCTAssertFalse(element("catalog.item.\(decoyID)", in: app).exists)
        XCTAssertTrue(jump.exists, "Clear must retain the selected library's alphabet preference.")

        let reset = Array(try await receipt().pages.dropFirst(filtered.pages.count))
        let page = try XCTUnwrap(reset.first)
        XCTAssertEqual(reset.count, 1)
        XCTAssertEqual(page.parent, "selected")
        XCTAssertEqual(page.startindex, "0")
        XCTAssertEqual(page.sortby, combination.sortby)
        XCTAssertEqual(page.sortorder, combination.sortorder)
        XCTAssertTrue(page.filters.isEmpty && page.years.isEmpty && page.tags.isEmpty)

        openViewOptions()
        for _ in 0..<20 where !clear.exists && !clearLabel.exists { remote.press(.down) }
        XCTAssertFalse(clear.exists || clearLabel.exists)
        remote.press(.menu)
        XCTAssertTrue(sortMenu.waitForNonExistence(timeout: timeout), app.debugDescription)
        func gridFocused() -> Bool { [first, tagged, last].contains(where: focused) }
        for _ in 0..<5 where !gridFocused() { remote.press(.down) }
        XCTAssertTrue(gridFocused(), app.debugDescription)
        remote.press(.menu)
        let returnedToAlphabet = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(jump) }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [returnedToAlphabet], timeout: timeout), .completed, app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(library.waitForExistence(timeout: timeout), app.debugDescription)
        openLibrary()
        XCTAssertTrue(first.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertTrue(tagged.exists)
        XCTAssertTrue(jump.exists)
        let reopened = try await receipt()
        XCTAssertEqual(reopened.pages.map(\.parent), Array(repeating: "selected", count: reopened.pages.count))
        XCTAssertEqual(reopened.pages.last?.sortby, "SortName")
        XCTAssertEqual(reopened.pages.last?.years, "")
        XCTAssertEqual(reopened.pages.last?.tags, "")
        XCTAssertEqual(reopened.serverSearches, 0)
        XCTAssertEqual(reopened.wrongViewer, 0)
    }

    // library_browse_search_test.dart and library_browse_screen.dart's TV letter selection and grid Back.
    func testAppleTVJellyfinAlphabetJumpsToAFilteredTitleAndReturnsToTheIndex() throws {
        let fixture = ProcessInfo.processInfo.environment
        guard let address = fixture["MOONFIN_BROWSE_SEARCH_URL"],
              let url = URL(string: address), url.host == "127.0.0.1",
              let libraryID = fixture["MOONFIN_BROWSE_SEARCH_OWNED"],
              let letterTitleID = fixture["MOONFIN_BROWSE_SEARCH_LATE"],
              let firstID = fixture["MOONFIN_BROWSE_SEARCH_FIRST"],
              let excludedID = fixture["MOONFIN_BROWSE_SEARCH_EXCLUDED"],
              let outsideID = fixture["MOONFIN_BROWSE_SEARCH_DECOY"] else {
            throw XCTSkip("Run with the disposable authenticated Apple TV library fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }

        func hasFocus(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            let host = control.otherElements.firstMatch
            return control.hasFocus || (host.exists && host.hasFocus)
        }

        let libraries = element("Libraries", in: app)
        let home = element("Home", in: app)
        XCTAssertTrue(libraries.waitForExistence(timeout: timeout), app.debugDescription)
        for _ in 0..<5 where !home.hasFocus && !libraries.hasFocus { remote.press(.up) }
        if !libraries.hasFocus { remote.press(.right) }
        XCTAssertTrue(libraries.hasFocus, app.debugDescription)

        let library = app.cells["Owned Archive"].firstMatch
        let libraryLink = element("catalog.library.\(libraryID)", in: app)
        if !library.waitForExistence(timeout: 2) { remote.press(.select) }
        XCTAssertTrue(library.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertTrue(libraryLink.exists)
        for _ in 0..<6 where !library.hasFocus && !libraryLink.hasFocus { remote.press(.down) }
        XCTAssertTrue(library.hasFocus || libraryLink.hasFocus, app.debugDescription)
        remote.press(.select)

        let first = element("catalog.item.\(firstID)", in: app)
        let selected = element("catalog.item.\(letterTitleID)", in: app)
        let jump = element("catalog.alphabet.jump", in: app)
        let genres = element("catalog.genres", in: app)
        let options = element("catalog.view-options", in: app)
        XCTAssertTrue(first.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertFalse(selected.exists, "Z must come from an unloaded page of the exact library.")
        XCTAssertTrue(jump.waitForExistence(timeout: timeout), app.debugDescription)
        for _ in 0..<5 where !hasFocus(jump) && !hasFocus(genres) && !hasFocus(options) { remote.press(.up) }
        for _ in 0..<3 where !hasFocus(jump) { remote.press(.right) }
        XCTAssertTrue(hasFocus(jump), app.debugDescription)
        remote.press(.select)

        let number = element("catalog.alphabet.pick.#", in: app)
        let letter = element("catalog.alphabet.pick.Z", in: app)
        XCTAssertTrue(letter.waitForExistence(timeout: timeout), app.debugDescription)
        for _ in 0..<6 where !hasFocus(number) { remote.press(.up) }
        for _ in 0..<6 where !hasFocus(number) { remote.press(.left) }
        XCTAssertTrue(hasFocus(number), app.debugDescription)
        for _ in 0..<5 { remote.press(.right) }
        for _ in 0..<3 where !hasFocus(letter) { remote.press(.down) }
        XCTAssertTrue(hasFocus(letter), app.debugDescription)
        remote.press(.select)

        XCTAssertTrue(letter.waitForNonExistence(timeout: timeout), app.debugDescription)
        XCTAssertTrue(selected.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(selected.label, "Late Archive Feature")
        let focused = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in hasFocus(selected) }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [focused], timeout: timeout), .completed,
                       "Selecting Z must focus the first matching title for the selected year on a later page. \(app.debugDescription)")
        XCTAssertFalse(element("catalog.item.\(excludedID)", in: app).exists)
        XCTAssertFalse(element("catalog.item.\(outsideID)", in: app).exists)

        remote.press(.menu)
        let indexFocused = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in hasFocus(jump) }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [indexFocused], timeout: timeout), .completed,
                       "One Back from a focused title must return to the library's alphabet control. \(app.debugDescription)")
        XCTAssertTrue(selected.exists)
        remote.press(.menu)
        XCTAssertTrue(library.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertTrue(jump.waitForNonExistence(timeout: timeout), app.debugDescription)
    }

    func testAppleTVRemoteCanJumpToFirstLibraryTitle() {
        let app = launchDemo()
        let remote = XCUIRemote.shared
        func hasFocus(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            let focusHost = control.otherElements.firstMatch
            return control.hasFocus || (focusHost.exists && focusHost.hasFocus)
        }

        let home = element("Home", in: app)
        let libraries = element("Libraries", in: app)
        XCTAssertTrue(home.waitForExistence(timeout: timeout), app.debugDescription)
        for _ in 0..<5 where !home.hasFocus && !libraries.hasFocus { remote.press(.up) }
        if !libraries.hasFocus { remote.press(.right) }
        XCTAssertTrue(libraries.hasFocus, app.debugDescription)

        let movies = app.cells["Movies"].firstMatch
        if !movies.waitForExistence(timeout: 2) { remote.press(.select) }
        XCTAssertTrue(movies.waitForExistence(timeout: timeout), app.debugDescription)
        for _ in 0..<3 where !movies.hasFocus { remote.press(.down) }
        XCTAssertTrue(movies.hasFocus, app.debugDescription)
        remote.press(.select)

        let options = element("catalog.view-options", in: app)
        let genres = element("catalog.genres", in: app)
        let jump = element("catalog.alphabet.jump", in: app)
        XCTAssertTrue(options.waitForExistence(timeout: timeout), app.debugDescription)
        for _ in 0..<3 where !hasFocus(options) && !hasFocus(genres) && !hasFocus(jump) { remote.press(.up) }
        if !jump.exists {
            if !hasFocus(options) { remote.press(.right) }
            XCTAssertTrue(hasFocus(options), app.debugDescription)
            remote.press(.select)

            let showAlphabet = app.cells.containing(.other, identifier: "Show Alphabet").firstMatch
            XCTAssertTrue(showAlphabet.waitForExistence(timeout: timeout), app.debugDescription)
            for _ in 0..<8 where !showAlphabet.hasFocus { remote.press(.down) }
            XCTAssertTrue(showAlphabet.hasFocus, app.debugDescription)
            remote.press(.select)
        }

        XCTAssertTrue(jump.waitForExistence(timeout: timeout), app.debugDescription)
        for _ in 0..<3 where !hasFocus(jump) { remote.press(.right) }
        XCTAssertTrue(hasFocus(jump), app.debugDescription)
        remote.press(.select)

        let firstTitle = element("catalog.alphabet.pick.ALL", in: app)
        XCTAssertTrue(firstTitle.waitForExistence(timeout: timeout), app.debugDescription)
        for _ in 0..<6 where !hasFocus(firstTitle) { remote.press(.down) }
        XCTAssertTrue(hasFocus(firstTitle), app.debugDescription)
        remote.press(.select)

        let title = element("catalog.item.last-observatory", in: app)
        let focused = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in title.hasFocus }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [focused], timeout: timeout), .completed, app.debugDescription)
    }

    // Pinned Flutter's Details Audio action applies the selected edition's exact stream index.
    @MainActor
    func testAppleTVJellyfinNouveauPrePlayAudioUsesTheCurrentEditionAndExactStream() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let value = environment["MOONFIN_TV_JELLYFIN_TITLE_VERSIONS"],
              let address = URL(string: value), address.host == "127.0.0.1",
              let mode = environment["MOONFIN_TV_JELLYFIN_PREPLAY_AUDIO"] else {
            throw XCTSkip("Run with the authenticated Apple TV Jellyfin pre-play audio fixture.")
        }
        struct Event: Decodable {
            let event: String
            let source: String?
            let session: String?
            let audio: Int?
            let ticks: Int64?
        }
        struct Receipt: Decodable { let events: [Event] }
        func receipt() async throws -> [Event] {
            let (data, response) = try await URLSession.shared.data(from: address.appending(path: "fixture/title-versions"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data).events
        }
        func waitForReceipt(_ predicate: ([Event]) -> Bool) async throws -> [Event] {
            let deadline = ContinuousClock.now + .seconds(12)
            var events = try await receipt()
            while !predicate(events), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
                events = try await receipt()
            }
            return events
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-resumePlayback", "YES", "-applyEDL", "YES"]
        app.launch()
        func move(to target: XCUIElement, directions: [XCUIRemote.Button]) {
            for direction in directions where !hasTVPlaylistFocus(target) { remote.press(direction) }
            XCTAssertTrue(hasTVPlaylistFocus(target), app.debugDescription)
        }
        let featured = element("catalog.featured", in: app)
        XCTAssertTrue(featured.waitForExistence(timeout: 12), app.debugDescription)
        move(to: featured, directions: Array(repeating: .down, count: 6))
        remote.press(.select)

        let play = app.buttons["detail.play"].firstMatch
        let version = app.buttons["detail.version"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(version.waitForExistence(timeout: 8), app.debugDescription)
        move(to: version, directions: Array(repeating: .down, count: 7))
        remote.press(.select)
        let extended = app.buttons["Extended Cut"].firstMatch
        XCTAssertTrue(extended.waitForExistence(timeout: 8), app.debugDescription)
        move(to: extended, directions: [.down, .down, .down])
        remote.press(.select)
        XCTAssertTrue(extended.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(version.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertEqual(version.value as? String, "Extended Cut")

        let audio = app.buttons["detail.audio"].firstMatch
        XCTAssertTrue(audio.waitForExistence(timeout: 8), "Nouveau Details needs a pre-play Audio action for the active edition's two tracks.")
        XCTAssertFalse(app.buttons["detail.premiere.audio"].exists, app.debugDescription)
        move(to: audio, directions: [.down, .down, .right])
        XCTAssertEqual(audio.value as? String, "Automatic")
        remote.press(.select)
        let japanese = app.buttons["Extended Japanese"].firstMatch
        XCTAssertTrue(japanese.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["Extended English"].exists, app.debugDescription)
        XCTAssertFalse(app.buttons["Theatrical German"].exists, app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(japanese.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(audio.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertEqual(audio.value as? String, "Automatic")

        remote.press(.select)
        XCTAssertTrue(japanese.waitForExistence(timeout: 8), app.debugDescription)
        move(to: japanese, directions: [.down, .down, .down])
        remote.press(.select)
        XCTAssertTrue(japanese.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(audio.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertEqual(audio.value as? String, "Extended Japanese")
        remote.press(.select)
        XCTAssertTrue(japanese.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertTrue(japanese.isSelected)
        let switchesEdition = mode == "edition-switch"
        let automatic = app.buttons["Automatic"].firstMatch
        if mode == "automatic" {
            move(to: automatic, directions: [.down, .down])
            remote.press(.select)
        } else {
            remote.press(.menu)
        }
        XCTAssertTrue(japanese.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(audio.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)

        if switchesEdition {
            move(to: version, directions: [.up, .left, .up])
            remote.press(.select)
            let theatrical = app.buttons["Theatrical Cut"].firstMatch
            XCTAssertTrue(theatrical.waitForExistence(timeout: 8), app.debugDescription)
            move(to: theatrical, directions: [.down, .down, .down])
            remote.press(.select)
            XCTAssertTrue(theatrical.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(version.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
            XCTAssertEqual(version.value as? String, "Theatrical Cut")
            move(to: audio, directions: [.down, .down, .right])
            XCTAssertEqual(audio.value as? String, "Automatic")
            remote.press(.select)
            let german = app.buttons["Theatrical German"].firstMatch
            XCTAssertTrue(german.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(german.isSelected)
            XCTAssertFalse(japanese.exists)
            remote.press(.menu)
            XCTAssertTrue(german.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(audio.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        }
        let selectedAudio = mode == "explicit" ? "Extended Japanese" : "Automatic"
        XCTAssertEqual(audio.value as? String, selectedAudio)
        let before = try await receipt()
        XCTAssertTrue(before.isEmpty)
        move(to: play, directions: [.up, .up, .left, .left, .up, .left])
        remote.press(.select)

        let close = app.playerCloseControl
        XCTAssertTrue(close.waitForExistence(timeout: 12), app.debugDescription)
        let playing = try await waitForReceipt { $0.contains { $0.event == "start" } && $0.contains { $0.event == "stream" } }
        let source = String(repeating: switchesEdition ? "a" : "b", count: 32)
        let index: Int? = mode == "explicit" ? 13 : nil
        let negotiations = playing.filter { $0.event == "negotiate" }
        XCTAssertEqual(negotiations.count, 1)
        let negotiation = try XCTUnwrap(negotiations.first)
        XCTAssertEqual(negotiation.source, source)
        XCTAssertEqual(negotiation.audio, index)
        let stream = try XCTUnwrap(playing.first { $0.event == "stream" })
        XCTAssertEqual(stream.source, source)
        XCTAssertEqual(stream.audio, index)
        XCTAssertEqual(stream.session, negotiation.session)
        XCTAssertEqual(playing.filter { $0.event == "edl" }.compactMap(\.source), [source])
        let start = try XCTUnwrap(playing.first { $0.event == "start" })
        XCTAssertEqual(start.source, source)
        XCTAssertEqual(start.session, negotiation.session)
        XCTAssertEqual(Double(try XCTUnwrap(start.ticks)) / 10_000_000, switchesEdition ? 6 : 9, accuracy: 0.3)
        remote.press(.menu)
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(audio.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(audio.value as? String, selectedAudio)
        let ended = try await waitForReceipt { $0.contains { $0.event == "stop" } }
        let stops = ended.filter { $0.event == "stop" }
        XCTAssertEqual(stops.count, 1)
        XCTAssertEqual(stops.first?.source, source)
        XCTAssertEqual(stops.first?.session, negotiation.session)
    }

    // Pinned Flutter's Details Subtitle action applies the selected edition's exact stream index.
    @MainActor
    func testAppleTVJellyfinNouveauPrePlaySubtitleUsesTheCurrentEditionAndExactStream() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let value = environment["MOONFIN_TV_JELLYFIN_TITLE_VERSIONS"],
              let address = URL(string: value), address.host == "127.0.0.1",
              let mode = environment["MOONFIN_TV_JELLYFIN_PREPLAY_SUBTITLE"] else {
            throw XCTSkip("Run with the authenticated Apple TV Jellyfin pre-play subtitle fixture.")
        }
        struct Event: Decodable {
            let event: String
            let source: String?
            let session: String?
            let audio: Int?
            let subtitle: Int?
            let ticks: Int64?
        }
        struct Receipt: Decodable { let events: [Event] }
        func receipt() async throws -> [Event] {
            let (data, response) = try await URLSession.shared.data(from: address.appending(path: "fixture/title-versions"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data).events
        }
        func waitForReceipt(_ predicate: ([Event]) -> Bool) async throws -> [Event] {
            let deadline = ContinuousClock.now + .seconds(12)
            var events = try await receipt()
            while !predicate(events), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
                events = try await receipt()
            }
            return events
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-resumePlayback", "YES", "-applyEDL", "YES"]
        app.launch()
        func move(to target: XCUIElement, directions: [XCUIRemote.Button]) {
            for direction in directions where !hasTVPlaylistFocus(target) { remote.press(direction) }
            XCTAssertTrue(hasTVPlaylistFocus(target), app.debugDescription)
        }
        let featured = element("catalog.featured", in: app)
        XCTAssertTrue(featured.waitForExistence(timeout: 12), app.debugDescription)
        move(to: featured, directions: Array(repeating: .down, count: 6))
        remote.press(.select)

        let play = app.buttons["detail.play"].firstMatch
        let version = app.buttons["detail.version"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(version.waitForExistence(timeout: 8), app.debugDescription)
        move(to: version, directions: Array(repeating: .down, count: 7))
        remote.press(.select)
        let extended = app.buttons["Extended Cut"].firstMatch
        XCTAssertTrue(extended.waitForExistence(timeout: 8), app.debugDescription)
        move(to: extended, directions: [.down, .down, .down])
        remote.press(.select)
        XCTAssertTrue(extended.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(version.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertEqual(version.value as? String, "Extended Cut")

        let subtitles = app.buttons["detail.subtitles"].firstMatch
        XCTAssertTrue(subtitles.waitForExistence(timeout: 8),
                      "Nouveau Details needs a pre-play Subtitle action for the selected Extended Cut.")
        XCTAssertFalse(app.buttons["detail.premiere.subtitles"].exists, app.debugDescription)
        move(to: subtitles, directions: [.down, .down, .right, .right])
        XCTAssertEqual(subtitles.value as? String, "Automatic")
        remote.press(.select)
        let french = app.buttons["Extended French Captions"].firstMatch
        let english = app.buttons["Extended English Captions"].firstMatch
        let off = app.buttons["Off"].firstMatch
        let automatic = app.buttons["Automatic"].firstMatch
        XCTAssertTrue(french.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(automatic.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertTrue((english.value as? String)?.contains("Embedded") == true, app.debugDescription)
        XCTAssertTrue((french.value as? String)?.contains("External") == true, app.debugDescription)
        XCTAssertLessThan(english.frame.minY, french.frame.minY, app.debugDescription)
        XCTAssertFalse(app.buttons["Theatrical German Captions"].exists, app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(french.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(subtitles.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertEqual(subtitles.value as? String, "Automatic")

        remote.press(.select)
        XCTAssertTrue(french.waitForExistence(timeout: 8), app.debugDescription)
        let firstChoice = mode == "off" ? off : french
        move(to: firstChoice, directions: Array(repeating: .down, count: 5))
        remote.press(.select)
        XCTAssertTrue(french.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(subtitles.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertEqual(subtitles.value as? String, mode == "off" ? "Off" : "Extended French Captions")

        remote.press(.select)
        XCTAssertTrue(firstChoice.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertTrue(firstChoice.isSelected)
        if mode == "automatic" {
            move(to: automatic, directions: [.down, .down])
            remote.press(.select)
        } else {
            remote.press(.menu)
        }
        XCTAssertTrue(firstChoice.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(subtitles.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)

        let switchesEdition = mode == "edition-switch"
        if switchesEdition {
            move(to: version, directions: [.up, .left, .left, .up, .up])
            remote.press(.select)
            let theatrical = app.buttons["Theatrical Cut"].firstMatch
            XCTAssertTrue(theatrical.waitForExistence(timeout: 8), app.debugDescription)
            move(to: theatrical, directions: [.down, .down, .down])
            remote.press(.select)
            XCTAssertTrue(theatrical.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(version.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
            XCTAssertEqual(version.value as? String, "Theatrical Cut")
            move(to: subtitles, directions: [.down, .down, .right, .right])
            XCTAssertEqual(subtitles.value as? String, "Automatic")
            remote.press(.select)
            let german = app.buttons["Theatrical German Captions"].firstMatch
            XCTAssertTrue(german.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(german.isSelected)
            XCTAssertFalse(french.exists)
            remote.press(.menu)
            XCTAssertTrue(german.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(subtitles.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        }
        let selected = mode == "explicit" ? "Extended French Captions" : mode == "off" ? "Off" : "Automatic"
        XCTAssertEqual(subtitles.value as? String, selected)
        let before = try await receipt()
        XCTAssertTrue(before.isEmpty)
        move(to: play, directions: [.up, .up, .left, .left, .left, .up, .left])
        remote.press(.select)

        let close = app.playerCloseControl
        XCTAssertTrue(close.waitForExistence(timeout: 12), app.debugDescription)
        let playing = try await waitForReceipt { $0.contains { $0.event == "start" } && $0.contains { $0.event == "stream" } }
        let source = String(repeating: switchesEdition ? "a" : "b", count: 32)
        let index: Int? = mode == "explicit" ? 9 : mode == "off" ? -1 : nil
        let negotiations = playing.filter { $0.event == "negotiate" }
        XCTAssertEqual(negotiations.count, 1)
        let negotiation = try XCTUnwrap(negotiations.first)
        XCTAssertEqual(negotiation.source, source)
        XCTAssertEqual(negotiation.subtitle, index)
        XCTAssertNil(negotiation.audio)
        let stream = try XCTUnwrap(playing.first { $0.event == "stream" })
        XCTAssertEqual(stream.source, source)
        XCTAssertEqual(stream.subtitle, index)
        XCTAssertEqual(stream.session, negotiation.session)
        XCTAssertEqual(playing.filter { $0.event == "edl" }.compactMap(\.source), [source])
        let start = try XCTUnwrap(playing.first { $0.event == "start" })
        XCTAssertEqual(start.source, source)
        XCTAssertEqual(start.session, negotiation.session)
        XCTAssertEqual(Double(try XCTUnwrap(start.ticks)) / 10_000_000, switchesEdition ? 6 : 9, accuracy: 0.3)

        if mode == "explicit" || mode == "off" {
            let screenshot = XCUIScreen.main.screenshot()
            let recognition = VNRecognizeTextRequest()
            recognition.recognitionLevel = .accurate
            try VNImageRequestHandler(data: screenshot.pngRepresentation).perform([recognition])
            let text = (recognition.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            XCTAssertEqual(text.uppercased().contains("BONJOUR"), mode == "explicit", text)
            let capture = XCTAttachment(screenshot: screenshot)
            capture.name = mode == "explicit" ? "Extended French caption at source time" : "Extended caption off"
            capture.lifetime = .keepAlways
            add(capture)
        }
        remote.press(.menu)
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(subtitles.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(subtitles.value as? String, selected)
        let ended = try await waitForReceipt { $0.contains { $0.event == "stop" } }
        let stops = ended.filter { $0.event == "stop" }
        XCTAssertEqual(stops.count, 1)
        XCTAssertEqual(stops.first?.source, source)
        XCTAssertEqual(stops.first?.session, negotiation.session)
    }

    // Pinned Flutter's Select Version dialog distinguishes the exact media sources before playback.
    @MainActor
    func testAppleTVJellyfinVersionPickerKeepsExactEditionAndEDLClock() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let value = environment["MOONFIN_TV_JELLYFIN_TITLE_VERSIONS"],
              let address = URL(string: value), address.host == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated Apple TV Jellyfin title editions fixture.")
        }
        struct EditionEvent: Decodable {
            let event: String
            let source: String?
            let session: String?
            let ticks: Int64?
        }
        struct Receipt: Decodable { let events: [EditionEvent] }
        func receipt() async throws -> [EditionEvent] {
            let (data, response) = try await URLSession.shared.data(from: address.appending(path: "fixture/title-versions"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data).events
        }
        func waitForReceipt(_ predicate: ([EditionEvent]) -> Bool) async throws -> [EditionEvent] {
            let deadline = ContinuousClock.now + .seconds(12)
            var events = try await receipt()
            while !predicate(events), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
                events = try await receipt()
            }
            return events
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-resumePlayback", "YES", "-applyEDL", "YES"]
        app.launch()
        func move(to target: XCUIElement, directions: [XCUIRemote.Button]) {
            for direction in directions where !hasTVPlaylistFocus(target) { remote.press(direction) }
            XCTAssertTrue(hasTVPlaylistFocus(target), app.debugDescription)
        }
        let featured = element("catalog.featured", in: app)
        XCTAssertTrue(featured.waitForExistence(timeout: 12), app.debugDescription)
        move(to: featured, directions: Array(repeating: .down, count: 6))
        remote.press(.select)
        let play = app.buttons["detail.play"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 10), app.debugDescription)
        let inlineVersions = app.segmentedControls["detail.version"].firstMatch
        if inlineVersions.exists {
            let visibleEdition = inlineVersions.buttons["Extended Cut"].firstMatch
            XCTAssertTrue(visibleEdition.exists, app.debugDescription)
            XCTAssertTrue((visibleEdition.value as? String)?.contains("2.5 Mbps") == true,
                          "The existing version choices show the edition name without its bitrate.")
        }
        let version = app.descendants(matching: .any).matching(identifier: "detail.version").firstMatch
        XCTAssertTrue(version.waitForExistence(timeout: 8), app.debugDescription)
        move(to: version, directions: Array(repeating: .down, count: 7))
        remote.press(.select)

        let alternate = app.buttons["Extended Cut"].firstMatch
        XCTAssertTrue(alternate.waitForExistence(timeout: 8), app.debugDescription)
        let bitrate = app.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS %@ OR value CONTAINS %@", "2.5 Mbps", "2.5 Mbps"
        )).firstMatch
        XCTAssertTrue(bitrate.waitForExistence(timeout: 4), "Select Version should expose the exact alternate edition's container and bitrate.")
        let standard = app.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS %@ OR value CONTAINS %@", "1.5 Mbps", "1.5 Mbps"
        )).firstMatch
        XCTAssertTrue(standard.exists, app.debugDescription)
        let container = app.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS %@ OR value CONTAINS %@", "MP4", "MP4"
        )).firstMatch
        XCTAssertTrue(container.exists, app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(alternate.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(version.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertEqual(version.value as? String, "Automatic")
        let extended = environment["MOONFIN_TV_JELLYFIN_VERSION_PLAYBACK"] != "automatic"
        remote.press(.select)
        XCTAssertTrue(alternate.waitForExistence(timeout: 8), app.debugDescription)
        move(to: alternate, directions: Array(repeating: .down, count: 5))
        remote.press(.select)
        XCTAssertTrue(alternate.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(version.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertEqual(version.value as? String, "Extended Cut")
        remote.press(.select)
        XCTAssertTrue(alternate.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertTrue(alternate.isSelected)
        let automatic = app.buttons["Automatic"].firstMatch
        XCTAssertTrue(automatic.exists, app.debugDescription)
        XCTAssertLessThan(alternate.frame.midY, automatic.frame.midY)
        if extended {
            remote.press(.menu)
        } else {
            move(to: automatic, directions: [.down, .down, .down])
            remote.press(.select)
        }
        XCTAssertTrue(alternate.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(version.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertEqual(version.value as? String, extended ? "Extended Cut" : "Automatic")
        let before = try await receipt()
        XCTAssertTrue(before.isEmpty)
        move(to: play, directions: [.up, .left, .left, .up, .left])
        remote.press(.select)
        let close = app.playerCloseControl
        XCTAssertTrue(close.waitForExistence(timeout: 12), app.debugDescription)
        let playing = try await waitForReceipt { $0.contains { $0.event == "start" } && $0.contains { $0.event == "stream" } }
        let expected = String(repeating: extended ? "b" : "a", count: 32)
        let start = try XCTUnwrap(playing.first { $0.event == "start" })
        XCTAssertEqual(start.source, expected)
        XCTAssertEqual(start.session, "edition-playback-1")
        XCTAssertEqual(Double(try XCTUnwrap(start.ticks)) / 10_000_000, extended ? 9 : 6, accuracy: 0.25)
        XCTAssertEqual(playing.filter { $0.event == "negotiate" }.map(\.source), [extended ? expected : nil])
        XCTAssertEqual(Set(playing.filter { $0.event == "stream" }.compactMap(\.source)), [expected])
        XCTAssertEqual(playing.filter { $0.event == "edl" }.compactMap(\.source), [expected])
        remote.press(.menu)
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(version.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(version.value as? String, extended ? "Extended Cut" : "Automatic")
        let ended = try await waitForReceipt { $0.contains { $0.event == "stop" } }
        let stops = ended.filter { $0.event == "stop" }
        XCTAssertEqual(stops.count, 1)
        XCTAssertEqual(stops.first?.source, expected)
        XCTAssertEqual(stops.first?.session, start.session)
    }

    func testAppleTVPlayPauseStartsTheFocusedFeaturedTitleAndReturnsToItsDetails() {
        continueAfterFailure = false
        let app = launchDemo()
        let remote = XCUIRemote.shared
        let featured = element("catalog.featured", in: app)
        XCTAssertTrue(featured.waitForExistence(timeout: timeout))
        if !featured.hasFocus { remote.press(.down) }
        XCTAssertTrue(featured.hasFocus, app.debugDescription)
        XCTAssertEqual(featured.label, movie)
        remote.press(.playPause)

        let close = app.playerCloseControl
        XCTAssertTrue(close.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertFalse(app.images["playback.audio.cover"].exists)
        remote.press(.menu)
        XCTAssertTrue(close.waitForNonExistence(timeout: timeout),
                      "A single Menu press should exit Featured playback. \(app.debugDescription)")
        let play = element("detail.play", in: app)
        XCTAssertTrue(play.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertTrue(app.staticTexts[movie].exists)

        if !play.hasFocus { remote.press(.down) }
        for _ in 0..<3 where !play.hasFocus { remote.press(.left) }
        XCTAssertTrue(play.hasFocus, app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(close.waitForExistence(timeout: timeout), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(close.waitForNonExistence(timeout: timeout),
                      "A single Menu press should also exit playback reopened from details. \(app.debugDescription)")
        XCTAssertTrue(play.waitForExistence(timeout: timeout), app.debugDescription)
        XCTAssertTrue(app.staticTexts[movie].exists)
    }

    // test/ui/library_browse_grid_focus_test.dart and test/ui/navigation/playback_launcher_test.dart
    func testAppleTVRemoteOpensAndClosesFeaturedPlayback() {
        let app = launchDemo()
        XCTAssertTrue(app.staticTexts["Continue Watching"].waitForExistence(timeout: timeout))
        let remote = XCUIRemote.shared
        let featured = element("catalog.featured", in: app)
        XCTAssertTrue(featured.waitForExistence(timeout: timeout))
        if !featured.hasFocus { remote.press(.down) }
        XCTAssertTrue(featured.hasFocus)
        remote.press(.select)

        let play = element("detail.play", in: app)
        XCTAssertTrue(play.waitForExistence(timeout: timeout))
        if !play.hasFocus { remote.press(.down) }
        XCTAssertTrue(play.hasFocus)
        remote.press(.select)

        let close = app.playerCloseControl
        XCTAssertTrue(close.waitForExistence(timeout: timeout))
        remote.press(.menu)
        XCTAssertTrue(close.waitForNonExistence(timeout: timeout))
        XCTAssertTrue(play.waitForExistence(timeout: timeout))
    }
    #endif

    private func launchDemo(extraArguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--demo"] + extraArguments
        app.launch()
        return app
    }

    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func titledElement(_ name: String, in app: XCUIApplication) -> XCUIElement {
        let button = app.buttons[name].firstMatch
        return button.exists ? button : app.staticTexts[name].firstMatch
    }
}

#if os(iOS)
final class AdministrationMediaSummaryUITests: XCTestCase {
    @MainActor
    func testAdministratorMediaSummaryKeepsRealZeroAndOnlyRefillsTheMissingMetric() async throws {
        let fixture = try fixtureURL()
        let app = launch()
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        let movies = metric("movies", in: app)
        XCTAssertTrue(movies.waitForExistence(timeout: 10), "Server Administration needs its Media Summary section.")
        XCTAssertEqual(movies.value as? String, "12")
        XCTAssertEqual(metric("albums", in: app).value as? String, "0")
        XCTAssertEqual(metric("books", in: app).value as? String, "7")
        let first = try await receipt(fixture) { $0.reads.count == 2 }
        XCTAssertEqual(first.reads, [
            .init(profile: "admin", path: "/Items/Counts", query: [:]),
            .init(profile: "admin", path: "/Items", query: Self.bookQuery),
        ])
        XCTAssertTrue(first.writes.isEmpty)

        _ = try await URLSession.shared.data(from: fixture.appendingPathComponent("admin-fixture/fail-books"))
        tap(app.buttons["Refresh"].firstMatch, in: app)
        let books = metric("books", in: app)
        let unavailable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Unavailable"), object: books)
        await fulfillment(of: [unavailable], timeout: 12)
        XCTAssertEqual(movies.value as? String, "12")
        XCTAssertEqual(metric("albums", in: app).value as? String, "0")
        XCTAssertTrue(app.staticTexts["Operations"].exists)
        let refreshed = try await receipt(fixture) { $0.reads.count == 4 }
        XCTAssertEqual(refreshed.reads, first.reads + first.reads)
        XCTAssertTrue(refreshed.writes.isEmpty)
    }

    @MainActor
    func testHeldAdministratorMediaSummaryDoesNotFollowTheViewerProfile() async throws {
        let fixture = try fixtureURL()
        let app = launch()
        connect("admin", fixture: fixture, in: app)
        _ = try await URLSession.shared.data(from: fixture.appendingPathComponent("admin-fixture/hold-counts"))
        openAdmin(in: app)
        _ = try await receipt(fixture) { $0.held }
        tap(app.navigationBars["Server Administration"].buttons["BackButton"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 8))
        tap(app.buttons["Switch or Add Account"], in: app)
        connect("viewer", fixture: fixture, in: app)
        openSettings(in: app)
        _ = try await URLSession.shared.data(from: fixture.appendingPathComponent("admin-fixture/release-counts"))
        let state = try await receipt(fixture) { $0.finished }
        XCTAssertFalse(app.buttons["Server Administration"].waitForExistence(timeout: 3))
        XCTAssertFalse(metric("movies", in: app).exists)
        XCTAssertEqual(state.reads, [.init(profile: "admin", path: "/Items/Counts", query: [:])])
        XCTAssertTrue(state.writes.isEmpty)
    }

    @MainActor
    func testContentAnalyticsShowsCountsBeforeInsightsAndStopsOnRevokedAccess() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_LIBRARY_ANALYTICS_FIXTURE_URL"],
              let fixture = URL(string: input), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated administrator library analytics fixture.")
        }
        let app = openFixtureAnalytics(fixture)
        XCTAssertFalse(app.buttons["admin.analytics.library.c1"].exists)
        XCTAssertFalse(app.buttons["admin.analytics.library.p1"].exists)
        XCTAssertFalse(app.buttons["admin.analytics.library.v1"].exists)
        tap(app.buttons["admin.analytics.library.h1"], in: app)
        XCTAssertEqual(analyticsMetric("videos", in: app).value as? String, "4")
        XCTAssertEqual(analyticsMetric("photos", in: app).value as? String, "0")
        tap(app.navigationBars["Camera Roll"].buttons["BackButton"].firstMatch, in: app)
        tap(app.buttons["admin.analytics.library.m1"], in: app)
        XCTAssertTrue(app.navigationBars["Films"].waitForExistence(timeout: 10))
        let movies = analyticsMetric("movies", in: app)
        XCTAssertTrue(movies.waitForExistence(timeout: 8))
        XCTAssertEqual(movies.value as? String, "301")
        XCTAssertTrue(app.staticTexts["Loading Library Insights…"].exists)
        XCTAssertFalse(app.staticTexts["HEVC"].exists)

        struct AnalyticsReceipt: Decodable {
            struct Read: Decodable { let path: String; let query: [String: [String]] }
            let reads: [Read]
            let held: Bool
            let writes: [Receipt.Write]
            let rejected: [String]
        }
        func call(_ command: String) async throws -> Data {
            let url = fixture.appendingPathComponent("analytics-fixture/\(command)")
            let (data, response) = try await URLSession.shared.data(from: url)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> AnalyticsReceipt {
            try JSONDecoder().decode(AnalyticsReceipt.self, from: try await call("state"))
        }
        for _ in 0..<40 {
            if try await state().held { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        let held = try await state()
        XCTAssertTrue(held.held)
        let countReads = held.reads.filter { $0.query["Limit"] == ["1"] }
        XCTAssertEqual(Set(countReads.compactMap { $0.query["IncludeItemTypes"]?.first }), ["Movie", "Photo", "Video"])
        XCTAssertEqual(held.reads.count - countReads.count, 1)
        _ = try await call("revoke-and-release")
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(movies.exists)
        XCTAssertFalse(app.staticTexts["HEVC"].exists)
        let revoked = try await state()
        XCTAssertEqual(revoked.reads.count, held.reads.count, "A retired administrator cannot fetch the next page.")

        _ = try await call("restore")
        tap(app.buttons["Retry"], in: app)
        let codec = app.staticTexts["HEVC"]
        for _ in 0..<5 where !codec.exists { app.swipeUp() }
        XCTAssertTrue(codec.waitForExistence(timeout: 15), app.debugDescription)
        let final = try await state()
        XCTAssertEqual(final.reads.filter { $0.query["Limit"] == ["1"] }.count, countReads.count)
        XCTAssertEqual(final.reads.filter { $0.query["Fields"] != nil }.compactMap { $0.query["StartIndex"]?.first },
                       ["0", "0", "300"])
        XCTAssertTrue(final.reads.allSatisfy { $0.path == "/Items" && $0.query["ParentId"]?.count == 1 })
        XCTAssertTrue(final.rejected.isEmpty)
        XCTAssertTrue(final.writes.isEmpty)
    }

    @MainActor
    func testContentAnalyticsCodecListsAuthorizedItemsAndOpensExactMetadataEditor() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_LIBRARY_ANALYTICS_FIXTURE_URL"],
              let fixture = URL(string: input), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated administrator codec drill-down fixture.")
        }
        let app = openFixtureAnalytics(fixture)
        tap(app.buttons["admin.analytics.library.m1"], in: app)
        XCTAssertTrue(app.navigationBars["Films"].waitForExistence(timeout: 10))
        let codecText = app.staticTexts["HEVC"].firstMatch
        for _ in 0..<6 where !codecText.exists { app.swipeUp() }
        XCTAssertTrue(codecText.waitForExistence(timeout: 12), app.debugDescription)
        let codec = app.buttons["admin.analytics.codec.HEVC"].firstMatch
        XCTAssertTrue(codec.waitForExistence(timeout: 6), "The analyzed HEVC row needs to open its matching items.")
        tap(codec, in: app)
        XCTAssertTrue(app.navigationBars["HEVC"].waitForExistence(timeout: 8))
        let first = app.buttons["admin.analytics.item.film-0"].firstMatch
        let late = app.buttons["admin.analytics.item.film-300"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertTrue(late.exists)
        XCTAssertFalse(app.buttons["admin.analytics.item.film-1"].exists)
        XCTAssertFalse(app.buttons["admin.analytics.item.film-2"].exists)

        struct CodecReceipt: Decodable {
            struct Read: Decodable { let path: String; let query: [String: [String]] }
            let reads: [Read]
            let metadataReads: [String]
            let writes: [Receipt.Write]
            let rejected: [String]
            var pages: [String] { reads.compactMap { $0.query["StartIndex"]?.first } }
        }
        func call(_ command: String) async throws -> Data {
            let url = fixture.appendingPathComponent("codec-fixture/\(command)")
            let (data, response) = try await URLSession.shared.data(from: url)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> CodecReceipt {
            try JSONDecoder().decode(CodecReceipt.self, from: try await call("state"))
        }
        let list = try await state()
        XCTAssertEqual(list.pages, ["0", "300"], "The chart and codec list reuse the same authorized item pages.")
        XCTAssertTrue(list.metadataReads.isEmpty)

        _ = try await call("change-codec")
        tap(first, in: app)
        XCTAssertTrue(app.alerts["Title No Longer Matches"].waitForExistence(timeout: 10))
        tap(app.alerts["Title No Longer Matches"].buttons["OK"], in: app)
        XCTAssertFalse(app.navigationBars["Edit Metadata"].exists)
        let stale = try await state()
        XCTAssertEqual(stale.pages, ["0", "300", "0"])
        XCTAssertTrue(stale.metadataReads.isEmpty)

        _ = try await call("revoke")
        tap(late, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(late.exists)
        let revoked = try await state()
        XCTAssertEqual(revoked.pages, stale.pages)
        XCTAssertTrue(revoked.metadataReads.isEmpty)

        _ = try await call("restore")
        tap(app.buttons["Retry"], in: app)
        tap(late, in: app)
        let editor = app.navigationBars["Edit Metadata"]
        XCTAssertTrue(editor.waitForExistence(timeout: 12))
        let title = app.textFields["metadata.field.Name"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.value as? String, "Late HEVC Film")
        XCTAssertFalse(app.buttons["metadata.save"].isEnabled)
        tap(editor.buttons["Cancel"], in: app)
        XCTAssertTrue(app.navigationBars["HEVC"].waitForExistence(timeout: 10))
        XCTAssertTrue(late.exists)
        XCTAssertTrue(first.exists)
        let final = try await state()
        XCTAssertEqual(final.pages, ["0", "300", "0", "300"])
        XCTAssertEqual(final.metadataReads, ["/Users/admin/Items/film-300", "/Items/film-300/MetadataEditor"])
        _ = try await call("move-title")
        tap(first, in: app)
        let moved = app.alerts["Title No Longer Matches"]
        XCTAssertTrue(moved.waitForExistence(timeout: 10))
        let beforeRefresh = try await state()
        XCTAssertEqual(beforeRefresh.pages, final.pages + ["0"])
        XCTAssertEqual(beforeRefresh.metadataReads, final.metadataReads)
        tap(moved.buttons["Refresh"], in: app)
        XCTAssertTrue(first.waitForExistence(timeout: 12))
        tap(first, in: app)
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.value as? String, "Night Film")
        tap(editor.buttons["Cancel"], in: app)
        XCTAssertTrue(app.navigationBars["HEVC"].waitForExistence(timeout: 10))
        let refreshed = try await state()
        XCTAssertEqual(refreshed.pages, final.pages + ["0", "0", "300", "300"])
        XCTAssertEqual(refreshed.metadataReads, final.metadataReads + ["/Users/admin/Items/film-0", "/Items/film-0/MetadataEditor"])
        XCTAssertTrue(refreshed.reads.allSatisfy { $0.path == "/Items" && $0.query["ParentId"]?.count == 1 })
        XCTAssertTrue(refreshed.rejected.isEmpty)
        XCTAssertTrue(refreshed.writes.isEmpty)
    }

    @MainActor
    func testContentAnalyticsKeepsIdenticalAudioAndContainerKeysInTheirOwnDimensions() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_LIBRARY_ANALYTICS_FIXTURE_URL"],
              let fixture = URL(string: input), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated administrator technical drill-down fixture.")
        }
        let app = openFixtureAnalytics(fixture)
        tap(app.buttons["admin.analytics.library.m1"], in: app)
        XCTAssertTrue(app.navigationBars["Films"].waitForExistence(timeout: 10))
        let audioHeader = app.staticTexts["Audio Codecs"].firstMatch
        for _ in 0..<8 where !audioHeader.exists { app.swipeUp() }
        XCTAssertTrue(audioHeader.waitForExistence(timeout: 12), app.debugDescription)
        let audio = app.buttons["admin.analytics.audioCodecs.AAC"].firstMatch
        XCTAssertTrue(audio.waitForExistence(timeout: 6), "An authorized audio codec should open its matching titles.")
        tap(audio, in: app)

        struct TechnicalReceipt: Decodable {
            struct Read: Decodable { let path: String; let query: [String: [String]] }
            let reads: [Read]
            let metadataReads: [String]
            let writes: [Receipt.Write]
            let rejected: [String]
            var pages: [String] { reads.compactMap { $0.query["StartIndex"]?.first } }
        }
        func call(_ command: String) async throws -> Data {
            let url = fixture.appendingPathComponent("codec-fixture/\(command)")
            let (data, response) = try await URLSession.shared.data(from: url)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> TechnicalReceipt {
            try JSONDecoder().decode(TechnicalReceipt.self, from: try await call("state"))
        }
        let audioItem = app.buttons["admin.analytics.item.film-0"].firstMatch
        let containerItem = app.buttons["admin.analytics.item.film-300"].firstMatch
        let editor = app.navigationBars["Edit Metadata"]
        let title = app.textFields["metadata.field.Name"]
        let category = app.navigationBars["AAC"]
        func rejectChangedItem(_ item: XCUIElement) async throws {
            let previous = try await state()
            _ = try await call("change-codec")
            tap(item, in: app)
            let changed = app.alerts["Title No Longer Matches"]
            XCTAssertTrue(changed.waitForExistence(timeout: 10))
            tap(changed.buttons["OK"], in: app)
            let current = try await state()
            XCTAssertEqual(current.metadataReads, previous.metadataReads)
            XCTAssertEqual(current.pages.count, previous.pages.count + 1)
            XCTAssertFalse(editor.exists)
            _ = try await call("restore")
        }
        func openAndClose(_ item: XCUIElement, name: String, dimension: String) {
            tap(item, in: app)
            XCTAssertTrue(editor.waitForExistence(timeout: 12))
            XCTAssertTrue(title.waitForExistence(timeout: 10))
            XCTAssertEqual(title.value as? String, name)
            XCTAssertFalse(app.buttons["metadata.save"].isEnabled)
            tap(editor.buttons["Cancel"], in: app)
            XCTAssertTrue(category.waitForExistence(timeout: 10))
            XCTAssertTrue(app.staticTexts[dimension].exists)
            XCTAssertTrue(item.exists)
        }

        XCTAssertTrue(category.waitForExistence(timeout: 10))
        XCTAssertTrue(audioItem.waitForExistence(timeout: 10))
        XCTAssertFalse(containerItem.exists)
        XCTAssertFalse(app.buttons["admin.analytics.item.film-1"].exists)
        XCTAssertFalse(app.buttons["admin.analytics.item.film-2"].exists)
        let audioList = try await state()
        XCTAssertEqual(audioList.pages, ["0", "300"])
        try await rejectChangedItem(audioItem)
        openAndClose(audioItem, name: "Audio Match", dimension: "Audio Codecs")
        let afterAudio = try await state()
        XCTAssertEqual(afterAudio.pages, ["0", "300", "0", "0"])
        XCTAssertEqual(afterAudio.metadataReads, ["/Users/admin/Items/film-0", "/Items/film-0/MetadataEditor"])

        tap(category.buttons["BackButton"].firstMatch, in: app)
        let container = app.buttons["admin.analytics.containers.AAC"].firstMatch
        tap(container, in: app)
        XCTAssertTrue(category.waitForExistence(timeout: 10))
        XCTAssertTrue(containerItem.waitForExistence(timeout: 10))
        XCTAssertFalse(audioItem.exists)
        let containerList = try await state()
        XCTAssertEqual(containerList.pages, afterAudio.pages + ["0", "300"])
        try await rejectChangedItem(containerItem)
        openAndClose(containerItem, name: "Container Match", dimension: "Containers")
        let final = try await state()
        XCTAssertEqual(final.pages, containerList.pages + ["300", "300"])
        XCTAssertEqual(final.metadataReads, afterAudio.metadataReads + ["/Users/admin/Items/film-300", "/Items/film-300/MetadataEditor"])
        XCTAssertTrue(final.reads.allSatisfy { $0.path == "/Items" && $0.query["ParentId"]?.count == 1 })
        XCTAssertTrue(final.rejected.isEmpty)
        XCTAssertTrue(final.writes.isEmpty)
    }

    @MainActor
    func testContentAnalyticsAllLibrariesPublishesOnlyCompleteAuthorizedTechnicalTotals() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_LIBRARY_ANALYTICS_FIXTURE_URL"],
              let fixture = URL(string: input), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated administrator All Libraries fixture.")
        }
        let app = openFixtureAnalytics(fixture)
        XCTAssertTrue(app.buttons["admin.analytics.library.m1"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["admin.analytics.library.m2"].exists)

        struct AggregateReceipt: Decodable {
            struct Read: Decodable { let path: String; let query: [String: [String]] }
            let reads: [Read]
            let writes: [Receipt.Write]
            let rejected: [String]
            var pages: [String] {
                reads.compactMap { read in
                    guard let parent = read.query["ParentId"]?.first, let offset = read.query["StartIndex"]?.first else { return nil }
                    return "\(parent):\(offset)"
                }
            }
        }
        func call(_ command: String) async throws -> Data {
            let url = fixture.appendingPathComponent("aggregate-fixture/\(command)")
            let (data, response) = try await URLSession.shared.data(from: url)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> AggregateReceipt {
            try JSONDecoder().decode(AggregateReceipt.self, from: try await call("state"))
        }
        func aggregate(_ dimension: String, _ key: String) -> XCUIElement {
            app.descendants(matching: .any)["admin.analytics.all.\(dimension).\(key)"].firstMatch
        }
        let original = try await state()
        XCTAssertTrue(original.pages.isEmpty, "Technical scans only start after opening All Libraries.")
        let all = app.buttons["admin.analytics.all.open"].firstMatch
        XCTAssertTrue(all.waitForExistence(timeout: 6), "Content Analytics should open the All Libraries technical summary.")
        tap(all, in: app)
        XCTAssertTrue(app.navigationBars["All Libraries"].waitForExistence(timeout: 10))
        let mkv = aggregate("containers", "MKV")
        XCTAssertTrue(app.staticTexts["Couldn’t Load Library Analytics"].waitForExistence(timeout: 10))
        XCTAssertFalse(mkv.exists, "No partial total should be published when a page is incomplete.")
        let incomplete = try await state()
        XCTAssertEqual(incomplete.pages, ["m1:0", "m1:300"])

        _ = try await call("revoke-midway")
        tap(app.buttons["Retry"], in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(mkv.exists)
        let revoked = try await state()
        XCTAssertEqual(revoked.pages, incomplete.pages + ["m1:0", "m1:300"])

        _ = try await call("restore")
        tap(app.buttons["Retry"], in: app)
        XCTAssertTrue(mkv.waitForExistence(timeout: 15), app.debugDescription)
        for (dimension, key, count) in [("containers", "MKV", "2"), ("containers", "MP4", "1"),
                                        ("videoCodecs", "H264", "1"), ("videoCodecs", "HEVC", "2"),
                                        ("audioCodecs", "AAC", "3"), ("audioCodecs", "AC3", "1")] {
            let row = aggregate(dimension, key)
            for _ in 0..<3 where !row.exists { app.swipeUp() }
            XCTAssertTrue(row.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(row.label, key)
            XCTAssertEqual(row.value as? String, count)
        }
        let result = try await state()
        XCTAssertEqual(result.pages, revoked.pages + ["m1:0", "m1:300", "m2:0"])
        XCTAssertEqual(Set(result.reads.compactMap { $0.query["ParentId"]?.first }), ["m1", "m2", "h1"])
        XCTAssertTrue(result.reads.allSatisfy { $0.path == "/Items" && $0.query["ParentId"]?.count == 1 })
        XCTAssertTrue(result.rejected.isEmpty)
        XCTAssertTrue(result.writes.isEmpty)
    }

    @MainActor
    func testContentAnalyticsAllLibrariesOpensDistinctTitlesThroughVerifiedOrigins() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_LIBRARY_ANALYTICS_FIXTURE_URL"],
              let fixture = URL(string: input), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated aggregate technical category fixture.")
        }
        let app = openFixtureAnalytics(fixture)
        tap(app.buttons["admin.analytics.all.open"], in: app)
        XCTAssertTrue(app.navigationBars["All Libraries"].waitForExistence(timeout: 10))
        let typedID = "admin.analytics.all.audioCodecs.AAC"
        let total = app.descendants(matching: .any)[typedID].firstMatch
        for _ in 0..<5 where !total.exists { app.swipeUp() }
        XCTAssertTrue(total.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertEqual(total.value as? String, "4", "An overlapping title counts once and its peers’ separate tracks still count.")
        let audio = app.buttons[typedID].firstMatch
        XCTAssertTrue(audio.waitForExistence(timeout: 6), "All Libraries should open the titles for the selected technical category.")
        tap(audio, in: app)

        struct DrilldownReceipt: Decodable {
            struct Read: Decodable { let path: String; let query: [String: [String]] }
            let reads: [Read]
            let metadataReads: [String]
            let writes: [Receipt.Write]
            let rejected: [String]
            var pages: [String] {
                reads.compactMap { read in
                    guard let parent = read.query["ParentId"]?.first, let offset = read.query["StartIndex"]?.first else { return nil }
                    return "\(parent):\(offset)"
                }
            }
        }
        func call(_ command: String) async throws -> Data {
            let url = fixture.appendingPathComponent("codec-fixture/\(command)")
            let (data, response) = try await URLSession.shared.data(from: url)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> DrilldownReceipt {
            try JSONDecoder().decode(DrilldownReceipt.self, from: try await call("state"))
        }
        let category = app.navigationBars["AAC"]
        let shared = app.buttons["admin.analytics.item.film-shared"].firstMatch
        let archive = app.buttons["admin.analytics.item.film-archive"].firstMatch
        let tail = app.buttons["admin.analytics.item.film-tail"].firstMatch
        let editor = app.navigationBars["Edit Metadata"]
        let title = app.textFields["metadata.field.Name"]
        func openAndClose(_ row: XCUIElement, name: String) {
            tap(row, in: app)
            XCTAssertTrue(editor.waitForExistence(timeout: 12))
            XCTAssertTrue(title.waitForExistence(timeout: 10))
            XCTAssertEqual(title.value as? String, name)
            XCTAssertFalse(app.buttons["metadata.save"].isEnabled)
            tap(editor.buttons["Cancel"], in: app)
            XCTAssertTrue(category.waitForExistence(timeout: 10))
            XCTAssertTrue(app.staticTexts["Audio Codecs"].exists)
            XCTAssertTrue(row.exists)
        }

        XCTAssertTrue(category.waitForExistence(timeout: 10))
        XCTAssertTrue(shared.waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons.matching(identifier: "admin.analytics.item.film-shared").count, 1)
        XCTAssertTrue(archive.exists)
        XCTAssertTrue(tail.exists)
        XCTAssertFalse(app.buttons["admin.analytics.item.film-container"].exists)
        let initial = try await state()
        XCTAssertEqual(initial.pages, ["m1:0", "m1:300", "m2:0"], "Opening the typed list reuses the authorized report.")
        openAndClose(shared, name: "Shared Film")
        let first = try await state()
        XCTAssertEqual(first.pages, initial.pages + ["m1:0"])
        XCTAssertEqual(first.metadataReads, ["/Users/admin/Items/film-shared", "/Items/film-shared/MetadataEditor"])

        _ = try await call("revoke")
        tap(tail, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(tail.exists)
        let revoked = try await state()
        XCTAssertEqual(revoked.pages, first.pages)
        XCTAssertEqual(revoked.metadataReads, first.metadataReads)
        _ = try await call("restore")
        tap(app.buttons["Retry"], in: app)
        openAndClose(archive, name: "Archive Audio")
        let second = try await state()
        XCTAssertEqual(second.pages, first.pages + ["m2:0"])
        XCTAssertEqual(second.metadataReads, first.metadataReads + ["/Users/admin/Items/film-archive", "/Items/film-archive/MetadataEditor"])

        _ = try await call("move-title")
        tap(tail, in: app)
        let moved = app.alerts["Title No Longer Matches"]
        XCTAssertTrue(moved.waitForExistence(timeout: 10))
        let stale = try await state()
        XCTAssertEqual(stale.pages, second.pages + ["m1:300"])
        XCTAssertEqual(stale.metadataReads, second.metadataReads)
        tap(moved.buttons["Refresh"], in: app)
        XCTAssertTrue(tail.waitForExistence(timeout: 12))
        openAndClose(tail, name: "Moved Film")
        let final = try await state()
        XCTAssertEqual(final.pages, stale.pages + ["m1:0", "m1:300", "m2:0", "m2:0"])
        XCTAssertEqual(final.metadataReads, second.metadataReads + ["/Users/admin/Items/film-tail", "/Items/film-tail/MetadataEditor"])
        XCTAssertTrue(final.reads.allSatisfy { $0.path == "/Items" && $0.query["ParentId"]?.count == 1 })
        XCTAssertTrue(final.rejected.isEmpty)
        XCTAssertTrue(final.writes.isEmpty)
    }

    @MainActor
    func testContentAnalyticsGenreAndRatingKeepEqualLabelsInTheirOwnDimensions() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_LIBRARY_ANALYTICS_FIXTURE_URL"],
              let fixture = URL(string: input), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated administrator genre and rating drill-down fixture.")
        }
        let app = openFixtureAnalytics(fixture)
        tap(app.buttons["admin.analytics.library.m1"], in: app)
        XCTAssertTrue(app.navigationBars["Films"].waitForExistence(timeout: 10))
        let genreHeader = app.staticTexts["Genres"].firstMatch
        for _ in 0..<5 where !genreHeader.exists { app.swipeUp() }
        XCTAssertTrue(genreHeader.waitForExistence(timeout: 12))
        let genre = app.buttons["admin.analytics.genres.PG"].firstMatch
        XCTAssertTrue(genre.waitForExistence(timeout: 6), "A library genre should open its matching titles.")
        tap(genre, in: app)

        struct GenreRatingReceipt: Decodable {
            struct Read: Decodable { let path: String; let query: [String: [String]] }
            let reads: [Read]
            let metadataReads: [String]
            let writes: [Receipt.Write]
            let rejected: [String]
            var pages: [String] { reads.compactMap { $0.query["StartIndex"]?.first } }
        }
        func call(_ command: String) async throws -> Data {
            let url = fixture.appendingPathComponent("codec-fixture/\(command)")
            let (data, response) = try await URLSession.shared.data(from: url)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> GenreRatingReceipt {
            try JSONDecoder().decode(GenreRatingReceipt.self, from: try await call("state"))
        }
        let category = app.navigationBars["PG"]
        let genreItem = app.buttons["admin.analytics.item.film-0"].firstMatch
        let ratingItem = app.buttons["admin.analytics.item.film-300"].firstMatch
        let editor = app.navigationBars["Edit Metadata"]
        let title = app.textFields["metadata.field.Name"]
        func rejectChangedItem(_ item: XCUIElement, offset: String) async throws {
            let previous = try await state()
            _ = try await call("change-codec")
            tap(item, in: app)
            let changed = app.alerts["Title No Longer Matches"]
            XCTAssertTrue(changed.waitForExistence(timeout: 10))
            tap(changed.buttons["OK"], in: app)
            let current = try await state()
            XCTAssertEqual(current.metadataReads, previous.metadataReads)
            XCTAssertEqual(current.pages, previous.pages + [offset])
            XCTAssertFalse(editor.exists)
            _ = try await call("restore")
        }
        func openAndClose(_ row: XCUIElement, title expected: String, dimension: String) {
            tap(row, in: app)
            XCTAssertTrue(editor.waitForExistence(timeout: 12))
            XCTAssertTrue(title.waitForExistence(timeout: 10))
            XCTAssertEqual(title.value as? String, expected)
            XCTAssertFalse(app.buttons["metadata.save"].isEnabled)
            tap(editor.buttons["Cancel"], in: app)
            XCTAssertTrue(category.waitForExistence(timeout: 10))
            XCTAssertTrue(app.staticTexts[dimension].exists)
            XCTAssertTrue(row.exists)
        }

        XCTAssertTrue(category.waitForExistence(timeout: 10))
        XCTAssertTrue(genreItem.waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons.matching(identifier: "admin.analytics.item.film-0").count, 1)
        XCTAssertFalse(ratingItem.exists)
        XCTAssertFalse(app.buttons["admin.analytics.item.film-1"].exists)
        let genreList = try await state()
        XCTAssertEqual(genreList.pages, ["0", "300"])
        try await rejectChangedItem(genreItem, offset: "0")

        _ = try await call("revoke")
        tap(genreItem, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(genreItem.exists)
        let revoked = try await state()
        XCTAssertEqual(revoked.pages, ["0", "300", "0"])
        XCTAssertTrue(revoked.metadataReads.isEmpty)
        _ = try await call("restore")
        tap(app.buttons["Retry"], in: app)
        openAndClose(genreItem, title: "Genre Match", dimension: "Genres")
        let afterGenre = try await state()
        XCTAssertEqual(afterGenre.pages, ["0", "300", "0", "0"])
        XCTAssertEqual(afterGenre.metadataReads, ["/Users/admin/Items/film-0", "/Items/film-0/MetadataEditor"])

        tap(category.buttons["BackButton"].firstMatch, in: app)
        tap(app.buttons["admin.analytics.ratings.PG"].firstMatch, in: app)
        XCTAssertTrue(category.waitForExistence(timeout: 10))
        XCTAssertTrue(ratingItem.waitForExistence(timeout: 10))
        XCTAssertFalse(genreItem.exists)
        XCTAssertFalse(app.buttons["admin.analytics.item.film-1"].exists)
        let ratingList = try await state()
        XCTAssertEqual(ratingList.pages, afterGenre.pages + ["0", "300"])
        try await rejectChangedItem(ratingItem, offset: "300")
        openAndClose(ratingItem, title: "Rating Match", dimension: "Ratings")
        let final = try await state()
        XCTAssertEqual(final.pages, ratingList.pages + ["300", "300"])
        XCTAssertEqual(final.metadataReads, afterGenre.metadataReads + ["/Users/admin/Items/film-300", "/Items/film-300/MetadataEditor"])
        XCTAssertTrue(final.reads.allSatisfy { $0.path == "/Items" && $0.query["ParentId"]?.count == 1 })
        XCTAssertTrue(final.rejected.isEmpty)
        XCTAssertTrue(final.writes.isEmpty)
    }

    @MainActor
    func testContentAnalyticsYearWindowsAndRuntimeGroupsKeepTheirExactValues() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_LIBRARY_ANALYTICS_FIXTURE_URL"],
              let fixture = URL(string: input), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated administrator release year and runtime fixture.")
        }
        let app = openFixtureAnalytics(fixture)
        tap(app.buttons["admin.analytics.library.m1"], in: app)
        XCTAssertTrue(app.navigationBars["Films"].waitForExistence(timeout: 10))
        let yearHeader = app.staticTexts["Release Years"].firstMatch
        for _ in 0..<5 where !yearHeader.exists { app.swipeUp() }
        XCTAssertTrue(yearHeader.waitForExistence(timeout: 12))
        let decade = app.buttons["admin.analytics.years.1901-1939"].firstMatch
        XCTAssertTrue(decade.waitForExistence(timeout: 6), "The earliest observed decades should fold into a selectable release window.")
        tap(decade, in: app)

        struct YearRuntimeReceipt: Decodable {
            struct Read: Decodable { let path: String; let query: [String: [String]] }
            let reads: [Read]
            let metadataReads: [String]
            let writes: [Receipt.Write]
            let rejected: [String]
            var pages: [String] { reads.compactMap { $0.query["StartIndex"]?.first } }
        }
        func call(_ command: String) async throws -> Data {
            let url = fixture.appendingPathComponent("codec-fixture/\(command)")
            let (data, response) = try await URLSession.shared.data(from: url)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> YearRuntimeReceipt {
            try JSONDecoder().decode(YearRuntimeReceipt.self, from: try await call("state"))
        }
        let early = app.buttons["admin.analytics.item.film-300"].firstMatch
        let short = app.buttons["admin.analytics.item.film-0"].firstMatch
        let editor = app.navigationBars["Edit Metadata"]
        let title = app.textFields["metadata.field.Name"]
        func rejectChangedItem(_ item: XCUIElement, offset: String) async throws {
            let previous = try await state()
            _ = try await call("change-codec")
            tap(item, in: app)
            let changed = app.alerts["Title No Longer Matches"]
            XCTAssertTrue(changed.waitForExistence(timeout: 12))
            tap(changed.buttons["OK"], in: app)
            let current = try await state()
            XCTAssertEqual(current.metadataReads, previous.metadataReads)
            XCTAssertEqual(current.pages, previous.pages + [offset])
            XCTAssertFalse(editor.exists)
            _ = try await call("restore")
        }
        func openAndClose(_ row: XCUIElement, title expected: String, grouping: String, dimension: String) {
            tap(row, in: app)
            XCTAssertTrue(editor.waitForExistence(timeout: 12))
            XCTAssertTrue(title.waitForExistence(timeout: 10))
            XCTAssertEqual(title.value as? String, expected)
            XCTAssertFalse(app.buttons["metadata.save"].isEnabled)
            tap(editor.buttons["Cancel"], in: app)
            XCTAssertTrue(app.navigationBars[grouping].waitForExistence(timeout: 10))
            XCTAssertTrue(app.staticTexts[dimension].exists)
            XCTAssertTrue(row.exists)
        }

        let folded = app.navigationBars["1901-1939"]
        XCTAssertTrue(folded.waitForExistence(timeout: 10))
        XCTAssertTrue(early.waitForExistence(timeout: 10))
        let yearItems = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "admin.analytics.item."))
        XCTAssertEqual(yearItems.allElementsBoundByIndex.map(\.identifier),
                       ["admin.analytics.item.film-300", "admin.analytics.item.film-0"])
        let yearList = try await state()
        XCTAssertEqual(yearList.pages, ["0", "300"])
        try await rejectChangedItem(early, offset: "300")
        openAndClose(early, title: "Early Film", grouping: "1901-1939", dimension: "Release Years")
        let afterYear = try await state()
        XCTAssertEqual(afterYear.pages, ["0", "300", "300", "300"])
        XCTAssertEqual(afterYear.metadataReads, ["/Users/admin/Items/film-300", "/Items/film-300/MetadataEditor"])

        tap(folded.buttons["BackButton"].firstMatch, in: app)
        tap(app.buttons["admin.analytics.runtimes.<60m"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["<60m"].waitForExistence(timeout: 10))
        XCTAssertTrue(short.waitForExistence(timeout: 10))
        XCTAssertTrue(early.exists)
        XCTAssertTrue(app.buttons["admin.analytics.item.film-2"].exists)
        XCTAssertFalse(app.buttons["admin.analytics.item.film-1"].exists, "Exactly 60 minutes belongs to the next bucket.")
        XCTAssertFalse(app.buttons["admin.analytics.item.film-3"].exists, "Missing runtime cannot match a runtime group.")
        let runtimeList = try await state()
        XCTAssertEqual(runtimeList.pages, afterYear.pages + ["0", "300"])
        try await rejectChangedItem(short, offset: "0")
        _ = try await call("revoke")
        tap(short, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(short.exists)
        let revoked = try await state()
        XCTAssertEqual(revoked.pages, runtimeList.pages + ["0"])
        XCTAssertEqual(revoked.metadataReads, afterYear.metadataReads)
        _ = try await call("restore")
        tap(app.buttons["Retry"], in: app)
        openAndClose(short, title: "Short Film", grouping: "<60m", dimension: "Runtime")
        let final = try await state()
        XCTAssertEqual(final.pages, revoked.pages + ["0"])
        XCTAssertEqual(final.metadataReads, afterYear.metadataReads + ["/Users/admin/Items/film-0", "/Items/film-0/MetadataEditor"])
        XCTAssertTrue(final.reads.allSatisfy { $0.path == "/Items" && $0.query["ParentId"]?.count == 1 })
        XCTAssertTrue(final.rejected.isEmpty)
        XCTAssertTrue(final.writes.isEmpty)
    }

    @MainActor
    func testContentAnalyticsContributorNamesStayScopedToArtistsAndAuthors() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_LIBRARY_ANALYTICS_FIXTURE_URL"],
              let fixture = URL(string: input), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated administrator contributor fixture.")
        }
        let app = openFixtureAnalytics(fixture)
        tap(app.buttons["admin.analytics.library.music1"], in: app)
        XCTAssertTrue(app.navigationBars["Music"].waitForExistence(timeout: 10))
        let artistLabel = app.staticTexts["Alex"].firstMatch
        for _ in 0..<5 where !artistLabel.exists { app.swipeUp() }
        XCTAssertTrue(artistLabel.waitForExistence(timeout: 12), app.debugDescription)
        let artist = app.buttons["admin.analytics.contributors.Alex"].firstMatch
        XCTAssertTrue(artist.waitForExistence(timeout: 6), "A Music artist should open the titles credited to that name.")
        tap(artist, in: app)

        struct ContributorReceipt: Decodable {
            struct Read: Decodable { let path: String; let query: [String: [String]] }
            let reads: [Read]
            let metadataReads: [String]
            let writes: [Receipt.Write]
            let rejected: [String]
            var pages: [Read] { reads.filter { $0.query["StartIndex"] != nil } }
        }
        func call(_ command: String) async throws -> Data {
            let url = fixture.appendingPathComponent("codec-fixture/\(command)")
            let (data, response) = try await URLSession.shared.data(from: url)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> ContributorReceipt {
            try JSONDecoder().decode(ContributorReceipt.self, from: try await call("state"))
        }
        let matchingMusic = app.buttons["admin.analytics.item.music-track"].firstMatch
        let matchingBook = app.buttons["admin.analytics.item.book-writer"].firstMatch
        let person = app.navigationBars["Alex"]
        let editor = app.navigationBars["Edit Metadata"]
        let title = app.textFields["metadata.field.Name"]
        func rejectChangedItem(_ item: XCUIElement, libraryID: String) async throws {
            let previous = try await state()
            _ = try await call("change-codec")
            tap(item, in: app)
            let changed = app.alerts["Title No Longer Matches"]
            XCTAssertTrue(changed.waitForExistence(timeout: 10))
            tap(changed.buttons["OK"], in: app)
            let current = try await state()
            XCTAssertEqual(current.metadataReads, previous.metadataReads)
            XCTAssertEqual(current.pages.count, previous.pages.count + 1)
            XCTAssertEqual(current.pages.last?.query["ParentId"], [libraryID])
            XCTAssertFalse(editor.exists)
            _ = try await call("restore")
        }
        func openAndClose(_ row: XCUIElement, title expected: String, dimension: String) {
            tap(row, in: app)
            XCTAssertTrue(editor.waitForExistence(timeout: 12))
            XCTAssertTrue(title.waitForExistence(timeout: 10))
            XCTAssertEqual(title.value as? String, expected)
            XCTAssertFalse(app.buttons["metadata.save"].isEnabled)
            tap(editor.buttons["Cancel"], in: app)
            XCTAssertTrue(person.waitForExistence(timeout: 10))
            XCTAssertTrue(app.staticTexts[dimension].exists)
            XCTAssertTrue(row.exists)
        }

        XCTAssertTrue(person.waitForExistence(timeout: 10))
        XCTAssertTrue(matchingMusic.waitForExistence(timeout: 10))
        let artistItems = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "admin.analytics.item."))
        XCTAssertEqual(artistItems.allElementsBoundByIndex.map(\.identifier), ["admin.analytics.item.music-album", "admin.analytics.item.music-track"])
        let artistList = try await state()
        XCTAssertEqual(artistList.pages.compactMap { $0.query["ParentId"]?.first }, ["music1"])
        try await rejectChangedItem(matchingMusic, libraryID: "music1")
        openAndClose(matchingMusic, title: "Artist Track", dimension: "Artists")
        let afterMusic = try await state()
        XCTAssertEqual(afterMusic.pages.compactMap { $0.query["ParentId"]?.first }, Array(repeating: "music1", count: 3))
        XCTAssertEqual(afterMusic.metadataReads, ["/Users/admin/Items/music-track", "/Items/music-track/MetadataEditor"])

        tap(person.buttons["BackButton"].firstMatch, in: app)
        tap(app.navigationBars["Music"].buttons["BackButton"].firstMatch, in: app)
        tap(app.buttons["admin.analytics.library.books1"], in: app)
        tap(app.buttons["admin.analytics.contributors.Alex"].firstMatch, in: app)
        XCTAssertTrue(person.waitForExistence(timeout: 10))
        XCTAssertTrue(matchingBook.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["admin.analytics.item.book-author"].exists)
        XCTAssertFalse(app.buttons["admin.analytics.item.book-unrelated"].exists)
        XCTAssertFalse(matchingMusic.exists)
        let authorList = try await state()
        XCTAssertEqual(authorList.pages.filter { $0.query["ParentId"] == ["books1"] }.count, 1)
        try await rejectChangedItem(matchingBook, libraryID: "books1")
        let beforeRevocation = try await state()
        _ = try await call("revoke")
        tap(matchingBook, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(matchingBook.exists)
        let revoked = try await state()
        XCTAssertEqual(revoked.pages.count, beforeRevocation.pages.count)
        XCTAssertEqual(revoked.metadataReads, afterMusic.metadataReads)
        _ = try await call("restore")
        tap(app.buttons["Retry"], in: app)
        openAndClose(matchingBook, title: "Written Book", dimension: "Authors")
        let final = try await state()
        XCTAssertEqual(final.pages.filter { $0.query["ParentId"] == ["books1"] }.count, 3)
        XCTAssertEqual(final.metadataReads, afterMusic.metadataReads + ["/Users/admin/Items/book-writer", "/Items/book-writer/MetadataEditor"])
        XCTAssertTrue(final.pages.allSatisfy { $0.path == "/Items" && $0.query["ParentId"]?.count == 1 })
        XCTAssertTrue(final.rejected.isEmpty)
        XCTAssertTrue(final.writes.isEmpty)
    }

    @MainActor
    func testContentAnalyticsMediaTypeCountsOpenExactRowsAndRecognizedZero() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_LIBRARY_ANALYTICS_FIXTURE_URL"],
              let fixture = URL(string: input), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated administrator media type fixture.")
        }
        let app = openFixtureAnalytics(fixture)
        tap(app.buttons["admin.analytics.library.music1"], in: app)
        XCTAssertTrue(app.navigationBars["Music"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Artists"].waitForExistence(timeout: 12))
        let songs = app.buttons["admin.analytics.metric.songs"].firstMatch
        XCTAssertTrue(songs.waitForExistence(timeout: 6), "A recognized song count should open only the library’s songs.")
        tap(songs, in: app)

        struct MediaTypeReceipt: Decodable {
            struct Read: Decodable { let path: String; let query: [String: [String]] }
            let reads: [Read]
            let metadataReads: [String]
            let writes: [Receipt.Write]
            let rejected: [String]
            var pages: [Read] { reads.filter { $0.query["StartIndex"] != nil } }
        }
        func call(_ command: String) async throws -> Data {
            let url = fixture.appendingPathComponent("codec-fixture/\(command)")
            let (data, response) = try await URLSession.shared.data(from: url)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> MediaTypeReceipt {
            try JSONDecoder().decode(MediaTypeReceipt.self, from: try await call("state"))
        }
        let song = app.buttons["admin.analytics.item.media-song"].firstMatch
        let album = app.buttons["admin.analytics.item.media-album"].firstMatch
        let songList = app.navigationBars["Songs"]
        let editor = app.navigationBars["Edit Metadata"]
        let title = app.textFields["metadata.field.Name"]
        func openAndClose(_ row: XCUIElement, title expected: String, category: XCUIElement) {
            tap(row, in: app)
            XCTAssertTrue(editor.waitForExistence(timeout: 12))
            XCTAssertTrue(title.waitForExistence(timeout: 10))
            XCTAssertEqual(title.value as? String, expected)
            XCTAssertFalse(app.buttons["metadata.save"].isEnabled)
            tap(editor.buttons["Cancel"], in: app)
            XCTAssertTrue(category.waitForExistence(timeout: 10))
            XCTAssertTrue(row.exists)
        }

        XCTAssertTrue(songList.waitForExistence(timeout: 10))
        XCTAssertTrue(song.waitForExistence(timeout: 10))
        XCTAssertFalse(album.exists, "An identically named album is a different media type.")
        let initial = try await state()
        XCTAssertEqual(initial.pages.compactMap { $0.query["IncludeItemTypes"]?.first }, ["Audio,MusicAlbum"])
        _ = try await call("revoke")
        tap(song, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(song.exists)
        let revoked = try await state()
        XCTAssertEqual(revoked.pages.count, initial.pages.count)
        XCTAssertTrue(revoked.metadataReads.isEmpty)
        _ = try await call("restore")
        tap(app.buttons["Retry"], in: app)
        openAndClose(song, title: "Same Title", category: songList)
        let afterSong = try await state()
        XCTAssertEqual(afterSong.pages.compactMap { $0.query["IncludeItemTypes"]?.first }, ["Audio,MusicAlbum", "Audio,MusicAlbum"])
        XCTAssertEqual(afterSong.metadataReads, ["/Users/admin/Items/media-song", "/Items/media-song/MetadataEditor"])

        tap(songList.buttons["BackButton"].firstMatch, in: app)
        XCTAssertTrue(app.staticTexts["Artists"].waitForExistence(timeout: 12))
        tap(app.buttons["admin.analytics.metric.albums"].firstMatch, in: app)
        let albumList = app.navigationBars["Albums"]
        XCTAssertTrue(albumList.waitForExistence(timeout: 10))
        XCTAssertTrue(album.waitForExistence(timeout: 10))
        XCTAssertFalse(song.exists)
        tap(albumList.buttons["BackButton"].firstMatch, in: app)
        tap(app.navigationBars["Music"].buttons["BackButton"].firstMatch, in: app)
        tap(app.buttons["admin.analytics.library.home1"], in: app)
        let photos = app.buttons["admin.analytics.metric.photos"].firstMatch
        XCTAssertTrue(photos.waitForExistence(timeout: 10))
        XCTAssertEqual(photos.value as? String, "0")
        tap(photos, in: app)
        let photoList = app.navigationBars["Photos"]
        XCTAssertTrue(photoList.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["No Matching Titles"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["admin.analytics.item.media-video"].exists)
        tap(photoList.buttons["BackButton"].firstMatch, in: app)
        tap(app.buttons["admin.analytics.metric.videos"].firstMatch, in: app)
        let videoList = app.navigationBars["Videos"]
        XCTAssertTrue(videoList.waitForExistence(timeout: 10))
        openAndClose(app.buttons["admin.analytics.item.media-video"].firstMatch, title: "Camera Clip", category: videoList)
        let final = try await state()
        let home = final.pages.filter { $0.query["ParentId"] == ["home1"] }
        XCTAssertEqual(home.compactMap { $0.query["IncludeItemTypes"]?.first }, ["Photo", "Video", "Video"])
        XCTAssertTrue(home.allSatisfy { $0.query["Fields"] == nil && $0.query["StartIndex"] == ["0"] })
        XCTAssertEqual(final.metadataReads, afterSong.metadataReads + ["/Users/admin/Items/media-video", "/Items/media-video/MetadataEditor"])
        XCTAssertTrue(final.rejected.isEmpty)
        XCTAssertTrue(final.writes.isEmpty)
    }

    @MainActor
    func testContentAnalyticsAggregateCountsRetainExactOriginsAndDashboardRoutes() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_LIBRARY_ANALYTICS_FIXTURE_URL"],
              let fixture = URL(string: input), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated administrator aggregate media type fixture.")
        }
        struct AggregateTypeReceipt: Decodable {
            struct Read: Decodable { let query: [String: [String]] }
            let reads: [Read]
            let metadataReads: [String]
            let writes: [Receipt.Write]
            let rejected: [String]

            var pages: [[String: [String]]] {
                reads.map(\.query).filter { $0["StartIndex"] != nil }
            }
        }
        func call(_ command: String) async throws -> Data {
            let url = fixture.appendingPathComponent("codec-fixture/\(command)")
            let (data, response) = try await URLSession.shared.data(from: url)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> AggregateTypeReceipt {
            try JSONDecoder().decode(AggregateTypeReceipt.self, from: try await call("state"))
        }
        let app = openFixtureAnalytics(fixture)
        let analytics = app.navigationBars["Content Analytics"]
        let allLink = app.buttons["admin.analytics.all.open"].firstMatch
        tap(allLink, in: app)
        let all = app.navigationBars["All Libraries"]
        XCTAssertTrue(all.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["admin.analytics.all.audioCodecs.FLAC"].waitForExistence(timeout: 12))
        let songs = app.buttons["admin.analytics.all.mediaTypes.songs"].firstMatch
        XCTAssertTrue(songs.waitForExistence(timeout: 6), "The All Libraries song total must open its typed list.")
        XCTAssertEqual(songs.value as? String, "4", "Displayed totals sum the library counts independently of deduplicated rows.")
        XCTAssertFalse(app.buttons["admin.analytics.all.mediaTypes.collections"].exists)
        XCTAssertFalse(app.buttons["admin.analytics.all.mediaTypes.photos"].exists)
        tap(songs, in: app)

        let songList = app.navigationBars["Songs"]
        let shared = app.buttons["admin.analytics.item.media-shared"]
        let archive = app.buttons["admin.analytics.item.media-archive"]
        XCTAssertTrue(songList.waitForExistence(timeout: 10))
        XCTAssertTrue(archive.waitForExistence(timeout: 10))
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "admin.analytics.item."))
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(Set(rows.allElementsBoundByIndex.map(\.identifier)),
                       ["admin.analytics.item.media-shared", "admin.analytics.item.media-song", "admin.analytics.item.media-archive"])
        XCTAssertFalse(app.buttons["admin.analytics.item.media-album"].exists, "An identically named album is a different type.")
        let initial = try await state()
        XCTAssertEqual(initial.pages.map { $0["ParentId"] }, [["music1"], ["mixed1"]])
        XCTAssertEqual(initial.pages.map { $0["IncludeItemTypes"] }, [["Audio,MusicAlbum"], ["Audio"]])
        XCTAssertNotNil(initial.pages[0]["Fields"])
        XCTAssertNil(initial.pages[1]["Fields"])

        _ = try await call("revoke")
        tap(archive, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        let revoked = try await state()
        XCTAssertEqual(revoked.pages, initial.pages)
        XCTAssertTrue(revoked.metadataReads.isEmpty)
        _ = try await call("restore")
        tap(app.buttons["Retry"], in: app)
        XCTAssertTrue(shared.waitForExistence(timeout: 10))
        let recovered = try await state()
        _ = try await call("move-title")
        tap(shared, in: app)
        let editor = app.navigationBars["Edit Metadata"]
        let title = app.textFields["metadata.field.Name"]
        XCTAssertTrue(editor.waitForExistence(timeout: 12))
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.value as? String, "Same Title")
        XCTAssertFalse(app.buttons["metadata.save"].isEnabled)
        tap(editor.buttons["Cancel"], in: app)
        XCTAssertTrue(songList.waitForExistence(timeout: 10))
        XCTAssertEqual(rows.count, 3)
        let final = try await state()
        XCTAssertEqual(final.pages, recovered.pages + initial.pages, "Check both known origins and match their original paging shapes.")
        XCTAssertEqual(final.metadataReads, ["/Users/admin/Items/media-shared", "/Items/media-shared/MetadataEditor"])
        XCTAssertTrue(final.rejected.isEmpty)
        XCTAssertTrue(final.writes.isEmpty)

        tap(songList.buttons["BackButton"].firstMatch, in: app)
        tap(all.buttons["BackButton"].firstMatch, in: app)
        tap(analytics.buttons["BackButton"].firstMatch, in: app)
        let dashboard = app.navigationBars["Server Administration"]
        XCTAssertTrue(dashboard.waitForExistence(timeout: 10))
        let globalSongs = app.buttons["admin.media-summary.songs"].firstMatch
        for _ in 0..<5 where !globalSongs.exists || !globalSongs.isHittable { app.swipeDown() }
        XCTAssertTrue(globalSongs.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(globalSongs.value as? String, "16", "The dashboard preserves the server-wide count.")
        let globalAlbums = metric("albums", in: app)
        XCTAssertTrue(globalAlbums.waitForExistence(timeout: 10))
        XCTAssertEqual(globalAlbums.value as? String, "0")
        XCTAssertFalse(app.buttons["admin.media-summary.albums"].exists)
        let beforeDashboardLinks = try await state()
        tap(globalSongs, in: app)
        XCTAssertTrue(analytics.waitForExistence(timeout: 10), "Every positive dashboard count enters the same unfiltered Analytics landing.")
        XCTAssertTrue(allLink.exists)
        tap(analytics.buttons["BackButton"].firstMatch, in: app)
        tap(app.buttons["admin.media-summary.collections"].firstMatch, in: app)
        XCTAssertTrue(analytics.waitForExistence(timeout: 10))
        XCTAssertTrue(allLink.exists)
        let dashboardReceipt = try await state()
        XCTAssertEqual(dashboardReceipt.pages, beforeDashboardLinks.pages, "These dashboard links open analytics without starting a category scan.")
        XCTAssertEqual(dashboardReceipt.metadataReads, final.metadataReads)
        XCTAssertTrue(dashboardReceipt.writes.isEmpty)
        XCTAssertTrue(dashboardReceipt.rejected.isEmpty)
    }

    @MainActor
    func testJellyfinSplashRendersImportsAndRemovesOnlyTheConfirmedImage() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_SPLASH_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated Jellyfin splash image fixture.")
        }
        struct SplashReceipt: Decodable {
            struct Write: Decodable {
                let method: String
                let path: String
                let mime: String?
                let digest: String?
            }
            struct ConfigurationWrite: Decodable {}
            struct RedirectHit: Decodable { let method: String; let authorization: Bool }

            let reads: [String?]
            let writes: [Write]
            let rejected: [String]
            let configurationWrites: [ConfigurationWrite]
            let otherWrites: [Receipt.Write]
            let redirectHits: [RedirectHit]
        }
        func control(_ path: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent(path))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> SplashReceipt {
            try JSONDecoder().decode(SplashReceipt.self, from: try await control("splash-fixture/state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["admin.branding.open"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Branding"].waitForExistence(timeout: 10))
        let preview = app.images["admin.branding.splash.preview"].firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 8), "Branding must render the authorized server splash image.")
        XCTAssertEqual(preview.value as? String, "96 by 54 pixels")

        let choose = app.buttons["admin.branding.splash.choose"].firstMatch
        let pending = app.images["admin.branding.splash.pending"].firstMatch
        let save = app.buttons["admin.branding.splash.upload"].firstMatch
        let refresh = app.buttons["admin.branding.splash.refresh"].firstMatch
        func importImage() {
            tap(choose, in: app)
            let named = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "MoonfinSplashFixture")).firstMatch
            if !named.exists {
                let browse = app.buttons["Browse"].firstMatch
                if browse.waitForExistence(timeout: 5) { browse.tap() }
                let localStorage = NSPredicate(format: "label == %@ OR label == %@", "On My iPhone", "On My iPad")
                let local = app.descendants(matching: .any).matching(localStorage).firstMatch
                if local.waitForExistence(timeout: 5) { local.tap() }
                let folder = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Moonfin Test Attachments")).firstMatch
                if folder.waitForExistence(timeout: 5) { folder.tap() }
            }
            XCTAssertTrue(named.waitForExistence(timeout: 10), "The synthetic PNG must be seeded in local Files. \(app.debugDescription)")
            named.tap()
            XCTAssertTrue(pending.waitForExistence(timeout: 10))
            XCTAssertEqual(pending.value as? String, "160 by 90 pixels")
        }

        importImage()
        let staged = try await state()
        XCTAssertEqual(staged.reads.count, 1)
        XCTAssertTrue(staged.writes.isEmpty)
        _ = try await control("branding-fixture/revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(pending.exists)
        let revoked = try await state()
        XCTAssertEqual(revoked.reads, staged.reads)
        XCTAssertTrue(revoked.writes.isEmpty)
        _ = try await control("branding-fixture/restore")
        tap(refresh, in: app)
        XCTAssertTrue(preview.waitForExistence(timeout: 8))
        importImage()
        tap(save, in: app)
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        XCTAssertEqual(preview.value as? String, "160 by 90 pixels")
        let uploaded = try await state()
        XCTAssertEqual(uploaded.writes.map(\.method), ["POST"])
        XCTAssertEqual(uploaded.writes.first?.mime, "image/png")
        XCTAssertEqual(uploaded.reads.last ?? nil, uploaded.writes.first?.digest)

        let remove = app.buttons["admin.branding.splash.remove"].firstMatch
        let prompt = app.alerts["Remove Splash Image?"].firstMatch
        let confirm = prompt.buttons["Remove Splash Image"].firstMatch
        tap(remove, in: app)
        let cancel = prompt.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 6))
        cancel.tap()
        let canceled = try await state()
        XCTAssertEqual(canceled.writes.map(\.method), ["POST"])
        tap(remove, in: app)
        XCTAssertTrue(confirm.waitForExistence(timeout: 6))
        confirm.tap()
        XCTAssertTrue(app.staticTexts["No custom splashscreen"].waitForExistence(timeout: 8))
        XCTAssertFalse(preview.exists)
        let removed = try await state()
        XCTAssertEqual(removed.writes.map(\.method), ["POST", "DELETE"])
        XCTAssertTrue(removed.writes.allSatisfy { $0.path == "/Branding/Splashscreen" })
        XCTAssertGreaterThan(removed.reads.count, uploaded.reads.count)
        XCTAssertNil(removed.reads.last ?? nil)

        _ = try await control("splash-fixture/redirect")
        tap(refresh, in: app)
        XCTAssertTrue(app.staticTexts["Couldn’t Load Splash Image"].waitForExistence(timeout: 8))
        let final = try await state()
        XCTAssertEqual(final.writes.map(\.method), ["POST", "DELETE"])
        XCTAssertTrue(final.redirectHits.isEmpty)
        XCTAssertTrue(final.rejected.isEmpty)
        XCTAssertTrue(final.configurationWrites.isEmpty)
        XCTAssertTrue(final.otherWrites.isEmpty)
    }

    @MainActor
    func testLibraryMetadataSaversUseAdvertisedDefaultsAndPreserveExactLibraryOptions() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let raw = environment["MOONFIN_ADMIN_LIBRARY_METADATA_SAVERS_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Metadata savers fixture.")
        }
        let emby = environment["MOONFIN_ADMIN_LIBRARY_METADATA_SAVERS_PROVIDER"] == "emby"
        struct Options: Decodable, Equatable {
            struct Folder: Decodable, Equatable {
                let path: String
                let network: String?
                enum CodingKeys: String, CodingKey { case path = "Path", network = "NetworkPath" }
            }
            struct Provider: Decodable, Equatable {
                let metadataOrder: [String?]?
                enum CodingKeys: String, CodingKey { case metadataOrder = "MetadataFetcherOrder" }
            }
            struct Future: Decodable, Equatable { let revision: Int }
            let savers: [String]?
            let readers: [String]?
            let days: Int
            let language: String?
            let paths: [Folder]
            let providers: [Provider]?
            let future: Future
            enum CodingKeys: String, CodingKey {
                case savers = "MetadataSavers", readers = "LocalMetadataReaderOrder", days = "AutomaticRefreshIntervalDays"
                case language = "PreferredMetadataLanguage", paths = "PathInfos", providers = "TypeOptions", future = "FutureOptions"
            }
        }
        struct Change: Decodable {
            let id: String
            let options: Options
            enum CodingKeys: String, CodingKey { case id = "Id", options = "LibraryOptions" }
        }
        struct Library: Decodable, Equatable {
            let id: String
            let locations: [String]
            let options: Options
            enum CodingKeys: String, CodingKey { case id = "ItemId", locations = "Locations", options = "LibraryOptions" }
        }
        struct State: Decodable {
            let events: [String]
            let posts: [Change]
            let libraries: [Library]
            let rejected: [String]
            let otherWrites: [Receipt.Write]
        }
        func request(_ action: String) async throws -> Data {
            let path = fixture.appendingPathComponent("library-metadata-savers-fixture/\(action)")
            let (data, response) = try await URLSession.shared.data(from: path)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> State {
            try JSONDecoder().decode(State.self, from: try await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["Manage Libraries"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Manage Libraries"].waitForExistence(timeout: 10))
        let entry = app.buttons["admin.library.metadataSavers"].firstMatch
        let screen = app.navigationBars["Metadata savers"]
        let nfo = app.switches["admin.library.metadataSavers.Nfo"].firstMatch
        let save = app.buttons["admin.library.metadataSavers.save"].firstMatch
        let saved = app.staticTexts["Metadata savers saved"]
        let changed = app.staticTexts["Metadata savers changed on the server"]

        @MainActor func openDetail(_ name: String) {
            tap(app.buttons.containing(.staticText, identifier: name).firstMatch, in: app)
            XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 10))
        }

        @MainActor func openSavers(_ name: String) -> Bool {
            openDetail(name)
            guard entry.waitForExistence(timeout: 10) else {
                XCTFail("Eligible libraries should expose Metadata savers.")
                return false
            }
            tap(entry, in: app)
            XCTAssertTrue(screen.waitForExistence(timeout: 10))
            XCTAssertTrue(nfo.waitForExistence(timeout: 10))
            XCTAssertFalse(app.buttons["Move Up"].exists || app.buttons["Move Down"].exists)
            return true
        }

        @MainActor func closeSavers(_ name: String) {
            tap(screen.buttons["BackButton"].firstMatch, in: app)
            tap(app.navigationBars[name].buttons["BackButton"].firstMatch, in: app)
            XCTAssertTrue(app.navigationBars["Manage Libraries"].waitForExistence(timeout: 10))
        }

        @MainActor func setNfo(_ enabled: Bool) async throws {
            let target = enabled ? "1" : "0"
            if nfo.value as? String == target { return }
            let width = nfo.frame.width
            nfo.coordinate(withNormalizedOffset: CGVector(dx: width > 100 ? (width - 22) / width : 0.5, dy: 0.5)).tap()
            for _ in 0..<20 {
                if nfo.value as? String == target { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTAssertEqual(nfo.value as? String, target)
        }

        guard openSavers("Fixture Movies") else { return }
        XCTAssertEqual(nfo.value as? String, emby ? "0" : "1")
        XCTAssertFalse(save.isEnabled)
        let initial = try await state()
        XCTAssertEqual(initial.libraries.first?.options.savers, emby ? [] : nil)
        XCTAssertNil(initial.libraries.first?.options.readers)

        try await setNfo(emby)
        XCTAssertTrue(save.isEnabled)
        try await setNfo(!emby)
        XCTAssertFalse(save.isEnabled)
        let reverted = try await state()
        XCTAssertEqual(reverted.events, initial.events)
        XCTAssertTrue(reverted.posts.isEmpty)
        XCTAssertEqual(reverted.libraries.first?.options.savers, emby ? [] : nil)

        try await setNfo(emby)
        _ = try await request("concurrent")
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        let first = try await state()
        XCTAssertEqual(first.events, initial.events + ["catalog", "read", "post", "read"])
        let changedMovie = try XCTUnwrap(first.posts.first)
        XCTAssertEqual(changedMovie.id, "fixture+movies")
        XCTAssertEqual(changedMovie.options.savers, emby ? ["Fresh legacy saver", "Nfo"] : [])
        XCTAssertEqual(changedMovie.options.paths.first?.network, "/fixtures/fresh")
        XCTAssertEqual(changedMovie.options.future.revision, 2)
        XCTAssertEqual(changedMovie.options.language, "en")
        XCTAssertEqual(changedMovie.options.days, 17)
        XCTAssertNil(changedMovie.options.readers)
        XCTAssertEqual(changedMovie.options.providers?.first?.metadataOrder, [nil, "Remote metadata"])
        XCTAssertEqual(Array(first.libraries.dropFirst()), Array(initial.libraries.dropFirst()))

        try await setNfo(!emby)
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        let restoredMovie = try await state()
        XCTAssertEqual(restoredMovie.events, first.events + ["catalog", "read", "post", "read"])
        XCTAssertEqual(restoredMovie.posts.last?.options.savers, emby ? ["Fresh legacy saver"] : ["Nfo"])
        XCTAssertNil(restoredMovie.posts.last?.options.readers)
        closeSavers("Fixture Movies")

        openDetail("Fixture Books")
        XCTAssertFalse(entry.exists)
        tap(app.navigationBars["Fixture Books"].buttons["BackButton"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Manage Libraries"].waitForExistence(timeout: 10))
        guard openSavers("Fixture Series") else { return }
        XCTAssertEqual(nfo.value as? String, "1")
        XCTAssertFalse(app.switches["admin.library.metadataSavers.Retired Saver"].exists)
        try await setNfo(false)
        let beforeRetired = try await state()
        _ = try await request("retire")
        tap(save, in: app)
        XCTAssertTrue(changed.waitForExistence(timeout: 10))
        let retired = try await state()
        XCTAssertEqual(retired.events, beforeRetired.events + ["catalog"])
        XCTAssertEqual(retired.posts.count, 2)
        _ = try await request("restore")
        tap(app.buttons["Reload Settings"].firstMatch, in: app)
        XCTAssertTrue(nfo.waitForExistence(timeout: 10))
        XCTAssertEqual(nfo.value as? String, "1")
        try await setNfo(false)
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        let disabledTV = try await state()
        let legacy = ["Retired Saver", "Other old saver", "Retired Saver"]
        XCTAssertEqual(disabledTV.posts.last?.id, "fixture+series")
        XCTAssertEqual(disabledTV.posts.last?.options.savers, legacy)
        XCTAssertEqual(disabledTV.posts.last?.options.readers, ["Nfo", "Old reader"])
        try await setNfo(true)
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        let enabledTV = try await state()
        XCTAssertEqual(enabledTV.events, disabledTV.events + ["catalog", "read", "post", "read"])
        XCTAssertEqual(enabledTV.posts.last?.options.savers, legacy + ["Nfo"])
        XCTAssertEqual(enabledTV.posts.last?.options.readers, disabledTV.posts.last?.options.readers)
        closeSavers("Fixture Series")

        guard openSavers("Fixture Music") else { return }
        XCTAssertEqual(nfo.value as? String, "1")
        try await setNfo(false)
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        let music = try await state()
        XCTAssertEqual(music.posts.count, 5)
        XCTAssertEqual(music.posts.last?.id, "fixture+music")
        XCTAssertEqual(music.posts.last?.options.savers, [])
        XCTAssertEqual(music.libraries.last, initial.libraries.last)
        try await setNfo(true)
        _ = try await request("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        let denied = try await state()
        XCTAssertEqual(denied.events, music.events)
        XCTAssertEqual(denied.posts.count, 5)
        XCTAssertTrue(denied.rejected.isEmpty && denied.otherWrites.isEmpty)
    }

    @MainActor
    func testLibraryEmbeddedInfoSavesAdvertisedPreferencesAndRetainsHiddenValues() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let raw = environment["MOONFIN_ADMIN_LIBRARY_EMBEDDED_METADATA_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Embedded Info fixture.")
        }
        let emby = environment["MOONFIN_ADMIN_LIBRARY_EMBEDDED_METADATA_PROVIDER"] == "emby"
        struct Options: Decodable, Equatable {
            struct Folder: Decodable, Equatable {
                let path: String
                let network: String?
                enum CodingKeys: String, CodingKey { case path = "Path", network = "NetworkPath" }
            }
            struct ProviderOptions: Decodable, Equatable {
                let metadataOrder: [String?]?
                let artworkOrder: [String?]?
                enum CodingKeys: String, CodingKey {
                    case metadataOrder = "MetadataFetcherOrder", artworkOrder = "ImageFetcherOrder"
                }
            }
            struct Future: Decodable, Equatable { let revision: Int }
            let titles: Bool?
            let extras: Bool?
            let episodes: Bool?
            let language: String?
            let country: String?
            let savers: [String]?
            let days: Int
            let paths: [Folder]
            let providers: [ProviderOptions]?
            let future: Future
            enum CodingKeys: String, CodingKey {
                case titles = "EnableEmbeddedTitles", extras = "EnableEmbeddedExtrasTitles", episodes = "EnableEmbeddedEpisodeInfos"
                case language = "PreferredMetadataLanguage", country = "MetadataCountryCode"
                case savers = "MetadataSavers", days = "AutomaticRefreshIntervalDays", paths = "PathInfos"
                case providers = "TypeOptions", future = "FutureOptions"
            }
        }
        struct Change: Decodable {
            let id: String
            let options: Options
            enum CodingKeys: String, CodingKey { case id = "Id", options = "LibraryOptions" }
        }
        struct Library: Decodable, Equatable {
            let id: String
            let locations: [String]
            let options: Options
            enum CodingKeys: String, CodingKey { case id = "ItemId", locations = "Locations", options = "LibraryOptions" }
        }
        struct State: Decodable {
            let events: [String]
            let posts: [Change]
            let rejected: [String]
            let otherWrites: [Receipt.Write]
            let libraries: [Library]
        }
        func request(_ action: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("library-embedded-metadata-fixture/\(action)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> State {
            try JSONDecoder().decode(State.self, from: try await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["Manage Libraries"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Manage Libraries"].waitForExistence(timeout: 10))

        let screen = app.navigationBars["Library Metadata"]
        let language = app.buttons["admin.library.metadata.language"].firstMatch
        let titles = app.switches["admin.library.metadata.embeddedTitles"].firstMatch
        let extras = app.switches["admin.library.metadata.embeddedExtrasTitles"].firstMatch
        let episodes = app.switches["admin.library.metadata.embeddedEpisodeInfos"].firstMatch
        let save = app.buttons["admin.library.metadata.save"].firstMatch
        let saved = app.staticTexts["Library Metadata Settings Saved"]
        let changed = app.staticTexts["Library Metadata Settings Changed on the Server"]

        @MainActor func openLibrary(_ name: String) {
            tap(app.buttons.containing(.staticText, identifier: name).firstMatch, in: app)
            XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 10))
            tap(app.buttons["admin.library.metadata"].firstMatch, in: app)
            XCTAssertTrue(screen.waitForExistence(timeout: 10))
            XCTAssertTrue(language.waitForExistence(timeout: 10))
        }

        @MainActor func closeLibrary(_ name: String) {
            tap(screen.buttons["BackButton"].firstMatch, in: app)
            tap(app.navigationBars[name].buttons["BackButton"].firstMatch, in: app)
            XCTAssertTrue(app.navigationBars["Manage Libraries"].waitForExistence(timeout: 10))
        }

        @MainActor func set(_ control: XCUIElement, to enabled: Bool) async throws {
            let target = enabled ? "1" : "0"
            if control.value as? String == target { return }
            let width = control.frame.width
            control.coordinate(withNormalizedOffset: CGVector(dx: width > 100 ? (width - 22) / width : 0.5, dy: 0.5)).tap()
            for _ in 0..<20 {
                if control.value as? String == target { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTAssertEqual(control.value as? String, target)
        }

        openLibrary("Fixture Movies")
        guard titles.waitForExistence(timeout: 10) else {
            return XCTFail("Eligible libraries should offer Use embedded titles in Library Metadata.")
        }
        XCTAssertEqual(titles.value as? String, "0")
        XCTAssertFalse(extras.exists || episodes.exists || save.isEnabled)
        let initial = try await state()
        XCTAssertTrue(initial.posts.isEmpty)

        if !emby {
            try await set(titles, to: true)
            XCTAssertTrue(extras.waitForExistence(timeout: 10))
            try await set(extras, to: true)
            try await set(titles, to: false)
            XCTAssertTrue(extras.waitForNonExistence(timeout: 10))
            XCTAssertFalse(save.isEnabled)
            let reverted = try await state()
            XCTAssertEqual(reverted.events, initial.events)
            XCTAssertTrue(reverted.posts.isEmpty)
        }
        try await set(titles, to: true)
        if emby {
            XCTAssertFalse(extras.exists)
        } else {
            XCTAssertTrue(extras.waitForExistence(timeout: 10))
            XCTAssertEqual(extras.value as? String, "0")
            try await set(extras, to: true)
        }
        _ = try await request("concurrent")
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        let enabled = try await state()
        XCTAssertEqual(enabled.events, initial.events + ["read", "post", "read"])
        XCTAssertEqual(enabled.posts.count, 1)
        let first = try XCTUnwrap(enabled.posts.first)
        XCTAssertEqual(first.id, "fixture+movies")
        XCTAssertEqual(first.options.titles, true)
        XCTAssertEqual(first.options.extras, emby ? nil : true)
        XCTAssertEqual(first.options.episodes, emby ? nil : true)
        XCTAssertEqual(first.options.language, "en")
        XCTAssertEqual(first.options.country, "ZZ-MOONFIN")
        XCTAssertEqual(first.options.paths.first?.network, "/fixtures/fresh")
        XCTAssertEqual(first.options.days, 17)
        XCTAssertEqual(first.options.savers, ["Nfo", "Unknown saver", "Fresh saver"])
        XCTAssertEqual(first.options.providers?.first?.metadataOrder?.first, "Fresh metadata priority")
        XCTAssertEqual(first.options.providers?.first?.artworkOrder, ["Preserve Artwork"])
        XCTAssertEqual(first.options.future.revision, 2)
        XCTAssertEqual(Array(enabled.libraries.dropFirst()), Array(initial.libraries.dropFirst()))

        try await set(titles, to: false)
        XCTAssertTrue(extras.waitForNonExistence(timeout: 10))
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        let disabled = try await state()
        XCTAssertEqual(disabled.events, enabled.events + ["read", "post", "read"])
        XCTAssertEqual(disabled.posts.count, 2)
        XCTAssertEqual(disabled.posts.last?.options.titles, false)
        XCTAssertEqual(disabled.posts.last?.options.extras, emby ? nil : true)
        XCTAssertEqual(disabled.posts.last?.options.providers, first.options.providers)

        if !emby {
            try await set(titles, to: true)
            XCTAssertTrue(extras.waitForExistence(timeout: 10))
            XCTAssertEqual(extras.value as? String, "1")
            tap(save, in: app)
            XCTAssertTrue(saved.waitForExistence(timeout: 10))
            let reenabled = try await state()
            XCTAssertEqual(reenabled.events, disabled.events + ["read", "post", "read"])
            XCTAssertEqual(reenabled.posts.count, 3)
            try await set(extras, to: false)
            _ = try await request("stale-titles")
            tap(save, in: app)
            XCTAssertTrue(changed.waitForExistence(timeout: 10))
            let stale = try await state()
            XCTAssertEqual(stale.events, reenabled.events + ["read"])
            XCTAssertEqual(stale.posts.count, 3)
            XCTAssertEqual(stale.libraries.first?.options.titles, false)
            XCTAssertEqual(stale.libraries.first?.options.extras, true)
        }

        closeLibrary("Fixture Movies")
        openLibrary("Fixture Music")
        XCTAssertFalse(titles.exists || extras.exists || episodes.exists)
        closeLibrary("Fixture Music")
        openLibrary("Fixture Series")
        XCTAssertTrue(titles.waitForExistence(timeout: 10))
        XCTAssertEqual(titles.value as? String, "0")
        XCTAssertFalse(extras.exists)
        let beforeSeries = try await state()
        if emby {
            XCTAssertFalse(episodes.exists)
            try await set(titles, to: true)
        } else {
            XCTAssertTrue(episodes.waitForExistence(timeout: 10))
            try await set(episodes, to: true)
        }
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        let series = try await state()
        XCTAssertEqual(series.events, beforeSeries.events + ["read", "post", "read"])
        XCTAssertEqual(series.posts.count, emby ? 3 : 4)
        XCTAssertEqual(series.posts.last?.id, "fixture+series")
        XCTAssertEqual(series.posts.last?.options.titles, emby)
        XCTAssertEqual(series.posts.last?.options.episodes, emby ? nil : true)
        XCTAssertEqual(series.libraries.first, beforeSeries.libraries.first)
        XCTAssertEqual(series.libraries.last, initial.libraries.last)
        try await set(emby ? titles : episodes, to: false)
        _ = try await request("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        let denied = try await state()
        XCTAssertEqual(denied.events, series.events)
        XCTAssertEqual(denied.posts.count, series.posts.count)
        XCTAssertTrue(denied.rejected.isEmpty && denied.otherWrites.isEmpty)
    }

    @MainActor
    func testLibraryMetadataChoicesSaveExplicitlyAndPreserveFreshLibraryOptions() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let raw = environment["MOONFIN_ADMIN_LIBRARY_METADATA_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable library metadata settings fixture.")
        }
        let emby = environment["MOONFIN_ADMIN_LIBRARY_METADATA_PROVIDER"] == "emby"
        struct Options: Decodable, Equatable {
            struct Folder: Decodable, Equatable {
                let path: String
                let network: String?
                enum CodingKeys: String, CodingKey { case path = "Path", network = "NetworkPath" }
            }
            struct Future: Decodable, Equatable { let revision: Int }
            let language: String?
            let country: String?
            let days: Int
            let paths: [Folder]
            let future: Future
            enum CodingKeys: String, CodingKey {
                case language = "PreferredMetadataLanguage", country = "MetadataCountryCode"
                case days = "AutomaticRefreshIntervalDays", paths = "PathInfos", future = "FutureOptions"
            }
        }
        struct Change: Decodable {
            let id: String
            let options: Options
            enum CodingKeys: String, CodingKey { case id = "Id", options = "LibraryOptions" }
        }
        struct Library: Decodable, Equatable {
            let id: String
            let locations: [String]
            let options: Options
            enum CodingKeys: String, CodingKey { case id = "ItemId", locations = "Locations", options = "LibraryOptions" }
        }
        struct MetadataReceipt: Decodable {
            let events: [String]
            let posts: [Change]
            let rejected: [String]
            let otherWrites: [Receipt.Write]
            let libraries: [Library]
        }
        func request(_ action: String) async throws -> Data {
            let route = fixture.appendingPathComponent("library-metadata-fixture/\(action)")
            let (data, response) = try await URLSession.shared.data(from: route)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> MetadataReceipt {
            try JSONDecoder().decode(MetadataReceipt.self, from: try await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["Manage Libraries"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Manage Libraries"].waitForExistence(timeout: 10))
        tap(app.buttons.containing(.staticText, identifier: "Fixture Movies").firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Fixture Movies"].waitForExistence(timeout: 10))
        let entry = app.buttons["admin.library.metadata"].firstMatch
        guard entry.waitForExistence(timeout: 10) else { return XCTFail("An existing library should expose its metadata settings.") }
        tap(entry, in: app)
        XCTAssertTrue(app.navigationBars["Library Metadata"].waitForExistence(timeout: 10))
        let language = app.buttons["admin.library.metadata.language"].firstMatch
        let country = app.buttons["admin.library.metadata.country"].firstMatch
        let save = app.buttons["admin.library.metadata.save"].firstMatch
        let discard = app.buttons["admin.library.metadata.discard"].firstMatch
        let saved = app.staticTexts["Library Metadata Settings Saved"]
        let changed = app.staticTexts["Library Metadata Settings Changed on the Server"]
        XCTAssertTrue(language.waitForExistence(timeout: 10))
        XCTAssertTrue(country.exists && save.exists)
        XCTAssertFalse(save.isEnabled)

        @MainActor func shows(_ choice: String, in control: XCUIElement) -> Bool {
            control.label.contains(choice) || (control.value as? String)?.contains(choice) == true
                || control.staticTexts[choice].exists
        }

        @MainActor func choose(_ choice: String, in control: XCUIElement) {
            tap(control, in: app)
            tap(app.buttons[choice].firstMatch, in: app)
        }

        XCTAssertTrue(shows("Default", in: language))
        XCTAssertTrue(shows("ZZ-MOONFIN", in: country))
        let initial = try await state()
        XCTAssertNil(initial.libraries.first?.options.language)
        XCTAssertEqual(initial.libraries.first?.options.country, "ZZ-MOONFIN")
        XCTAssertEqual(Set(initial.events), ["read", "/Localization/Cultures", "/Localization/Countries"])
        XCTAssertEqual(initial.events.count, 3)

        tap(country, in: app)
        XCTAssertTrue(app.buttons["Canada"].exists && app.buttons["Australia"].exists)
        tap(app.buttons["Canada"].firstMatch, in: app)
        XCTAssertTrue(save.isEnabled)
        tap(discard, in: app)
        XCTAssertTrue(shows("ZZ-MOONFIN", in: country))
        XCTAssertFalse(save.isEnabled)
        let canceled = try await state()
        XCTAssertEqual(canceled.events, initial.events)
        XCTAssertTrue(canceled.posts.isEmpty)

        tap(language, in: app)
        XCTAssertTrue(app.buttons["Japanese"].exists)
        XCTAssertFalse(app.buttons["Duplicate French"].exists)
        XCTAssertFalse(app.buttons["Invalid"].exists)
        tap(app.buttons["French"].firstMatch, in: app)
        _ = try await request("concurrent")
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        XCTAssertTrue(shows("French", in: language) && shows("ZZ-MOONFIN", in: country))
        let first = try await state()
        XCTAssertEqual(first.events, canceled.events + ["/Localization/Cultures", "read", "post", "read"])
        XCTAssertEqual(first.posts.count, 1)
        XCTAssertEqual(first.posts.first?.id, "fixture+movies")
        XCTAssertEqual(first.posts.first?.options.language, "fr")
        XCTAssertEqual(first.posts.first?.options.country, "ZZ-MOONFIN")
        XCTAssertEqual(first.posts.first?.options.days, 17)
        XCTAssertEqual(first.posts.first?.options.future.revision, 2)
        XCTAssertEqual(first.posts.first?.options.paths.first?.network, "/fixtures/fresh")
        XCTAssertEqual(first.libraries.first?.locations, ["/fixture-media/Original", "/new/nested"])
        XCTAssertEqual(first.libraries.last, initial.libraries.last)

        choose("Default", in: country)
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        XCTAssertTrue(shows("Default", in: country))
        let second = try await state()
        XCTAssertEqual(second.events, first.events + ["read", "post", "read"])
        XCTAssertEqual(second.posts.count, 2)
        XCTAssertEqual(second.posts.last?.options.country, "")
        XCTAssertEqual(second.posts.last?.options.language, "fr")

        choose("Japanese", in: language)
        _ = try await request("retire")
        tap(save, in: app)
        XCTAssertTrue(changed.waitForExistence(timeout: 10))
        let retired = try await state()
        XCTAssertEqual(retired.events, second.events + ["/Localization/Cultures"])
        XCTAssertEqual(retired.posts.count, 2)
        _ = try await request("restore")
        tap(app.buttons["Reload Settings"].firstMatch, in: app)
        XCTAssertTrue(language.waitForExistence(timeout: 10))
        XCTAssertTrue(shows("French", in: language))

        choose("Japanese", in: language)
        let beforeStale = try await state()
        _ = try await request("stale")
        tap(save, in: app)
        XCTAssertTrue(changed.waitForExistence(timeout: 10))
        let stale = try await state()
        XCTAssertEqual(stale.events, beforeStale.events + ["/Localization/Cultures", "read"])
        XCTAssertEqual(stale.posts.count, 2)
        XCTAssertEqual(stale.libraries.first?.options.language, "qaa")

        tap(app.buttons["Reload Settings"].firstMatch, in: app)
        XCTAssertTrue(language.waitForExistence(timeout: 10))
        XCTAssertTrue(shows("qaa", in: language))
        choose("Canada", in: country)
        let beforeDenial = try await state()
        _ = try await request("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(language.exists)
        let denied = try await state()
        XCTAssertEqual(denied.events, beforeDenial.events)
        XCTAssertEqual(denied.posts.count, 2)
        XCTAssertEqual(denied.libraries.last, initial.libraries.last)
        XCTAssertTrue(denied.rejected.isEmpty && denied.otherWrites.isEmpty)
    }


    @MainActor
    func testSeriesArtworkPriorityPersistsOnDisposableStockEmby() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let raw = environment["MOONFIN_SERIES_ARTWORK_STOCK_EMBY_URL"],
              let stock = URL(string: raw), stock.scheme == "http", stock.host == "127.0.0.1", stock.port != nil,
              let password = environment["MOONFIN_SERIES_ARTWORK_STOCK_EMBY_PASSWORD"] else {
            throw XCTSkip("Run against the explicitly configured disposable stock Emby container.")
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        tap(app.buttons["login.type"], in: app)
        tap(app.buttons["Emby"].firstMatch, in: app)
        connect("fixture-admin", fixture: stock, in: app, password: password)
        let postponePasswordSave = app.sheets["Save Password?"].buttons["Not Now"]
        if postponePasswordSave.waitForExistence(timeout: 4) { postponePasswordSave.tap() }
        openAdmin(in: app)
        tap(app.buttons["Manage Libraries"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Manage Libraries"].waitForExistence(timeout: 10))
        tap(app.buttons.containing(.staticText, identifier: "Fixture Series").firstMatch, in: app)
        tap(app.buttons["admin.library.artworkFetchers"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Series Artwork Downloaders"].waitForExistence(timeout: 10))
        let up = app.buttons["admin.library.artworkFetchers.FanArt.moveUp"].firstMatch
        let fanArt = app.switches["admin.library.artworkFetchers.FanArt"].firstMatch
        XCTAssertTrue(up.waitForExistence(timeout: 10))
        XCTAssertEqual(fanArt.value as? String, "0")
        XCTAssertFalse(app.switches["admin.library.artworkFetchers.Image Capture"].exists)
        tap(up, in: app)
        XCTAssertFalse(up.isEnabled)
        tap(app.buttons["admin.library.artworkFetchers.save"].firstMatch, in: app)
        XCTAssertTrue(app.staticTexts["Series Artwork Downloaders Saved"].waitForExistence(timeout: 10))
        XCTAssertEqual(fanArt.value as? String, "0")
    }

    @MainActor
    func testMovieImageTypeTogglesKeepRawSettingsAndRequireExplicitSave() async throws {
        try await verifyLibraryImageTypeToggles(scope: "Movie", id: "fixture+movies")
    }

    @MainActor
    func testSeriesImageTypeTogglesPreserveChildSettingsAndProviderOffers() async throws {
        try await verifyLibraryImageTypeToggles(scope: "Series", id: "fixture+series")
    }

    @MainActor
    func testSeasonImageTypesUseOnlyTheCurrentEmbySeasonOffers() async throws {
        try await verifyLibraryImageTypeToggles(scope: "Season", id: "fixture+series")
    }

    @MainActor
    private func verifyLibraryImageTypeToggles(scope: String, id: String) async throws {
        let environment = ProcessInfo.processInfo.environment
        let series = scope == "Series"
        let season = scope == "Season"
        let television = series || season
        let prefix = "MOONFIN_ADMIN_LIBRARY_\(scope.uppercased())_IMAGE_TYPES"
        guard let raw = environment["\(prefix)_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable \(scope) image-type settings fixture.")
        }
        let emby = environment["\(prefix)_PROVIDER"] == "emby"
        let group = "admin.library.imageTypes"

        struct Options: Decodable, Equatable {
            struct Row: Decodable, Equatable {
                struct Image: Decodable, Equatable {
                    let type: String
                    let limit: Int?
                    let width: Int
                    enum CodingKeys: String, CodingKey { case type = "Type", limit = "Limit", width = "MinWidth" }
                }
                let type: String
                let artwork: [String]
                let artworkOrder: [String?]
                let metadata: [String]
                let metadataOrder: [String?]
                let images: [Image]
                enum CodingKeys: String, CodingKey {
                    case type = "Type", artwork = "ImageFetchers", artworkOrder = "ImageFetcherOrder"
                    case metadata = "MetadataFetchers", metadataOrder = "MetadataFetcherOrder", images = "ImageOptions"
                }
                func image(_ type: String) -> Image? { images.first { $0.type == type } }
            }
            struct Folder: Decodable, Equatable {
                let path: String
                let network: String?
                enum CodingKeys: String, CodingKey { case path = "Path", network = "NetworkPath" }
            }
            let rows: [Row]?
            let paths: [Folder]
            let interval: Int
            enum CodingKeys: String, CodingKey { case rows = "TypeOptions", paths = "PathInfos", interval = "AutomaticRefreshIntervalDays" }
            func row(_ type: String) -> Row? { rows?.first { $0.type == type } }
        }
        struct Change: Decodable {
            let id: String
            let options: Options
            enum CodingKeys: String, CodingKey { case id = "Id", options = "LibraryOptions" }
        }
        struct Library: Decodable, Equatable {
            let id: String
            let locations: [String]
            let options: Options
            enum CodingKeys: String, CodingKey { case id = "ItemId", locations = "Locations", options = "LibraryOptions" }
        }
        struct State: Decodable {
            let events: [String]
            let posts: [Change]
            let rejected: [String]
            let otherWrites: [Receipt.Write]
            let libraries: [Library]
        }
        func request(_ action: String) async throws -> Data {
            let route = fixture.appendingPathComponent("library-\(scope.lowercased())-image-types-fixture/\(action)")
            let (data, response) = try await URLSession.shared.data(from: route)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> State {
            try JSONDecoder().decode(State.self, from: try await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["Manage Libraries"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Manage Libraries"].waitForExistence(timeout: 10))
        tap(app.buttons.containing(.staticText, identifier: television ? "Fixture Series" : "Fixture Movies").firstMatch, in: app)
        tap(app.buttons["admin.library.artworkFetchers"].firstMatch, in: app)
        let entry = app.buttons[group].firstMatch
        if television {
            XCTAssertTrue(app.navigationBars["Series Artwork Downloaders"].waitForExistence(timeout: 10))
            XCTAssertTrue(entry.waitForExistence(timeout: 10))
            let picker = app.segmentedControls["admin.library.artworkFetchers.scope"]
            let episodeOffer = emby ? "Image Capture" : "Screen Grabber"
            tap(picker.buttons["Episode"], in: app)
            XCTAssertTrue(app.navigationBars["Episode Artwork Downloaders"].waitForExistence(timeout: 10))
            XCTAssertTrue(app.switches["admin.library.artworkFetchers.\(episodeOffer)"].waitForExistence(timeout: 10))
            XCTAssertFalse(entry.exists)
            tap(picker.buttons["Season"], in: app)
            XCTAssertTrue(app.navigationBars["Season Artwork Downloaders"].waitForExistence(timeout: 10))
            let seasonOffer = emby ? "FanArt" : "TheMovieDb"
            XCTAssertTrue(app.switches["admin.library.artworkFetchers.\(seasonOffer)"].waitForExistence(timeout: 10))
            if !emby {
                XCTAssertFalse(entry.exists)
                if season {
                    let untouched = try await state()
                    XCTAssertTrue(untouched.posts.isEmpty && untouched.rejected.isEmpty && untouched.otherWrites.isEmpty)
                    return
                }
            }
            if series {
                tap(picker.buttons["Series"], in: app)
                XCTAssertTrue(app.navigationBars["Series Artwork Downloaders"].waitForExistence(timeout: 10))
            }
        } else {
            XCTAssertTrue(app.navigationBars["Movie Artwork Downloaders"].waitForExistence(timeout: 10))
        }
        guard entry.waitForExistence(timeout: 10) else {
            return XCTFail("\(scope) artwork should offer its separate advertised image-type switches.")
        }
        tap(entry, in: app)
        XCTAssertTrue(app.navigationBars["\(scope) Image Types"].waitForExistence(timeout: 10))
        let primary = app.switches["\(group).Primary"].firstMatch
        let secondaryType = season ? "Banner" : "Logo"
        let secondary = app.switches["\(group).\(secondaryType)"].firstMatch
        let thumb = app.switches["\(group).Thumb"].firstMatch
        let art = app.switches["\(group).Art"].firstMatch
        let disc = app.switches["\(group).Disc"].firstMatch
        let malformed = app.descendants(matching: .any)["\(group).Banner"].firstMatch
        let save = app.buttons["\(group).save"].firstMatch
        let reload = app.buttons["Reload Settings"].firstMatch
        let inherited = app.staticTexts["Inherited image settings are read-only."]
        let saved = app.staticTexts["\(scope) Image Types Saved"]
        let changed = app.staticTexts["\(scope) Image Types Changed on the Server"]
        XCTAssertTrue(primary.waitForExistence(timeout: 10))
        XCTAssertTrue(inherited.exists)
        XCTAssertEqual(thumb.value as? String, season ? "0" : "1")
        XCTAssertFalse(thumb.isEnabled)
        XCTAssertFalse(app.switches["\(group).Backdrop"].exists || app.switches["\(group).BoxRear"].exists)
        XCTAssertEqual(art.exists, emby && !season)
        XCTAssertEqual(disc.exists, emby && !television)
        XCTAssertEqual(malformed.exists, emby)
        if emby {
            if season { XCTAssertFalse(app.switches["\(group).Logo"].exists) }
            else { XCTAssertFalse(app.switches["\(group).Banner"].exists) }
            if !television {
                XCTAssertFalse(disc.isEnabled)
                XCTAssertEqual(disc.value as? String, "0")
            }
        } else {
            XCTAssertFalse(primary.isEnabled || secondary.isEnabled || save.isEnabled)
            XCTAssertEqual(primary.value as? String, "1")
            XCTAssertEqual(secondary.value as? String, "1")
            let defaults = try await state()
            XCTAssertNil(defaults.libraries.first?.options.row(scope))
            XCTAssertTrue(defaults.posts.isEmpty)
            _ = try await request("configure")
            tap(reload, in: app)
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: primary)
            await fulfillment(of: [ready], timeout: 10)
        }
        XCTAssertEqual(primary.value as? String, "1")
        XCTAssertEqual(secondary.value as? String, "0")
        XCTAssertFalse(save.isEnabled)
        let initial = try await state()
        XCTAssertEqual(initial.libraries.first?.options.row(scope)?.image("Primary")?.limit, 4)
        XCTAssertEqual(initial.libraries.first?.options.row(scope)?.image(secondaryType)?.limit, -2)

        @MainActor func setSwitch(_ control: XCUIElement, enabled: Bool) async throws {
            let target = enabled ? "1" : "0"
            if control.value as? String == target { return }
            let width = control.frame.width
            control.coordinate(withNormalizedOffset: CGVector(dx: width > 100 ? (width - 22) / width : 0.5, dy: 0.5)).tap()
            for _ in 0..<20 {
                if control.value as? String == target { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTAssertEqual(control.value as? String, target)
        }

        try await setSwitch(primary, enabled: false)
        XCTAssertTrue(save.isEnabled)
        try await setSwitch(primary, enabled: true)
        XCTAssertFalse(save.isEnabled)
        let reverted = try await state()
        XCTAssertEqual(reverted.events, initial.events)
        XCTAssertTrue(reverted.posts.isEmpty)
        XCTAssertEqual(reverted.libraries.first?.options.row(scope)?.image("Primary")?.limit, 4)

        try await setSwitch(primary, enabled: false)
        _ = try await request("concurrent")
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        let first = try await state()
        XCTAssertEqual(first.events, initial.events + ["catalog", "read", "post", "read"])
        XCTAssertEqual(first.posts.count, 1)
        let captured = try XCTUnwrap(first.posts.first)
        let configured = try XCTUnwrap(captured.options.row(scope))
        XCTAssertEqual(captured.id, id)
        XCTAssertEqual(configured.image("Primary"), Options.Row.Image(type: "Primary", limit: 0, width: 360))
        XCTAssertEqual(configured.image(secondaryType), Options.Row.Image(type: secondaryType, limit: -2, width: 230))
        XCTAssertEqual(configured.image("Backdrop"), Options.Row.Image(type: "Backdrop", limit: 3, width: 960))
        XCTAssertEqual(configured.image("BoxRear"), initial.libraries.first?.options.row(scope)?.image("BoxRear"))
        XCTAssertNil(configured.image("Thumb"))
        XCTAssertEqual(configured.artwork.last, "Fresh artwork provider")
        XCTAssertEqual(configured.artworkOrder.first, "Fresh artwork priority")
        XCTAssertEqual(configured.metadata.last, "Fresh metadata provider")
        XCTAssertEqual(configured.metadataOrder.first, "Fresh metadata priority")
        for sibling in television ? [series ? "Season" : "Series", "Episode"] : ["Trailer"] {
            let original = try XCTUnwrap(initial.libraries.first?.options.row(sibling))
            XCTAssertEqual(captured.options.row(sibling), original)
        }
        XCTAssertEqual(captured.options.paths.first?.network, "/fixtures/fresh")
        XCTAssertEqual(captured.options.interval, 17)
        XCTAssertEqual(first.libraries.last, initial.libraries.last)

        try await setSwitch(primary, enabled: true)
        try await setSwitch(secondary, enabled: true)
        if emby && !season { try await setSwitch(art, enabled: true) }
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        let second = try await state()
        XCTAssertEqual(second.events, first.events + ["catalog", "read", "post", "read"])
        XCTAssertEqual(second.posts.count, 2)
        let final = try XCTUnwrap(second.posts.last?.options.row(scope))
        XCTAssertEqual(final.image("Primary"), Options.Row.Image(type: "Primary", limit: 1, width: 360))
        XCTAssertEqual(final.image(secondaryType), Options.Row.Image(type: secondaryType, limit: 1, width: 230))
        if emby && !season { XCTAssertEqual(final.image("Art"), Options.Row.Image(type: "Art", limit: 1, width: 310)) }
        XCTAssertEqual(final.image("Backdrop"), configured.image("Backdrop"))
        if emby && television {
            XCTAssertEqual(final.image("Disc"), initial.libraries.first?.options.row(scope)?.image("Disc"))
            XCTAssertEqual(final.image("Disc")?.limit, 2)
        }
        if !season { XCTAssertEqual(final.image("Banner"), configured.image("Banner")) }
        if season {
            for hidden in ["Art", "Logo"] {
                XCTAssertEqual(final.image(hidden), initial.libraries.first?.options.row(scope)?.image(hidden))
            }
        }
        XCTAssertEqual(final.image("BoxRear"), configured.image("BoxRear"))
        XCTAssertNil(final.image("Thumb"))
        XCTAssertEqual(final.artworkOrder, configured.artworkOrder)
        XCTAssertEqual(final.metadataOrder, configured.metadataOrder)

        try await setSwitch(primary, enabled: false)
        _ = try await request("stale")
        tap(save, in: app)
        XCTAssertTrue(changed.waitForExistence(timeout: 10))
        let stale = try await state()
        XCTAssertEqual(stale.events, second.events + ["catalog", "read"])
        XCTAssertEqual(stale.posts.count, 2)

        tap(reload, in: app)
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: primary)
        await fulfillment(of: [ready], timeout: 10)
        try await setSwitch(primary, enabled: false)
        let beforeDenial = try await state()
        _ = try await request("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(primary.exists)
        let denied = try await state()
        XCTAssertEqual(denied.events, beforeDenial.events)
        XCTAssertEqual(denied.posts.count, 2)
        XCTAssertTrue(denied.rejected.isEmpty && denied.otherWrites.isEmpty)
    }

    @MainActor
    func testMovieBackdropFieldsValidateSignedIntegersAndSaveOnlyTheSelectedValues() async throws {
        try await verifyLibraryBackdropSettings(scope: "Movie", id: "fixture+movies")
    }

    @MainActor
    func testSeriesBackdropFieldsUseOnlyTheSelectedSeriesConfiguration() async throws {
        try await verifyLibraryBackdropSettings(scope: "Series", id: "fixture+series")
    }

    @MainActor
    func testSeasonBackdropUsesTheExactEmbyOfferAndKeepsOtherScopes() async throws {
        try await verifyLibraryBackdropSettings(scope: "Season", id: "fixture+series")
    }

    @MainActor
    private func verifyLibraryBackdropSettings(scope: String, id: String) async throws {
        let environment = ProcessInfo.processInfo.environment
        let series = scope == "Series"
        let season = scope == "Season"
        let television = series || season
        let prefix = "MOONFIN_ADMIN_LIBRARY_\(scope.uppercased())_BACKDROPS"
        guard let raw = environment["\(prefix)_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable \(scope) backdrop settings fixture.")
        }
        let emby = environment["\(prefix)_PROVIDER"] == "emby"
        let group = "admin.library.backdrops"

        struct Options: Decodable, Equatable {
            struct Row: Decodable, Equatable {
                struct Image: Decodable, Equatable {
                    let type: String
                    let limit: Int
                    let width: Int
                    enum CodingKeys: String, CodingKey { case type = "Type", limit = "Limit", width = "MinWidth" }
                }
                let type: String
                let artwork: [String]
                let artworkOrder: [String?]
                let metadata: [String]
                let metadataOrder: [String?]
                let images: [Image]
                enum CodingKeys: String, CodingKey {
                    case type = "Type", artwork = "ImageFetchers", artworkOrder = "ImageFetcherOrder"
                    case metadata = "MetadataFetchers", metadataOrder = "MetadataFetcherOrder", images = "ImageOptions"
                }
                func image(_ type: String) -> Image? { images.first { $0.type == type } }
            }
            struct Folder: Decodable, Equatable {
                let path: String
                let network: String?
                enum CodingKeys: String, CodingKey { case path = "Path", network = "NetworkPath" }
            }
            let rows: [Row]?
            let paths: [Folder]
            let interval: Int
            enum CodingKeys: String, CodingKey { case rows = "TypeOptions", paths = "PathInfos", interval = "AutomaticRefreshIntervalDays" }
            func row(_ type: String) -> Row? { rows?.first { $0.type == type } }
        }
        struct Change: Decodable {
            let id: String
            let options: Options
            enum CodingKeys: String, CodingKey { case id = "Id", options = "LibraryOptions" }
        }
        struct Library: Decodable, Equatable {
            let id: String
            let locations: [String]
            let options: Options
            enum CodingKeys: String, CodingKey { case id = "ItemId", locations = "Locations", options = "LibraryOptions" }
        }
        struct State: Decodable {
            let events: [String]
            let posts: [Change]
            let rejected: [String]
            let otherWrites: [Receipt.Write]
            let libraries: [Library]
        }
        func request(_ action: String) async throws -> Data {
            let route = fixture.appendingPathComponent("library-\(scope.lowercased())-backdrops-fixture/\(action)")
            let (data, response) = try await URLSession.shared.data(from: route)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> State {
            try JSONDecoder().decode(State.self, from: try await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["Manage Libraries"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Manage Libraries"].waitForExistence(timeout: 10))
        tap(app.buttons.containing(.staticText, identifier: television ? "Fixture Series" : "Fixture Movies").firstMatch, in: app)
        tap(app.buttons["admin.library.artworkFetchers"].firstMatch, in: app)
        let entry = app.buttons[group].firstMatch
        if television {
            XCTAssertTrue(app.navigationBars["Series Artwork Downloaders"].waitForExistence(timeout: 10))
            XCTAssertTrue(entry.waitForExistence(timeout: 10))
            let picker = app.segmentedControls["admin.library.artworkFetchers.scope"]
            let episodeOffer = emby ? "Image Capture" : "Screen Grabber"
            tap(picker.buttons["Episode"], in: app)
            XCTAssertTrue(app.navigationBars["Episode Artwork Downloaders"].waitForExistence(timeout: 10))
            XCTAssertTrue(app.switches["admin.library.artworkFetchers.\(episodeOffer)"].waitForExistence(timeout: 10))
            XCTAssertFalse(entry.exists)
            tap(picker.buttons["Season"], in: app)
            XCTAssertTrue(app.navigationBars["Season Artwork Downloaders"].waitForExistence(timeout: 10))
            let seasonOffer = emby ? "FanArt" : "TheMovieDb"
            XCTAssertTrue(app.switches["admin.library.artworkFetchers.\(seasonOffer)"].waitForExistence(timeout: 10))
            if !emby {
                XCTAssertFalse(entry.exists)
                if season {
                    let untouched = try await state()
                    XCTAssertTrue(untouched.posts.isEmpty && untouched.rejected.isEmpty && untouched.otherWrites.isEmpty)
                    XCTAssertNil(untouched.libraries.first?.options.row("Season")?.image("Backdrop"))
                    return
                }
            }
            if series {
                tap(picker.buttons["Series"], in: app)
                XCTAssertTrue(app.navigationBars["Series Artwork Downloaders"].waitForExistence(timeout: 10))
            }
        } else {
            XCTAssertTrue(app.navigationBars["Movie Artwork Downloaders"].waitForExistence(timeout: 10))
        }
        guard entry.waitForExistence(timeout: 10) else {
            return XCTFail("\(scope) artwork should offer the separate authorized Backdrop Settings editor.")
        }
        tap(entry, in: app)
        XCTAssertTrue(app.navigationBars["Backdrop Settings"].waitForExistence(timeout: 10))
        let limit = app.textFields["\(group).limit"].firstMatch
        let width = app.textFields["\(group).minWidth"].firstMatch
        let save = app.buttons["\(group).save"].firstMatch
        let discard = app.buttons["\(group).discard"].firstMatch
        let reload = app.buttons["Reload Settings"].firstMatch
        let inherited = app.staticTexts["This library uses the server’s default backdrop settings."]
        let validation = app.staticTexts["Enter a whole number from -2147483648 to 2147483647."]
        let saved = app.staticTexts["Backdrop Settings Saved"]
        let changed = app.staticTexts["Backdrop Settings Changed on the Server"]
        XCTAssertTrue(limit.waitForExistence(timeout: 10))
        XCTAssertTrue(width.exists)
        if !emby || season {
            XCTAssertTrue(inherited.waitForExistence(timeout: 10))
            XCTAssertEqual(limit.value as? String, season ? "0" : "1")
            XCTAssertEqual(width.value as? String, "1280")
            XCTAssertFalse(limit.isEnabled || width.isEnabled || save.isEnabled)
            let defaults = try await state()
            XCTAssertNil(defaults.libraries.first?.options.row(scope)?.image("Backdrop"))
            XCTAssertTrue(defaults.posts.isEmpty)
            _ = try await request("configure")
            tap(reload, in: app)
            XCTAssertTrue(inherited.waitForNonExistence(timeout: 10))
            XCTAssertTrue(limit.waitForExistence(timeout: 10))
        }
        XCTAssertEqual(limit.value as? String, "3")
        XCTAssertEqual(width.value as? String, "720")
        let initial = try await state()
        XCTAssertTrue(initial.posts.isEmpty)

        @MainActor func enter(_ value: String, into field: XCUIElement) {
            tap(field, in: app)
            field.typeKey("a", modifierFlags: .command)
            field.typeText(value + "\n")
            XCTAssertEqual(field.value as? String, value)
        }
        enter("2147483648", into: limit)
        enter("-2147483649", into: width)
        XCTAssertTrue(validation.waitForExistence(timeout: 10))
        XCTAssertFalse(save.isEnabled)
        let invalid = try await state()
        XCTAssertEqual(invalid.events, initial.events)
        XCTAssertTrue(invalid.posts.isEmpty)
        tap(discard, in: app)
        XCTAssertEqual(limit.value as? String, "3")
        XCTAssertEqual(width.value as? String, "720")
        XCTAssertFalse(validation.exists)

        enter("-2147483648", into: limit)
        XCTAssertFalse(validation.exists)
        XCTAssertTrue(save.isEnabled)
        _ = try await request("concurrent")
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        XCTAssertEqual(limit.value as? String, "-2147483648")
        XCTAssertEqual(width.value as? String, "840")
        let first = try await state()
        XCTAssertEqual(first.events, initial.events + ["catalog", "read", "post", "read"])
        XCTAssertEqual(first.posts.count, 1)
        let captured = try XCTUnwrap(first.posts.first)
        let configured = try XCTUnwrap(captured.options.row(scope))
        XCTAssertEqual(captured.id, id)
        XCTAssertEqual(configured.images.map(\.type), ["Primary", "Backdrop", "Logo"])
        XCTAssertEqual(configured.image("Backdrop"), Options.Row.Image(type: "Backdrop", limit: -2147483648, width: 840))
        XCTAssertEqual(configured.image("Primary")?.limit, 6)
        XCTAssertEqual(configured.image("Logo"), initial.libraries.first?.options.row(scope)?.image("Logo"))
        XCTAssertEqual(configured.artwork.last, "Fresh artwork provider")
        XCTAssertEqual(configured.artworkOrder.first, "Fresh artwork priority")
        XCTAssertEqual(configured.metadata.last, "Fresh metadata provider")
        XCTAssertEqual(configured.metadataOrder.first, "Fresh metadata priority")
        for sibling in television ? [series ? "Season" : "Series", "Episode"] : ["Trailer"] {
            let original = try XCTUnwrap(initial.libraries.first?.options.row(sibling))
            XCTAssertEqual(captured.options.row(sibling), original)
        }
        XCTAssertEqual(captured.options.paths.first?.network, "/fixtures/fresh")
        XCTAssertEqual(captured.options.interval, 17)
        XCTAssertEqual(first.libraries.last, initial.libraries.last)

        enter("0", into: width)
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        let second = try await state()
        XCTAssertEqual(second.events, first.events + ["catalog", "read", "post", "read"])
        XCTAssertEqual(second.posts.count, 2)
        let confirmed = try XCTUnwrap(second.posts.last?.options.row(scope))
        XCTAssertEqual(confirmed.image("Backdrop"), Options.Row.Image(type: "Backdrop", limit: -2147483648, width: 0))
        XCTAssertEqual(confirmed.images.filter { $0.type != "Backdrop" }, configured.images.filter { $0.type != "Backdrop" })
        XCTAssertEqual(confirmed.artworkOrder, configured.artworkOrder)
        XCTAssertEqual(confirmed.metadataOrder, configured.metadataOrder)

        enter("960", into: width)
        _ = try await request("stale")
        tap(save, in: app)
        XCTAssertTrue(changed.waitForExistence(timeout: 10))
        let stale = try await state()
        XCTAssertEqual(stale.events, second.events + ["catalog", "read"])
        XCTAssertEqual(stale.posts.count, 2)

        tap(reload, in: app)
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: width)
        await fulfillment(of: [ready], timeout: 10)
        XCTAssertEqual(width.value as? String, "640")
        enter("-1", into: width)
        let beforeDenial = try await state()
        _ = try await request("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(width.exists)
        let denied = try await state()
        XCTAssertEqual(denied.events, beforeDenial.events)
        XCTAssertEqual(denied.posts.count, 2)
        XCTAssertTrue(denied.rejected.isEmpty && denied.otherWrites.isEmpty)
    }

    @MainActor
    func testChildArtworkDownloadersKeepMixedEditsInTheirSelectedScope() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let raw = environment["MOONFIN_ADMIN_LIBRARY_CHILD_ARTWORK_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Season and Episode artwork fixture.")
        }
        let emby = environment["MOONFIN_ADMIN_LIBRARY_CHILD_ARTWORK_PROVIDER"] == "emby"
        let tmdb = "TheMovieDb"
        let tvdb = "TheTVDB"
        let omdb = "The Open Movie Database"
        let first = emby ? tvdb : tmdb
        let moved = emby ? tmdb : omdb
        let group = "admin.library.artworkFetchers"

        struct Options: Decodable, Equatable {
            struct Row: Decodable, Equatable {
                struct ImageOption: Decodable, Equatable {
                    let type: String
                    let limit: Int
                    let width: Int?
                    enum CodingKeys: String, CodingKey { case type = "Type", limit = "Limit", width = "MinWidth" }
                }
                let type: String
                let enabled: [String]
                let priority: [String?]
                let metadata: [String]
                let metadataPriority: [String?]
                let images: [ImageOption]
                enum CodingKeys: String, CodingKey {
                    case type = "Type", enabled = "ImageFetchers", priority = "ImageFetcherOrder"
                    case metadata = "MetadataFetchers", metadataPriority = "MetadataFetcherOrder", images = "ImageOptions"
                }
            }
            struct Folder: Decodable, Equatable {
                let path: String
                let network: String?
                enum CodingKeys: String, CodingKey { case path = "Path", network = "NetworkPath" }
            }
            let rows: [Row]?
            let paths: [Folder]
            let interval: Int
            enum CodingKeys: String, CodingKey { case rows = "TypeOptions", paths = "PathInfos", interval = "AutomaticRefreshIntervalDays" }
            func row(_ type: String) -> Row? { rows?.first { $0.type == type } }
        }
        struct Change: Decodable {
            let id: String
            let options: Options
            enum CodingKeys: String, CodingKey { case id = "Id", options = "LibraryOptions" }
        }
        struct Library: Decodable, Equatable {
            let id: String
            let locations: [String]
            let options: Options
            enum CodingKeys: String, CodingKey { case id = "ItemId", locations = "Locations", options = "LibraryOptions" }
        }
        struct State: Decodable {
            let events: [String]
            let posts: [Change]
            let rejected: [String]
            let otherWrites: [Receipt.Write]
            let libraries: [Library]
        }
        func request(_ action: String) async throws -> Data {
            let route = fixture.appendingPathComponent("library-child-artwork-fixture/\(action)")
            let (data, response) = try await URLSession.shared.data(from: route)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> State {
            try JSONDecoder().decode(State.self, from: try await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["Manage Libraries"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Manage Libraries"].waitForExistence(timeout: 10))
        tap(app.buttons.containing(.staticText, identifier: "Fixture Series").firstMatch, in: app)
        tap(app.buttons[group].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Series Artwork Downloaders"].waitForExistence(timeout: 10))
        let picker = app.segmentedControls["\(group).scope"]
        guard picker.waitForExistence(timeout: 10) else {
            return XCTFail("The Series artwork editor should offer the separately advertised Season and Episode scopes.")
        }
        let season = picker.buttons["Season"]
        let episode = picker.buttons["Episode"]
        XCTAssertTrue(picker.buttons["Series"].exists)
        let mainSwitch = app.switches["\(group).\(first)"].firstMatch
        let movedSwitch = app.switches["\(group).\(moved)"].firstMatch
        let up = app.buttons["\(group).\(moved).moveUp"].firstMatch
        let down = app.buttons["\(group).\(moved).moveDown"].firstMatch
        let save = app.buttons["\(group).save"].firstMatch
        let discard = app.buttons["\(group).discard"].firstMatch
        let reload = app.buttons["Reload Settings"].firstMatch
        let inherited = app.staticTexts["This library uses the server’s default artwork downloaders."]

        tap(season, in: app)
        XCTAssertTrue(app.navigationBars["Season Artwork Downloaders"].waitForExistence(timeout: 10))
        XCTAssertTrue(mainSwitch.waitForExistence(timeout: 10))
        let episodeOnly = app.switches["\(group).\(emby ? "Image Capture" : "Screen Grabber")"].firstMatch
        XCTAssertFalse(episodeOnly.exists)
        XCTAssertEqual(app.switches["\(group).FanArt"].exists, emby)
        if !emby {
            XCTAssertTrue(inherited.waitForExistence(timeout: 10))
            XCTAssertFalse(mainSwitch.isEnabled || save.isEnabled)
            let defaults = try await state()
            XCTAssertNil(defaults.libraries.first?.options.row("Season"))
            XCTAssertTrue(defaults.posts.isEmpty)
            _ = try await request("configure")
            tap(reload, in: app)
            XCTAssertTrue(inherited.waitForNonExistence(timeout: 10))
            XCTAssertTrue(mainSwitch.waitForExistence(timeout: 10))
            XCTAssertEqual(app.switches.matching(NSPredicate(format: "identifier BEGINSWITH %@", "\(group)."))
                .allElementsBoundByIndex.map(\.identifier), ["\(group).\(tmdb)"])
            XCTAssertFalse(app.buttons["\(group).\(tmdb).moveDown"].exists)
        }
        XCTAssertEqual(mainSwitch.value as? String, "1")
        let initial = try await state()
        XCTAssertTrue(initial.posts.isEmpty)

        @MainActor func setSwitch(_ control: XCUIElement, enabled: Bool) async throws {
            let target = enabled ? "1" : "0"
            if control.value as? String == target { return }
            let width = control.frame.width
            let hasPriority = app.buttons["\(control.identifier).moveDown"].exists
            let inset = hasPriority ? 48.0 : 22.0
            control.coordinate(withNormalizedOffset: CGVector(dx: width > 100 ? (width - inset) / width : 0.5, dy: 0.5)).tap()
            for _ in 0..<20 {
                if control.value as? String == target { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTAssertEqual(control.value as? String, target)
        }
        try await setSwitch(mainSwitch, enabled: false)
        XCTAssertFalse(picker.isEnabled)
        tap(discard, in: app)
        XCTAssertTrue(picker.isEnabled)
        XCTAssertEqual(mainSwitch.value as? String, "1")
        let discarded = try await state()
        XCTAssertEqual(discarded.events, initial.events)
        XCTAssertTrue(discarded.posts.isEmpty)

        try await setSwitch(mainSwitch, enabled: false)
        _ = try await request("concurrent")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Season Artwork Downloaders Saved"].waitForExistence(timeout: 10))
        let firstSave = try await state()
        XCTAssertEqual(firstSave.events, initial.events + ["catalog", "read", "post Season", "read"])
        XCTAssertEqual(firstSave.posts.count, 1)
        let seasonSave = try XCTUnwrap(firstSave.posts.first)
        let seasonRow = try XCTUnwrap(seasonSave.options.row("Season"))
        XCTAssertEqual(seasonSave.id, "fixture+series")
        XCTAssertEqual(seasonSave.options.rows?.map(\.type), ["Series", "Season", "Episode"])
        XCTAssertEqual(seasonRow.enabled, ["Retired Season Artwork"])
        XCTAssertEqual(seasonRow.priority, ["", first, nil, "Retired Season Artwork"])
        XCTAssertEqual(seasonRow.metadataPriority, ["", "Fresh Season Metadata", nil])
        XCTAssertEqual(seasonSave.options.row("Series")?.images.first?.limit, 9)
        XCTAssertEqual(seasonSave.options.row("Episode")?.images.first?.width, 360)
        XCTAssertEqual(seasonSave.options.paths.first?.network, "/fixtures/fresh")
        XCTAssertEqual(seasonSave.options.interval, 17)
        XCTAssertEqual(firstSave.libraries.last, initial.libraries.last)

        tap(episode, in: app)
        XCTAssertTrue(app.navigationBars["Episode Artwork Downloaders"].waitForExistence(timeout: 10))
        XCTAssertTrue(up.waitForExistence(timeout: 10))
        XCTAssertTrue(episodeOnly.exists)
        XCTAssertFalse(app.switches["\(group).FanArt"].exists)
        XCTAssertEqual(mainSwitch.value as? String, "1")
        XCTAssertEqual(movedSwitch.value as? String, "0")
        let episodeLoaded = try await state()
        XCTAssertEqual(episodeLoaded.events, firstSave.events + ["read", "catalog"])
        tap(up, in: app)
        XCTAssertFalse(picker.isEnabled)
        try await setSwitch(movedSwitch, enabled: true)
        XCTAssertFalse(picker.isEnabled)
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Episode Artwork Downloaders Saved"].waitForExistence(timeout: 10))
        let second = try await state()
        XCTAssertEqual(second.events, episodeLoaded.events + ["catalog", "read", "post Episode", "read"])
        XCTAssertEqual(second.posts.count, 2)
        let episodeSave = try XCTUnwrap(second.posts.last)
        let episodeRow = try XCTUnwrap(episodeSave.options.row("Episode"))
        XCTAssertEqual(episodeSave.id, seasonSave.id)
        XCTAssertEqual(episodeRow.enabled, ["Retired Episode Artwork", first, moved])
        let priority: [String?] = emby ? ["", tmdb, nil, "Retired Episode Artwork", tvdb, omdb, "Image Capture"]
            : ["", omdb, nil, "Retired Episode Artwork", tmdb, "Embedded Image Extractor", "Screen Grabber"]
        XCTAssertEqual(episodeRow.priority, priority)
        XCTAssertEqual(episodeRow.images, seasonSave.options.row("Episode")?.images)
        XCTAssertEqual(episodeRow.metadataPriority, seasonSave.options.row("Episode")?.metadataPriority)
        XCTAssertEqual(episodeSave.options.row("Series"), seasonSave.options.row("Series"))
        XCTAssertEqual(episodeSave.options.row("Season"), seasonRow)

        tap(down, in: app)
        _ = try await request("stale")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Episode Artwork Downloaders Changed on the Server"].waitForExistence(timeout: 10))
        let stale = try await state()
        XCTAssertEqual(stale.events, second.events + ["catalog", "read"])
        XCTAssertEqual(stale.posts.count, 2)

        tap(reload, in: app)
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: season)
        await fulfillment(of: [ready], timeout: 10)
        tap(season, in: app)
        XCTAssertTrue(app.navigationBars["Season Artwork Downloaders"].waitForExistence(timeout: 10))
        XCTAssertTrue(mainSwitch.waitForExistence(timeout: 10))
        XCTAssertEqual(mainSwitch.value as? String, "0")
        try await setSwitch(mainSwitch, enabled: true)
        let beforeDenial = try await state()
        _ = try await request("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(picker.exists)
        let denied = try await state()
        XCTAssertEqual(denied.events, beforeDenial.events)
        XCTAssertEqual(denied.posts.count, 2)
        XCTAssertTrue(denied.rejected.isEmpty && denied.otherWrites.isEmpty)
    }

    @MainActor
    func testSeriesArtworkDownloadersUseOnlyTheSeriesCatalogAndStoredRow() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let raw = environment["MOONFIN_ADMIN_LIBRARY_SERIES_ARTWORK_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Series artwork downloader fixture.")
        }
        let emby = environment["MOONFIN_ADMIN_LIBRARY_SERIES_ARTWORK_PROVIDER"] == "emby"
        let tmdb = "TheMovieDb"
        let tvdb = "TheTVDB"
        let omdb = "The Open Movie Database"
        let first = emby ? tvdb : tmdb
        let retired = "Retired Series Artwork Downloader"
        let group = "admin.library.artworkFetchers"

        struct Options: Decodable, Equatable {
            struct Row: Decodable, Equatable {
                struct ImageOption: Decodable, Equatable {
                    let type: String
                    let limit: Int
                    let width: Int?
                    enum CodingKeys: String, CodingKey { case type = "Type", limit = "Limit", width = "MinWidth" }
                }
                let type: String
                let enabled: [String]
                let order: [String?]
                let metadata: [String]
                let metadataOrder: [String?]
                let imageOptions: [ImageOption]
                enum CodingKeys: String, CodingKey {
                    case type = "Type", enabled = "ImageFetchers", order = "ImageFetcherOrder"
                    case metadata = "MetadataFetchers", metadataOrder = "MetadataFetcherOrder", imageOptions = "ImageOptions"
                }
            }
            struct Folder: Decodable, Equatable {
                let path: String
                let network: String?
                enum CodingKeys: String, CodingKey { case path = "Path", network = "NetworkPath" }
            }
            let rows: [Row]?
            let paths: [Folder]
            let interval: Int
            enum CodingKeys: String, CodingKey { case rows = "TypeOptions", paths = "PathInfos", interval = "AutomaticRefreshIntervalDays" }
            func row(_ type: String) -> Row? { rows?.first { $0.type == type } }
        }
        struct Change: Decodable {
            let id: String
            let options: Options
            enum CodingKeys: String, CodingKey { case id = "Id", options = "LibraryOptions" }
        }
        struct Library: Decodable, Equatable {
            let id: String
            let locations: [String]
            let options: Options
            enum CodingKeys: String, CodingKey { case id = "ItemId", locations = "Locations", options = "LibraryOptions" }
        }
        struct ReceiptState: Decodable {
            let events: [String]
            let posts: [Change]
            let rejected: [String]
            let otherWrites: [Receipt.Write]
            let libraries: [Library]
        }
        func request(_ action: String) async throws -> Data {
            let route = fixture.appendingPathComponent("library-series-artwork-fixture/\(action)")
            let (data, response) = try await URLSession.shared.data(from: route)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> ReceiptState {
            try JSONDecoder().decode(ReceiptState.self, from: try await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["Manage Libraries"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Manage Libraries"].waitForExistence(timeout: 10))
        tap(app.buttons.containing(.staticText, identifier: "Fixture Series").firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Fixture Series"].waitForExistence(timeout: 10))
        let entry = app.buttons[group].firstMatch
        guard entry.waitForExistence(timeout: 10) else {
            return XCTFail("A managed TV Shows library should expose its separate Series artwork downloaders.")
        }
        XCTAssertTrue(app.buttons["admin.library.metadataFetchers"].exists)
        tap(entry, in: app)
        XCTAssertTrue(app.navigationBars["Series Artwork Downloaders"].waitForExistence(timeout: 10))
        let toggle = app.switches["\(group).\(first)"].firstMatch
        let fanArtToggle = app.switches["\(group).FanArt"].firstMatch
        let up = app.buttons["\(group).FanArt.moveUp"].firstMatch
        let down = app.buttons["\(group).FanArt.moveDown"].firstMatch
        let save = app.buttons["\(group).save"].firstMatch
        let discard = app.buttons["\(group).discard"].firstMatch
        let reload = app.buttons["Reload Settings"].firstMatch
        let inherited = app.staticTexts["This library uses the server’s default artwork downloaders."]
        let saved = app.staticTexts["Series Artwork Downloaders Saved"]
        let changed = app.staticTexts["Series Artwork Downloaders Changed on the Server"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        XCTAssertTrue(app.segmentedControls["\(group).scope"].buttons["Series"].exists)
        XCTAssertFalse(app.switches["\(group).\(emby ? "Image Capture" : "Screen Grabber")"].exists)
        if !emby {
            XCTAssertTrue(inherited.waitForExistence(timeout: 10))
            XCTAssertEqual(toggle.value as? String, "1")
            XCTAssertFalse(toggle.isEnabled || save.isEnabled)
            let defaults = try await state()
            XCTAssertNil(defaults.libraries.first?.options.row("Series"))
            XCTAssertTrue(defaults.posts.isEmpty)
            _ = try await request("configure")
            tap(reload, in: app)
            XCTAssertTrue(inherited.waitForNonExistence(timeout: 10))
            XCTAssertTrue(toggle.waitForExistence(timeout: 10))
            let switches = app.switches.matching(NSPredicate(format: "identifier BEGINSWITH %@", "\(group)."))
            XCTAssertEqual(switches.allElementsBoundByIndex.map(\.identifier), ["\(group).\(tmdb)"])
            XCTAssertFalse(app.buttons["\(group).\(tmdb).moveUp"].exists || app.buttons["\(group).\(tmdb).moveDown"].exists)
        }
        XCTAssertEqual(toggle.value as? String, "1")
        let initial = try await state()
        XCTAssertEqual(initial.events, emby ? ["read", "catalog"] : ["read", "catalog", "read", "catalog"])
        XCTAssertTrue(initial.posts.isEmpty)

        @MainActor func setFirst(_ enabled: Bool) async throws {
            let target = enabled ? "1" : "0"
            if toggle.value as? String == target { return }
            let inset = emby ? 48.0 : 22.0
            let width = toggle.frame.width
            toggle.coordinate(withNormalizedOffset: CGVector(dx: width > 100 ? (width - inset) / width : 0.5, dy: 0.5)).tap()
            for _ in 0..<20 {
                if toggle.value as? String == target { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTAssertEqual(toggle.value as? String, target)
        }
        try await setFirst(false)
        XCTAssertTrue(save.isEnabled)
        tap(discard, in: app)
        XCTAssertEqual(toggle.value as? String, "1")
        XCTAssertFalse(save.isEnabled)
        let discarded = try await state()
        XCTAssertEqual(discarded.events, initial.events)

        try await setFirst(false)
        _ = try await request("concurrent")
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        let firstSave = try await state()
        XCTAssertEqual(firstSave.events, initial.events + ["catalog", "read", "post", "read"])
        XCTAssertEqual(firstSave.posts.count, 1)
        let captured = try XCTUnwrap(firstSave.posts.first)
        let series = try XCTUnwrap(captured.options.row("Series"))
        XCTAssertEqual(captured.id, "fixture+series")
        XCTAssertEqual(captured.options.rows?.map(\.type), ["Season", "Series", "Episode"])
        XCTAssertEqual(series.enabled, [retired])
        XCTAssertEqual(series.order, ["", first, nil, retired])
        XCTAssertEqual(series.metadata, [tmdb, "Fresh Series metadata downloader"])
        XCTAssertEqual(series.metadataOrder, ["", omdb, nil, "Fresh Series metadata downloader"])
        XCTAssertEqual(series.imageOptions, [Options.Row.ImageOption(type: "Primary", limit: 8, width: 220)])
        XCTAssertEqual(captured.options.row("Season")?.imageOptions.first?.type, "Backdrop")
        XCTAssertEqual(captured.options.row("Episode"), initial.libraries.first?.options.row("Episode"))
        XCTAssertEqual(captured.options.paths.first?.network, "/fixtures/fresh")
        XCTAssertEqual(captured.options.interval, 17)
        XCTAssertEqual(firstSave.libraries.last, initial.libraries.last)

        if emby {
            XCTAssertTrue(up.waitForExistence(timeout: 10))
            XCTAssertEqual(fanArtToggle.value as? String, "0")
            tap(up, in: app)
            XCTAssertFalse(up.isEnabled)
            XCTAssertEqual(fanArtToggle.value as? String, "0")
        } else {
            try await setFirst(true)
        }
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        let second = try await state()
        XCTAssertEqual(second.events, firstSave.events + ["catalog", "read", "post", "read"])
        XCTAssertEqual(second.posts.count, 2)
        let final = try XCTUnwrap(second.posts.last?.options.row("Series"))
        XCTAssertEqual(final.enabled, emby ? [retired] : [retired, tmdb])
        XCTAssertEqual(final.order, emby ? ["", "FanArt", nil, retired, tvdb, tmdb, omdb] : series.order)
        XCTAssertEqual(final.metadata, series.metadata)
        XCTAssertEqual(final.metadataOrder, series.metadataOrder)
        XCTAssertEqual(final.imageOptions, series.imageOptions)
        XCTAssertEqual(second.posts.last?.options.row("Season"), captured.options.row("Season"))
        XCTAssertEqual(second.posts.last?.options.row("Episode"), captured.options.row("Episode"))

        if emby { tap(down, in: app) } else { try await setFirst(false) }
        _ = try await request("stale")
        tap(save, in: app)
        XCTAssertTrue(changed.waitForExistence(timeout: 10))
        let stale = try await state()
        XCTAssertEqual(stale.events, second.events + ["catalog", "read"])
        XCTAssertEqual(stale.posts.count, 2)

        tap(reload, in: app)
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: emby ? down : toggle)
        await fulfillment(of: [ready], timeout: 10)
        if emby { tap(down, in: app) } else { try await setFirst(false) }
        let beforeDenial = try await state()
        _ = try await request("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(toggle.exists)
        let denied = try await state()
        XCTAssertEqual(denied.events, beforeDenial.events)
        XCTAssertEqual(denied.posts.count, 2)
        XCTAssertTrue(denied.rejected.isEmpty && denied.otherWrites.isEmpty)
    }

    @MainActor
    func testMovieArtworkOrderPreservesEnablementAndIndependentMetadata() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let raw = environment["MOONFIN_ADMIN_LIBRARY_MOVIE_ARTWORK_ORDER_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Movie artwork priority fixture.")
        }
        let emby = environment["MOONFIN_ADMIN_LIBRARY_MOVIE_ARTWORK_ORDER_PROVIDER"] == "emby"
        let tmdb = "TheMovieDb"
        let omdb = "The Open Movie Database"
        let tvdb = "TheTVDB"
        let moved = emby ? tvdb : omdb
        let retired = "Retired Movie Artwork Downloader"

        struct Options: Decodable, Equatable {
            struct Row: Decodable, Equatable {
                let type: String
                let enabled: [String]
                let order: [String?]
                let metadata: [String]
                let metadataOrder: [String?]
                let imageOptions: [ImageOption]
                struct ImageOption: Decodable, Equatable {
                    let type: String
                    let limit: Int
                    let width: Int
                    enum CodingKeys: String, CodingKey { case type = "Type", limit = "Limit", width = "MinWidth" }
                }
                enum CodingKeys: String, CodingKey {
                    case type = "Type", enabled = "ImageFetchers", order = "ImageFetcherOrder"
                    case metadata = "MetadataFetchers", metadataOrder = "MetadataFetcherOrder", imageOptions = "ImageOptions"
                }
            }
            struct Folder: Decodable, Equatable {
                let path: String
                let network: String?
                enum CodingKeys: String, CodingKey { case path = "Path", network = "NetworkPath" }
            }
            let rows: [Row]?
            let paths: [Folder]
            let interval: Int
            enum CodingKeys: String, CodingKey { case rows = "TypeOptions", paths = "PathInfos", interval = "AutomaticRefreshIntervalDays" }
            func row(_ type: String) -> Row? { rows?.first { $0.type == type } }
        }
        struct Change: Decodable {
            let id: String
            let options: Options
            enum CodingKeys: String, CodingKey { case id = "Id", options = "LibraryOptions" }
        }
        struct Library: Decodable, Equatable {
            let id: String
            let locations: [String]
            let options: Options
            enum CodingKeys: String, CodingKey { case id = "ItemId", locations = "Locations", options = "LibraryOptions" }
        }
        struct State: Decodable {
            let events: [String]
            let posts: [Change]
            let rejected: [String]
            let otherWrites: [Receipt.Write]
            let libraries: [Library]
        }
        func request(_ action: String) async throws -> Data {
            let route = fixture.appendingPathComponent("library-movie-artwork-order-fixture/\(action)")
            let (data, response) = try await URLSession.shared.data(from: route)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> State {
            try JSONDecoder().decode(State.self, from: try await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["Manage Libraries"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Manage Libraries"].waitForExistence(timeout: 10))
        tap(app.buttons.containing(.staticText, identifier: "Fixture Movies").firstMatch, in: app)
        tap(app.buttons["admin.library.artworkFetchers"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Movie Artwork Downloaders"].waitForExistence(timeout: 10))
        let up = app.buttons["admin.library.artworkFetchers.\(moved).moveUp"].firstMatch
        guard up.waitForExistence(timeout: 10) else {
            return XCTFail("Movie artwork downloaders with an explicit unambiguous priority should have Move Up and Move Down.")
        }
        let down = app.buttons["admin.library.artworkFetchers.\(moved).moveDown"].firstMatch
        let toggle = app.switches["admin.library.artworkFetchers.\(moved)"].firstMatch
        let save = app.buttons["admin.library.artworkFetchers.save"].firstMatch
        let discard = app.buttons["admin.library.artworkFetchers.discard"].firstMatch
        let reload = app.buttons["Reload Settings"].firstMatch
        let saved = app.staticTexts["Movie Artwork Downloaders Saved"]
        let changed = app.staticTexts["Movie Artwork Downloaders Changed on the Server"]
        XCTAssertEqual(toggle.value as? String, "0")
        XCTAssertTrue(up.isEnabled)
        XCTAssertFalse(save.isEnabled)
        let initial = try await state()
        XCTAssertEqual(initial.events, ["read", "catalog"])
        let primary = try XCTUnwrap(initial.libraries.first?.options.row("Movie"))
        XCTAssertEqual(primary.order, emby ? [] : ["", retired, tmdb, nil, retired])
        XCTAssertTrue(initial.posts.isEmpty)

        tap(up, in: app)
        XCTAssertFalse(up.isEnabled)
        XCTAssertTrue(save.isEnabled)
        XCTAssertEqual(toggle.value as? String, "0")
        tap(discard, in: app)
        XCTAssertTrue(up.isEnabled)
        XCTAssertFalse(save.isEnabled)
        let discarded = try await state()
        XCTAssertEqual(discarded.events, initial.events)
        XCTAssertTrue(discarded.posts.isEmpty)

        tap(up, in: app)
        _ = try await request("concurrent")
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        let first = try await state()
        XCTAssertEqual(first.events, initial.events + ["catalog", "read", "post", "read"])
        XCTAssertEqual(first.posts.count, 1)
        let captured = try XCTUnwrap(first.posts.first)
        let movie = try XCTUnwrap(captured.options.row("Movie"))
        XCTAssertEqual(captured.id, "fixture+movies")
        let order: [String?] = emby ? [tvdb, tmdb, "FanArt", omdb, "Image Capture"]
            : ["", retired, omdb, nil, retired, tmdb, "Embedded Image Extractor", "Screen Grabber"]
        XCTAssertEqual(movie.order, order)
        XCTAssertEqual(movie.enabled, [retired, tmdb, "Fresh unknown artwork downloader"])
        XCTAssertEqual(movie.metadata, [omdb, "Fresh metadata downloader"])
        XCTAssertEqual(movie.metadataOrder, ["", omdb, "Fresh metadata downloader", nil, tmdb])
        XCTAssertEqual(movie.imageOptions, [Options.Row.ImageOption(type: "Primary", limit: 8, width: 300)])
        XCTAssertEqual(captured.options.paths.first?.network, "/fixtures/fresh")
        XCTAssertEqual(first.libraries.first?.locations, ["/fixture-media/Original", "/new/artwork-order"])
        XCTAssertEqual(captured.options.interval, 17)
        XCTAssertEqual(captured.options.row("Trailer"), initial.libraries.first?.options.row("Trailer"))
        XCTAssertEqual(first.libraries.last, initial.libraries.last)
        XCTAssertEqual(toggle.value as? String, "0")

        tap(down, in: app)
        _ = try await request("stale")
        tap(save, in: app)
        XCTAssertTrue(changed.waitForExistence(timeout: 10))
        let stale = try await state()
        XCTAssertEqual(stale.events, first.events + ["catalog", "read"])
        XCTAssertEqual(stale.posts.count, 1)

        tap(reload, in: app)
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: down)
        await fulfillment(of: [ready], timeout: 10)
        tap(down, in: app)
        let beforeDenial = try await state()
        _ = try await request("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(up.exists)
        let denied = try await state()
        XCTAssertEqual(denied.events, beforeDenial.events)
        XCTAssertEqual(denied.posts.count, 1)
        XCTAssertTrue(denied.rejected.isEmpty && denied.otherWrites.isEmpty)
    }

    @MainActor
    func testMovieArtworkDownloadersSaveOnlyTheAuthorizedArtworkEnablement() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let raw = environment["MOONFIN_ADMIN_LIBRARY_MOVIE_ARTWORK_PROVIDERS_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Movie artwork downloader fixture.")
        }
        let emby = environment["MOONFIN_ADMIN_LIBRARY_MOVIE_ARTWORK_PROVIDERS_PROVIDER"] == "emby"
        let tmdb = "TheMovieDb"
        let omdb = "The Open Movie Database"
        let chosen = emby ? "FanArt" : "Screen Grabber"
        let retired = "Retired Movie Artwork Downloader"

        struct Options: Decodable, Equatable {
            struct ImageOption: Decodable, Equatable {
                let type: String
                let limit: Int
                let width: Int
                enum CodingKeys: String, CodingKey { case type = "Type", limit = "Limit", width = "MinWidth" }
            }
            struct Row: Decodable, Equatable {
                let type: String
                let artwork: [String]
                let artworkOrder: [String?]
                let imageOptions: [ImageOption]
                let metadata: [String]
                let metadataOrder: [String?]
                enum CodingKeys: String, CodingKey {
                    case type = "Type", artwork = "ImageFetchers", artworkOrder = "ImageFetcherOrder"
                    case imageOptions = "ImageOptions", metadata = "MetadataFetchers", metadataOrder = "MetadataFetcherOrder"
                }
            }
            struct Path: Decodable, Equatable {
                let path: String
                let network: String?
                enum CodingKeys: String, CodingKey { case path = "Path", network = "NetworkPath" }
            }
            let rows: [Row]?
            let paths: [Path]
            let refresh: Int
            enum CodingKeys: String, CodingKey { case rows = "TypeOptions", paths = "PathInfos", refresh = "AutomaticRefreshIntervalDays" }
            func row(_ type: String) -> Row? { rows?.first { $0.type == type } }
        }
        struct Change: Decodable {
            let id: String
            let options: Options
            enum CodingKeys: String, CodingKey { case id = "Id", options = "LibraryOptions" }
        }
        struct Library: Decodable, Equatable {
            let id: String
            let locations: [String]
            let options: Options
            enum CodingKeys: String, CodingKey { case id = "ItemId", locations = "Locations", options = "LibraryOptions" }
        }
        struct State: Decodable {
            let events: [String]
            let posts: [Change]
            let rejected: [String]
            let otherWrites: [Receipt.Write]
            let libraries: [Library]
        }
        func request(_ action: String) async throws -> Data {
            let route = fixture.appendingPathComponent("library-movie-artwork-providers-fixture/\(action)")
            let (data, response) = try await URLSession.shared.data(from: route)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> State {
            try JSONDecoder().decode(State.self, from: try await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["Manage Libraries"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Manage Libraries"].waitForExistence(timeout: 10))
        tap(app.buttons.containing(.staticText, identifier: "Fixture Movies").firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Fixture Movies"].waitForExistence(timeout: 10))
        let artwork = app.buttons["admin.library.artworkFetchers"].firstMatch
        guard artwork.waitForExistence(timeout: 10) else {
            return XCTFail("The Movie library should offer a separate Artwork Downloaders destination.")
        }
        XCTAssertTrue(app.buttons["admin.library.metadataFetchers"].exists)
        tap(artwork, in: app)
        XCTAssertTrue(app.navigationBars["Movie Artwork Downloaders"].waitForExistence(timeout: 10))
        let tmdbSwitch = app.switches["admin.library.artworkFetchers.\(tmdb)"].firstMatch
        let chosenSwitch = app.switches["admin.library.artworkFetchers.\(chosen)"].firstMatch
        let save = app.buttons["admin.library.artworkFetchers.save"].firstMatch
        let discard = app.buttons["admin.library.artworkFetchers.discard"].firstMatch
        let reload = app.buttons["Reload Settings"].firstMatch
        let inherited = app.staticTexts["This library uses the server’s default artwork downloaders."]
        let saved = app.staticTexts["Movie Artwork Downloaders Saved"]
        let changed = app.staticTexts["Movie Artwork Downloaders Changed on the Server"]
        XCTAssertTrue(tmdbSwitch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.switches["admin.library.artworkFetchers.Metadata-only downloader"].exists)
        XCTAssertFalse(app.switches["admin.library.artworkFetchers.Trailer-only artwork downloader"].exists)
        if !emby {
            XCTAssertFalse(app.buttons["admin.library.artworkFetchers.\(tmdb).moveDown"].exists)
            XCTAssertTrue(inherited.waitForExistence(timeout: 10))
            XCTAssertFalse(tmdbSwitch.isEnabled || save.isEnabled)
            let defaults = try await state()
            XCTAssertNil(defaults.libraries.first?.options.row("Movie"))
            XCTAssertTrue(defaults.posts.isEmpty)
            _ = try await request("configure")
            tap(reload, in: app)
            XCTAssertTrue(inherited.waitForNonExistence(timeout: 10))
        }
        XCTAssertTrue(chosenSwitch.waitForExistence(timeout: 10))
        XCTAssertEqual(tmdbSwitch.value as? String, "1")
        XCTAssertEqual(chosenSwitch.value as? String, "0")
        let initial = try await state()
        XCTAssertTrue(initial.posts.isEmpty)
        XCTAssertEqual(initial.events, emby ? ["read", "catalog"] : ["read", "catalog", "read", "catalog"])

        @MainActor func setSwitch(_ control: XCUIElement, enabled: Bool) async throws {
            let target = enabled ? "1" : "0"
            if control.value as? String == target { return }
            let width = control.frame.width
            let hasPriorityControls = app.buttons["\(control.identifier).moveDown"].exists
            let inset = hasPriorityControls ? 48.0 : 22.0
            control.coordinate(withNormalizedOffset: CGVector(dx: width > 100 ? (width - inset) / width : 0.5, dy: 0.5)).tap()
            for _ in 0..<20 {
                if control.value as? String == target { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTAssertEqual(control.value as? String, target)
        }
        try await setSwitch(tmdbSwitch, enabled: false)
        XCTAssertTrue(save.isEnabled)
        tap(discard, in: app)
        XCTAssertEqual(tmdbSwitch.value as? String, "1")
        XCTAssertFalse(save.isEnabled)
        let discarded = try await state()
        XCTAssertEqual(discarded.events, initial.events)

        try await setSwitch(tmdbSwitch, enabled: false)
        _ = try await request("concurrent")
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        let first = try await state()
        XCTAssertEqual(first.events, initial.events + ["catalog", "read", "post", "read"])
        XCTAssertEqual(first.posts.count, 1)
        let captured = try XCTUnwrap(first.posts.first)
        let movie = try XCTUnwrap(captured.options.row("Movie"))
        XCTAssertEqual(captured.id, "fixture+movies")
        XCTAssertEqual(movie.artwork, [retired])
        XCTAssertEqual(movie.artworkOrder, [tmdb, chosen, "New artwork priority", nil, retired])
        XCTAssertEqual(movie.metadata, [omdb, "New metadata downloader"])
        XCTAssertEqual(movie.metadataOrder, ["", omdb, "New metadata downloader", nil, tmdb])
        XCTAssertEqual(movie.imageOptions.first?.limit, 7)
        XCTAssertEqual(movie.imageOptions.first?.width, 200)
        XCTAssertEqual(captured.options.paths.first?.network, "/fixtures/fresh")
        XCTAssertEqual(captured.options.refresh, 17)
        XCTAssertEqual(captured.options.row("Trailer"), initial.libraries.first?.options.row("Trailer"))
        XCTAssertEqual(first.libraries.last, initial.libraries.last)

        try await setSwitch(chosenSwitch, enabled: true)
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        let second = try await state()
        XCTAssertEqual(second.events, first.events + ["catalog", "read", "post", "read"])
        XCTAssertEqual(second.posts.count, 2)
        let secondMovie = try XCTUnwrap(second.posts.last?.options.row("Movie"))
        XCTAssertEqual(secondMovie.artwork, [retired, chosen])
        XCTAssertEqual(secondMovie.artworkOrder, movie.artworkOrder)
        XCTAssertEqual(secondMovie.metadata, movie.metadata)
        XCTAssertEqual(secondMovie.metadataOrder, movie.metadataOrder)
        XCTAssertEqual(secondMovie.imageOptions, movie.imageOptions)

        try await setSwitch(tmdbSwitch, enabled: true)
        _ = try await request("stale")
        tap(save, in: app)
        XCTAssertTrue(changed.waitForExistence(timeout: 10))
        let stale = try await state()
        XCTAssertEqual(stale.events, second.events + ["catalog", "read"])
        XCTAssertEqual(stale.posts.count, 2)

        tap(reload, in: app)
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: tmdbSwitch)
        await fulfillment(of: [ready], timeout: 10)
        try await setSwitch(tmdbSwitch, enabled: true)
        let beforeDenial = try await state()
        _ = try await request("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(tmdbSwitch.exists)
        let denied = try await state()
        XCTAssertEqual(denied.events, beforeDenial.events)
        XCTAssertEqual(denied.posts.count, 2)
        XCTAssertTrue(denied.rejected.isEmpty && denied.otherWrites.isEmpty)
    }

    @MainActor
    func testSeasonAndEpisodeMetadataDownloadersKeepDraftsInTheirSelectedScope() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let raw = environment["MOONFIN_ADMIN_LIBRARY_TV_CHILD_PROVIDERS_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Season and Episode downloader fixture.")
        }
        let emby = environment["MOONFIN_ADMIN_LIBRARY_TV_CHILD_PROVIDERS_PROVIDER"] == "emby"
        let tmdb = "TheMovieDb"
        let omdb = "The Open Movie Database"
        let tvdb = "TheTVDB"
        let moved = emby ? tvdb : omdb

        struct Options: Decodable, Equatable {
            struct Row: Decodable, Equatable {
                let type: String
                let enabled: [String]
                let order: [String?]
                let artworkOrder: [String]
                enum CodingKeys: String, CodingKey {
                    case type = "Type", enabled = "MetadataFetchers", order = "MetadataFetcherOrder", artworkOrder = "ImageFetcherOrder"
                }
            }
            let rows: [Row]?
            enum CodingKeys: String, CodingKey { case rows = "TypeOptions" }
            func row(_ type: String) -> Row? { rows?.first { $0.type == type } }
        }
        struct Change: Decodable {
            let id: String
            let options: Options
            enum CodingKeys: String, CodingKey { case id = "Id", options = "LibraryOptions" }
        }
        struct Library: Decodable, Equatable {
            let id: String
            let locations: [String]
            let options: Options
            enum CodingKeys: String, CodingKey { case id = "ItemId", locations = "Locations", options = "LibraryOptions" }
        }
        struct State: Decodable {
            let events: [String]
            let posts: [Change]
            let rejected: [String]
            let otherWrites: [Receipt.Write]
            let libraries: [Library]
        }
        func request(_ action: String) async throws -> Data {
            let route = fixture.appendingPathComponent("library-tv-child-providers-fixture/\(action)")
            let (data, response) = try await URLSession.shared.data(from: route)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> State {
            try JSONDecoder().decode(State.self, from: try await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["Manage Libraries"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Manage Libraries"].waitForExistence(timeout: 10))
        tap(app.buttons.containing(.staticText, identifier: "Fixture Series").firstMatch, in: app)
        tap(app.buttons["admin.library.metadataFetchers"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Series Metadata Downloaders"].waitForExistence(timeout: 10))
        let picker = app.segmentedControls["admin.library.metadataFetchers.scope"]
        guard picker.waitForExistence(timeout: 10) else {
            return XCTFail("The authorized TV library should offer separate Season and Episode downloader selections.")
        }
        let season = picker.buttons["Season"]
        let episode = picker.buttons["Episode"]
        let series = picker.buttons["Series"]
        XCTAssertTrue(series.exists)
        let tmdbSwitch = app.switches["admin.library.metadataFetchers.\(tmdb)"].firstMatch
        let omdbSwitch = app.switches["admin.library.metadataFetchers.\(omdb)"].firstMatch
        let tvdbSwitch = app.switches["admin.library.metadataFetchers.\(tvdb)"].firstMatch
        let save = app.buttons["admin.library.metadataFetchers.save"].firstMatch
        let discard = app.buttons["admin.library.metadataFetchers.discard"].firstMatch
        let reload = app.buttons["Reload Settings"].firstMatch
        let up = app.buttons["admin.library.metadataFetchers.\(moved).moveUp"].firstMatch
        let down = app.buttons["admin.library.metadataFetchers.\(moved).moveDown"].firstMatch
        let inherited = app.staticTexts["This library uses the server’s default metadata downloaders."]

        tap(season, in: app)
        XCTAssertTrue(app.navigationBars["Season Metadata Downloaders"].waitForExistence(timeout: 10))
        XCTAssertTrue(tmdbSwitch.waitForExistence(timeout: 10))
        XCTAssertFalse(omdbSwitch.exists)
        XCTAssertEqual(tvdbSwitch.exists, emby)
        if !emby {
            XCTAssertTrue(inherited.waitForExistence(timeout: 10))
            XCTAssertFalse(tmdbSwitch.isEnabled || save.isEnabled || up.exists)
            let defaults = try await state()
            XCTAssertNil(defaults.libraries.first?.options.row("Season"))
            XCTAssertTrue(defaults.posts.isEmpty)
            _ = try await request("configure")
            tap(reload, in: app)
            XCTAssertTrue(inherited.waitForNonExistence(timeout: 10))
            XCTAssertTrue(tmdbSwitch.waitForExistence(timeout: 10))
            XCTAssertFalse(app.buttons["admin.library.metadataFetchers.\(tmdb).moveDown"].exists)
        }
        let initial = try await state()
        XCTAssertTrue(initial.posts.isEmpty)
        XCTAssertEqual(tmdbSwitch.value as? String, "1")

        @MainActor func setTMDb(_ enabled: Bool, arrowControls: Bool) async throws {
            let target = enabled ? "1" : "0"
            if tmdbSwitch.value as? String == target { return }
            let width = tmdbSwitch.frame.width
            let offset = arrowControls ? 48.0 : 22.0
            tmdbSwitch.coordinate(withNormalizedOffset: CGVector(dx: width > 100 ? (width - offset) / width : 0.5, dy: 0.5)).tap()
            for _ in 0..<20 {
                if tmdbSwitch.value as? String == target { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTAssertEqual(tmdbSwitch.value as? String, target)
        }
        try await setTMDb(false, arrowControls: emby)
        XCTAssertTrue(save.isEnabled)
        XCTAssertFalse(picker.isEnabled)
        tap(discard, in: app)
        XCTAssertTrue(picker.isEnabled)
        XCTAssertFalse(save.isEnabled)
        XCTAssertEqual(tmdbSwitch.value as? String, "1")
        let discarded = try await state()
        XCTAssertEqual(discarded.events, initial.events)

        try await setTMDb(false, arrowControls: emby)
        _ = try await request("concurrent")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Season Metadata Downloaders Saved"].waitForExistence(timeout: 10))
        let first = try await state()
        XCTAssertEqual(first.events, discarded.events + ["catalog", "read", "post Season", "read"])
        XCTAssertEqual(first.posts.count, 1)
        let seasonSave = try XCTUnwrap(first.posts.first)
        XCTAssertEqual(seasonSave.id, "fixture+series")
        XCTAssertEqual(seasonSave.options.rows?.map(\.type), ["Series", "Season", "Episode"])
        XCTAssertEqual(seasonSave.options.row("Season")?.enabled, ["Retired Season Downloader"])
        XCTAssertEqual(seasonSave.options.row("Season")?.order, ["", tmdb, nil, "Retired Season Downloader"])
        XCTAssertEqual(seasonSave.options.row("Series")?.artworkOrder, ["Fresh Series artwork"])
        XCTAssertEqual(seasonSave.options.row("Episode"), initial.libraries.first?.options.row("Episode"))
        XCTAssertEqual(first.libraries.last, initial.libraries.last)

        tap(episode, in: app)
        XCTAssertTrue(app.navigationBars["Episode Metadata Downloaders"].waitForExistence(timeout: 10))
        XCTAssertTrue(up.waitForExistence(timeout: 10))
        XCTAssertTrue(omdbSwitch.exists)
        XCTAssertEqual(tmdbSwitch.value as? String, "1")
        let episodeLoaded = try await state()
        XCTAssertEqual(episodeLoaded.events, first.events + ["read", "catalog"])
        tap(up, in: app)
        XCTAssertFalse(picker.isEnabled)
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Episode Metadata Downloaders Saved"].waitForExistence(timeout: 10))
        let second = try await state()
        XCTAssertEqual(second.events, episodeLoaded.events + ["catalog", "read", "post Episode", "read"])
        XCTAssertEqual(second.posts.count, 2)
        let episodeSave = try XCTUnwrap(second.posts.last)
        XCTAssertEqual(episodeSave.id, seasonSave.id)
        XCTAssertEqual(episodeSave.options.row("Episode")?.enabled, ["Retired Episode Downloader", tmdb])
        let order: [String?] = emby ? ["", tvdb, nil, "Retired Episode Downloader", tmdb, omdb]
            : ["", omdb, nil, "Retired Episode Downloader", tmdb]
        XCTAssertEqual(episodeSave.options.row("Episode")?.order, order)
        XCTAssertEqual(episodeSave.options.row("Series"), seasonSave.options.row("Series"))
        XCTAssertEqual(episodeSave.options.row("Season"), seasonSave.options.row("Season"))

        tap(down, in: app)
        _ = try await request("stale")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Episode Metadata Downloaders Changed on the Server"].waitForExistence(timeout: 10))
        let stale = try await state()
        XCTAssertEqual(stale.events, second.events + ["catalog", "read"])
        XCTAssertEqual(stale.posts.count, 2)

        tap(reload, in: app)
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: season)
        await fulfillment(of: [ready], timeout: 10)
        XCTAssertTrue(season.isEnabled)
        tap(season, in: app)
        XCTAssertTrue(app.navigationBars["Season Metadata Downloaders"].waitForExistence(timeout: 10))
        XCTAssertTrue(tmdbSwitch.waitForExistence(timeout: 10))
        XCTAssertEqual(tmdbSwitch.value as? String, "0")
        try await setTMDb(true, arrowControls: emby)
        let beforeDenial = try await state()
        _ = try await request("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(picker.exists)
        let denied = try await state()
        XCTAssertEqual(denied.events, beforeDenial.events)
        XCTAssertEqual(denied.posts.count, 2)
        XCTAssertTrue(denied.rejected.isEmpty && denied.otherWrites.isEmpty)
    }

    @MainActor
    func testSeriesMetadataDownloadersOnlyEditStoredSeriesRow() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let raw = environment["MOONFIN_ADMIN_LIBRARY_SERIES_PROVIDERS_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Series metadata downloader fixture.")
        }
        let emby = environment["MOONFIN_ADMIN_LIBRARY_SERIES_PROVIDERS_PROVIDER"] == "emby"
        let tmdb = "TheMovieDb"
        let omdb = "The Open Movie Database"
        let tvdb = "TheTVDB"
        let retired = "Historical Series Downloader"
        let moved = emby ? tvdb : omdb

        struct Settings: Decodable, Equatable {
            struct Row: Decodable, Equatable {
                let type: String
                let enabled: [String]
                let order: [String?]
                let artworkOrder: [String]
                enum CodingKeys: String, CodingKey {
                    case type = "Type", enabled = "MetadataFetchers", order = "MetadataFetcherOrder", artworkOrder = "ImageFetcherOrder"
                }
            }
            struct Path: Decodable, Equatable {
                let path: String
                let network: String?
                enum CodingKeys: String, CodingKey { case path = "Path", network = "NetworkPath" }
            }
            let rows: [Row]?
            let paths: [Path]
            let refresh: Int
            enum CodingKeys: String, CodingKey { case rows = "TypeOptions", paths = "PathInfos", refresh = "AutomaticRefreshIntervalDays" }
            func row(_ type: String) -> Row? { rows?.first { $0.type == type } }
        }
        struct Change: Decodable {
            let id: String
            let options: Settings
            enum CodingKeys: String, CodingKey { case id = "Id", options = "LibraryOptions" }
        }
        struct Library: Decodable, Equatable {
            let id: String
            let locations: [String]
            let options: Settings
            enum CodingKeys: String, CodingKey { case id = "ItemId", locations = "Locations", options = "LibraryOptions" }
        }
        struct SeriesReceipt: Decodable {
            let events: [String]
            let posts: [Change]
            let rejected: [String]
            let otherWrites: [Receipt.Write]
            let libraries: [Library]
        }
        func request(_ action: String) async throws -> Data {
            let route = fixture.appendingPathComponent("library-series-providers-fixture/\(action)")
            let (data, response) = try await URLSession.shared.data(from: route)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> SeriesReceipt {
            try JSONDecoder().decode(SeriesReceipt.self, from: try await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["Manage Libraries"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Manage Libraries"].waitForExistence(timeout: 10))
        tap(app.buttons.containing(.staticText, identifier: "Fixture Series").firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Fixture Series"].waitForExistence(timeout: 10))
        let entry = app.buttons["admin.library.metadataFetchers"].firstMatch
        guard entry.waitForExistence(timeout: 10) else {
            return XCTFail("A TV Shows library should expose its Series metadata downloaders.")
        }
        tap(entry, in: app)
        XCTAssertTrue(app.navigationBars["Series Metadata Downloaders"].waitForExistence(timeout: 10))

        let tmdbSwitch = app.switches["admin.library.metadataFetchers.\(tmdb)"].firstMatch
        let movedSwitch = app.switches["admin.library.metadataFetchers.\(moved)"].firstMatch
        let up = app.buttons["admin.library.metadataFetchers.\(moved).moveUp"].firstMatch
        let down = app.buttons["admin.library.metadataFetchers.\(moved).moveDown"].firstMatch
        let save = app.buttons["admin.library.metadataFetchers.save"].firstMatch
        let discard = app.buttons["admin.library.metadataFetchers.discard"].firstMatch
        let saved = app.staticTexts["Series Metadata Downloaders Saved"]
        let changed = app.staticTexts["Series Metadata Downloaders Changed on the Server"]

        XCTAssertTrue(tmdbSwitch.waitForExistence(timeout: 10))
        XCTAssertTrue(movedSwitch.exists)
        XCTAssertFalse(app.staticTexts["Season-only downloader"].exists || app.staticTexts["Episode-only downloader"].exists)
        var loaded = try await state()
        XCTAssertEqual(loaded.events, ["read", "catalog"])
        XCTAssertTrue(loaded.posts.isEmpty)
        if !emby {
            let inherited = app.staticTexts["This library uses the server’s default metadata downloaders."]
            XCTAssertTrue(inherited.waitForExistence(timeout: 10))
            XCTAssertFalse(tmdbSwitch.isEnabled || movedSwitch.isEnabled || save.isEnabled || up.exists)
            XCTAssertNil(loaded.libraries.first?.options.row("Series"))
            _ = try await request("configure")
            tap(app.buttons["Reload Settings"].firstMatch, in: app)
            XCTAssertTrue(inherited.waitForNonExistence(timeout: 10))
            XCTAssertTrue(up.waitForExistence(timeout: 10))
            loaded = try await state()
            XCTAssertEqual(loaded.events, ["read", "catalog", "read", "catalog"])
            XCTAssertTrue(loaded.posts.isEmpty)
        }
        XCTAssertEqual(tmdbSwitch.value as? String, "1")
        XCTAssertEqual(movedSwitch.value as? String, "0")
        XCTAssertTrue(up.isEnabled)
        XCTAssertFalse(save.isEnabled)

        @MainActor func setTMDb(_ enabled: Bool) async throws {
            let expected = enabled ? "1" : "0"
            if tmdbSwitch.value as? String == expected { return }
            let width = tmdbSwitch.frame.width
            tmdbSwitch.coordinate(withNormalizedOffset: CGVector(dx: width > 100 ? (width - 48) / width : 0.5, dy: 0.5)).tap()
            for _ in 0..<20 {
                if tmdbSwitch.value as? String == expected { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTAssertEqual(tmdbSwitch.value as? String, expected)
        }

        try await setTMDb(false)
        XCTAssertTrue(save.isEnabled)
        tap(discard, in: app)
        XCTAssertEqual(tmdbSwitch.value as? String, "1")
        XCTAssertFalse(save.isEnabled)
        let discarded = try await state()
        XCTAssertEqual(discarded.events, loaded.events)

        try await setTMDb(false)
        _ = try await request("concurrent")
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        let first = try await state()
        let captured = try XCTUnwrap(first.posts.first)
        XCTAssertEqual(first.events, discarded.events + ["catalog", "read", "post", "read"])
        XCTAssertEqual(first.posts.count, 1)
        XCTAssertEqual(captured.id, "fixture+series")
        XCTAssertEqual(captured.options.rows?.map(\.type), ["Season", "Series", "Episode"])
        XCTAssertEqual(captured.options.row("Series")?.enabled, [retired])
        XCTAssertEqual(captured.options.row("Series")?.order, ["", tmdb, nil, retired])
        XCTAssertEqual(captured.options.row("Series")?.artworkOrder, ["Fresh Series artwork"])
        XCTAssertEqual(captured.options.row("Season")?.artworkOrder, ["Fresh Season artwork"])
        XCTAssertEqual(captured.options.row("Episode"), discarded.libraries.first?.options.row("Episode"))
        XCTAssertEqual(captured.options.refresh, 17)
        XCTAssertEqual(captured.options.paths.first?.network, "/fixtures/fresh")
        XCTAssertEqual(first.libraries.first?.locations, ["/fixture-media/Original", "/new/series"])
        XCTAssertEqual(first.libraries.last, discarded.libraries.last)

        tap(up, in: app)
        XCTAssertFalse(up.isEnabled)
        XCTAssertEqual(movedSwitch.value as? String, "0")
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        let second = try await state()
        XCTAssertEqual(second.events, first.events + ["catalog", "read", "post", "read"])
        XCTAssertEqual(second.posts.count, 2)
        let expected: [String?] = emby ? ["", tvdb, nil, retired, tmdb, omdb] : ["", omdb, nil, retired, tmdb]
        XCTAssertEqual(second.posts.last?.options.row("Series")?.order, expected)
        XCTAssertEqual(second.posts.last?.options.row("Series")?.enabled, [retired])
        XCTAssertEqual(second.posts.last?.options.row("Season"), captured.options.row("Season"))
        XCTAssertEqual(second.posts.last?.options.row("Episode"), captured.options.row("Episode"))

        tap(down, in: app)
        _ = try await request("stale")
        tap(save, in: app)
        XCTAssertTrue(changed.waitForExistence(timeout: 10))
        let stale = try await state()
        XCTAssertEqual(stale.events, second.events + ["catalog", "read"])
        XCTAssertEqual(stale.posts.count, 2)

        tap(app.buttons["Reload Settings"].firstMatch, in: app)
        XCTAssertTrue(changed.waitForNonExistence(timeout: 10))
        XCTAssertTrue(up.waitForExistence(timeout: 10))
        tap(up, in: app)
        let beforeDenial = try await state()
        _ = try await request("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(up.exists)
        let denied = try await state()
        XCTAssertEqual(denied.events, beforeDenial.events)
        XCTAssertEqual(denied.posts.count, 2)
        XCTAssertTrue(denied.rejected.isEmpty && denied.otherWrites.isEmpty)
    }

    @MainActor
    func testMovieLibraryMetadataOrderPreservesOpaqueSlotsAndExplicitSave() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let raw = environment["MOONFIN_ADMIN_LIBRARY_METADATA_ORDER_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Movie downloader order fixture.")
        }
        let emby = environment["MOONFIN_ADMIN_LIBRARY_METADATA_ORDER_PROVIDER"] == "emby"
        let tmdb = "TheMovieDb"
        let omdb = "The Open Movie Database"
        let tvdb = "TheTVDB"
        let retired = "Retired Movie Provider"
        let moved = emby ? tvdb : omdb
        struct Options: Decodable, Equatable {
            struct Path: Decodable, Equatable {
                let path: String
                let network: String?
                enum CodingKeys: String, CodingKey { case path = "Path", network = "NetworkPath" }
            }
            struct Future: Decodable, Equatable { let revision: Int }
            struct TypeOptions: Decodable, Equatable {
                let type: String
                let enabled: [String]?
                let order: [String?]?
                let artworkOrder: [String]?
                enum CodingKeys: String, CodingKey {
                    case type = "Type", enabled = "MetadataFetchers", order = "MetadataFetcherOrder", artworkOrder = "ImageFetcherOrder"
                }
            }
            let paths: [Path]
            let future: Future
            let types: [TypeOptions]?
            let refresh: Int
            enum CodingKeys: String, CodingKey {
                case paths = "PathInfos", future = "FutureOptions", types = "TypeOptions", refresh = "AutomaticRefreshIntervalDays"
            }
            var movie: TypeOptions? { types?.first { $0.type == "Movie" } }
        }
        struct Change: Decodable {
            let id: String
            let options: Options
            enum CodingKeys: String, CodingKey { case id = "Id", options = "LibraryOptions" }
        }
        struct Library: Decodable, Equatable {
            let id: String
            let locations: [String]
            let options: Options
            enum CodingKeys: String, CodingKey { case id = "ItemId", locations = "Locations", options = "LibraryOptions" }
        }
        struct OrderReceipt: Decodable {
            let events: [String]
            let posts: [Change]
            let rejected: [String]
            let otherWrites: [Receipt.Write]
            let libraries: [Library]
        }
        func request(_ action: String) async throws -> Data {
            let route = fixture.appendingPathComponent("library-metadata-order-fixture/\(action)")
            let (data, response) = try await URLSession.shared.data(from: route)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> OrderReceipt {
            try JSONDecoder().decode(OrderReceipt.self, from: try await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["Manage Libraries"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Manage Libraries"].waitForExistence(timeout: 10))
        tap(app.buttons.containing(.staticText, identifier: "Fixture Movies").firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Fixture Movies"].waitForExistence(timeout: 10))
        tap(app.buttons["admin.library.metadataFetchers"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Movie Metadata Downloaders"].waitForExistence(timeout: 10))

        @MainActor func moveControl(_ provider: String, _ direction: String) -> XCUIElement {
            app.buttons["admin.library.metadataFetchers.\(provider).\(direction)"].firstMatch
        }
        let up = moveControl(moved, "moveUp")
        let down = moveControl(moved, "moveDown")
        let tmdbUp = moveControl(tmdb, "moveUp")
        let movedSwitch = app.switches["admin.library.metadataFetchers.\(moved)"].firstMatch
        let save = app.buttons["admin.library.metadataFetchers.save"].firstMatch
        let discard = app.buttons["admin.library.metadataFetchers.discard"].firstMatch
        let saved = app.staticTexts["Movie Metadata Downloaders Saved"]
        let changed = app.staticTexts["Movie Metadata Downloaders Changed on the Server"]
        guard up.waitForExistence(timeout: 10) else {
            return XCTFail("A configured Movie library should expose the advertised downloader priority controls.")
        }
        XCTAssertFalse(tmdbUp.isEnabled)
        XCTAssertTrue(up.isEnabled)
        XCTAssertEqual(movedSwitch.value as? String, "0")
        XCTAssertFalse(save.isEnabled)
        let loaded = try await state()
        let initialOrder: [String?] = emby ? [] : ["", retired, tmdb, nil, retired]
        XCTAssertEqual(loaded.libraries.first?.options.movie?.order, initialOrder)
        XCTAssertEqual(loaded.events, ["read", "catalog"])

        tap(up, in: app)
        XCTAssertFalse(up.isEnabled)
        XCTAssertTrue(down.isEnabled)
        XCTAssertLessThan(up.frame.midY, tmdbUp.frame.midY)
        XCTAssertEqual(movedSwitch.value as? String, "0", "Changing priority must preserve a disabled provider’s enablement.")
        XCTAssertTrue(save.isEnabled)
        tap(discard, in: app)
        XCTAssertTrue(up.isEnabled)
        XCTAssertFalse(tmdbUp.isEnabled)
        XCTAssertFalse(save.isEnabled)
        let discarded = try await state()
        XCTAssertEqual(discarded.events, loaded.events)
        XCTAssertTrue(discarded.posts.isEmpty)

        tap(up, in: app)
        _ = try await request("concurrent")
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        let first = try await state()
        let captured = try XCTUnwrap(first.posts.first)
        XCTAssertEqual(first.events, discarded.events + ["catalog", "read", "post", "read"])
        XCTAssertEqual(first.posts.count, 1)
        XCTAssertEqual(captured.id, "fixture+movies")
        let expected: [String?] = emby ? [tvdb, tmdb, omdb] : ["", retired, omdb, nil, retired, tmdb]
        XCTAssertEqual(captured.options.movie?.order, expected)
        XCTAssertEqual(first.libraries.first?.options.movie?.order, expected)
        XCTAssertEqual(captured.options.movie?.enabled, [retired, tmdb, "Remote-only configured downloader"])
        XCTAssertEqual(captured.options.movie?.artworkOrder, ["Fresh artwork provider", "Existing artwork provider"])
        XCTAssertEqual(captured.options.types?.first { $0.type == "Trailer" }, loaded.libraries.first?.options.types?.first { $0.type == "Trailer" })
        XCTAssertEqual(captured.options.refresh, 17)
        XCTAssertEqual(captured.options.future.revision, 2)
        XCTAssertEqual(captured.options.paths.first?.network, "/fixtures/fresh")
        XCTAssertEqual(first.libraries.first?.locations, ["/fixture-media/Original", "/new/priority"])
        XCTAssertEqual(first.libraries.last, loaded.libraries.last)
        XCTAssertFalse(up.isEnabled)
        XCTAssertEqual(movedSwitch.value as? String, "0")

        tap(down, in: app)
        _ = try await request("stale")
        tap(save, in: app)
        XCTAssertTrue(changed.waitForExistence(timeout: 10))
        let stale = try await state()
        XCTAssertEqual(stale.events, first.events + ["catalog", "read"])
        XCTAssertEqual(stale.posts.count, 1)

        tap(app.buttons["Reload Settings"].firstMatch, in: app)
        XCTAssertTrue(changed.waitForNonExistence(timeout: 10))
        let nextUp = moveControl(emby ? tmdb : omdb, "moveUp")
        XCTAssertTrue(nextUp.waitForExistence(timeout: 10))
        tap(nextUp, in: app)
        let beforeRetirement = try await state()
        _ = try await request("retire")
        tap(save, in: app)
        XCTAssertTrue(changed.waitForExistence(timeout: 10))
        let retiredState = try await state()
        XCTAssertEqual(retiredState.events, beforeRetirement.events + ["catalog"])
        XCTAssertEqual(retiredState.posts.count, 1)

        _ = try await request("restore")
        tap(app.buttons["Reload Settings"].firstMatch, in: app)
        XCTAssertTrue(changed.waitForNonExistence(timeout: 10))
        XCTAssertTrue(nextUp.waitForExistence(timeout: 10))
        tap(nextUp, in: app)
        let beforeDenial = try await state()
        _ = try await request("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(nextUp.exists)
        let denied = try await state()
        XCTAssertEqual(denied.events, beforeDenial.events)
        XCTAssertEqual(denied.posts.count, 1)
        XCTAssertEqual(denied.libraries.last, loaded.libraries.last)
        XCTAssertTrue(denied.rejected.isEmpty && denied.otherWrites.isEmpty)
    }

    @MainActor
    func testMovieLibraryMetadataFetchersSaveOnlyAdvertisedProviderChanges() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let raw = environment["MOONFIN_ADMIN_LIBRARY_METADATA_FETCHERS_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Movie metadata downloaders fixture.")
        }
        let emby = environment["MOONFIN_ADMIN_LIBRARY_METADATA_FETCHERS_PROVIDER"] == "emby"
        struct Options: Decodable, Equatable {
            struct Path: Decodable, Equatable {
                let path: String
                let network: String?
                enum CodingKeys: String, CodingKey { case path = "Path", network = "NetworkPath" }
            }
            struct Future: Decodable, Equatable { let revision: Int }
            struct TypeOptions: Decodable, Equatable {
                struct ImageOption: Decodable, Equatable {
                    let limit: Int
                    enum CodingKeys: String, CodingKey { case limit = "Limit" }
                }
                let type: String
                let enabled: [String]?
                let order: [String]?
                let imageOrder: [String]?
                let images: [ImageOption]?
                enum CodingKeys: String, CodingKey {
                    case type = "Type", enabled = "MetadataFetchers", order = "MetadataFetcherOrder"
                    case imageOrder = "ImageFetcherOrder", images = "ImageOptions"
                }
            }
            let paths: [Path]
            let future: Future
            let typeOptions: [TypeOptions]?
            let refresh: Int
            enum CodingKeys: String, CodingKey {
                case paths = "PathInfos", future = "FutureOptions", typeOptions = "TypeOptions", refresh = "AutomaticRefreshIntervalDays"
            }
            var movie: TypeOptions? { typeOptions?.first { $0.type == "Movie" } }
        }
        struct Change: Decodable {
            let id: String
            let options: Options
            enum CodingKeys: String, CodingKey { case id = "Id", options = "LibraryOptions" }
        }
        struct Library: Decodable, Equatable {
            let id: String
            let locations: [String]
            let options: Options
            enum CodingKeys: String, CodingKey { case id = "ItemId", locations = "Locations", options = "LibraryOptions" }
        }
        struct FetcherReceipt: Decodable {
            let events: [String]
            let posts: [Change]
            let rejected: [String]
            let otherWrites: [Receipt.Write]
            let libraries: [Library]
        }
        func request(_ action: String) async throws -> Data {
            let route = fixture.appendingPathComponent("library-metadata-fetchers-fixture/\(action)")
            let (data, response) = try await URLSession.shared.data(from: route)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> FetcherReceipt {
            try JSONDecoder().decode(FetcherReceipt.self, from: try await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["Manage Libraries"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Manage Libraries"].waitForExistence(timeout: 10))
        let entry = app.buttons["admin.library.metadataFetchers"].firstMatch

        tap(app.buttons.containing(.staticText, identifier: "Fixture Music").firstMatch, in: app)
        let music = app.navigationBars["Fixture Music"]
        XCTAssertTrue(music.waitForExistence(timeout: 10))
        XCTAssertFalse(entry.exists)
        tap(music.buttons["BackButton"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Manage Libraries"].waitForExistence(timeout: 10))

        tap(app.buttons.containing(.staticText, identifier: "Fixture Movies").firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Fixture Movies"].waitForExistence(timeout: 10))
        guard entry.waitForExistence(timeout: 10) else {
            return XCTFail("An existing movie library should expose its advertised metadata downloaders.")
        }
        tap(entry, in: app)
        XCTAssertTrue(app.navigationBars["Movie Metadata Downloaders"].waitForExistence(timeout: 10))

        let movieDb = app.switches["admin.library.metadataFetchers.TheMovieDb"].firstMatch
        let openDb = app.switches["admin.library.metadataFetchers.The Open Movie Database"].firstMatch
        let tvDb = app.switches["admin.library.metadataFetchers.TheTVDB"].firstMatch
        let save = app.buttons["admin.library.metadataFetchers.save"].firstMatch
        let discard = app.buttons["admin.library.metadataFetchers.discard"].firstMatch
        let saved = app.staticTexts["Movie Metadata Downloaders Saved"]
        let changed = app.staticTexts["Movie Metadata Downloaders Changed on the Server"]
        XCTAssertTrue(movieDb.waitForExistence(timeout: 10))
        XCTAssertTrue(openDb.exists)
        XCTAssertEqual(tvDb.exists, emby)
        XCTAssertEqual(movieDb.value as? String, emby ? "0" : "1")
        XCTAssertEqual(openDb.value as? String, emby ? "0" : "1")
        if emby {
            XCTAssertEqual(tvDb.value as? String, "0")
            XCTAssertLessThan(openDb.frame.midY, movieDb.frame.midY, "Preserve the known stored Movie provider order.")
        }
        XCTAssertFalse(app.staticTexts["Retired Movie Provider"].exists)
        XCTAssertFalse(app.staticTexts["Do not expose image provider"].exists)
        XCTAssertFalse(app.staticTexts["Do not expose trailer provider"].exists)
        XCTAssertFalse(save.isEnabled)
        var loaded = try await state()
        XCTAssertEqual(loaded.events, ["read", "catalog"])
        XCTAssertTrue(loaded.posts.isEmpty)
        if !emby {
            let inherited = app.staticTexts["This library uses the server’s default metadata downloaders."]
            XCTAssertTrue(inherited.waitForExistence(timeout: 10), "An inherited Movie configuration must stay read-only.")
            XCTAssertFalse(movieDb.isEnabled || openDb.isEnabled || save.isEnabled)
            XCTAssertNil(loaded.libraries.first?.options.movie)
            _ = try await request("configure")
            tap(app.buttons["Reload Settings"].firstMatch, in: app)
            XCTAssertTrue(inherited.waitForNonExistence(timeout: 10))
            XCTAssertTrue(movieDb.waitForExistence(timeout: 10))
            XCTAssertTrue(movieDb.isEnabled && openDb.isEnabled)
            loaded = try await state()
            XCTAssertEqual(loaded.events, ["read", "catalog", "read", "catalog"])
            XCTAssertTrue(loaded.posts.isEmpty)
        }

        @MainActor func set(_ toggle: XCUIElement, to enabled: Bool) async throws {
            let value = enabled ? "1" : "0"
            guard toggle.value as? String != value else { return }
            XCTAssertTrue(toggle.isEnabled && toggle.isHittable)
            let width = toggle.frame.width
            // XCTest exposes a whole SwiftUI row. Aim for the trailing switch track.
            toggle.coordinate(withNormalizedOffset: CGVector(dx: width > 100 ? (width - 48) / width : 0.5, dy: 0.5)).tap()
            for _ in 0..<20 {
                if toggle.value as? String == value { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTAssertEqual(toggle.value as? String, value)
        }

        try await set(movieDb, to: emby)
        XCTAssertTrue(save.isEnabled)
        tap(discard, in: app)
        XCTAssertEqual(movieDb.value as? String, emby ? "0" : "1")
        XCTAssertFalse(save.isEnabled)
        let discarded = try await state()
        XCTAssertEqual(discarded.events, loaded.events)
        XCTAssertTrue(discarded.posts.isEmpty)

        try await set(movieDb, to: emby)
        _ = try await request("concurrent")
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        let first = try await state()
        let captured = try XCTUnwrap(first.posts.first)
        XCTAssertEqual(first.events, discarded.events + ["catalog", "read", "post", "read"])
        XCTAssertEqual(first.posts.count, 1)
        XCTAssertEqual(captured.id, "fixture+movies")
        XCTAssertEqual(captured.options.movie?.enabled, emby ? ["Retired Movie Provider", "TheMovieDb"] : ["The Open Movie Database"])
        XCTAssertEqual(captured.options.movie?.order, loaded.libraries.first?.options.movie?.order)
        XCTAssertEqual(captured.options.movie?.imageOrder, loaded.libraries.first?.options.movie?.imageOrder)
        XCTAssertEqual(captured.options.movie?.images?.first?.limit, 4)
        XCTAssertEqual(captured.options.typeOptions?.first { $0.type == "Trailer" }, loaded.libraries.first?.options.typeOptions?.first { $0.type == "Trailer" })
        XCTAssertEqual(captured.options.refresh, 17)
        XCTAssertEqual(captured.options.future.revision, 2)
        XCTAssertEqual(captured.options.paths.first?.network, "/fixtures/fresh")
        XCTAssertEqual(first.libraries.first?.locations, ["/fixture-media/Original", "/new/metadata"])
        XCTAssertEqual(first.libraries.last, discarded.libraries.last)

        try await set(openDb, to: emby)
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        let second = try await state()
        XCTAssertEqual(second.events, first.events + ["catalog", "read", "post", "read"])
        XCTAssertEqual(second.posts.count, 2)
        let expected = emby ? ["Retired Movie Provider", "TheMovieDb", "The Open Movie Database"] : []
        XCTAssertEqual(second.posts.last?.options.movie?.enabled, expected)
        XCTAssertEqual(second.libraries.first?.options.movie?.enabled, expected)
        XCTAssertEqual(second.posts.last?.options.movie?.order, captured.options.movie?.order)

        try await set(movieDb, to: !emby)
        _ = try await request("retire")
        tap(save, in: app)
        XCTAssertTrue(changed.waitForExistence(timeout: 10))
        let stale = try await state()
        XCTAssertEqual(stale.events, second.events + ["catalog"])
        XCTAssertEqual(stale.posts.count, 2)

        tap(app.buttons["Reload Settings"].firstMatch, in: app)
        XCTAssertTrue(changed.waitForNonExistence(timeout: 10))
        XCTAssertTrue(openDb.waitForExistence(timeout: 10))
        XCTAssertFalse(movieDb.exists)

        try await set(openDb, to: !emby)
        let beforeDenial = try await state()
        _ = try await request("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(openDb.exists)
        let denied = try await state()
        XCTAssertEqual(denied.events, beforeDenial.events)
        XCTAssertEqual(denied.posts.count, 2)
        XCTAssertEqual(denied.libraries.last, discarded.libraries.last)
        XCTAssertTrue(denied.rejected.isEmpty && denied.otherWrites.isEmpty)
    }

    @MainActor
    func testEmbyLibraryPreviewThumbnailsKeepLegacyCadenceUntilExplicitSave() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let raw = environment["MOONFIN_ADMIN_LIBRARY_EMBY_THUMBNAILS_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Emby thumbnail settings fixture.")
        }
        let emby = environment["MOONFIN_ADMIN_LIBRARY_EMBY_THUMBNAILS_PROVIDER"] == "emby"
        struct Options: Decodable, Equatable {
            struct Path: Decodable, Equatable {
                let path: String
                let network: String?
                enum CodingKeys: String, CodingKey { case path = "Path", network = "NetworkPath" }
            }
            struct Future: Decodable, Equatable { let revision: Int }
            let interval: Int?
            let withMedia: Bool?
            let chapters: Bool
            let chapterScan: Bool
            let monitor: Bool
            let refresh: Int
            let metadataLanguage: String?
            let paths: [Path]
            let future: Future
            enum CodingKeys: String, CodingKey {
                case interval = "ThumbnailImagesIntervalSeconds", withMedia = "SaveLocalThumbnailSets"
                case chapters = "EnableChapterImageExtraction", chapterScan = "ExtractChapterImagesDuringLibraryScan"
                case monitor = "EnableRealtimeMonitor", refresh = "AutomaticRefreshIntervalDays", metadataLanguage = "PreferredMetadataLanguage"
                case paths = "PathInfos", future = "FutureOptions"
            }
        }
        struct Change: Decodable {
            let id: String
            let options: Options
            enum CodingKeys: String, CodingKey { case id = "Id", options = "LibraryOptions" }
        }
        struct Library: Decodable, Equatable {
            let id: String
            let locations: [String]
            let options: Options
            enum CodingKeys: String, CodingKey { case id = "ItemId", locations = "Locations", options = "LibraryOptions" }
        }
        struct ThumbnailReceipt: Decodable {
            let events: [String]
            let posts: [Change]
            let rejected: [String]
            let otherWrites: [Receipt.Write]
            let libraries: [Library]
        }
        func request(_ action: String) async throws -> Data {
            let route = fixture.appendingPathComponent("library-emby-thumbnails-fixture/\(action)")
            let (data, response) = try await URLSession.shared.data(from: route)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> ThumbnailReceipt {
            try JSONDecoder().decode(ThumbnailReceipt.self, from: try await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["Manage Libraries"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Manage Libraries"].waitForExistence(timeout: 10))
        tap(app.buttons.containing(.staticText, identifier: "Fixture Movies").firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Fixture Movies"].waitForExistence(timeout: 10))
        tap(app.buttons["admin.library.scanning"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Library Scanning"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.switches["admin.library.scanning.monitor"].firstMatch.waitForExistence(timeout: 10))

        let interval = app.buttons["admin.library.scanning.previewThumbnailInterval"].firstMatch
        let withMedia = app.switches["admin.library.scanning.previewThumbnailsWithMedia"].firstMatch
        let save = app.buttons["admin.library.scanning.save"].firstMatch
        let discard = app.buttons["admin.library.scanning.discard"].firstMatch
        let saved = app.staticTexts["Library Scanning Settings Saved"]
        let changed = app.staticTexts["Library Scanning Settings Changed on the Server"]

        if !emby {
            XCTAssertTrue(app.switches["admin.library.scanning.chapterImages"].firstMatch.exists)
            XCTAssertTrue(app.switches["admin.library.scanning.trickplay"].firstMatch.exists)
            XCTAssertFalse(interval.exists || withMedia.exists)
            let isolated = try await state()
            XCTAssertTrue(isolated.posts.isEmpty && isolated.otherWrites.isEmpty && isolated.rejected.isEmpty)
            return
        }

        guard interval.waitForExistence(timeout: 10) else {
            return XCTFail("An Emby movie library should expose its advertised preview thumbnail interval.")
        }
        XCTAssertTrue(withMedia.exists)
        XCTAssertFalse(save.isEnabled)

        @MainActor func showsCadence(_ title: String) -> Bool {
            interval.label.contains(title) || (interval.value as? String)?.contains(title) == true
                || interval.staticTexts[title].exists
        }

        @MainActor func choose(_ title: String) {
            tap(interval, in: app)
            tap(app.buttons[title].firstMatch, in: app)
        }

        @MainActor func setStorage(_ enabled: Bool) async throws {
            let value = enabled ? "1" : "0"
            guard withMedia.value as? String != value else { return }
            for _ in 0..<3 where !withMedia.isHittable { app.swipeUp() }
            XCTAssertTrue(withMedia.isHittable && withMedia.isEnabled)
            let width = withMedia.frame.width
            // SwiftUI reports the full row, so tap the trailing switch track.
            withMedia.coordinate(withNormalizedOffset: CGVector(dx: width > 100 ? (width - 48) / width : 0.5, dy: 0.5)).tap()
            for _ in 0..<20 {
                if withMedia.value as? String == value { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTAssertEqual(withMedia.value as? String, value)
        }

        XCTAssertTrue(showsCadence("Every 17 seconds"))
        tap(interval, in: app)
        XCTAssertTrue(app.buttons["Every 17 seconds"].exists)
        XCTAssertTrue(app.buttons["Every 10 seconds"].exists)
        tap(app.buttons["At chapter markers"].firstMatch, in: app)
        XCTAssertTrue(save.isEnabled)
        tap(discard, in: app)
        XCTAssertTrue(showsCadence("Every 17 seconds"))
        XCTAssertFalse(save.isEnabled)
        let discarded = try await state()
        XCTAssertTrue(discarded.posts.isEmpty)

        try await setStorage(true)
        _ = try await request("concurrent")
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        XCTAssertTrue(showsCadence("Every 17 seconds"))
        let first = try await state()
        let captured = try XCTUnwrap(first.posts.first)
        XCTAssertEqual(first.events, discarded.events + ["read", "post", "read"])
        XCTAssertEqual(first.posts.count, 1)
        XCTAssertEqual(captured.id, "fixture+movies")
        XCTAssertEqual(captured.options.interval, 17)
        XCTAssertEqual(captured.options.withMedia, true)
        XCTAssertTrue(captured.options.chapters)
        XCTAssertFalse(captured.options.chapterScan || captured.options.monitor)
        XCTAssertEqual(captured.options.refresh, 17)
        XCTAssertEqual(captured.options.metadataLanguage, "fr")
        XCTAssertEqual(captured.options.future.revision, 2)
        XCTAssertEqual(captured.options.paths.first?.network, "/fixtures/fresh")
        XCTAssertEqual(first.libraries.first?.locations, ["/fixture-media/Original", "/new/thumbnails"])
        XCTAssertEqual(first.libraries.last, discarded.libraries.last)

        choose("Every 10 seconds")
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        XCTAssertTrue(showsCadence("Every 10 seconds"))
        let second = try await state()
        XCTAssertEqual(second.events, first.events + ["read", "post", "read"])
        XCTAssertEqual(second.posts.count, 2)
        XCTAssertEqual(second.posts.last?.options.interval, 10)
        XCTAssertEqual(second.posts.last?.options.withMedia, true)

        choose("At chapter markers")
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        XCTAssertTrue(showsCadence("At chapter markers"))
        let third = try await state()
        XCTAssertEqual(third.events, second.events + ["read", "post", "read"])
        XCTAssertEqual(third.posts.count, 3)
        XCTAssertEqual(third.posts.last?.options.interval, -1)
        XCTAssertEqual(third.posts.last?.options.withMedia, true)

        choose("Every 10 seconds")
        _ = try await request("stale")
        tap(save, in: app)
        XCTAssertTrue(changed.waitForExistence(timeout: 10))
        let stale = try await state()
        XCTAssertEqual(stale.events, third.events + ["read"])
        XCTAssertEqual(stale.posts.count, 3)
        XCTAssertEqual(stale.libraries.first?.options.interval, 23)

        tap(app.buttons["Reload Settings"].firstMatch, in: app)
        XCTAssertTrue(changed.waitForNonExistence(timeout: 10))
        XCTAssertTrue(interval.waitForExistence(timeout: 10))
        XCTAssertTrue(showsCadence("Every 23 seconds"))

        try await setStorage(false)
        let beforeDenial = try await state()
        _ = try await request("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(interval.exists || withMedia.exists)
        let denied = try await state()
        XCTAssertEqual(denied.events, beforeDenial.events)
        XCTAssertEqual(denied.posts.count, 3)
        XCTAssertEqual(denied.libraries.last, discarded.libraries.last)
        XCTAssertTrue(denied.rejected.isEmpty && denied.otherWrites.isEmpty)
    }

    @MainActor
    func testJellyfinLibraryTrickplaySavesExactAdvertisedSettings() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let raw = environment["MOONFIN_ADMIN_LIBRARY_TRICKPLAY_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable existing-library Trickplay fixture.")
        }
        let emby = environment["MOONFIN_ADMIN_LIBRARY_TRICKPLAY_PROVIDER"] == "emby"
        struct Options: Decodable, Equatable {
            struct Path: Decodable, Equatable {
                let path: String
                let network: String?
                enum CodingKeys: String, CodingKey { case path = "Path", network = "NetworkPath" }
            }
            struct Future: Decodable, Equatable { let revision: Int }
            let extract: Bool?
            let duringScan: Bool?
            let withMedia: Bool?
            let chapters: Bool
            let chapterScan: Bool
            let monitor: Bool
            let refresh: Int
            let metadataLanguage: String?
            let paths: [Path]
            let future: Future
            enum CodingKeys: String, CodingKey {
                case extract = "EnableTrickplayImageExtraction", duringScan = "ExtractTrickplayImagesDuringLibraryScan"
                case withMedia = "SaveTrickplayWithMedia", chapters = "EnableChapterImageExtraction", chapterScan = "ExtractChapterImagesDuringLibraryScan"
                case monitor = "EnableRealtimeMonitor", refresh = "AutomaticRefreshIntervalDays", metadataLanguage = "PreferredMetadataLanguage"
                case paths = "PathInfos", future = "FutureOptions"
            }
        }
        struct Change: Decodable {
            let id: String
            let options: Options
            enum CodingKeys: String, CodingKey { case id = "Id", options = "LibraryOptions" }
        }
        struct Library: Decodable, Equatable {
            let id: String
            let locations: [String]
            let options: Options
            enum CodingKeys: String, CodingKey { case id = "ItemId", locations = "Locations", options = "LibraryOptions" }
        }
        struct TrickplayReceipt: Decodable {
            let events: [String]
            let posts: [Change]
            let rejected: [String]
            let otherWrites: [Receipt.Write]
            let libraries: [Library]
        }
        func request(_ action: String) async throws -> Data {
            let route = fixture.appendingPathComponent("library-trickplay-fixture/\(action)")
            let (data, response) = try await URLSession.shared.data(from: route)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> TrickplayReceipt {
            try JSONDecoder().decode(TrickplayReceipt.self, from: try await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["Manage Libraries"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Manage Libraries"].waitForExistence(timeout: 10))
        tap(app.buttons.containing(.staticText, identifier: "Fixture Movies").firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Fixture Movies"].waitForExistence(timeout: 10))
        tap(app.buttons["admin.library.scanning"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Library Scanning"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.switches["admin.library.scanning.monitor"].firstMatch.waitForExistence(timeout: 10))

        let extract = app.switches["admin.library.scanning.trickplay"].firstMatch
        let duringScan = app.switches["admin.library.scanning.trickplayDuringScan"].firstMatch
        let withMedia = app.switches["admin.library.scanning.trickplayWithMedia"].firstMatch
        let save = app.buttons["admin.library.scanning.save"].firstMatch
        let discard = app.buttons["admin.library.scanning.discard"].firstMatch
        let saved = app.staticTexts["Library Scanning Settings Saved"]
        let changed = app.staticTexts["Library Scanning Settings Changed on the Server"]

        if emby {
            XCTAssertTrue(app.switches["admin.library.scanning.chapterImages"].firstMatch.exists)
            XCTAssertFalse(extract.exists || duringScan.exists || withMedia.exists)
            let isolated = try await state()
            XCTAssertTrue(isolated.posts.isEmpty && isolated.otherWrites.isEmpty && isolated.rejected.isEmpty)
            return
        }

        guard extract.waitForExistence(timeout: 10) else {
            return XCTFail("A Jellyfin movie library should expose its advertised Trickplay extraction switch.")
        }
        XCTAssertTrue(duringScan.exists && withMedia.exists)
        XCTAssertFalse(save.isEnabled)

        @MainActor func set(_ toggle: XCUIElement, to enabled: Bool) async throws {
            let value = enabled ? "1" : "0"
            guard toggle.value as? String != value else { return }
            for _ in 0..<3 where !toggle.isHittable { app.swipeUp() }
            XCTAssertTrue(toggle.isEnabled && toggle.isHittable)
            let width = toggle.frame.width
            // XCTest reports the whole row, including its label.
            toggle.coordinate(withNormalizedOffset: CGVector(dx: width > 100 ? (width - 48) / width : 0.5, dy: 0.5)).tap()
            for _ in 0..<20 {
                if toggle.value as? String == value { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTAssertEqual(toggle.value as? String, value)
        }

        try await set(duringScan, to: true)
        XCTAssertEqual(extract.value as? String, "0")
        tap(discard, in: app)
        XCTAssertEqual(duringScan.value as? String, "0")
        XCTAssertFalse(save.isEnabled)
        let discarded = try await state()
        XCTAssertTrue(discarded.posts.isEmpty)

        try await set(withMedia, to: true)
        _ = try await request("concurrent")
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        let first = try await state()
        let captured = try XCTUnwrap(first.posts.first)
        XCTAssertEqual(first.events, discarded.events + ["read", "post", "read"])
        XCTAssertEqual(first.posts.count, 1)
        XCTAssertEqual(captured.id, "fixture+movies")
        XCTAssertEqual(captured.options.extract, false)
        XCTAssertEqual(captured.options.duringScan, false)
        XCTAssertEqual(captured.options.withMedia, true)
        XCTAssertTrue(captured.options.chapters)
        XCTAssertFalse(captured.options.chapterScan || captured.options.monitor)
        XCTAssertEqual(captured.options.refresh, 17)
        XCTAssertEqual(captured.options.metadataLanguage, "fr")
        XCTAssertEqual(captured.options.future.revision, 2)
        XCTAssertEqual(captured.options.paths.first?.network, "/fixtures/fresh")
        XCTAssertEqual(first.libraries.first?.locations, ["/fixture-media/Original", "/new/trickplay"])
        XCTAssertEqual(first.libraries.last, discarded.libraries.last)

        try await set(extract, to: true)
        try await set(duringScan, to: true)
        try await set(withMedia, to: false)
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        let second = try await state()
        XCTAssertEqual(second.events, first.events + ["read", "post", "read"])
        XCTAssertEqual(second.posts.count, 2)
        XCTAssertEqual(second.posts.last?.options.extract, true)
        XCTAssertEqual(second.posts.last?.options.duringScan, true)
        XCTAssertEqual(second.posts.last?.options.withMedia, false)

        try await set(duringScan, to: false)
        _ = try await request("stale")
        tap(save, in: app)
        XCTAssertTrue(changed.waitForExistence(timeout: 10))
        let stale = try await state()
        XCTAssertEqual(stale.events, second.events + ["read"])
        XCTAssertEqual(stale.posts.count, 2)
        XCTAssertNil(stale.libraries.first?.options.duringScan)

        tap(app.buttons["Reload Settings"].firstMatch, in: app)
        XCTAssertTrue(changed.waitForNonExistence(timeout: 10))
        XCTAssertTrue(withMedia.waitForExistence(timeout: 10))
        XCTAssertFalse(duringScan.exists)
        XCTAssertEqual(extract.value as? String, "1")

        try await set(withMedia, to: true)
        let beforeDenial = try await state()
        _ = try await request("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(withMedia.exists)
        let denied = try await state()
        XCTAssertEqual(denied.events, beforeDenial.events)
        XCTAssertEqual(denied.posts.count, 2)
        XCTAssertEqual(denied.libraries.last, discarded.libraries.last)
        XCTAssertTrue(denied.rejected.isEmpty && denied.otherWrites.isEmpty)
    }

    @MainActor
    func testEmbyLibrarySubtitleLanguagesUseExactNamedSelectionAndFreshSave() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let raw = environment["MOONFIN_ADMIN_LIBRARY_SUBTITLE_LANGUAGES_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable existing-library subtitle languages fixture.")
        }
        let emby = environment["MOONFIN_ADMIN_LIBRARY_SUBTITLE_LANGUAGES_PROVIDER"] == "emby"
        func request(_ operation: String) async throws -> [String: Any] {
            let route = fixture.appendingPathComponent("library-subtitle-languages-fixture/\(operation)")
            let (data, response) = try await URLSession.shared.data(from: route)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 where !address.exists || !address.isHittable { app.swipeUp(velocity: .fast) }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["Manage Libraries"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Manage Libraries"].waitForExistence(timeout: 10))

        let storage = app.switches["admin.library.scanning.subtitleStorage"].firstMatch
        let link = app.buttons["admin.library.scanning.subtitleLanguages"].firstMatch
        let libraryScreen = app.navigationBars["Library Scanning"]
        let english = app.switches["admin.library.subtitleLanguage.eng"].firstMatch
        let french = app.switches["admin.library.subtitleLanguage.fre"].firstMatch
        let save = app.buttons["admin.library.subtitleLanguages.save"].firstMatch
        let discard = app.buttons["admin.library.subtitleLanguages.discard"].firstMatch
        let saved = app.staticTexts["Library Scanning Settings Saved"]

        @MainActor func openLibrary(_ name: String) {
            tap(app.buttons.containing(.staticText, identifier: name).firstMatch, in: app)
            XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 10))
            tap(app.buttons["admin.library.scanning"].firstMatch, in: app)
            XCTAssertTrue(libraryScreen.waitForExistence(timeout: 10))
            for _ in 0..<3 where !storage.exists || !storage.isHittable { app.swipeUp() }
            XCTAssertTrue(storage.waitForExistence(timeout: 10), app.debugDescription)
        }

        @MainActor func change(_ choice: XCUIElement, to enabled: Bool) async throws {
            let value = enabled ? "1" : "0"
            guard choice.value as? String != value else { return }
            XCTAssertTrue(choice.isEnabled && choice.isHittable)
            let width = choice.frame.width
            choice.coordinate(withNormalizedOffset: CGVector(dx: width > 100 ? (width - 48) / width : 0.5, dy: 0.5)).tap()
            for _ in 0..<20 {
                if choice.value as? String == value { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTAssertEqual(choice.value as? String, value)
        }

        let initial = try await request("state")
        let initialLibraries = try XCTUnwrap(initial["libraries"] as? [NSDictionary])
        if emby {
            openLibrary("Fixture Music Videos")
            XCTAssertFalse(link.exists)
            tap(libraryScreen.buttons["BackButton"].firstMatch, in: app)
            tap(app.navigationBars["Fixture Music Videos"].buttons["BackButton"].firstMatch, in: app)
        }
        openLibrary("Fixture Mixed")
        let beforeOpen = try await request("state")
        XCTAssertEqual(beforeOpen["cultures"] as? [String], [])
        if !emby {
            XCTAssertFalse(link.exists)
            XCTAssertEqual(beforeOpen["catalogTypes"] as? [String], [])
            XCTAssertEqual((beforeOpen["posts"] as? [NSDictionary])?.count, 0)
            XCTAssertEqual(beforeOpen["libraries"] as? [NSDictionary], initialLibraries)
            return
        }

        guard link.waitForExistence(timeout: 5) else {
            return XCTFail("The advertised Emby Mixed library should offer the named download-language selector.")
        }
        tap(link, in: app)
        XCTAssertTrue(app.navigationBars["Download languages"].waitForExistence(timeout: 10))
        XCTAssertTrue(english.waitForExistence(timeout: 10))
        XCTAssertTrue(french.exists)
        XCTAssertFalse(app.staticTexts["French duplicate"].exists)
        XCTAssertFalse(app.staticTexts["Two-letter fallback"].exists)
        XCTAssertEqual(english.value as? String, "1")
        XCTAssertEqual(french.value as? String, "0")
        XCTAssertFalse(save.isEnabled)

        try await change(french, to: true)
        tap(discard, in: app)
        XCTAssertEqual(french.value as? String, "0")
        let discarded = try await request("state")
        XCTAssertEqual((discarded["posts"] as? [NSDictionary])?.count, 0)

        try await change(english, to: false)
        try await change(french, to: true)
        _ = try await request("concurrent")
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        XCTAssertEqual(french.value as? String, "1")
        let confirmed = try await request("state")
        let written = try XCTUnwrap(confirmed["posts"] as? [NSDictionary])
        XCTAssertEqual(written.count, 1)
        let post = try XCTUnwrap(written.first)
        XCTAssertEqual(post["Id"] as? String, initialLibraries.first?["ItemId"] as? String)
        let options = try XCTUnwrap(post["LibraryOptions"] as? NSDictionary)
        XCTAssertEqual(options["SubtitleDownloadLanguages"] as? [String], ["opaque", "ENG", "fre"])
        XCTAssertEqual(options["SubtitleFetcherOrder"] as? [String], ["Open Subtitles", "legacy order", "fresh order"])
        XCTAssertEqual(options["DisabledSubtitleFetchers"] as? [String], ["legacy", "other"])
        XCTAssertEqual(options["RequirePerfectSubtitleMatch"] as? Bool, true)
        let libraries = try XCTUnwrap(confirmed["libraries"] as? [NSDictionary])
        XCTAssertEqual(Array(libraries.dropFirst()), Array(initialLibraries.dropFirst()))

        try await change(french, to: false)
        _ = try await request("retire-culture")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Library Scanning Settings Changed on the Server"].waitForExistence(timeout: 10))
        tap(app.buttons["Reload Settings"].firstMatch, in: app)
        XCTAssertTrue(english.waitForExistence(timeout: 10))
        XCTAssertTrue(french.waitForNonExistence(timeout: 5))
        let retired = try await request("state")
        XCTAssertEqual(retired["posts"] as? [NSDictionary], written)
        XCTAssertEqual(retired["libraries"] as? [NSDictionary], libraries)
        XCTAssertEqual(retired["rejected"] as? [String], [])
        XCTAssertEqual((retired["otherWrites"] as? [NSDictionary])?.count, 0)
    }


    @MainActor
    func testEmbyLibrarySubtitleFetchersToggleOnlyTheExactAdvertisedSelection() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let raw = environment["MOONFIN_ADMIN_LIBRARY_SUBTITLE_FETCHERS_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable subtitle downloader fixture.")
        }
        let emby = environment["MOONFIN_ADMIN_LIBRARY_SUBTITLE_FETCHERS_PROVIDER"] == "emby"
        func request(_ action: String) async throws -> [String: Any] {
            let prefix = action == "concurrent" ? "library-subtitle-fetchers-fixture" : "library-subtitle-rules-fixture"
            let route = fixture.appendingPathComponent("\(prefix)/\(action)")
            let (data, response) = try await URLSession.shared.data(from: route)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 where !address.exists || !address.isHittable { app.swipeUp(velocity: .fast) }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["Manage Libraries"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Manage Libraries"].waitForExistence(timeout: 10))

        let storage = app.switches["admin.library.scanning.subtitleStorage"].firstMatch
        let fetcher = app.switches["admin.library.scanning.subtitleFetcher.Open Subtitles"].firstMatch
        let unadvertised = app.switches["admin.library.scanning.subtitleFetcher.open subtitles"].firstMatch
        let perfect = app.switches["admin.library.scanning.subtitleRule.RequirePerfectSubtitleMatch"].firstMatch
        let screen = app.navigationBars["Library Scanning"]
        let save = app.buttons["admin.library.scanning.save"].firstMatch
        let discard = app.buttons["admin.library.scanning.discard"].firstMatch
        let saved = app.staticTexts["Library Scanning Settings Saved"]

        @MainActor func openLibrary(_ name: String) {
            tap(app.buttons.containing(.staticText, identifier: name).firstMatch, in: app)
            XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 10))
            tap(app.buttons["admin.library.scanning"].firstMatch, in: app)
            XCTAssertTrue(screen.waitForExistence(timeout: 10))
            for _ in 0..<3 where !storage.exists || !storage.isHittable { app.swipeUp() }
            XCTAssertTrue(storage.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertEqual(storage.value as? String, "1")
        }

        @MainActor func setFetcher(to enabled: Bool) async throws {
            let value = enabled ? "1" : "0"
            guard fetcher.value as? String != value else { return }
            for _ in 0..<3 where !fetcher.isHittable { app.swipeUp() }
            XCTAssertTrue(fetcher.isEnabled && fetcher.isHittable)
            let width = fetcher.frame.width
            fetcher.coordinate(withNormalizedOffset: CGVector(dx: width > 100 ? (width - 48) / width : 0.5, dy: 0.5)).tap()
            for _ in 0..<20 {
                if fetcher.value as? String == value { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTAssertEqual(fetcher.value as? String, value)
        }

        let initial = try await request("state")
        let initialLibraries = try XCTUnwrap(initial["libraries"] as? [NSDictionary])
        if emby {
            openLibrary("Fixture Music Videos")
            app.swipeUp()
            XCTAssertFalse(fetcher.exists)
            tap(screen.buttons["BackButton"].firstMatch, in: app)
            tap(app.navigationBars["Fixture Music Videos"].buttons["BackButton"].firstMatch, in: app)
        }
        openLibrary("Fixture Mixed")
        for _ in 0..<3 where !fetcher.exists || !fetcher.isHittable { app.swipeUp() }
        if !emby {
            XCTAssertFalse(fetcher.exists)
            let unchanged = try await request("state")
            XCTAssertEqual(unchanged["catalogTypes"] as? [String], [])
            XCTAssertEqual((unchanged["posts"] as? [NSDictionary])?.count, 0)
            XCTAssertEqual(unchanged["libraries"] as? [NSDictionary], initialLibraries)
            return
        }

        guard fetcher.waitForExistence(timeout: 5) else {
            return XCTFail("An advertised subtitle downloader with stored enablement should offer its switch.")
        }
        XCTAssertFalse(unadvertised.exists)
        XCTAssertEqual(fetcher.value as? String, "0")
        XCTAssertEqual(perfect.value as? String, "1")
        XCTAssertFalse(save.isEnabled)

        try await setFetcher(to: true)
        tap(discard, in: app)
        XCTAssertEqual(fetcher.value as? String, "0")
        let discarded = try await request("state")
        XCTAssertEqual((discarded["posts"] as? [NSDictionary])?.count, 0)

        try await setFetcher(to: true)
        _ = try await request("concurrent")
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        XCTAssertEqual(fetcher.value as? String, "1")
        let enabled = try await request("state")
        let firstPosts = try XCTUnwrap(enabled["posts"] as? [NSDictionary])
        XCTAssertEqual(firstPosts.count, 1)
        let first = try XCTUnwrap(firstPosts.first)
        let options = try XCTUnwrap(first["LibraryOptions"] as? NSDictionary)
        XCTAssertEqual(first["Id"] as? String, initialLibraries.first?["ItemId"] as? String)
        XCTAssertEqual(options["DisabledSubtitleFetchers"] as? [String], ["legacy", "open subtitles", "legacy", "tail"])
        XCTAssertEqual(options["SubtitleDownloadLanguages"] as? [String], ["eng", "legacy", "ENG", "fre"])
        XCTAssertEqual(options["SubtitleFetcherOrder"] as? [String], ["legacy order", "Open Subtitles", "tail order", "fresh order"])
        XCTAssertEqual(options["RequirePerfectSubtitleMatch"] as? Bool, true)
        XCTAssertEqual(options["SaveSubtitlesWithMedia"] as? Bool, true)
        let updatedLibraries = try XCTUnwrap(enabled["libraries"] as? [NSDictionary])
        XCTAssertEqual(Array(updatedLibraries.dropFirst()), Array(initialLibraries.dropFirst()))

        try await setFetcher(to: false)
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        XCTAssertEqual(fetcher.value as? String, "0")
        let disabled = try await request("state")
        let written = try XCTUnwrap(disabled["posts"] as? [NSDictionary])
        XCTAssertEqual(written.count, 2)
        let final = try XCTUnwrap(written.last?["LibraryOptions"] as? NSDictionary)
        XCTAssertEqual(final["DisabledSubtitleFetchers"] as? [String], ["legacy", "open subtitles", "legacy", "tail", "Open Subtitles"])
        XCTAssertEqual(final["SubtitleFetcherOrder"] as? [String], options["SubtitleFetcherOrder"] as? [String])

        try await setFetcher(to: true)
        _ = try await request("withdraw")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Library Scanning Settings Changed on the Server"].waitForExistence(timeout: 10))
        tap(app.buttons["Reload Settings"].firstMatch, in: app)
        XCTAssertTrue(storage.waitForExistence(timeout: 10))
        XCTAssertTrue(fetcher.waitForNonExistence(timeout: 5))
        let retired = try await request("state")
        XCTAssertEqual(retired["posts"] as? [NSDictionary], written)
        XCTAssertEqual(retired["rejected"] as? [String], [])
        XCTAssertEqual((retired["otherWrites"] as? [NSDictionary])?.count, 0)
    }

    @MainActor
    func testEmbyLibrarySubtitleRulesUseExactAdvertisementAndFreshSave() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let raw = environment["MOONFIN_ADMIN_LIBRARY_SUBTITLE_RULES_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable subtitle matching rules fixture.")
        }
        let emby = environment["MOONFIN_ADMIN_LIBRARY_SUBTITLE_RULES_PROVIDER"] == "emby"
        func request(_ action: String) async throws -> [String: Any] {
            let route = fixture.appendingPathComponent("library-subtitle-rules-fixture/\(action)")
            let (data, response) = try await URLSession.shared.data(from: route)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 where !address.exists || !address.isHittable { app.swipeUp(velocity: .fast) }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["Manage Libraries"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Manage Libraries"].waitForExistence(timeout: 10))

        let storage = app.switches["admin.library.scanning.subtitleStorage"].firstMatch
        let rulePrefix = "admin.library.scanning.subtitleRule."
        let perfect = app.switches[rulePrefix + "RequirePerfectSubtitleMatch"].firstMatch
        let skipAudio = app.switches[rulePrefix + "SkipSubtitlesIfAudioTrackMatches"].firstMatch
        let skipEmbedded = app.switches[rulePrefix + "SkipSubtitlesIfEmbeddedSubtitlesPresent"].firstMatch
        let forced = app.switches[rulePrefix + "ForcedSubtitlesOnly"].firstMatch
        let rules = [perfect, skipAudio, skipEmbedded, forced]
        let screen = app.navigationBars["Library Scanning"]
        let save = app.buttons["admin.library.scanning.save"].firstMatch
        let discard = app.buttons["admin.library.scanning.discard"].firstMatch

        @MainActor func openLibrary(_ name: String) {
            tap(app.buttons.containing(.staticText, identifier: name).firstMatch, in: app)
            XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 10))
            tap(app.buttons["admin.library.scanning"].firstMatch, in: app)
            XCTAssertTrue(screen.waitForExistence(timeout: 10))
            for _ in 0..<3 where !storage.exists || !storage.isHittable { app.swipeUp() }
            XCTAssertTrue(storage.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertEqual(storage.value as? String, "1")
        }

        @MainActor func set(_ rule: XCUIElement, to enabled: Bool) async throws {
            let value = enabled ? "1" : "0"
            guard rule.value as? String != value else { return }
            for _ in 0..<3 where !rule.isHittable { app.swipeUp() }
            XCTAssertTrue(rule.isEnabled && rule.isHittable)
            let width = rule.frame.width
            rule.coordinate(withNormalizedOffset: CGVector(dx: width > 100 ? (width - 48) / width : 0.5, dy: 0.5)).tap()
            for _ in 0..<20 {
                if rule.value as? String == value { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTAssertEqual(rule.value as? String, value)
        }

        let initial = try await request("state")
        let initialLibraries = try XCTUnwrap(initial["libraries"] as? [NSDictionary])
        if emby {
            openLibrary("Fixture Music Videos")
            XCTAssertTrue(rules.allSatisfy { !$0.exists })
            tap(screen.buttons["BackButton"].firstMatch, in: app)
            tap(app.navigationBars["Fixture Music Videos"].buttons["BackButton"].firstMatch, in: app)
        }
        openLibrary("Fixture Mixed")
        if !emby {
            XCTAssertTrue(rules.allSatisfy { !$0.exists })
            let denied = try await request("state")
            XCTAssertEqual(denied["catalogTypes"] as? [String], [])
            XCTAssertEqual((denied["posts"] as? [NSDictionary])?.count, 0)
            XCTAssertEqual(denied["libraries"] as? [NSDictionary], initialLibraries)
            return
        }

        for _ in 0..<3 where !forced.exists || !forced.isHittable { app.swipeUp() }
        guard perfect.waitForExistence(timeout: 5) else {
            return XCTFail("An explicitly advertised Emby subtitle fetcher should offer the matching rules on Mixed.")
        }
        XCTAssertTrue(rules.allSatisfy { $0.exists })
        XCTAssertEqual(perfect.value as? String, "1")
        XCTAssertEqual(skipAudio.value as? String, "0")
        XCTAssertEqual(skipEmbedded.value as? String, "0")
        XCTAssertEqual(forced.value as? String, "0")
        XCTAssertFalse(save.isEnabled)

        try await set(skipAudio, to: true)
        tap(discard, in: app)
        XCTAssertEqual(skipAudio.value as? String, "0")
        let discarded = try await request("state")
        XCTAssertEqual((discarded["posts"] as? [NSDictionary])?.count, 0)

        try await set(perfect, to: false)
        try await set(forced, to: true)
        _ = try await request("concurrent")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Library Scanning Settings Saved"].waitForExistence(timeout: 10))
        let saved = try await request("state")
        let changes = try XCTUnwrap(saved["posts"] as? [NSDictionary])
        XCTAssertEqual(changes.count, 1)
        let post = try XCTUnwrap(changes.first)
        XCTAssertEqual(post["Id"] as? String, initialLibraries.first?["ItemId"] as? String)
        let options = try XCTUnwrap(post["LibraryOptions"] as? NSDictionary)
        XCTAssertEqual(options["RequirePerfectSubtitleMatch"] as? Bool, false)
        XCTAssertEqual(options["ForcedSubtitlesOnly"] as? Bool, true)
        XCTAssertEqual(options["SaveSubtitlesWithMedia"] as? Bool, true)
        XCTAssertEqual(options["SubtitleDownloadLanguages"] as? [String], ["eng", "legacy", "deu"])
        XCTAssertEqual(options["SubtitleFetcherOrder"] as? [String], ["Open Subtitles", "Legacy"])
        XCTAssertEqual(options["DisabledSubtitleFetchers"] as? [String], ["Legacy"])
        let savedLibraries = try XCTUnwrap(saved["libraries"] as? [NSDictionary])
        XCTAssertEqual(Array(savedLibraries.dropFirst()), Array(initialLibraries.dropFirst()))

        try await set(skipEmbedded, to: true)
        _ = try await request("withdraw")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Library Scanning Settings Changed on the Server"].waitForExistence(timeout: 10))
        tap(app.buttons["Reload Settings"].firstMatch, in: app)
        XCTAssertTrue(storage.waitForExistence(timeout: 10))
        XCTAssertTrue(rules.allSatisfy { !$0.exists })
        let after = try await request("state")
        XCTAssertEqual(after["posts"] as? [NSDictionary], changes)
        XCTAssertEqual(after["rejected"] as? [String], [])
        XCTAssertEqual((after["otherWrites"] as? [NSDictionary])?.count, 0)
        let catalogTypes = try XCTUnwrap(after["catalogTypes"] as? [String])
        XCTAssertEqual(Set(catalogTypes), Set(["mixed", "musicvideos"]))
    }

    @MainActor
    func testLibrarySubtitleStorageRequiresExplicitSaveAndFreshScope() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let raw = environment["MOONFIN_ADMIN_LIBRARY_SUBTITLE_STORAGE_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable library subtitle storage fixture.")
        }
        let emby = environment["MOONFIN_ADMIN_LIBRARY_SUBTITLE_STORAGE_PROVIDER"] == "emby"
        func request(_ action: String) async throws -> [String: Any] {
            let route = fixture.appendingPathComponent("library-subtitle-storage-fixture/\(action)")
            let (data, response) = try await URLSession.shared.data(from: route)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 where !address.exists || !address.isHittable { app.swipeUp(velocity: .fast) }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["Manage Libraries"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Manage Libraries"].waitForExistence(timeout: 10))

        let storage = app.switches["admin.library.scanning.subtitleStorage"].firstMatch
        let screen = app.navigationBars["Library Scanning"]
        let save = app.buttons["admin.library.scanning.save"].firstMatch
        let discard = app.buttons["admin.library.scanning.discard"].firstMatch
        let saved = app.staticTexts["Library Scanning Settings Saved"]
        let changed = app.staticTexts["Library Scanning Settings Changed on the Server"]

        @MainActor func openLibrary(_ name: String) {
            tap(app.buttons.containing(.staticText, identifier: name).firstMatch, in: app)
            XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 10))
            tap(app.buttons["admin.library.scanning"].firstMatch, in: app)
            XCTAssertTrue(screen.waitForExistence(timeout: 10))
            XCTAssertTrue(app.switches["admin.library.scanning.monitor"].firstMatch.waitForExistence(timeout: 10))
        }

        @MainActor func changeStorage(to enabled: Bool) async throws {
            let value = enabled ? "1" : "0"
            for _ in 0..<3 where !storage.isHittable { app.swipeUp() }
            XCTAssertTrue(storage.isEnabled && storage.isHittable)
            if storage.value as? String != value {
                let width = storage.frame.width
                storage.coordinate(withNormalizedOffset: CGVector(dx: width > 100 ? (width - 48) / width : 0.5, dy: 0.5)).tap()
            }
            for _ in 0..<20 {
                if storage.value as? String == value { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTAssertEqual(storage.value as? String, value)
        }

        let initial = try await request("state")
        let initialLibraries = try XCTUnwrap(initial["libraries"] as? [NSDictionary])
        for name in ["Fixture Music", "Fixture TV Shows"] {
            openLibrary(name)
            app.swipeUp()
            XCTAssertFalse(storage.exists, "\(name) has no editable subtitle storage control.")
            tap(screen.buttons["BackButton"].firstMatch, in: app)
            tap(app.navigationBars[name].buttons["BackButton"].firstMatch, in: app)
        }

        openLibrary("Fixture Movies")
        for _ in 0..<3 where !storage.exists || !storage.isHittable { app.swipeUp() }
        guard storage.waitForExistence(timeout: 5) else {
            return XCTFail("A movie library with an explicit disabled subtitle storage setting should expose its switch.")
        }
        XCTAssertEqual(storage.value as? String, "0")
        XCTAssertFalse(save.isEnabled)
        try await changeStorage(to: true)
        tap(discard, in: app)
        XCTAssertEqual(storage.value as? String, "0")
        XCTAssertFalse(save.isEnabled)
        let discarded = try await request("state")
        XCTAssertEqual((discarded["posts"] as? [NSDictionary])?.count, 0)
        XCTAssertEqual(discarded["libraries"] as? [NSDictionary], initialLibraries)

        try await changeStorage(to: true)
        _ = try await request("concurrent")
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(storage.value as? String, "1")
        let confirmed = try await request("state")
        let posts = try XCTUnwrap(confirmed["posts"] as? [NSDictionary])
        XCTAssertEqual(posts.count, 1)
        let first = try XCTUnwrap(posts.first)
        XCTAssertEqual(first["Id"] as? String, initialLibraries.first?["ItemId"] as? String)
        let options = try XCTUnwrap(first["LibraryOptions"] as? NSDictionary)
        XCTAssertEqual(options["SaveSubtitlesWithMedia"] as? Bool, true)
        XCTAssertEqual(options["SubtitleDownloadLanguages"] as? [String], ["eng", "opaque", "deu"])
        let stored = try XCTUnwrap(confirmed["libraries"] as? [NSDictionary])
        XCTAssertEqual(Array(stored.dropFirst()), Array(initialLibraries.dropFirst()))

        try await changeStorage(to: false)
        _ = try await request("stale")
        tap(save, in: app)
        XCTAssertTrue(changed.waitForExistence(timeout: 10))
        _ = try await request("restore")
        tap(app.buttons["Reload Settings"].firstMatch, in: app)
        XCTAssertTrue(storage.waitForExistence(timeout: 10))
        try await changeStorage(to: false)
        _ = try await request("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        let final = try await request("state")
        XCTAssertEqual((final["posts"] as? [NSDictionary])?.count, 1)
        XCTAssertEqual(final["rejected"] as? [String], [])
        XCTAssertEqual((final["otherWrites"] as? [NSDictionary])?.count, 0)
    }

    @MainActor
    func testLibraryChapterImagesSaveIndependentlyAndRequireFreshOptions() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let raw = environment["MOONFIN_ADMIN_LIBRARY_CHAPTER_IMAGES_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable chapter-image settings fixture.")
        }
        let emby = environment["MOONFIN_ADMIN_LIBRARY_CHAPTER_IMAGES_PROVIDER"] == "emby"
        struct Options: Decodable, Equatable {
            struct Path: Decodable, Equatable {
                let path: String
                let network: String?
                enum CodingKeys: String, CodingKey { case path = "Path", network = "NetworkPath" }
            }
            struct Future: Decodable, Equatable { let revision: Int }
            let extract: Bool?
            let duringScan: Bool?
            let monitor: Bool
            let refresh: Int
            let metadataLanguage: String?
            let trickplay: Bool?
            let thumbnailInterval: Int?
            let paths: [Path]
            let future: Future
            enum CodingKeys: String, CodingKey {
                case extract = "EnableChapterImageExtraction", duringScan = "ExtractChapterImagesDuringLibraryScan"
                case monitor = "EnableRealtimeMonitor", refresh = "AutomaticRefreshIntervalDays", metadataLanguage = "PreferredMetadataLanguage"
                case trickplay = "EnableTrickplayImageExtraction", thumbnailInterval = "ThumbnailImagesIntervalSeconds"
                case paths = "PathInfos", future = "FutureOptions"
            }
        }
        struct Change: Decodable {
            let id: String
            let options: Options
            enum CodingKeys: String, CodingKey { case id = "Id", options = "LibraryOptions" }
        }
        struct Library: Decodable, Equatable {
            let id: String
            let locations: [String]
            let options: Options
            enum CodingKeys: String, CodingKey { case id = "ItemId", locations = "Locations", options = "LibraryOptions" }
        }
        struct ChapterReceipt: Decodable {
            let events: [String]
            let posts: [Change]
            let rejected: [String]
            let otherWrites: [Receipt.Write]
            let libraries: [Library]
        }
        func request(_ action: String) async throws -> Data {
            let route = fixture.appendingPathComponent("library-chapter-images-fixture/\(action)")
            let (data, response) = try await URLSession.shared.data(from: route)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> ChapterReceipt {
            try JSONDecoder().decode(ChapterReceipt.self, from: try await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["Manage Libraries"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Manage Libraries"].waitForExistence(timeout: 10))

        let extract = app.switches["admin.library.scanning.chapterImages"].firstMatch
        let duringScan = app.switches["admin.library.scanning.chapterImagesDuringScan"].firstMatch
        let screen = app.navigationBars["Library Scanning"]

        @MainActor func openLibrary(_ name: String) {
            tap(app.buttons.containing(.staticText, identifier: name).firstMatch, in: app)
            XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 10))
            tap(app.buttons["admin.library.scanning"].firstMatch, in: app)
            XCTAssertTrue(screen.waitForExistence(timeout: 10))
        }

        openLibrary("Fixture Music")
        XCTAssertTrue(app.switches["admin.library.scanning.monitor"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(extract.exists || duringScan.exists)
        tap(screen.buttons["BackButton"].firstMatch, in: app)
        tap(app.navigationBars["Fixture Music"].buttons["BackButton"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Manage Libraries"].waitForExistence(timeout: 10))

        openLibrary("Fixture Movies")
        guard extract.waitForExistence(timeout: 10) else {
            return XCTFail("A movie library with chapter-image capability should expose the extraction switch.")
        }
        XCTAssertTrue(duringScan.exists)
        XCTAssertEqual(extract.value as? String, "0")
        XCTAssertEqual(duringScan.value as? String, "0")
        let save = app.buttons["admin.library.scanning.save"].firstMatch
        let discard = app.buttons["admin.library.scanning.discard"].firstMatch
        let saved = app.staticTexts["Library Scanning Settings Saved"]
        let changed = app.staticTexts["Library Scanning Settings Changed on the Server"]
        XCTAssertFalse(save.isEnabled)

        @MainActor func set(_ toggle: XCUIElement, to enabled: Bool) async throws {
            let value = enabled ? "1" : "0"
            guard toggle.value as? String != value else { return }
            for _ in 0..<3 where !toggle.isHittable { app.swipeUp() }
            XCTAssertTrue(toggle.isEnabled && toggle.isHittable)
            let width = toggle.frame.width
            // SwiftUI reports the full row. Tap the trailing switch track.
            toggle.coordinate(withNormalizedOffset: CGVector(dx: width > 100 ? (width - 48) / width : 0.5, dy: 0.5)).tap()
            for _ in 0..<20 {
                if toggle.value as? String == value { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTAssertEqual(toggle.value as? String, value)
        }

        try await set(duringScan, to: true)
        XCTAssertEqual(extract.value as? String, "0", "The two server settings are independent.")
        tap(discard, in: app)
        XCTAssertEqual(duringScan.value as? String, "0")
        XCTAssertFalse(save.isEnabled)
        let discarded = try await state()
        XCTAssertTrue(discarded.posts.isEmpty)

        try await set(extract, to: true)
        _ = try await request("concurrent")
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        let enabled = try await state()
        let first = try XCTUnwrap(enabled.posts.first)
        XCTAssertEqual(enabled.events, discarded.events + ["read", "post", "read"])
        XCTAssertEqual(enabled.posts.count, 1)
        XCTAssertEqual(first.id, "fixture+movies")
        XCTAssertEqual(first.options.extract, true)
        XCTAssertEqual(first.options.duringScan, false)
        XCTAssertEqual(first.options.monitor, false)
        XCTAssertEqual(first.options.refresh, 17)
        XCTAssertEqual(first.options.metadataLanguage, "fr")
        XCTAssertEqual(first.options.trickplay, emby ? nil : true)
        XCTAssertEqual(first.options.thumbnailInterval, emby ? 17 : nil)
        XCTAssertEqual(first.options.future.revision, 2)
        XCTAssertEqual(first.options.paths.first?.network, "/fixtures/fresh")
        XCTAssertEqual(enabled.libraries.first?.locations, ["/fixture-media/Original", "/new/chapter"])
        XCTAssertEqual(enabled.libraries.last, discarded.libraries.last)

        try await set(duringScan, to: true)
        try await set(extract, to: false)
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        let independent = try await state()
        XCTAssertEqual(independent.events, enabled.events + ["read", "post", "read"])
        XCTAssertEqual(independent.posts.count, 2)
        XCTAssertEqual(independent.posts.last?.options.extract, false)
        XCTAssertEqual(independent.posts.last?.options.duringScan, true)

        try await set(extract, to: true)
        _ = try await request("stale")
        tap(save, in: app)
        XCTAssertTrue(changed.waitForExistence(timeout: 10))
        let stale = try await state()
        XCTAssertEqual(stale.events, independent.events + ["read"])
        XCTAssertEqual(stale.posts.count, 2)
        XCTAssertNil(stale.libraries.first?.options.extract)
        tap(app.buttons["Reload Settings"].firstMatch, in: app)
        XCTAssertTrue(changed.waitForNonExistence(timeout: 10))
        XCTAssertTrue(duringScan.waitForExistence(timeout: 10))
        XCTAssertFalse(extract.exists)
        XCTAssertEqual(duringScan.value as? String, "1")

        try await set(duringScan, to: false)
        let beforeDenial = try await state()
        _ = try await request("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(duringScan.exists)
        let denied = try await state()
        XCTAssertEqual(denied.events, beforeDenial.events)
        XCTAssertEqual(denied.posts.count, 2)
        XCTAssertEqual(denied.libraries.last, discarded.libraries.last)
        XCTAssertTrue(denied.rejected.isEmpty && denied.otherWrites.isEmpty)
    }

    @MainActor
    func testLibraryScanningOptionsSaveExplicitlyAndPreserveTheFreshLibraryOptions() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let raw = environment["MOONFIN_ADMIN_LIBRARY_SCANNING_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable library scanning settings fixture.")
        }
        let emby = environment["MOONFIN_ADMIN_LIBRARY_SCANNING_PROVIDER"] == "emby"
        struct Options: Decodable {
            struct Folder: Decodable {
                let path: String
                let network: String?
                let future: [String: [Int]]?
                enum CodingKeys: String, CodingKey { case path = "Path", network = "NetworkPath", future = "FutureFolderData" }
            }
            struct Future: Decodable, Equatable {
                let revision: Int
            }
            let monitor: Bool
            let days: Int
            let paths: [Folder]
            let language: String?
            let future: Future
            enum CodingKeys: String, CodingKey {
                case monitor = "EnableRealtimeMonitor", days = "AutomaticRefreshIntervalDays", paths = "PathInfos"
                case language = "PreferredMetadataLanguage", future = "FutureOptions"
            }
        }
        struct Change: Decodable {
            let id: String
            let options: Options
            enum CodingKeys: String, CodingKey { case id = "Id", options = "LibraryOptions" }
        }
        struct Library: Decodable {
            let id: String
            let locations: [String]
            let options: Options
            enum CodingKeys: String, CodingKey { case id = "ItemId", locations = "Locations", options = "LibraryOptions" }
        }
        struct ScanningReceipt: Decodable {
            let events: [String]
            let posts: [Change]
            let rejected: [String]
            let otherWrites: [Receipt.Write]
            let libraries: [Library]
        }
        func request(_ action: String) async throws -> Data {
            let route = fixture.appendingPathComponent("library-scanning-options-fixture/\(action)")
            let (data, response) = try await URLSession.shared.data(from: route)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> ScanningReceipt {
            try JSONDecoder().decode(ScanningReceipt.self, from: try await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["Manage Libraries"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Manage Libraries"].waitForExistence(timeout: 10))
        tap(app.buttons.containing(.staticText, identifier: "Fixture Movies").firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Fixture Movies"].waitForExistence(timeout: 10))
        let entry = app.buttons["admin.library.scanning"].firstMatch
        guard entry.waitForExistence(timeout: 10) else { return XCTFail("An existing library should expose its scanning settings.") }
        tap(entry, in: app)
        XCTAssertTrue(app.navigationBars["Library Scanning"].waitForExistence(timeout: 10))
        let monitor = app.switches["admin.library.scanning.monitor"].firstMatch
        let interval = app.buttons["admin.library.scanning.interval"].firstMatch
        let save = app.buttons["admin.library.scanning.save"].firstMatch
        let discard = app.buttons["admin.library.scanning.discard"].firstMatch
        let saved = app.staticTexts["Library Scanning Settings Saved"]
        XCTAssertTrue(monitor.waitForExistence(timeout: 10))
        XCTAssertTrue(interval.exists && save.exists)
        XCTAssertEqual(monitor.value as? String, emby ? "1" : "0")
        XCTAssertFalse(save.isEnabled)

        @MainActor
        func showsInterval(_ string: String) -> Bool {
            interval.label.contains(string) || (interval.value as? String)?.contains(string) == true
                || interval.staticTexts[string].exists
        }

        @MainActor
        func setMonitoring(_ enabled: Bool) async throws {
            let value = enabled ? "1" : "0"
            guard monitor.value as? String != value else { return }
            XCTAssertTrue(monitor.isHittable && monitor.isEnabled)
            // iOS exposes the whole row. Aim inside the trailing switch track.
            let width = monitor.frame.width
            let horizontal = width > 100 ? (width - 48) / width : 0.5
            monitor.coordinate(withNormalizedOffset: CGVector(dx: horizontal, dy: 0.5)).tap()
            for _ in 0..<20 {
                if monitor.value as? String == value { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTAssertEqual(monitor.value as? String, value)
        }

        XCTAssertTrue(showsInterval("17 days"))
        try await setMonitoring(!emby)
        XCTAssertTrue(save.isEnabled)
        tap(discard, in: app)
        XCTAssertEqual(monitor.value as? String, emby ? "1" : "0")
        XCTAssertFalse(save.isEnabled)
        let canceled = try await state()
        XCTAssertTrue(canceled.posts.isEmpty)

        try await setMonitoring(!emby)
        _ = try await request("concurrent")
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        XCTAssertEqual(monitor.value as? String, emby ? "0" : "1")
        XCTAssertTrue(showsInterval("17 days"))
        let first = try await state()
        let monitored = try XCTUnwrap(first.posts.first)
        XCTAssertEqual(first.events, canceled.events + ["read", "post", "read"])
        XCTAssertEqual(first.posts.count, 1)
        XCTAssertEqual(monitored.id, "fixture+movies")
        XCTAssertEqual(monitored.options.monitor, !emby)
        XCTAssertEqual(monitored.options.days, 17)
        XCTAssertEqual(monitored.options.language, "fr")
        XCTAssertEqual(monitored.options.future.revision, 2)
        XCTAssertEqual(monitored.options.paths.first?.network, "/fixtures/fresh")
        XCTAssertEqual(monitored.options.paths.last?.future, ["ordered": [1, 2]])
        XCTAssertEqual(first.libraries.first?.locations, ["/fixture-media/Original", "/new/nested"])
        XCTAssertEqual(first.libraries.last?.id, "fixture-peer")
        XCTAssertEqual(first.libraries.last?.options.days, 90)
        XCTAssertEqual(first.libraries.last?.options.future.revision, 40)

        @MainActor
        func choose(_ period: String) {
            tap(interval, in: app)
            tap(app.buttons[period].firstMatch, in: app)
        }

        choose("60 days")
        tap(save, in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        XCTAssertTrue(showsInterval("60 days"))
        let second = try await state()
        XCTAssertEqual(second.events, first.events + ["read", "post", "read"])
        XCTAssertEqual(second.posts.count, 2)
        XCTAssertEqual(second.posts.last?.options.days, 60)
        XCTAssertEqual(second.posts.last?.options.monitor, !emby)
        XCTAssertEqual(second.posts.last?.options.future.revision, 2)

        choose("90 days")
        _ = try await request("stale")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Library Scanning Settings Changed on the Server"].waitForExistence(timeout: 10))
        let stale = try await state()
        XCTAssertEqual(stale.events, second.events + ["read"])
        XCTAssertEqual(stale.posts.count, 2)
        XCTAssertEqual(stale.libraries.first?.options.days, 30)

        tap(app.buttons["Reload Settings"].firstMatch, in: app)
        XCTAssertTrue(interval.waitForExistence(timeout: 10))
        XCTAssertTrue(showsInterval("30 days"))
        try await setMonitoring(emby)
        let beforeDenial = try await state()
        _ = try await request("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        let denied = try await state()
        XCTAssertEqual(denied.events, beforeDenial.events)
        XCTAssertEqual(denied.posts.count, 2)
        XCTAssertEqual(denied.libraries.last?.locations, ["/fixture-media/Peer"])
        XCTAssertTrue(denied.rejected.isEmpty && denied.otherWrites.isEmpty)
    }

    @MainActor
    func testExistingLibraryRemovesOnlyTheConfirmedFolderAndKeepsTheLibrary() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let raw = environment["MOONFIN_ADMIN_REMOVE_LIBRARY_FOLDER_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable library-folder removal fixture.")
        }
        let emby = environment["MOONFIN_ADMIN_REMOVE_LIBRARY_FOLDER_PROVIDER"] == "emby"
        let last = environment["MOONFIN_ADMIN_REMOVE_LIBRARY_FOLDER_LAST"] == "1"
        struct Library: Decodable {
            let itemID: String
            let locations: [String]
            let options: Options
            struct Options: Decodable {
                let paths: [[String: String]]
                let unknown: [String: Int]
                enum CodingKeys: String, CodingKey { case paths = "PathInfos", unknown = "UnknownSettings" }
            }
            enum CodingKeys: String, CodingKey { case itemID = "ItemId", locations = "Locations", options = "LibraryOptions" }
        }
        struct FolderReceipt: Decodable {
            let events: [String]
            let deletions: [[String: [String]]]
            let rejected: [String]
            let writes: [Receipt.Write]
            let libraries: [Library]
        }
        func request(_ action: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("remove-library-folder-fixture/\(action)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> FolderReceipt {
            try JSONDecoder().decode(FolderReceipt.self, from: try await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["Manage Libraries"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Manage Libraries"].waitForExistence(timeout: 10))
        tap(app.buttons.containing(.staticText, identifier: "Fixture Movies").firstMatch, in: app)
        let library = app.navigationBars["Fixture Movies"]
        XCTAssertTrue(library.waitForExistence(timeout: 10))
        let selected = "/fixture-media/Archive, Second"
        let remaining = "/fixture-media/Original"
        XCTAssertTrue(app.staticTexts[selected].exists)
        let confirmation = app.alerts["Remove Server Folder"].firstMatch
        let initial = try await state()

        @MainActor
        func stage(_ path: String, removingLast: Bool) -> Bool {
            let identified = app.descendants(matching: .any)["admin.library.folder.\(path)"].firstMatch
            let row = identified.exists ? identified : app.staticTexts[path].firstMatch
            row.swipeLeft()
            let remove = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@",
                "admin.library.removeFolder.\(path)", "Remove Folder")).firstMatch
            guard remove.waitForExistence(timeout: 10) else {
                XCTFail("An existing library folder should offer its own removal action.")
                return false
            }
            remove.tap()
            XCTAssertTrue(confirmation.waitForExistence(timeout: 10))
            XCTAssertTrue(confirmation.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", path)).firstMatch.exists)
            XCTAssertEqual(confirmation.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "The library will have no server folders.")).firstMatch.exists,
                           removingLast)
            return confirmation.exists
        }

        guard stage(selected, removingLast: last) else { return }
        confirmation.buttons["Cancel"].tap()
        let canceled = try await state()
        XCTAssertEqual(canceled.events, initial.events)
        XCTAssertTrue(canceled.deletions.isEmpty)
        XCTAssertEqual(canceled.libraries.first?.locations, last ? [selected] : [selected, remaining])

        guard stage(selected, removingLast: last) else { return }
        confirmation.buttons["Remove Folder"].tap()
        XCTAssertTrue(app.staticTexts[selected].waitForNonExistence(timeout: 10))
        XCTAssertTrue(library.exists)
        if last {
            XCTAssertTrue(app.staticTexts["No server folders configured"].exists)
            XCTAssertTrue(app.buttons["admin.library.addFolder"].exists)
        } else {
            XCTAssertTrue(app.staticTexts[remaining].exists)
        }
        let saved = try await state()
        let deletion = try XCTUnwrap(saved.deletions.first)
        var expected = ["name": ["Fixture Movies"], "path": [selected], "refreshLibrary": ["true"]]
        if emby { expected["Id"] = ["fixture+movies"] }
        XCTAssertEqual(deletion, expected)
        XCTAssertEqual(saved.deletions.count, 1)
        XCTAssertEqual(saved.events, initial.events + ["inventory", "delete", "inventory"])
        XCTAssertEqual(saved.libraries.map(\.itemID), ["fixture+movies", "fixture-peer"])
        XCTAssertEqual(saved.libraries.first?.locations, last ? [] : [remaining])
        XCTAssertEqual(saved.libraries.first?.options.paths, last ? [] : [["Path": remaining]])
        XCTAssertEqual(saved.libraries.last?.locations, ["/fixture-media/Peer"])
        XCTAssertEqual(saved.libraries.map { $0.options.unknown["generation"] }, [1, 2])
        XCTAssertTrue(saved.rejected.isEmpty && saved.writes.isEmpty)
        if last { return }

        guard stage(remaining, removingLast: true) else { return }
        confirmation.buttons["Cancel"].tap()
        let stillPresent = try await state()
        XCTAssertEqual(stillPresent.events, saved.events)
        XCTAssertEqual(stillPresent.libraries.first?.locations, [remaining])

        guard stage(remaining, removingLast: true) else { return }
        _ = try await request("revoke")
        confirmation.buttons["Remove Folder"].tap()
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        let denied = try await state()
        XCTAssertEqual(denied.deletions, [expected])
        XCTAssertEqual(denied.events, saved.events)
        XCTAssertEqual(denied.libraries.first?.locations, [remaining])
        XCTAssertTrue(denied.rejected.isEmpty && denied.writes.isEmpty)
    }

    @MainActor
    func testExistingLibraryAddsOnlyTheConfirmedServerFolderAndReadsBackOnce() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let raw = environment["MOONFIN_ADMIN_LIBRARY_FOLDER_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable existing-library folder fixture.")
        }
        let emby = environment["MOONFIN_ADMIN_LIBRARY_FOLDER_PROVIDER"] == "emby"
        struct Library: Decodable {
            let itemID: String
            let name: String
            let locations: [String]
            let options: Options
            struct Options: Decodable {
                let unknown: [String: Int]
                enum CodingKeys: String, CodingKey { case unknown = "UnknownSettings" }
            }
            enum CodingKeys: String, CodingKey { case itemID = "ItemId", name = "Name", locations = "Locations", options = "LibraryOptions" }
        }
        struct FolderPost: Decodable {
            let name: String
            let id: String?
            let path: String?
            let pathInfo: [String: String]?
            enum CodingKeys: String, CodingKey { case name = "Name", id = "Id", path = "Path", pathInfo = "PathInfo" }
        }
        struct FolderReceipt: Decodable {
            let events: [String]
            let posts: [FolderPost]
            let rejected: [String]
            let writes: [Receipt.Write]
            let libraries: [Library]
        }
        func request(_ action: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("library-folder-fixture/\(action)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> FolderReceipt {
            try JSONDecoder().decode(FolderReceipt.self, from: try await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["Manage Libraries"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Manage Libraries"].waitForExistence(timeout: 10))
        tap(app.buttons.containing(.staticText, identifier: "Fixture Movies").firstMatch, in: app)
        let library = app.navigationBars["Fixture Movies"]
        XCTAssertTrue(library.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["/fixture-media/Original"].exists)
        let add = app.buttons["admin.library.addFolder"].firstMatch
        guard add.waitForExistence(timeout: 10) else { return XCTFail("Existing library should offer adding a server folder.") }
        let picker = app.navigationBars["Server Folder"]
        let confirmation = app.alerts["Add Server Folder"].firstMatch
        let folder = "/fixture-media/Archive, Second"
        let next = "/fixture-media/Third"

        tap(add, in: app)
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        tap(app.buttons["admin.server-path.cancel"].firstMatch, in: app)
        XCTAssertTrue(library.waitForExistence(timeout: 10))
        let browsingCanceled = try await state()
        XCTAssertTrue(browsingCanceled.posts.isEmpty)

        func stage(_ path: String) {
            tap(add, in: app)
            XCTAssertTrue(picker.waitForExistence(timeout: 10))
            tap(app.buttons["admin.server-path.entry./fixture-media"].firstMatch, in: app)
            tap(app.buttons["admin.server-path.entry.\(path)"].firstMatch, in: app)
            tap(app.buttons["Use This Folder"].firstMatch, in: app)
            XCTAssertTrue(confirmation.waitForExistence(timeout: 10))
            XCTAssertTrue(confirmation.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", path)).firstMatch.exists)
        }

        stage(folder)
        confirmation.buttons["Cancel"].tap()
        let confirmationCanceled = try await state()
        XCTAssertTrue(confirmationCanceled.posts.isEmpty)
        XCTAssertEqual(confirmationCanceled.libraries.first?.locations, ["/fixture-media/Original"])

        stage(folder)
        confirmation.buttons["Add Folder"].tap()
        XCTAssertTrue(app.staticTexts[folder].waitForExistence(timeout: 10))
        XCTAssertTrue(library.exists)
        XCTAssertTrue(app.staticTexts["/fixture-media/Original"].exists)
        let saved = try await state()
        let post = try XCTUnwrap(saved.posts.first)
        XCTAssertEqual(saved.posts.count, 1)
        XCTAssertEqual(post.name, "Fixture Movies")
        XCTAssertEqual(post.id, emby ? "fixture+movies" : nil)
        XCTAssertEqual(post.pathInfo, emby ? ["Path": folder] : nil)
        XCTAssertEqual(post.path, emby ? nil : folder)
        let mutation = try XCTUnwrap(saved.events.firstIndex(of: "post"))
        XCTAssertEqual(Array(saved.events[mutation...]), ["post", "inventory"])
        XCTAssertEqual(saved.libraries.map(\.itemID), ["fixture+movies", "fixture-peer"])
        XCTAssertEqual(saved.libraries.first?.locations, [folder, "/fixture-media/Original"])
        XCTAssertEqual(saved.libraries.last?.locations, ["/fixture-media/Peer"])
        XCTAssertEqual(saved.libraries.map { $0.options.unknown["generation"] }, [1, 2])

        stage(next)
        let beforeDenial = try await state()
        _ = try await request("revoke")
        confirmation.buttons["Add Folder"].tap()
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        let denied = try await state()
        XCTAssertEqual(denied.posts.count, 1)
        XCTAssertEqual(denied.events, beforeDenial.events)
        XCTAssertEqual(denied.libraries.first?.locations, saved.libraries.first?.locations)
        XCTAssertTrue(denied.rejected.isEmpty && denied.writes.isEmpty)
    }

    @MainActor
    func testEmbyGuideRefreshReconcilesOneUncertainStartAndRevokesAdministratorAccess() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_EMBY_GUIDE_REFRESH_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Emby guide refresh fixture.")
        }
        struct RefreshReceipt: Decodable {
            let events: [String]
            let starts: [String]
            let rejected: [String]
            let otherWrites: [Receipt.Write]
            let guideWrites: [String]
        }
        func request(_ action: String) async throws -> Data {
            let route = fixture.appendingPathComponent("emby-guide-refresh-fixture/\(action)")
            let (data, response) = try await URLSession.shared.data(from: route)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> RefreshReceipt {
            try JSONDecoder().decode(RefreshReceipt.self, from: try await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        tap(app.buttons["login.type"], in: app)
        tap(app.buttons["Emby"].firstMatch, in: app)
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["admin.emby.livetv.guide"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Guide Data Providers"].waitForExistence(timeout: 10))
        let refresh = app.buttons["admin.livetv.guide.refreshTask"].firstMatch
        for _ in 0..<5 where !refresh.exists { app.swipeUp() }
        guard refresh.waitForExistence(timeout: 10) else {
            return XCTFail("Emby Guide Data Providers should offer the configured server's guide refresh.")
        }
        let progress = app.staticTexts["admin.livetv.guide.refreshProgress"].firstMatch
        guard progress.waitForExistence(timeout: 10) else { return XCTFail("Expected Emby's reported refresh progress.") }
        XCTAssertEqual(progress.label, "37%")
        XCTAssertFalse(refresh.isEnabled)
        let running = try await state()
        XCTAssertTrue(running.starts.isEmpty)

        func waitUntilReady() async throws {
            for _ in 0..<40 {
                if refresh.isEnabled { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTAssertTrue(refresh.isEnabled)
        }

        _ = try await request("idle")
        try await waitUntilReady()
        tap(refresh, in: app)
        let check = app.buttons["Check Guide Refresh Status"].firstMatch
        XCTAssertTrue(check.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["The server did not confirm the guide refresh. Check the current status."].exists)
        XCTAssertFalse(refresh.isEnabled)
        let uncertain = try await state()
        XCTAssertEqual(uncertain.starts, ["emby+guide refresh"])
        let start = try XCTUnwrap(uncertain.events.firstIndex(of: "start"))
        XCTAssertGreaterThan(start, 0)
        XCTAssertEqual(Array(uncertain.events[(start - 1)...]), ["read", "start", "read"])
        try await Task.sleep(for: .seconds(1.3))
        let stillUncertain = try await state()
        XCTAssertEqual(stillUncertain.events, uncertain.events)
        XCTAssertEqual(stillUncertain.starts, uncertain.starts)

        _ = try await request("complete")
        tap(check, in: app)
        try await waitUntilReady()
        XCTAssertTrue(app.staticTexts["Guide data refresh started"].exists)
        let confirmed = try await state()
        XCTAssertEqual(confirmed.events, uncertain.events + ["read"])
        XCTAssertEqual(confirmed.starts, uncertain.starts)

        _ = try await request("revoke")
        tap(refresh, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(refresh.isEnabled)
        let denied = try await state()
        XCTAssertEqual(denied.events, confirmed.events)
        XCTAssertEqual(denied.starts, confirmed.starts)
        XCTAssertTrue(denied.rejected.isEmpty && denied.otherWrites.isEmpty && denied.guideWrites.isEmpty)
    }

    @MainActor
    func testJellyfinGuideRefreshShowsServerProgressAndStartsOnlyTheExactVisibleTask() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_GUIDE_REFRESH_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Jellyfin guide refresh fixture.")
        }
        struct RefreshReceipt: Decodable {
            let reads: [[String: [String]]]
            let starts: [String]
            let state: String
            let rejected: [String]
            let otherWrites: [Receipt.Write]
        }
        func request(_ action: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("guide-refresh-fixture/\(action)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> RefreshReceipt {
            try JSONDecoder().decode(RefreshReceipt.self, from: try await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["admin.livetv.guide"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Guide Data Providers"].waitForExistence(timeout: 10))
        let refresh = app.buttons["admin.livetv.guide.refreshTask"].firstMatch
        for _ in 0..<5 where !refresh.exists { app.swipeUp() }
        guard refresh.waitForExistence(timeout: 10) else {
            return XCTFail("Jellyfin XMLTV administration should offer the native guide refresh action.")
        }
        let progress = app.staticTexts["admin.livetv.guide.refreshProgress"].firstMatch
        @MainActor
        func expectProgress(_ value: String) async throws {
            for _ in 0..<40 {
                if progress.exists && progress.label == value { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTAssertEqual(progress.label, value)
        }
        @MainActor
        func waitUntilReady() async throws {
            for _ in 0..<40 {
                if refresh.isEnabled { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTAssertTrue(refresh.isEnabled)
        }

        try await expectProgress("40%")
        XCTAssertFalse(refresh.isEnabled)
        let running = try await state()
        XCTAssertTrue(running.starts.isEmpty)

        _ = try await request("idle")
        try await waitUntilReady()
        tap(refresh, in: app)
        try await expectProgress("65%")
        XCTAssertFalse(refresh.isEnabled)
        let started = try await state()
        XCTAssertEqual(started.starts, ["guide-refresh-fixture"])
        XCTAssertEqual(started.state, "Running")
        XCTAssertFalse(started.reads.isEmpty)
        XCTAssertTrue(started.reads.allSatisfy { $0 == ["isHidden": ["false"]] })
        XCTAssertTrue(started.rejected.isEmpty && started.otherWrites.isEmpty)

        _ = try await request("complete")
        try await waitUntilReady()
        let beforeRevocation = try await state()
        _ = try await request("revoke")
        tap(refresh, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(refresh.isEnabled)
        let denied = try await state()
        XCTAssertEqual(denied.starts, beforeRevocation.starts)
        XCTAssertEqual(denied.reads, beforeRevocation.reads)
        XCTAssertTrue(denied.rejected.isEmpty && denied.otherWrites.isEmpty)
    }

    @MainActor
    func testJellyfinSchedulesDirectShowsCountriesAndReadsOnlyTheSavedProviderLineups() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_SCHEDULES_DIRECT_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Schedules Direct read fixture.")
        }
        struct SchedulesReceipt: Decodable {
            let guideReads: Int
            let countries: Int
            let lineups: [[String: [String]]]
            let rejected: [String]
            let posts: [String]
            let otherWrites: [Receipt.Write]
        }
        func request(_ action: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("schedules-fixture/\(action)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> SchedulesReceipt {
            try JSONDecoder().decode(SchedulesReceipt.self, from: try await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        let guide = app.buttons["admin.livetv.guide"].firstMatch
        for _ in 0..<5 where !guide.exists || !guide.isHittable { app.swipeUp() }
        tap(guide, in: app)
        let inventory = app.navigationBars["Guide Data Providers"].firstMatch
        XCTAssertTrue(inventory.waitForExistence(timeout: 10))
        let countryRoute = app.buttons["admin.livetv.guide.schedulesDirect.countries"].firstMatch
        guard countryRoute.waitForExistence(timeout: 10) else {
            return XCTFail("Jellyfin Guide Data Providers should open Schedules Direct country availability.")
        }
        let initial = try await state()
        XCTAssertEqual(initial.countries, 0)
        XCTAssertTrue(initial.lineups.isEmpty && initial.posts.isEmpty)
        tap(countryRoute, in: app)
        let countries = app.navigationBars["Schedules Direct Countries"].firstMatch
        XCTAssertTrue(countries.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Canada"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["United States"].exists)
        XCTAssertFalse(app.staticTexts["Hidden fixture country"].exists || app.staticTexts["Malformed fixture country"].exists)
        let browsed = try await state()
        XCTAssertEqual(browsed.countries, 1)
        XCTAssertTrue(browsed.lineups.isEmpty && browsed.posts.isEmpty)
        tap(countries.buttons["BackButton"].firstMatch, in: app)
        XCTAssertTrue(inventory.waitForExistence(timeout: 10))

        let provider = app.navigationBars["Schedules Direct"].firstMatch
        let peer = app.buttons["admin.livetv.guide.schedulesDirect.provider.sd-peer"].firstMatch
        tap(peer, in: app)
        XCTAssertTrue(provider.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Schedules Direct account required"].waitForExistence(timeout: 10))
        let missingLogin = try await state()
        XCTAssertTrue(missingLogin.lineups.isEmpty && missingLogin.posts.isEmpty)
        tap(provider.buttons["BackButton"].firstMatch, in: app)
        XCTAssertTrue(inventory.waitForExistence(timeout: 10))

        let configured = app.buttons["admin.livetv.guide.schedulesDirect.provider.sd-one+live"].firstMatch
        tap(configured, in: app)
        XCTAssertTrue(provider.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Toronto Antenna"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Toronto Cable"].exists)
        XCTAssertFalse(app.staticTexts["fixture-account-sentinel"].exists || app.staticTexts["fixture-password-sentinel"].exists)
        XCTAssertTrue(app.secureTextFields.allElementsBoundByIndex.isEmpty)
        let lineups = try await state()
        XCTAssertEqual(lineups.lineups, [["Id": ["sd-one+live"], "Location": ["M5V 2T6"], "Country": ["CAN"]]])
        XCTAssertTrue(lineups.posts.isEmpty)

        _ = try await request("revoke")
        tap(app.buttons["admin.livetv.guide.schedulesDirect.refreshLineups"].firstMatch, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Toronto Antenna"].exists)
        let denied = try await state()
        XCTAssertEqual(denied.guideReads, lineups.guideReads)
        XCTAssertEqual(denied.countries, lineups.countries)
        XCTAssertEqual(denied.lineups, lineups.lineups)
        XCTAssertTrue(denied.posts.isEmpty && denied.rejected.isEmpty && denied.otherWrites.isEmpty)
    }

    @MainActor
    func testJellyfinXMLTVRemovalConfirmsExactProviderAndRequiresReadback() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_GUIDE_REMOVAL_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable XMLTV guide removal fixture.")
        }
        struct RemovalReceipt: Decodable {
            struct Provider: Decodable {
                let id: String

                enum CodingKeys: String, CodingKey { case id = "Id" }
            }

            let reads: Int
            let deletes: [String]
            let providers: [Provider]
            let rejected: [String]
            let posts: [Provider]
            let otherWrites: [Receipt.Write]
        }
        func request(_ action: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("guide-removal-fixture/\(action)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> RemovalReceipt {
            try JSONDecoder().decode(RemovalReceipt.self, from: try await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["admin.livetv.guide"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Guide Data Providers"].waitForExistence(timeout: 10))
        let first = app.buttons["admin.livetv.guide.edit.xmltv-one"].firstMatch
        let peer = app.buttons["admin.livetv.guide.edit.xmltv-peer"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertTrue(peer.exists)
        let alert = app.alerts["Delete guide provider"].firstMatch

        @MainActor
        func openRemoval(_ item: XCUIElement, id: String, path: String) {
            item.swipeLeft()
            let action = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@",
                "admin.livetv.guide.delete.\(id)", "Delete guide provider")).firstMatch
            guard action.waitForExistence(timeout: 10) else {
                return XCTFail("A saved XMLTV provider should offer an explicit deletion action.")
            }
            tap(action, in: app)
            XCTAssertTrue(alert.waitForExistence(timeout: 10))
            XCTAssertTrue(alert.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", path)).firstMatch.exists)
        }
        let confirm = alert.buttons["Delete"].firstMatch
        let refresh = app.buttons["Refresh"].firstMatch

        let before = try await state()
        openRemoval(first, id: "xmltv-one", path: "/srv/selected.xml")
        tap(alert.buttons["Cancel"].firstMatch, in: app)
        XCTAssertTrue(first.exists && peer.exists)
        let canceled = try await state()
        XCTAssertEqual(canceled.reads, before.reads)
        XCTAssertTrue(canceled.deletes.isEmpty)

        openRemoval(first, id: "xmltv-one", path: "/srv/selected.xml")
        tap(confirm, in: app)
        for _ in 0..<48 where first.exists { try await Task.sleep(for: .milliseconds(250)) }
        XCTAssertFalse(first.exists)
        XCTAssertTrue(peer.exists)
        let confirmed = try await state()
        XCTAssertEqual(confirmed.reads, before.reads + 2)
        XCTAssertEqual(confirmed.deletes, ["xmltv-one"])
        XCTAssertEqual(confirmed.providers.map(\.id), ["xmltv-peer"])

        openRemoval(peer, id: "xmltv-peer", path: "/srv/peer.xml")
        _ = try await request("replace-peer")
        tap(confirm, in: app)
        XCTAssertTrue(app.staticTexts["Guide provider changed on the server"].waitForExistence(timeout: 10))
        let replaced = try await state()
        XCTAssertEqual(replaced.deletes, ["xmltv-one"])

        tap(refresh, in: app)
        XCTAssertTrue(peer.waitForExistence(timeout: 10))
        openRemoval(peer, id: "xmltv-peer", path: "/srv/replacement.xml")
        _ = try await request("unconfirmed")
        tap(confirm, in: app)
        XCTAssertTrue(app.staticTexts["The server did not confirm the guide provider removal. Refresh the list before trying again."].waitForExistence(timeout: 10))
        let uncertain = try await state()
        XCTAssertEqual(uncertain.deletes, ["xmltv-one", "xmltv-peer"])
        XCTAssertEqual(uncertain.providers.map(\.id), ["xmltv-peer"])

        tap(refresh, in: app)
        XCTAssertTrue(peer.waitForExistence(timeout: 10))
        openRemoval(peer, id: "xmltv-peer", path: "/srv/replacement.xml")
        let beforeRevocation = try await state()
        _ = try await request("revoke")
        tap(confirm, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        let denied = try await state()
        XCTAssertEqual(denied.deletes, beforeRevocation.deletes)
        XCTAssertEqual(denied.reads, beforeRevocation.reads)
        XCTAssertTrue(denied.rejected.isEmpty && denied.posts.isEmpty && denied.otherWrites.isEmpty)
    }

    @MainActor
    func testJellyfinXMLTVServerFilePickerStagesOnlyAValidatedReadableFile() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_GUIDE_FILE_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable XMLTV server file picker fixture.")
        }
        struct FileReceipt: Decodable {
            struct Provider: Decodable {
                let id: String
                let path: String

                enum CodingKeys: String, CodingKey { case id = "Id", path = "Path" }
            }

            let browse: [String]
            let validations: [String]
            let posts: [Provider]
            let rejected: [String]
            let otherWrites: [Receipt.Write]
        }
        func request(_ action: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("guide-file-fixture/\(action)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> FileReceipt {
            try JSONDecoder().decode(FileReceipt.self, from: try await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["admin.livetv.guide"].firstMatch, in: app)
        let existing = app.buttons["admin.livetv.guide.edit.xmltv-one"].firstMatch
        tap(existing, in: app)
        XCTAssertTrue(app.navigationBars["XMLTV"].waitForExistence(timeout: 10))
        let browse = app.buttons["admin.livetv.guide.browseFile"].firstMatch
        guard browse.waitForExistence(timeout: 10) else {
            return XCTFail("The native XMLTV form should offer a server file picker.")
        }
        let source = app.textFields["admin.livetv.guide.field.Path"].firstMatch
        let save = app.buttons["admin.livetv.guide.save"].firstMatch
        let picker = app.navigationBars["Server File"].firstMatch
        let cancel = app.buttons["admin.server-path.cancel"].firstMatch
        let updated = app.buttons["admin.server-path.entry./srv/edited.xml"].firstMatch
        XCTAssertEqual(source.value as? String, "/srv/previous.xml")

        @MainActor
        func openFiles() {
            tap(browse, in: app)
            XCTAssertTrue(picker.waitForExistence(timeout: 10))
            tap(app.buttons["admin.server-path.entry./"].firstMatch, in: app)
            tap(app.buttons["admin.server-path.entry./srv"].firstMatch, in: app)
            XCTAssertTrue(updated.waitForExistence(timeout: 10))
        }

        openFiles()
        XCTAssertFalse(app.buttons["admin.server-path.entry.https://source.invalid/remote.xml"].exists)
        XCTAssertFalse(app.buttons["admin.server-path.entry./srv/unknown.xml"].exists)
        tap(app.buttons["admin.server-path.entry./srv/archive"].firstMatch, in: app)
        XCTAssertTrue(app.staticTexts["No files or folders to display."].waitForExistence(timeout: 10))
        tap(app.buttons["admin.server-path.parent"].firstMatch, in: app)
        XCTAssertTrue(updated.waitForExistence(timeout: 10))
        let beforeChoice = try await state()
        XCTAssertEqual(beforeChoice.browse, ["drives", "directory /", "directory /srv", "directory /srv/archive",
                                             "parent /srv/archive", "directory /srv"])
        XCTAssertTrue(beforeChoice.validations.isEmpty && beforeChoice.posts.isEmpty)
        tap(app.buttons["admin.server-path.entry./srv/missing.xml"].firstMatch, in: app)
        XCTAssertTrue(app.staticTexts["Could not validate this server file"].waitForExistence(timeout: 10))
        tap(cancel, in: app)
        XCTAssertTrue(source.waitForExistence(timeout: 10))
        XCTAssertEqual(source.value as? String, "/srv/previous.xml")
        XCTAssertFalse(save.isEnabled)
        let canceled = try await state()
        XCTAssertEqual(canceled.validations, ["/srv/missing.xml"])
        XCTAssertTrue(canceled.posts.isEmpty)

        openFiles()
        tap(updated, in: app)
        XCTAssertTrue(source.waitForExistence(timeout: 10))
        XCTAssertEqual(source.value as? String, "/srv/edited.xml")
        XCTAssertTrue(save.isEnabled)
        let staged = try await state()
        XCTAssertEqual(staged.validations, ["/srv/missing.xml", "/srv/edited.xml"])
        XCTAssertTrue(staged.posts.isEmpty)
        tap(save, in: app)
        XCTAssertTrue(app.navigationBars["Guide Data Providers"].waitForExistence(timeout: 10))
        let saved = try await state()
        XCTAssertEqual(saved.posts.count, 1)
        XCTAssertEqual(saved.posts.first?.id, "xmltv-one")
        XCTAssertEqual(saved.posts.first?.path, "/srv/edited.xml")

        tap(existing, in: app)
        openFiles()
        let beforeRevocation = try await state()
        _ = try await request("revoke")
        tap(updated, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        let denied = try await state()
        XCTAssertEqual(denied.browse, beforeRevocation.browse)
        XCTAssertEqual(denied.validations, beforeRevocation.validations)
        XCTAssertEqual(denied.posts.count, 1)
        XCTAssertTrue(denied.rejected.isEmpty && denied.otherWrites.isEmpty)
    }

    @MainActor
    func testJellyfinXMLTVMappingConfirmsTheExactProviderAndPair() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_MAPPING_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Jellyfin XMLTV channel mapping fixture.")
        }
        struct MappingReceipt: Decodable, Equatable {
            let options: [String]
            let posts: [[String: String]]
            let rejected: [String]
            let otherWrites: [[String: String]]
        }
        func request(_ action: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("mapping-fixture/\(action)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> MappingReceipt {
            try JSONDecoder().decode(MappingReceipt.self, from: try await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["admin.livetv.guide"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Guide Data Providers"].waitForExistence(timeout: 10))
        let first = app.buttons["admin.livetv.guide.mapping.xmltv-one"].firstMatch
        let peer = app.buttons["admin.livetv.guide.mapping.xmltv-peer"].firstMatch
        guard first.waitForExistence(timeout: 10) else {
            return XCTFail("A saved XMLTV guide provider should offer native channel mapping.")
        }
        let channel = app.buttons["admin.livetv.mapping.tuner.m3u-main"].firstMatch
        let map = app.buttons["admin.livetv.mapping.save"].firstMatch
        let cancel = app.buttons["admin.livetv.mapping.cancel"].firstMatch
        let navigation = app.navigationBars["Map Channels"].firstMatch
        func expectMapping(_ label: String) async throws {
            for _ in 0..<28 {
                if channel.exists && channel.value as? String == label { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTAssertEqual(channel.value as? String, label)
        }

        tap(peer, in: app)
        try await expectMapping("Peer Only")
        tap(channel, in: app)
        XCTAssertTrue(app.buttons["admin.livetv.mapping.option.peer.only"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["admin.livetv.mapping.option.verify.one"].exists)
        tap(cancel, in: app)
        let back = navigation.buttons["Guide Data Providers"].firstMatch
        tap(back.exists ? back : navigation.buttons.firstMatch, in: app)

        tap(first, in: app)
        try await expectMapping("Verify One")
        tap(channel, in: app)
        let target = app.buttons["admin.livetv.mapping.option.verify.two"].firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["admin.livetv.mapping.option.peer.only"].exists)
        XCTAssertFalse(map.isEnabled)
        tap(target, in: app)
        XCTAssertTrue(map.isEnabled)
        let staged = try await state()
        XCTAssertEqual(staged.options, ["xmltv-peer", "xmltv-one"])
        XCTAssertTrue(staged.posts.isEmpty)
        tap(cancel, in: app)
        try await expectMapping("Verify One")
        let canceled = try await state()
        XCTAssertEqual(canceled, staged)

        tap(channel, in: app)
        tap(target, in: app)
        tap(map, in: app)
        try await expectMapping("Verify Two")
        let saved = try await state()
        XCTAssertEqual(saved.options, ["xmltv-peer", "xmltv-one", "xmltv-one"])
        XCTAssertEqual(saved.posts, [["ProviderId": "xmltv-one", "TunerChannelId": "m3u-main", "ProviderChannelId": "verify.two"]])
        XCTAssertTrue(saved.rejected.isEmpty && saved.otherWrites.isEmpty)

        tap(channel, in: app)
        tap(app.buttons["admin.livetv.mapping.option.verify.one"].firstMatch, in: app)
        _ = try await request("revoke")
        tap(map, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        let denied = try await state()
        XCTAssertEqual(denied, saved)
    }

    @MainActor
    func testJellyfinXMLTVGuideDataUsesServerDefaultsAndPreservesExistingMappings() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_GUIDE_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Live TV guide data fixture.")
        }
        struct GuideReceipt: Decodable {
            struct Provider: Decodable {
                struct Mapping: Decodable, Equatable {
                    let name: String
                    let value: String

                    enum CodingKeys: String, CodingKey { case name = "Name", value = "Value" }
                }
                struct Future: Decodable { let revision: Int }
                let id: String?
                let type: String
                let path: String
                let movieCategories: [String]?
                let kidsCategories: [String]?
                let enableAllTuners: Bool?
                let enabledTuners: [String]?
                let channelMappings: [Mapping]
                let futureDefault: Future?
                let providerFuture: Future?

                enum CodingKeys: String, CodingKey {
                    case id = "Id", type = "Type", path = "Path"
                    case movieCategories = "MovieCategories", kidsCategories = "KidsCategories"
                    case enableAllTuners = "EnableAllTuners", enabledTuners = "EnabledTuners"
                    case channelMappings = "ChannelMappings", futureDefault = "FutureDefault", providerFuture = "ProviderFuture"
                }
            }
            let reads: Int
            let defaults: Int
            let posts: [Provider]
            let rejected: [String]
            let otherWrites: [Receipt.Write]
        }
        func request(_ action: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("guide-fixture/\(action)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> GuideReceipt {
            try JSONDecoder().decode(GuideReceipt.self, from: try await request("state"))
        }

        let emby = fixture.path.hasSuffix("/emby")
        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        let route = app.buttons["admin.livetv.guide"].firstMatch
        if emby {
            let transcoding = app.buttons["admin.emby.encoding.open"].firstMatch
            let branding = app.buttons["admin.branding.open"].firstMatch
            for _ in 0..<5 where !transcoding.exists { app.swipeUp() }
            XCTAssertTrue(transcoding.waitForExistence(timeout: 10))
            XCTAssertFalse(route.exists)
            for _ in 0..<5 where !branding.exists { app.swipeUp(); XCTAssertFalse(route.exists) }
            XCTAssertTrue(branding.waitForExistence(timeout: 10))
            XCTAssertFalse(route.exists)
            let receipt = try await state()
            XCTAssertEqual(receipt.reads, 0)
            XCTAssertEqual(receipt.defaults, 0)
            XCTAssertTrue(receipt.posts.isEmpty && receipt.rejected.isEmpty && receipt.otherWrites.isEmpty)
            return
        }
        for _ in 0..<5 where !route.exists || !route.isHittable { app.swipeUp() }
        guard route.waitForExistence(timeout: 10) else {
            return XCTFail("Jellyfin Server Administration should open its native guide data providers.")
        }
        tap(route, in: app)
        let inventory = app.navigationBars["Guide Data Providers"]
        XCTAssertTrue(inventory.waitForExistence(timeout: 10))
        let existing = app.buttons["admin.livetv.guide.edit.xmltv-one"].firstMatch
        XCTAssertTrue(existing.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Schedules Direct"].exists)
        XCTAssertFalse(app.buttons["admin.livetv.guide.edit.sd-two"].exists)
        let initial = try await state()
        XCTAssertEqual(initial.defaults, 0)
        XCTAssertTrue(initial.posts.isEmpty)

        tap(app.buttons["admin.livetv.guide.add"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["XMLTV"].waitForExistence(timeout: 10))
        let source = app.textFields["admin.livetv.guide.field.Path"].firstMatch
        let movies = app.textFields["admin.livetv.guide.field.MovieCategories"].firstMatch
        XCTAssertEqual(movies.value as? String, "movie|movies")
        let save = app.buttons["admin.livetv.guide.save"].firstMatch
        XCTAssertFalse(save.isEnabled)
        tap(source, in: app)
        source.typeText("/srv/guide.xml")
        XCTAssertTrue(save.isEnabled)
        let staged = try await state()
        XCTAssertEqual(staged.defaults, 1)
        XCTAssertTrue(staged.posts.isEmpty)
        tap(save, in: app)
        XCTAssertTrue(inventory.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["admin.livetv.guide.edit.xmltv-created"].waitForExistence(timeout: 10))
        let created = try await state()
        XCTAssertEqual(created.posts.count, 1)
        let added = try XCTUnwrap(created.posts.first)
        XCTAssertNil(added.id)
        XCTAssertEqual(added.type, "xmltv")
        XCTAssertEqual(added.path, "/srv/guide.xml")
        XCTAssertEqual(added.movieCategories, ["movie", "movies"])
        XCTAssertEqual(added.kidsCategories, ["kids", "family"])
        XCTAssertEqual(added.enableAllTuners, true)
        XCTAssertEqual(added.enabledTuners, [])
        XCTAssertEqual(added.futureDefault?.revision, 3)

        tap(existing, in: app)
        XCTAssertTrue(app.navigationBars["XMLTV"].waitForExistence(timeout: 10))
        tap(source, in: app)
        let oldPath = try XCTUnwrap(source.value as? String)
        XCTAssertEqual(oldPath, "/srv/previous.xml")
        source.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: oldPath.count))
        source.typeText("/srv/edited.xml")
        _ = try await request("concurrent")
        tap(save, in: app)
        XCTAssertTrue(inventory.waitForExistence(timeout: 10))
        let saved = try await state()
        XCTAssertEqual(saved.posts.count, 2)
        let edited = try XCTUnwrap(saved.posts.last)
        XCTAssertEqual(edited.id, "xmltv-one")
        XCTAssertEqual(edited.path, "/srv/edited.xml")
        XCTAssertEqual(edited.channelMappings, [.init(name: "channel-one", value: "verify.two")])
        XCTAssertEqual(edited.providerFuture?.revision, 2)
        XCTAssertEqual(edited.enableAllTuners, true)
        XCTAssertEqual(edited.enabledTuners, [])
        XCTAssertTrue(saved.rejected.isEmpty && saved.otherWrites.isEmpty)

        tap(existing, in: app)
        XCTAssertTrue(app.navigationBars["XMLTV"].waitForExistence(timeout: 10))
        tap(source, in: app)
        source.typeText(".denied")
        let beforeRevocation = try await state()
        _ = try await request("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        let denied = try await state()
        XCTAssertEqual(denied.reads, beforeRevocation.reads)
        XCTAssertEqual(denied.defaults, beforeRevocation.defaults)
        XCTAssertEqual(denied.posts.count, beforeRevocation.posts.count)
        XCTAssertTrue(denied.rejected.isEmpty && denied.otherWrites.isEmpty)
    }

    @MainActor
    func testJellyfinRecordingFoldersRequireARealWritableDirectoryAndExplicitSave() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_RECORDING_FOLDERS_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable recording folders fixture.")
        }
        struct FolderReceipt: Decodable {
            struct Validation: Decodable, Equatable {
                let path: String
                let phase: String
            }

            struct Saved: Decodable {
                struct Future: Decodable { let revision: Int }
                let recording: String
                let movie: String
                let series: String
                let guideDays: Int
                let future: Future

                enum CodingKeys: String, CodingKey {
                    case recording = "RecordingPath", movie = "MovieRecordingPath", series = "SeriesRecordingPath"
                    case guideDays = "GuideDays", future = "Future"
                }
            }

            let reads: Int
            let browse: [String]
            let validations: [Validation]
            let posts: [Saved]
            let rejected: [String]
            let otherWrites: [Receipt.Write]
        }
        func request(_ action: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("recording-folders-fixture/\(action)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> FolderReceipt {
            try JSONDecoder().decode(FolderReceipt.self, from: try await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        let route = app.buttons["admin.livetv.recordingDefaults.open"].firstMatch
        for _ in 0..<5 where !route.exists || !route.isHittable { app.swipeUp() }
        tap(route, in: app)
        XCTAssertTrue(app.navigationBars["Recording Settings"].waitForExistence(timeout: 10))
        let browseRecording = app.buttons["admin.livetv.recordingDefaults.browse.RecordingPath"].firstMatch
        for _ in 0..<2 where !browseRecording.exists { app.swipeUp() }
        guard browseRecording.waitForExistence(timeout: 10) else {
            return XCTFail("Recording Settings should browse and save the Jellyfin output directories.")
        }

        let current = "/recordings"
        let writable = current + "/daily + archive"
        let readOnly = current + "/read-only"
        let file = current + "/movie.mkv"
        let peer = "/movies/current"
        let peerChoice = peer + "/selected"
        let output = app.textFields["admin.livetv.recordingDefaults.field.RecordingPath"].firstMatch
        let movie = app.textFields["admin.livetv.recordingDefaults.field.MovieRecordingPath"].firstMatch
        let series = app.textFields["admin.livetv.recordingDefaults.field.SeriesRecordingPath"].firstMatch
        let save = app.buttons["admin.livetv.recordingDefaults.save"].firstMatch
        let picker = app.navigationBars["Server Folder"].firstMatch
        let useFolder = app.buttons["Use This Folder"].firstMatch
        let chooseTyped = app.buttons["Add This Path"].firstMatch
        let cancel = app.buttons["admin.server-path.cancel"].firstMatch
        XCTAssertEqual(output.value as? String, current)
        XCTAssertEqual(movie.value as? String, "/movies")
        XCTAssertEqual(series.value as? String, "/series")
        XCTAssertFalse(save.isEnabled)

        tap(browseRecording, in: app)
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        let readOnlyRow = app.buttons["admin.server-path.entry.\(readOnly)"].firstMatch
        tap(readOnlyRow, in: app)
        XCTAssertTrue(app.staticTexts[readOnly].waitForExistence(timeout: 10))
        tap(useFolder, in: app)
        XCTAssertTrue(app.staticTexts["The server returned HTTP 500."].waitForExistence(timeout: 10))
        let typed = app.textFields["Server Folder Path"].firstMatch
        for _ in 0..<4 where !typed.exists || !typed.isHittable { app.swipeDown() }
        XCTAssertEqual(typed.value as? String, current)
        typed.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        typed.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        typed.typeText(file)
        XCTAssertEqual(typed.value as? String, file)
        tap(chooseTyped, in: app)
        XCTAssertTrue(app.staticTexts["The server couldn’t find the requested item or endpoint."].waitForExistence(timeout: 10))
        tap(cancel, in: app)
        XCTAssertTrue(output.waitForExistence(timeout: 10))
        XCTAssertEqual(output.value as? String, current)
        XCTAssertFalse(save.isEnabled)
        let rejected = try await state()
        XCTAssertEqual(rejected.validations, [.init(path: readOnly, phase: "directory"),
                                               .init(path: readOnly, phase: "writable"),
                                               .init(path: file, phase: "directory")])
        XCTAssertTrue(rejected.posts.isEmpty)

        tap(browseRecording, in: app)
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        tap(app.buttons["admin.server-path.entry.\(writable)"].firstMatch, in: app)
        XCTAssertTrue(app.staticTexts[writable].waitForExistence(timeout: 10))
        tap(useFolder, in: app)
        XCTAssertTrue(output.waitForExistence(timeout: 10))
        XCTAssertEqual(output.value as? String, writable)
        XCTAssertTrue(save.isEnabled)
        let staged = try await state()
        let selectedValidations: [FolderReceipt.Validation] = [.init(path: writable, phase: "directory"),
                                                               .init(path: writable, phase: "writable")]
        XCTAssertEqual(staged.validations, rejected.validations + selectedValidations)
        XCTAssertTrue(staged.posts.isEmpty)
        _ = try await request("concurrent")
        tap(save, in: app)
        for _ in 0..<3 where !app.staticTexts["Recording Settings Saved"].exists { app.swipeDown() }
        XCTAssertTrue(app.staticTexts["Recording Settings Saved"].waitForExistence(timeout: 10))
        let saved = try await state()
        XCTAssertEqual(saved.validations, staged.validations + selectedValidations)
        XCTAssertEqual(saved.posts.count, 1)
        let payload = try XCTUnwrap(saved.posts.first)
        XCTAssertEqual(payload.recording, writable)
        XCTAssertEqual(payload.movie, peer)
        XCTAssertEqual(payload.series, "/series")
        XCTAssertEqual(payload.guideDays, 6)
        XCTAssertEqual(payload.future.revision, 2)

        let browseMovie = app.buttons["admin.livetv.recordingDefaults.browse.MovieRecordingPath"].firstMatch
        tap(browseMovie, in: app)
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        tap(app.buttons["admin.server-path.entry.\(peerChoice)"].firstMatch, in: app)
        XCTAssertTrue(app.staticTexts[peerChoice].waitForExistence(timeout: 10))
        tap(useFolder, in: app)
        XCTAssertTrue(movie.waitForExistence(timeout: 10))
        XCTAssertEqual(movie.value as? String, peerChoice)
        let beforeRevocation = try await state()
        _ = try await request("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        let denied = try await state()
        XCTAssertEqual(denied.reads, beforeRevocation.reads)
        XCTAssertEqual(denied.validations, beforeRevocation.validations)
        XCTAssertEqual(denied.posts.count, 1)
        XCTAssertTrue(denied.rejected.isEmpty && denied.otherWrites.isEmpty)
    }

    @MainActor
    func testEmbyRecordingDefaultsConfirmOmittedAutomaticAndExactFractionalPadding() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_RECORDING_DEFAULTS_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1", fixture.path.hasSuffix("/emby") else {
            throw XCTSkip("Run with the disposable Emby recording defaults fixture.")
        }
        struct RecordingReceipt: Decodable {
            struct Saved: Decodable {
                struct Future: Decodable { let revision: Int }
                struct Tuner: Decodable {
                    let id: String
                    enum CodingKeys: String, CodingKey { case id = "Id" }
                }
                let guideDays: Int?
                let wake: Bool
                let pre: Int
                let post: Int
                let path: String
                let tuners: [Tuner]
                let future: Future

                enum CodingKeys: String, CodingKey {
                    case guideDays = "GuideDays", wake = "WakeServer", pre = "PrePaddingSeconds"
                    case post = "PostPaddingSeconds", path = "RecordingPath", tuners = "TunerHosts", future = "Future"
                }
            }

            let reads: Int
            let posts: [Saved]
            let readbackKeys: [String]
            let rejected: [String]
            let otherWrites: [Receipt.Write]
        }
        func request(_ action: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("recording-defaults-fixture/\(action)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> RecordingReceipt {
            try JSONDecoder().decode(RecordingReceipt.self, from: try await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        tap(app.buttons["login.type"], in: app)
        tap(app.buttons["Emby"].firstMatch, in: app)
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        let route = app.buttons["admin.emby.livetv.recordingDefaults.open"].firstMatch
        for _ in 0..<5 where !route.exists || !route.isHittable { app.swipeUp() }
        guard route.waitForExistence(timeout: 10) else {
            return XCTFail("Emby should open native guide and recording defaults from its Server Administration.")
        }
        tap(route, in: app)
        XCTAssertTrue(app.navigationBars["Recording Settings"].waitForExistence(timeout: 10))
        let guide = app.buttons["admin.emby.livetv.recordingDefaults.field.GuideDays"].firstMatch
        let wake = app.switches["admin.emby.livetv.recordingDefaults.field.WakeServer"].firstMatch
        let pre = app.textFields["admin.emby.livetv.recordingDefaults.field.PrePaddingSeconds"].firstMatch
        let post = app.textFields["admin.emby.livetv.recordingDefaults.field.PostPaddingSeconds"].firstMatch
        let save = app.buttons["admin.emby.livetv.recordingDefaults.save"].firstMatch
        XCTAssertTrue(guide.waitForExistence(timeout: 10))
        XCTAssertEqual(guide.value as? String, "21 days")
        XCTAssertEqual(pre.value as? String, "1.5")
        XCTAssertEqual(post.value as? String, "2.5")
        XCTAssertEqual(wake.value as? String, "1")
        XCTAssertFalse(save.isEnabled)
        XCTAssertFalse(app.textFields["admin.emby.livetv.recordingDefaults.field.RecordingPath"].exists)

        tap(guide, in: app)
        let automatic = app.buttons["Automatic"].firstMatch
        XCTAssertTrue(app.buttons["21 days"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["14 days"].firstMatch.exists)
        XCTAssertFalse(app.buttons["15 days"].exists)
        tap(automatic, in: app)
        wake.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        XCTAssertEqual(wake.value as? String, "0")
        pre.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        pre.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3))
        XCTAssertTrue(app.staticTexts["Enter a nonnegative number of minutes for recording padding."].waitForExistence(timeout: 10))
        XCTAssertFalse(save.isEnabled, "An empty edited padding value is invalid.")
        pre.typeText("1.25")
        XCTAssertEqual(pre.value as? String, "1.25")
        XCTAssertTrue(save.isEnabled)
        let staged = try await state()
        XCTAssertTrue(staged.posts.isEmpty)
        _ = try await request("concurrent")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Recording Settings Saved"].waitForExistence(timeout: 10))
        let saved = try await state()
        let payload = try XCTUnwrap(saved.posts.first)
        XCTAssertEqual(saved.posts.count, 1)
        XCTAssertEqual(saved.reads, staged.reads + 2)
        XCTAssertFalse(saved.readbackKeys.contains("GuideDays"))
        XCTAssertEqual(guide.value as? String, "Automatic")
        XCTAssertNil(payload.guideDays)
        XCTAssertFalse(payload.wake)
        XCTAssertEqual(payload.pre, 75)
        XCTAssertEqual(payload.post, 210)
        XCTAssertEqual(payload.path, "/recordings")
        XCTAssertEqual(payload.tuners.map(\.id), ["one", "peer"])
        XCTAssertEqual(payload.future.revision, 2)
        XCTAssertEqual(post.value as? String, "3.5")

        wake.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        XCTAssertEqual(wake.value as? String, "1")
        XCTAssertTrue(save.isEnabled)
        _ = try await request("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        let denied = try await state()
        XCTAssertEqual(denied.reads, saved.reads)
        XCTAssertEqual(denied.posts.count, 1)
        XCTAssertTrue(denied.rejected.isEmpty && denied.otherWrites.isEmpty)
    }

    @MainActor
    func testJellyfinRecordingDefaultsSaveOnlyTheExactGuideAndFractionalPaddingEdits() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_RECORDING_DEFAULTS_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Live TV recording defaults fixture.")
        }
        struct RecordingReceipt: Decodable {
            struct Saved: Decodable {
                struct Future: Decodable { let revision: Int }
                struct Tuner: Decodable {
                    let id: String
                    enum CodingKeys: String, CodingKey { case id = "Id" }
                }
                let guideDays: Int?
                let wake: Bool
                let pre: Int
                let post: Int
                let path: String
                let tuners: [Tuner]
                let future: Future

                enum CodingKeys: String, CodingKey {
                    case guideDays = "GuideDays", wake = "WakeServer", pre = "PrePaddingSeconds"
                    case post = "PostPaddingSeconds", path = "RecordingPath", tuners = "TunerHosts", future = "Future"
                }
            }

            let reads: Int
            let posts: [Saved]
            let rejected: [String]
            let otherWrites: [Receipt.Write]
        }
        func request(_ action: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("recording-defaults-fixture/\(action)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> RecordingReceipt {
            try JSONDecoder().decode(RecordingReceipt.self, from: try await request("state"))
        }

        let emby = fixture.path.hasSuffix("/emby")
        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        let route = app.buttons["admin.livetv.recordingDefaults.open"].firstMatch
        if emby {
            let transcoding = app.buttons["admin.emby.encoding.open"].firstMatch
            let branding = app.buttons["admin.branding.open"].firstMatch
            for _ in 0..<5 where !transcoding.exists { app.swipeUp() }
            XCTAssertTrue(transcoding.waitForExistence(timeout: 10))
            XCTAssertFalse(route.exists)
            for _ in 0..<5 where !branding.exists {
                app.swipeUp()
                XCTAssertFalse(route.exists)
            }
            XCTAssertTrue(branding.waitForExistence(timeout: 10))
            XCTAssertFalse(route.exists)
            let isolated = try await state()
            XCTAssertEqual(isolated.reads, 0)
            XCTAssertTrue(isolated.posts.isEmpty && isolated.rejected.isEmpty && isolated.otherWrites.isEmpty)
            return
        }
        for _ in 0..<5 where !route.exists || !route.isHittable { app.swipeUp() }
        guard route.waitForExistence(timeout: 10) else {
            return XCTFail("Jellyfin should open native guide and recording defaults from Server Administration.")
        }
        tap(route, in: app)
        XCTAssertTrue(app.navigationBars["Recording Settings"].waitForExistence(timeout: 10))
        let guide = app.buttons["admin.livetv.recordingDefaults.field.GuideDays"].firstMatch
        let wake = app.switches["admin.livetv.recordingDefaults.field.WakeServer"].firstMatch
        let pre = app.textFields["admin.livetv.recordingDefaults.field.PrePaddingSeconds"].firstMatch
        let post = app.textFields["admin.livetv.recordingDefaults.field.PostPaddingSeconds"].firstMatch
        let save = app.buttons["admin.livetv.recordingDefaults.save"].firstMatch
        XCTAssertTrue(guide.waitForExistence(timeout: 10))
        XCTAssertEqual(guide.value as? String, "21 days")
        XCTAssertEqual(pre.value as? String, "1.5")
        XCTAssertEqual(post.value as? String, "2.5")
        XCTAssertEqual(wake.value as? String, "0")
        XCTAssertFalse(save.isEnabled)

        tap(guide, in: app)
        let automatic = app.buttons["Automatic"].firstMatch
        XCTAssertTrue(app.buttons["21 days"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["14 days"].firstMatch.exists)
        XCTAssertFalse(app.buttons["15 days"].exists)
        tap(automatic, in: app)
        wake.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        XCTAssertEqual(wake.value as? String, "1")
        pre.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        pre.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3))
        XCTAssertTrue(app.staticTexts["Enter a nonnegative number of minutes for recording padding."].waitForExistence(timeout: 10))
        XCTAssertFalse(save.isEnabled, "An empty edited padding value is invalid.")
        pre.typeText("1.25")
        XCTAssertEqual(pre.value as? String, "1.25")
        XCTAssertTrue(save.isEnabled)
        let staged = try await state()
        XCTAssertTrue(staged.posts.isEmpty)
        _ = try await request("concurrent")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Recording Settings Saved"].waitForExistence(timeout: 10))
        let saved = try await state()
        let payload = try XCTUnwrap(saved.posts.first)
        XCTAssertEqual(saved.posts.count, 1)
        XCTAssertNil(payload.guideDays)
        XCTAssertTrue(payload.wake)
        XCTAssertEqual(payload.pre, 75)
        XCTAssertEqual(payload.post, 210)
        XCTAssertEqual(payload.path, "/recordings")
        XCTAssertEqual(payload.tuners.map(\.id), ["one", "peer"])
        XCTAssertEqual(payload.future.revision, 2)
        XCTAssertEqual(post.value as? String, "3.5")

        wake.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        XCTAssertEqual(wake.value as? String, "0")
        XCTAssertTrue(save.isEnabled)
        _ = try await request("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        let denied = try await state()
        XCTAssertEqual(denied.reads, saved.reads)
        XCTAssertEqual(denied.posts.count, 1)
        XCTAssertTrue(denied.rejected.isEmpty && denied.otherWrites.isEmpty)
    }

    @MainActor
    func testJellyfinDiscoveryStagesOnlyACurrentUnconfiguredTunerUntilExplicitSave() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_DISCOVER_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable tuner discovery fixture.")
        }
        struct DiscoverReceipt: Decodable {
            struct Added: Decodable {
                let id: String?
                let deviceID: String
                let address: String
                let type: String
                let tunerCount: Int

                enum CodingKeys: String, CodingKey {
                    case id = "Id", deviceID = "DeviceId", address = "Url", type = "Type", tunerCount = "TunerCount"
                }
            }

            let scans: [String]
            let posts: [Added]
            let deletes: [String]
            let hostIds: [String]
            let rejected: [String]
            let otherWrites: [Receipt.Write]
        }
        func request(_ action: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("discover-fixture/\(action)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> DiscoverReceipt {
            try JSONDecoder().decode(DiscoverReceipt.self, from: try await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        let route = app.buttons["admin.livetv.tuners"].firstMatch
        for _ in 0..<5 where !route.exists || !route.isHittable { app.swipeUp() }
        tap(route, in: app)
        let inventory = app.navigationBars["Tuner Devices"].firstMatch
        XCTAssertTrue(inventory.waitForExistence(timeout: 10))
        let discover = app.buttons["admin.livetv.tuner.discover"].firstMatch
        guard discover.waitForExistence(timeout: 10) else {
            return XCTFail("Jellyfin Tuner Devices should offer explicit detection.")
        }

        let empty = app.staticTexts["No new devices found"].firstMatch
        let candidate = app.buttons["admin.livetv.tuner.discovered.1000ab03.add"].firstMatch
        let editor = app.navigationBars["Add HDHomeRun Tuner"].firstMatch
        let source = app.textFields["admin.livetv.tuner.hdhomerun.address"].firstMatch
        let save = app.buttons["admin.livetv.tuner.hdhomerun.save"].firstMatch
        let manualAdd = app.buttons["admin.livetv.tuner.add.hdhomerun"].firstMatch
        XCTAssertTrue(manualAdd.exists)
        let initial = try await state()
        XCTAssertTrue(initial.scans.isEmpty && initial.posts.isEmpty)
        tap(discover, in: app)
        XCTAssertTrue(empty.waitForExistence(timeout: 10))
        let noResults = try await state()
        XCTAssertEqual(noResults.scans, ["empty"])
        XCTAssertTrue(noResults.posts.isEmpty)

        _ = try await request("available")
        tap(discover, in: app)
        XCTAssertTrue(candidate.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Already configured duplicate"].exists)
        XCTAssertFalse(app.staticTexts["Ambiguous result one"].exists)
        XCTAssertFalse(app.staticTexts["Ambiguous result two"].exists)
        let detected = try await state()
        XCTAssertEqual(detected.scans, ["empty", "available"])
        XCTAssertTrue(detected.posts.isEmpty)
        tap(candidate, in: app)
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        XCTAssertEqual(source.value as? String, "http://10.0.0.90")
        XCTAssertFalse(source.isEnabled)
        XCTAssertEqual(app.textFields["admin.livetv.tuner.hdhomerun.name"].value as? String, "Discovered antenna")
        tap(editor.buttons["BackButton"].firstMatch, in: app)
        XCTAssertTrue(inventory.waitForExistence(timeout: 10))
        let canceled = try await state()
        XCTAssertEqual(canceled.scans, detected.scans)
        XCTAssertTrue(canceled.posts.isEmpty)

        tap(candidate, in: app)
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        _ = try await request("disappeared")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Discovered tuner changed or is no longer available"].waitForExistence(timeout: 10))
        let stale = try await state()
        XCTAssertEqual(stale.scans, ["empty", "available", "disappeared"])
        XCTAssertTrue(stale.posts.isEmpty)
        tap(app.buttons["Refresh Tuner List"].firstMatch, in: app)
        XCTAssertTrue(inventory.waitForExistence(timeout: 10))

        _ = try await request("available")
        tap(discover, in: app)
        XCTAssertTrue(candidate.waitForExistence(timeout: 10))
        tap(candidate, in: app)
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        let staged = try await state()
        XCTAssertTrue(staged.posts.isEmpty)
        tap(save, in: app)
        XCTAssertTrue(inventory.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["admin.livetv.tuner.edit.hd-discovered"].waitForExistence(timeout: 10))
        let added = try await state()
        XCTAssertEqual(added.scans, ["empty", "available", "disappeared", "available", "available"])
        XCTAssertEqual(added.posts.count, 1)
        let payload = try XCTUnwrap(added.posts.first)
        XCTAssertNil(payload.id)
        XCTAssertEqual(payload.deviceID, "1000ab03")
        XCTAssertEqual(payload.address, "http://10.0.0.90")
        XCTAssertEqual(payload.type, "hdhomerun")
        XCTAssertEqual(payload.tunerCount, 2)
        XCTAssertEqual(added.hostIds, ["m3u-one", "hd-two", "hd-discovered"])

        tap(discover, in: app)
        XCTAssertTrue(empty.waitForExistence(timeout: 10))
        XCTAssertFalse(candidate.exists)
        XCTAssertTrue(manualAdd.exists)
        let final = try await state()
        XCTAssertEqual(final.scans, added.scans + ["available"])
        XCTAssertEqual(final.posts.count, 1)
        XCTAssertTrue(final.deletes.isEmpty && final.rejected.isEmpty && final.otherWrites.isEmpty)
    }

    @MainActor
    func testJellyfinHDHomeRunCreatesEditsAndReadsBackOnlyItsAuthorizedTuner() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_HDHR_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable HDHomeRun tuner fixture.")
        }
        struct HDReceipt: Decodable {
            struct Post: Decodable {
                struct Future: Decodable { let revision: Int }
                let id: String?
                let device: String?
                let type: String
                let address: String
                let name: String
                let bitrate: Int
                let favorites: Bool
                let hardware: Bool
                let future: Future?

                enum CodingKeys: String, CodingKey {
                    case id = "Id", device = "DeviceId", type = "Type", address = "Url", name = "FriendlyName"
                    case bitrate = "FallbackMaxStreamingBitrate", favorites = "ImportFavoritesOnly"
                    case hardware = "AllowHWTranscoding", future = "UnknownOptions"
                }
            }

            let reads: Int
            let types: Int
            let posts: [Post]
            let hostIds: [String]
            let deletes: [String]
            let rejected: [String]
            let otherWrites: [Receipt.Write]
        }
        func request(_ action: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("tuner-fixture/\(action)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> HDReceipt {
            try JSONDecoder().decode(HDReceipt.self, from: try await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        let route = app.buttons["admin.livetv.tuners"].firstMatch
        for _ in 0..<5 where !route.exists || !route.isHittable { app.swipeUp() }
        tap(route, in: app)
        let inventory = app.navigationBars["Tuner Devices"].firstMatch
        XCTAssertTrue(inventory.waitForExistence(timeout: 10))
        let add = app.buttons["admin.livetv.tuner.add.hdhomerun"].firstMatch
        guard add.waitForExistence(timeout: 10) else {
            return XCTFail("Jellyfin should offer an editor for an advertised HDHomeRun tuner.")
        }

        let existing = app.buttons["admin.livetv.tuner.edit.hd-two"].firstMatch
        let source = app.textFields["admin.livetv.tuner.hdhomerun.address"].firstMatch
        let name = app.textFields["admin.livetv.tuner.hdhomerun.name"].firstMatch
        let bitrate = app.textFields["admin.livetv.tuner.hdhomerun.bitrate"].firstMatch
        let favorites = app.switches["admin.livetv.tuner.hdhomerun.favorites"].firstMatch
        let hardware = app.switches["admin.livetv.tuner.hdhomerun.hardware"].firstMatch
        let save = app.buttons["admin.livetv.tuner.hdhomerun.save"].firstMatch
        XCTAssertTrue(existing.waitForExistence(timeout: 10))
        tap(add, in: app)
        XCTAssertTrue(app.navigationBars["Add HDHomeRun Tuner"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["admin.livetv.tuner.browseFile"].exists)
        XCTAssertFalse(app.textFields["admin.livetv.tuner.field.TunerCount"].exists)
        XCTAssertFalse(save.isEnabled)
        for _ in 0..<3 where !hardware.isHittable { app.swipeUp() }
        hardware.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        XCTAssertEqual(hardware.value as? String, "1")
        tap(source, in: app)
        source.typeText("10.0.0.80:80")
        tap(name, in: app)
        name.typeText("Kitchen")
        XCTAssertTrue(save.isEnabled)
        let staged = try await state()
        XCTAssertTrue(staged.posts.isEmpty)
        tap(save, in: app)
        XCTAssertTrue(inventory.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["admin.livetv.tuner.edit.hd-created"].waitForExistence(timeout: 10))
        let created = try await state()
        XCTAssertEqual(created.posts.count, 1)
        let newTuner = try XCTUnwrap(created.posts.first)
        XCTAssertNil(newTuner.id)
        XCTAssertNil(newTuner.device)
        XCTAssertEqual(newTuner.type, "hdhomerun")
        XCTAssertEqual(newTuner.address, "10.0.0.80:80")
        XCTAssertEqual(newTuner.name, "Kitchen")
        XCTAssertEqual(newTuner.bitrate, 30_000_000)
        XCTAssertFalse(newTuner.favorites)
        XCTAssertTrue(newTuner.hardware)

        tap(existing, in: app)
        XCTAssertTrue(app.navigationBars["Edit HDHomeRun Tuner"].waitForExistence(timeout: 10))
        XCTAssertEqual(source.value as? String, "10.0.0.25")
        XCTAssertEqual(bitrate.value as? String, "24")
        XCTAssertEqual(favorites.value as? String, "1")
        XCTAssertFalse(save.isEnabled)
        favorites.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        XCTAssertEqual(favorites.value as? String, "0")
        let (_, concurrentResponse) = try await URLSession.shared.data(from: fixture.appendingPathComponent("hdhomerun-fixture/concurrent"))
        XCTAssertEqual((concurrentResponse as? HTTPURLResponse)?.statusCode, 200)
        tap(save, in: app)
        XCTAssertTrue(inventory.waitForExistence(timeout: 10))
        let edited = try await state()
        XCTAssertEqual(edited.posts.count, 2)
        let changed = try XCTUnwrap(edited.posts.last)
        XCTAssertEqual(changed.id, "hd-two")
        XCTAssertEqual(changed.device, "10000001")
        XCTAssertEqual(changed.address, "10.0.0.25")
        XCTAssertFalse(changed.favorites)
        XCTAssertTrue(changed.hardware)
        XCTAssertEqual(changed.future?.revision, 2)
        XCTAssertEqual(edited.hostIds, ["m3u-one", "hd-two", "hd-created"])

        tap(existing, in: app)
        favorites.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        XCTAssertEqual(favorites.value as? String, "1")
        XCTAssertTrue(save.isEnabled)
        let beforeRevocation = try await state()
        _ = try await request("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        let denied = try await state()
        XCTAssertEqual(denied.reads, beforeRevocation.reads)
        XCTAssertEqual(denied.types, beforeRevocation.types)
        XCTAssertEqual(denied.posts.count, 2)
        XCTAssertTrue(denied.deletes.isEmpty && denied.rejected.isEmpty && denied.otherWrites.isEmpty)
    }

    @MainActor
    func testJellyfinTunerRemovalConfirmsTheExactRowAndRejectsRevokedAccess() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_TUNER_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1", !fixture.path.hasSuffix("/emby") else {
            throw XCTSkip("Run with the disposable Jellyfin Live TV tuner fixture.")
        }
        struct RemovalReceipt: Decodable, Equatable {
            let reads: Int
            let types: Int
            let deletes: [String]
            let hostIds: [String]
            let rejected: [String]
            struct Write: Decodable, Equatable { let method: String? }
            let posts: [Write]
            let otherWrites: [Write]
        }
        func request(_ action: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("tuner-fixture/\(action)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> RemovalReceipt {
            try JSONDecoder().decode(RemovalReceipt.self, from: await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        let route = app.buttons["admin.livetv.tuners"].firstMatch
        tap(route, in: app)
        XCTAssertTrue(app.navigationBars["Tuner Devices"].waitForExistence(timeout: 10))
        let m3u = app.buttons["admin.livetv.tuner.edit.m3u-one"].firstMatch
        XCTAssertTrue(m3u.waitForExistence(timeout: 10))
        let hardware = app.staticTexts["Network tuner"].firstMatch
        XCTAssertTrue(hardware.exists)
        let baseline = try await state()

        @MainActor
        func confirmRemoval(_ row: XCUIElement, id: String, matching name: String) {
            row.swipeLeft()
            let action = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@",
                                                             "admin.livetv.tuner.delete.\(id)", "Delete tuner device")).firstMatch
            guard action.waitForExistence(timeout: 10) else {
                return XCTFail("The saved tuner row should offer explicit removal.")
            }
            action.tap()
            let dialog = app.alerts["Delete tuner device"].firstMatch
            XCTAssertTrue(dialog.waitForExistence(timeout: 10))
            XCTAssertTrue(dialog.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", name)).firstMatch.exists)
        }
        let dialog = app.alerts["Delete tuner device"].firstMatch
        confirmRemoval(m3u, id: "m3u-one", matching: "Existing playlist")
        let staged = try await state()
        XCTAssertEqual(staged, baseline)
        dialog.buttons["Cancel"].tap()
        XCTAssertTrue(m3u.exists)
        let cancelled = try await state()
        XCTAssertEqual(cancelled, baseline)

        confirmRemoval(m3u, id: "m3u-one", matching: "Existing playlist")
        dialog.buttons["Delete"].tap()
        for _ in 0..<48 where m3u.exists { try await Task.sleep(for: .milliseconds(250)) }
        XCTAssertFalse(m3u.exists)
        XCTAssertTrue(hardware.exists)
        let removed = try await state()
        XCTAssertEqual(removed.deletes, ["m3u-one"])
        XCTAssertEqual(removed.hostIds, ["hd-two"])
        XCTAssertEqual(removed.reads, baseline.reads + 2)
        XCTAssertEqual(removed.types, baseline.types)
        XCTAssertTrue(removed.rejected.isEmpty && removed.posts.isEmpty && removed.otherWrites.isEmpty)

        let hardwareCell = app.cells.containing(.staticText, identifier: "Network tuner").firstMatch
        confirmRemoval(hardwareCell.exists ? hardwareCell : hardware, id: "hd-two", matching: "Network tuner")
        _ = try await request("revoke")
        dialog.buttons["Delete"].tap()
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        let denied = try await state()
        XCTAssertEqual(denied, removed)
    }

    @MainActor
    func testJellyfinM3UTunerFilePickerStagesAReadableLocalPlaylistUntilSave() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_TUNER_FILE_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable M3U tuner file picker fixture.")
        }
        struct FileReceipt: Decodable {
            struct Tuner: Decodable {
                let id: String
                let source: String
                let deviceID: String
                let type: String

                enum CodingKeys: String, CodingKey {
                    case id = "Id", source = "Url", deviceID = "DeviceId", type = "Type"
                }
            }

            let browse: [String]
            let validations: [String]
            let posts: [Tuner]
            let deletes: [String]
            let rejected: [String]
            let otherWrites: [Receipt.Write]
        }
        func state() async throws -> FileReceipt {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("tuner-file-fixture/state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(FileReceipt.self, from: data)
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        let route = app.buttons["admin.livetv.tuners"].firstMatch
        for _ in 0..<5 where !route.exists || !route.isHittable { app.swipeUp() }
        tap(route, in: app)
        let inventory = app.navigationBars["Tuner Devices"]
        let existing = app.buttons["admin.livetv.tuner.edit.m3u-one"].firstMatch
        tap(existing, in: app)
        XCTAssertTrue(app.navigationBars["Edit tuner device"].waitForExistence(timeout: 10))
        let browse = app.buttons["admin.livetv.tuner.browseFile"].firstMatch
        guard browse.waitForExistence(timeout: 10) else {
            return XCTFail("The native M3U tuner editor should offer a server file picker.")
        }
        let source = app.textFields["admin.livetv.tuner.field.Url"].firstMatch
        let save = app.buttons["admin.livetv.tuner.save"].firstMatch
        let picker = app.navigationBars["Server File"]
        let cancel = app.buttons["admin.server-path.cancel"].firstMatch
        let folder = "/srv/playlists"
        let original = "https://source.invalid/existing.m3u?token=fixture-reference"
        let readable = folder + "/channel list.m3u"
        let missing = folder + "/unavailable.m3u"
        let available = app.buttons["admin.server-path.entry.\(readable)"].firstMatch
        XCTAssertEqual(source.value as? String, original)
        XCTAssertFalse(save.isEnabled)

        @MainActor
        func openFiles() {
            tap(browse, in: app)
            XCTAssertTrue(picker.waitForExistence(timeout: 10))
            tap(app.buttons["admin.server-path.entry./"].firstMatch, in: app)
            tap(app.buttons["admin.server-path.entry.\(folder)"].firstMatch, in: app)
            XCTAssertTrue(available.waitForExistence(timeout: 10))
        }

        openFiles()
        XCTAssertFalse(app.buttons["admin.server-path.entry.https://source.invalid/player.m3u"].exists)
        XCTAssertFalse(app.buttons["admin.server-path.entry.\(folder)/unknown.m3u"].exists)
        let listed = try await state()
        XCTAssertEqual(listed.browse, ["drives", "/", folder])
        XCTAssertTrue(listed.validations.isEmpty && listed.posts.isEmpty)
        tap(app.buttons["admin.server-path.entry.\(missing)"].firstMatch, in: app)
        XCTAssertTrue(app.staticTexts["Could not validate this server file"].waitForExistence(timeout: 10))
        tap(cancel, in: app)
        XCTAssertTrue(source.waitForExistence(timeout: 10))
        XCTAssertEqual(source.value as? String, original)
        XCTAssertFalse(save.isEnabled)
        let canceled = try await state()
        XCTAssertEqual(canceled.validations, [missing])
        XCTAssertTrue(canceled.posts.isEmpty)

        openFiles()
        tap(available, in: app)
        XCTAssertTrue(source.waitForExistence(timeout: 10))
        XCTAssertEqual(source.value as? String, readable)
        XCTAssertTrue(save.isEnabled)
        let staged = try await state()
        XCTAssertEqual(staged.validations, [missing, readable])
        XCTAssertTrue(staged.posts.isEmpty)
        tap(save, in: app)
        XCTAssertTrue(inventory.waitForExistence(timeout: 10))
        let saved = try await state()
        XCTAssertEqual(saved.posts.count, 1)
        XCTAssertEqual(saved.posts.first?.id, "m3u-one")
        XCTAssertEqual(saved.posts.first?.deviceID, "fixed-device")
        XCTAssertEqual(saved.posts.first?.type, "m3u")
        XCTAssertEqual(saved.posts.first?.source, readable)

        tap(existing, in: app)
        openFiles()
        let beforeRevocation = try await state()
        let (_, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("tuner-fixture/revoke"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        tap(available, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        let denied = try await state()
        XCTAssertEqual(denied.browse, beforeRevocation.browse)
        XCTAssertEqual(denied.validations, beforeRevocation.validations)
        XCTAssertEqual(denied.posts.count, 1)
        XCTAssertTrue(denied.deletes.isEmpty && denied.rejected.isEmpty && denied.otherWrites.isEmpty)
    }

    @MainActor
    func testEmbyXMLTVRemovalUsesTheSelectedSourceAndNeverRepeatsAnUncertainWrite() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_EMBY_XMLTV_REMOVAL_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Emby XMLTV removal fixture.")
        }
        struct RemovalReceipt: Decodable {
            let reads: [String]
            let posts: [String]
            let providerIds: [String]
            let unexpected: [String]
            let otherGuideWrites: [String]
            let otherWrites: [Receipt.Write]
        }
        func request(_ action: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("emby-xmltv-removal-fixture/\(action)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> RemovalReceipt {
            try JSONDecoder().decode(RemovalReceipt.self, from: try await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        tap(app.buttons["login.type"], in: app)
        tap(app.buttons["Emby"].firstMatch, in: app)
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["admin.emby.livetv.guide"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Guide Data Providers"].waitForExistence(timeout: 10))

        let selectedID = "remove+guide &live"
        let selected = app.buttons["admin.emby.livetv.guide.xmltv.edit.\(selectedID)"].firstMatch
        let peer = app.buttons["admin.emby.livetv.guide.xmltv.edit.xmltv-peer"].firstMatch
        XCTAssertTrue(selected.waitForExistence(timeout: 10))
        XCTAssertTrue(peer.exists)
        XCTAssertFalse(app.buttons["admin.emby.livetv.guide.xmltv.edit.emby-guide-peer"].exists)
        let fallback = app.buttons["admin.emby.livetv.guide.xmltv.edit.xmltv-fallback"].firstMatch
        XCTAssertTrue(fallback.exists)
        XCTAssertTrue(fallback.staticTexts["Unverified XMLTV listing"].exists)
        let dragStart = fallback.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
        let dragEnd = fallback.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
        dragStart.press(forDuration: 0.05, thenDragTo: dragEnd)
        XCTAssertFalse(app.buttons["admin.emby.livetv.guide.xmltv.delete.xmltv-fallback"].exists)
        XCTAssertFalse(app.buttons["Delete guide provider"].exists)
        let editorBar = app.navigationBars["XMLTV"]
        if editorBar.exists { tap(editorBar.buttons.firstMatch, in: app) }
        XCTAssertTrue(app.navigationBars["Guide Data Providers"].waitForExistence(timeout: 10))
        XCTAssertTrue(selected.exists)
        let initial = try await state()
        XCTAssertTrue(initial.posts.isEmpty)

        let dialog = app.alerts["Delete guide provider"].firstMatch
        @MainActor
        func stage(_ row: XCUIElement, id: String, source: String) -> Bool {
            row.swipeLeft()
            let action = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@",
                "admin.emby.livetv.guide.xmltv.delete.\(id)", "Delete guide provider")).firstMatch
            guard action.waitForExistence(timeout: 10) else {
                XCTFail("A configured Emby XMLTV guide should offer explicit removal.")
                return false
            }
            action.tap()
            XCTAssertTrue(dialog.waitForExistence(timeout: 10))
            XCTAssertTrue(dialog.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "XMLTV")).firstMatch.exists)
            XCTAssertTrue(dialog.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", source)).firstMatch.exists)
            return dialog.exists
        }

        guard stage(selected, id: selectedID, source: "https://guide.invalid/selected.xml") else { return }
        XCTAssertFalse(dialog.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "selected-secret")).firstMatch.exists)
        let staged = try await state()
        XCTAssertEqual(staged.reads, initial.reads)
        XCTAssertTrue(staged.posts.isEmpty)
        dialog.buttons["Cancel"].tap()
        let canceled = try await state()
        XCTAssertEqual(canceled.reads, initial.reads)
        XCTAssertTrue(canceled.posts.isEmpty)
        XCTAssertEqual(canceled.providerIds, initial.providerIds)

        guard stage(selected, id: selectedID, source: "https://guide.invalid/selected.xml") else { return }
        dialog.buttons["Delete"].tap()
        for _ in 0..<48 where selected.exists { try await Task.sleep(for: .milliseconds(250)) }
        XCTAssertFalse(selected.exists)
        XCTAssertTrue(peer.exists)
        XCTAssertTrue(app.staticTexts["Independent Emby lineup"].exists)
        let removed = try await state()
        let configuration = "/System/Configuration/livetv"
        XCTAssertEqual(removed.reads, initial.reads + [configuration, configuration])
        XCTAssertEqual(removed.posts, [selectedID])
        XCTAssertEqual(removed.providerIds, ["xmltv-peer", "xmltv-fallback", "emby-guide-peer"])

        guard stage(peer, id: "xmltv-peer", source: "https://guide.invalid/peer.xml") else { return }
        _ = try await request("stale")
        dialog.buttons["Delete"].tap()
        XCTAssertTrue(app.staticTexts["Guide provider changed on the server"].waitForExistence(timeout: 10))
        let stale = try await state()
        XCTAssertEqual(stale.reads, removed.reads + [configuration])
        XCTAssertEqual(stale.posts, removed.posts)

        tap(app.buttons["admin.emby.livetv.guide.refresh"].firstMatch, in: app)
        XCTAssertTrue(peer.waitForExistence(timeout: 10))
        guard stage(peer, id: "xmltv-peer", source: "https://guide.invalid/peer.xml") else { return }
        let beforeDenial = try await state()
        _ = try await request("revoke")
        dialog.buttons["Delete"].tap()
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        let denied = try await state()
        XCTAssertEqual(denied.reads, beforeDenial.reads)
        XCTAssertEqual(denied.posts, removed.posts)
        XCTAssertEqual(denied.providerIds, removed.providerIds)
        XCTAssertTrue(denied.unexpected.isEmpty && denied.otherGuideWrites.isEmpty && denied.otherWrites.isEmpty)
    }

    @MainActor
    func testEmbyXMLTVExplicitlyCreatesAndEditsOnlyTheConfirmedGuideProvider() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_EMBY_XMLTV_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Emby XMLTV fixture.")
        }
        struct GuideRecord: Decodable {
            struct FutureSettings: Decodable { let revision: Int }
            let id: String?
            let type: String
            let path: String?
            let categories: [String]?
            let news: [String]?
            let enabled: [String]?
            let mappings: [[String: String]]?
            let future: FutureSettings?
            enum CodingKeys: String, CodingKey {
                case id = "Id", type = "Type", path = "Path", categories = "MovieCategories", news = "NewsCategories"
                case enabled = "EnabledTuners", mappings = "ChannelMappings", future = "UnknownSettings"
            }
        }
        struct GuideReceipt: Decodable {
            let reads: [String]
            let posts: [GuideRecord]
            let providers: [GuideRecord]
            let unexpected: [String]
            let otherWrites: [Receipt.Write]
            let otherGuideWrites: [String]
        }
        func request(_ action: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("emby-xmltv-fixture/\(action)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> GuideReceipt {
            try JSONDecoder().decode(GuideReceipt.self, from: try await request("state"))
        }
        func replace(_ field: XCUIElement, with value: String, in app: XCUIApplication) {
            tap(field, in: app)
            if let old = field.value as? String, !old.isEmpty, old != field.placeholderValue {
                field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count))
            }
            field.typeText(value)
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        tap(app.buttons["login.type"], in: app)
        tap(app.buttons["Emby"].firstMatch, in: app)
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["admin.emby.livetv.guide"].firstMatch, in: app)
        let inventory = app.navigationBars["Guide Data Providers"].firstMatch
        XCTAssertTrue(inventory.waitForExistence(timeout: 10))
        let add = app.buttons["admin.emby.livetv.guide.xmltv.add"].firstMatch
        for _ in 0..<5 where !add.exists { app.swipeUp() }
        guard add.waitForExistence(timeout: 10) else {
            return XCTFail("The advertised Emby XMLTV provider should offer a native Add form.")
        }
        XCTAssertFalse(app.buttons["admin.emby.livetv.guide.xmltv.edit.emby-guide-config"].exists)
        let path = app.textFields["admin.emby.livetv.guide.field.Path"].firstMatch
        let movie = app.textFields["admin.emby.livetv.guide.field.MovieCategories"].firstMatch
        let news = app.textFields["admin.emby.livetv.guide.field.NewsCategories"].firstMatch
        let prefix = app.textFields["admin.emby.livetv.guide.field.MoviePrefix"].firstMatch
        let save = app.buttons["admin.emby.livetv.guide.xmltv.save"].firstMatch
        let cancel = app.buttons["admin.emby.livetv.guide.xmltv.cancel"].firstMatch

        tap(add, in: app)
        XCTAssertTrue(path.waitForExistence(timeout: 10))
        XCTAssertFalse(save.isEnabled)
        XCTAssertTrue(app.buttons["admin.emby.livetv.guide.browseFile"].exists)
        XCTAssertFalse(app.switches["admin.emby.livetv.guide.field.EnableAllTuners"].exists)
        replace(path, with: "/srv/guide/cancel.xml", in: app)
        tap(cancel, in: app)
        XCTAssertTrue(inventory.waitForExistence(timeout: 10))
        let canceled = try await state()
        XCTAssertTrue(canceled.posts.isEmpty)
        XCTAssertTrue(canceled.reads.contains("/LiveTv/ListingProviders/Default"))

        tap(add, in: app)
        XCTAssertTrue(path.waitForExistence(timeout: 10))
        replace(path, with: "/srv/guide/created.xml", in: app)
        replace(movie, with: "Film|Feature", in: app)
        let staged = try await state()
        XCTAssertTrue(staged.posts.isEmpty)
        tap(save, in: app)
        XCTAssertTrue(inventory.waitForExistence(timeout: 10))
        let created = app.buttons["admin.emby.livetv.guide.xmltv.edit.created-xmltv"].firstMatch
        XCTAssertTrue(created.waitForExistence(timeout: 10))
        let added = try await state()
        XCTAssertEqual(added.posts.count, 1)
        XCTAssertNil(added.posts.first?.id)
        XCTAssertEqual(added.posts.first?.categories, ["Film", "Feature"])
        XCTAssertEqual(added.providers.first(where: { $0.id == "created-xmltv" })?.path, "/srv/guide/created.xml")

        let selected = app.buttons["admin.emby.livetv.guide.xmltv.edit.existing-xmltv"].firstMatch
        tap(selected, in: app)
        XCTAssertTrue(path.waitForExistence(timeout: 10))
        XCTAssertEqual(path.value as? String, "/srv/guide/existing.xml")
        _ = try await request("concurrent")
        replace(path, with: "http://guide.invalid/edited.xml", in: app)
        replace(news, with: "World|Local", in: app)
        tap(save, in: app)
        XCTAssertTrue(inventory.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["http://guide.invalid/edited.xml"].waitForExistence(timeout: 10))
        let edited = try await state()
        XCTAssertEqual(edited.posts.count, 2)
        let edit = try XCTUnwrap(edited.posts.last)
        XCTAssertEqual(edit.id, "existing-xmltv")
        XCTAssertEqual(edit.type, "xmltv")
        XCTAssertEqual(edit.news, ["World", "Local"])
        XCTAssertEqual(edit.enabled, ["not-a-guide-provider"])
        XCTAssertEqual(edit.future?.revision, 2)
        XCTAssertEqual(edit.mappings?.first?["Value"], "preserved")
        XCTAssertEqual(edited.providers.first(where: { $0.id == "peer-xmltv" })?.path, "/srv/guide/peer.xml")
        XCTAssertEqual(edited.providers.first(where: { $0.id == "created-xmltv" })?.path, "/srv/guide/created.xml")

        tap(selected, in: app)
        XCTAssertTrue(prefix.waitForExistence(timeout: 10))
        replace(prefix, with: "Denied change", in: app)
        _ = try await request("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        let denied = try await state()
        XCTAssertEqual(denied.posts.count, 2)
        XCTAssertTrue(denied.unexpected.isEmpty && denied.otherWrites.isEmpty && denied.otherGuideWrites.isEmpty)
    }

    @MainActor
    func testEmbyGuideInventoryReadsConfiguredAndAdvertisedSourcesWithoutWrites() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_EMBY_GUIDE_INVENTORY_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable guide provider inventory fixture.")
        }
        struct GuideReceipt: Decodable {
            let reads: [String]
            let unexpected: [String]
            let guideWrites: [String]
            let otherWrites: [Receipt.Write]
        }
        func request(_ action: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("emby-guide-inventory-fixture/\(action)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> GuideReceipt {
            try JSONDecoder().decode(GuideReceipt.self, from: try await request("state"))
        }

        let emby = fixture.path.hasSuffix("/emby")
        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        let route = app.buttons["admin.emby.livetv.guide"].firstMatch
        let jellyfinRoute = app.buttons["admin.livetv.guide"].firstMatch
        if !emby {
            for _ in 0..<5 where !jellyfinRoute.exists { app.swipeUp() }
            XCTAssertTrue(jellyfinRoute.waitForExistence(timeout: 10))
            XCTAssertFalse(route.exists)
            let isolated = try await state()
            XCTAssertTrue(isolated.reads.isEmpty && isolated.unexpected.isEmpty &&
                          isolated.guideWrites.isEmpty && isolated.otherWrites.isEmpty)
            return
        }
        for _ in 0..<5 where !route.exists || !route.isHittable { app.swipeUp() }
        guard route.waitForExistence(timeout: 10) else {
            return XCTFail("Emby administrators should be able to open the native guide provider inventory.")
        }
        XCTAssertFalse(jellyfinRoute.exists)
        let unopened = try await state()
        XCTAssertTrue(unopened.reads.isEmpty && unopened.guideWrites.isEmpty)
        tap(route, in: app)
        XCTAssertTrue(app.navigationBars["Guide Data Providers"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["https://guide.invalid/schedule.xml"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Fixture Lineup"].exists)
        XCTAssertTrue(app.staticTexts["custom-guide"].exists)
        for hidden in ["Unidentified guide provider", "Unrecognized Type", "Duplicate XMLTV", "private-setup", "fixture-secret"] {
            XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", hidden)).firstMatch.exists)
        }
        let xmltv = app.staticTexts["admin.emby.livetv.guide.type.xmltv"].firstMatch
        let embyGuide = app.staticTexts["admin.emby.livetv.guide.type.embygn"].firstMatch
        for _ in 0..<4 where !xmltv.exists || !embyGuide.exists { app.swipeUp() }
        XCTAssertTrue(xmltv.waitForExistence(timeout: 10))
        XCTAssertTrue(embyGuide.exists)
        let expected = ["/System/Configuration/livetv", "/LiveTv/ListingProviders/Available"]
        let populated = try await state()
        XCTAssertEqual(populated.reads, expected)
        XCTAssertTrue(populated.unexpected.isEmpty && populated.guideWrites.isEmpty && populated.otherWrites.isEmpty)

        _ = try await request("empty")
        tap(app.buttons["admin.emby.livetv.guide.refresh"].firstMatch, in: app)
        XCTAssertTrue(app.staticTexts["No listing providers configured"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["No guide provider types advertised"].exists)
        XCTAssertFalse(embyGuide.exists)
        let emptied = try await state()
        XCTAssertEqual(emptied.reads, expected + expected)
        XCTAssertTrue(emptied.guideWrites.isEmpty)

        _ = try await request("revoke")
        tap(app.buttons["admin.emby.livetv.guide.refresh"].firstMatch, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        let denied = try await state()
        XCTAssertEqual(denied.reads, emptied.reads)
        XCTAssertTrue(denied.unexpected.isEmpty && denied.guideWrites.isEmpty && denied.otherWrites.isEmpty)
    }

    @MainActor
    func testEmbyTunerInventoryShowsConfiguredRowsAndOnlyReadsAdvertisedTypesOnRequest() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_EMBY_TUNER_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Emby tuner inventory fixture.")
        }
        struct TunerReceipt: Decodable {
            let configReads: Int
            let typeReads: Int
            let unexpected: [String]
            let otherWrites: [Receipt.Write]
        }
        func request(_ action: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("emby-tuners-fixture/\(action)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> TunerReceipt {
            try JSONDecoder().decode(TunerReceipt.self, from: try await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        tap(app.buttons["login.type"], in: app)
        tap(app.buttons["Emby"].firstMatch, in: app)
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        let inventory = app.buttons["admin.emby.livetv.tuners"].firstMatch
        for _ in 0..<6 where !inventory.exists || !inventory.isHittable { app.swipeUp() }
        guard inventory.waitForExistence(timeout: 10) else {
            return XCTFail("Emby Server Administration should open its read-only tuner inventory.")
        }
        XCTAssertFalse(app.buttons["admin.livetv.tuners"].exists)
        let beforeOpening = try await state()
        XCTAssertEqual(beforeOpening.configReads, 0)
        XCTAssertEqual(beforeOpening.typeReads, 0)
        tap(inventory, in: app)
        let tunerScreen = app.navigationBars["Tuner Devices"].firstMatch
        XCTAssertTrue(tunerScreen.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Existing Emby playlist"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["HDHomeRun"].exists)
        XCTAssertTrue(app.staticTexts["Other configured tuner"].exists)
        XCTAssertTrue(app.staticTexts["https://device.invalid/guide.m3u"].exists)
        XCTAssertFalse(app.staticTexts["Unidentified configuration row"].exists)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "private-query")).firstMatch.exists)
        XCTAssertFalse(app.buttons["admin.livetv.tuner.add"].exists)
        XCTAssertFalse(app.buttons["admin.livetv.tuner.discover"].exists)
        let displayed = try await state()
        XCTAssertEqual(displayed.configReads, 1)
        XCTAssertEqual(displayed.typeReads, 0)

        _ = try await request("empty")
        tap(app.buttons["admin.emby.livetv.tuners.refresh"].firstMatch, in: app)
        XCTAssertTrue(app.staticTexts["No tuner hosts configured"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Existing Emby playlist"].exists)
        let cleared = try await state()
        XCTAssertEqual(cleared.configReads, 2)
        XCTAssertEqual(cleared.typeReads, 0)

        tap(app.buttons["admin.emby.livetv.tuners.types"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Available Tuner Types"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["HD Homerun"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["M3U"].exists)
        XCTAssertTrue(app.staticTexts["Provider-supplied type"].exists)
        XCTAssertFalse(app.staticTexts["Unidentified type"].exists)
        let listed = try await state()
        XCTAssertEqual(listed.configReads, cleared.configReads)
        XCTAssertEqual(listed.typeReads, 1)
        XCTAssertTrue(listed.unexpected.isEmpty && listed.otherWrites.isEmpty)

        _ = try await request("revoke")
        tap(app.buttons["admin.emby.livetv.tuners.types.refresh"].firstMatch, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Provider-supplied type"].exists)
        let denied = try await state()
        XCTAssertEqual(denied.configReads, listed.configReads)
        XCTAssertEqual(denied.typeReads, listed.typeReads)
        XCTAssertTrue(denied.unexpected.isEmpty && denied.otherWrites.isEmpty)
        let typesScreen = app.navigationBars["Available Tuner Types"].firstMatch
        tap(typesScreen.buttons["BackButton"].firstMatch, in: app)
        XCTAssertTrue(tunerScreen.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].exists)
        XCTAssertFalse(app.buttons["admin.emby.livetv.tuners.types"].exists)
    }

    @MainActor
    func testEmbyM3URemovalConfirmsTheExactRowAndNeverRepeatsARequest() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_EMBY_M3U_REMOVAL_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Emby M3U removal fixture.")
        }
        struct RemovalReceipt: Decodable {
            let configReads: Int
            let typeReads: Int
            let posts: [String]
            let hostIds: [String]
            let unexpected: [String]
            let otherWrites: [Receipt.Write]
        }
        func request(_ action: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("emby-m3u-removal-fixture/\(action)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> RemovalReceipt {
            try JSONDecoder().decode(RemovalReceipt.self, from: try await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        tap(app.buttons["login.type"], in: app)
        tap(app.buttons["Emby"].firstMatch, in: app)
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["admin.emby.livetv.tuners"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Tuner Devices"].waitForExistence(timeout: 10))
        let chosenID = "remove+this &live"
        let chosen = app.buttons["admin.emby.livetv.tuner.m3u.edit.\(chosenID)"].firstMatch
        let peer = app.buttons["admin.emby.livetv.tuner.m3u.edit.same-name-peer"].firstMatch
        XCTAssertTrue(chosen.waitForExistence(timeout: 10))
        XCTAssertTrue(peer.exists)
        let initial = try await state()

        let dialog = app.alerts["Delete tuner device"].firstMatch
        @MainActor
        func stage(_ row: XCUIElement, id: String, containing source: String) -> Bool {
            row.swipeLeft()
            let action = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@",
                "admin.emby.livetv.tuner.m3u.delete.\(id)", "Delete tuner device")).firstMatch
            guard action.waitForExistence(timeout: 10) else {
                XCTFail("A configured Emby M3U tuner should offer explicit removal.")
                return false
            }
            action.tap()
            XCTAssertTrue(dialog.waitForExistence(timeout: 10))
            XCTAssertTrue(dialog.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Same Emby tuner")).firstMatch.exists)
            XCTAssertTrue(dialog.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", source)).firstMatch.exists)
            return dialog.exists
        }
        guard stage(chosen, id: chosenID, containing: "selected.m3u") else { return }
        let staged = try await state()
        XCTAssertEqual(staged.configReads, initial.configReads)
        XCTAssertTrue(staged.posts.isEmpty)
        XCTAssertFalse(dialog.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "original-token")).firstMatch.exists)
        dialog.buttons["Cancel"].tap()
        let canceled = try await state()
        XCTAssertEqual(canceled.configReads, initial.configReads)
        XCTAssertEqual(canceled.hostIds, initial.hostIds)
        XCTAssertTrue(canceled.posts.isEmpty)

        guard stage(chosen, id: chosenID, containing: "selected.m3u") else { return }
        dialog.buttons["Delete"].tap()
        for _ in 0..<48 where chosen.exists { try await Task.sleep(for: .milliseconds(250)) }
        XCTAssertFalse(chosen.exists)
        XCTAssertTrue(peer.exists)
        XCTAssertTrue(app.staticTexts["Other tuner"].exists)
        let removed = try await state()
        XCTAssertEqual(removed.posts, [chosenID])
        XCTAssertEqual(removed.hostIds, ["same-name-peer", "other-type"])
        XCTAssertEqual(removed.configReads, initial.configReads + 2)
        XCTAssertEqual(removed.typeReads, initial.typeReads)
        XCTAssertTrue(removed.unexpected.isEmpty && removed.otherWrites.isEmpty)

        guard stage(peer, id: "same-name-peer", containing: "peer.m3u") else { return }
        _ = try await request("stale")
        dialog.buttons["Delete"].tap()
        XCTAssertTrue(app.staticTexts["Tuner changed on the server"].waitForExistence(timeout: 10))
        let stale = try await state()
        XCTAssertEqual(stale.posts, removed.posts)
        XCTAssertEqual(stale.configReads, removed.configReads + 1)

        tap(app.buttons["admin.emby.livetv.tuners.refresh"].firstMatch, in: app)
        XCTAssertTrue(peer.waitForExistence(timeout: 10))
        guard stage(peer, id: "same-name-peer", containing: "peer.m3u") else { return }
        let beforeDenial = try await state()
        _ = try await request("revoke")
        dialog.buttons["Delete"].tap()
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        let denied = try await state()
        XCTAssertEqual(denied.posts, beforeDenial.posts)
        XCTAssertEqual(denied.configReads, beforeDenial.configReads)
        XCTAssertEqual(denied.hostIds, beforeDenial.hostIds)
        XCTAssertTrue(denied.unexpected.isEmpty && denied.otherWrites.isEmpty)
    }

    @MainActor
    func testEmbyDiscoveryStagesOnlyNewHardwareAndRequiresASeparateAuthorizedAdd() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_EMBY_TUNER_DISCOVER_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Emby tuner discovery fixture.")
        }
        struct Tuner: Decodable {
            let id: String?
            let device: String?
            let address: String?
            enum CodingKeys: String, CodingKey {
                case id = "Id", device = "DeviceId", address = "Url"
            }
        }
        struct DiscoveryReceipt: Decodable {
            let discoveries: Int
            let posts: [Tuner]
            let tuners: [Tuner]
            let unexpected: [String]
            let otherWrites: [Receipt.Write]
        }
        func request(_ action: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("emby-tuner-discover-fixture/\(action)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> DiscoveryReceipt {
            try JSONDecoder().decode(DiscoveryReceipt.self, from: try await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        tap(app.buttons["login.type"], in: app)
        tap(app.buttons["Emby"].firstMatch, in: app)
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["admin.emby.livetv.tuners"].firstMatch, in: app)
        let inventory = app.navigationBars["Tuner Devices"].firstMatch
        XCTAssertTrue(inventory.waitForExistence(timeout: 10))
        let initial = try await state()
        XCTAssertEqual(initial.discoveries, 0)
        XCTAssertTrue(initial.posts.isEmpty)
        let discover = app.buttons["admin.emby.livetv.tuners.discover"].firstMatch
        guard discover.waitForExistence(timeout: 10) else {
            return XCTFail("The authorized Emby tuner inventory should offer explicit discovery.")
        }
        func candidate(_ hardware: String) -> XCUIElement {
            app.buttons["admin.emby.livetv.tuner.hdhomerun.discovered.\(hardware)"].firstMatch
        }
        let save = app.buttons["admin.emby.livetv.tuner.hdhomerun.save"].firstMatch
        let cancel = app.buttons["admin.emby.livetv.tuner.hdhomerun.cancel"].firstMatch
        let source = app.textFields["admin.emby.livetv.tuner.hdhomerun.Url"].firstMatch

        tap(discover, in: app)
        let chosen = candidate("10000003")
        XCTAssertTrue(chosen.waitForExistence(timeout: 10))
        for excluded in ["10000009", "10000010", "10000011"] {
            XCTAssertFalse(candidate(excluded).exists)
        }
        let results = try await state()
        XCTAssertEqual(results.discoveries, 1)
        XCTAssertTrue(results.posts.isEmpty)

        tap(chosen, in: app)
        XCTAssertTrue(source.waitForExistence(timeout: 10))
        XCTAssertEqual(source.value as? String, "http://10.0.0.43")
        XCTAssertFalse(source.isEnabled)
        let staged = try await state()
        XCTAssertTrue(staged.posts.isEmpty)
        tap(cancel, in: app)
        XCTAssertTrue(inventory.waitForExistence(timeout: 10))
        let canceled = try await state()
        XCTAssertTrue(canceled.posts.isEmpty)

        tap(chosen, in: app)
        XCTAssertTrue(source.waitForExistence(timeout: 10))
        tap(save, in: app)
        XCTAssertTrue(inventory.waitForExistence(timeout: 10))
        let created = app.buttons["admin.emby.livetv.tuner.hdhomerun.edit.created-from-discovery"].firstMatch
        XCTAssertTrue(created.waitForExistence(timeout: 10))
        XCTAssertFalse(chosen.exists)
        let added = try await state()
        XCTAssertEqual(added.posts.count, 1)
        XCTAssertNil(added.posts.first?.id)
        XCTAssertEqual(added.posts.first?.device, "10000003")
        XCTAssertEqual(added.posts.first?.address, "http://10.0.0.43")
        XCTAssertEqual(added.tuners.first(where: { $0.id == "created-from-discovery" })?.device, "10000003")

        tap(discover, in: app)
        let competing = candidate("10000004")
        XCTAssertTrue(competing.waitForExistence(timeout: 10))
        XCTAssertFalse(chosen.exists)
        tap(competing, in: app)
        XCTAssertTrue(source.waitForExistence(timeout: 10))
        _ = try await request("other-client-added")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Discovered tuner changed or is no longer available"].waitForExistence(timeout: 10))
        let stale = try await state()
        XCTAssertEqual(stale.posts.count, 1)
        XCTAssertEqual(stale.tuners.first(where: { $0.id == "concurrent-configuration" })?.device, "10000004")
        tap(cancel, in: app)

        XCTAssertTrue(inventory.waitForExistence(timeout: 10))
        tap(discover, in: app)
        let revoked = candidate("10000005")
        XCTAssertTrue(revoked.waitForExistence(timeout: 10))
        XCTAssertFalse(competing.exists)
        tap(revoked, in: app)
        XCTAssertTrue(source.waitForExistence(timeout: 10))
        _ = try await request("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        let denied = try await state()
        XCTAssertEqual(denied.posts.count, 1)
        XCTAssertTrue(denied.unexpected.isEmpty && denied.otherWrites.isEmpty)
    }

    @MainActor
    func testEmbyHDHomeRunRemovalConfirmsHardwareIdentityAndNeverRepeatsARequest() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_EMBY_HDHR_REMOVAL_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Emby HDHomeRun removal fixture.")
        }
        struct RemovalReceipt: Decodable {
            let configReads: Int
            let typeReads: Int
            let posts: [String]
            let hostIds: [String]
            let devices: [String: String]
            let unexpected: [String]
            let otherWrites: [Receipt.Write]
        }
        func request(_ action: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("emby-hdhr-removal-fixture/\(action)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> RemovalReceipt {
            try JSONDecoder().decode(RemovalReceipt.self, from: try await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        tap(app.buttons["login.type"], in: app)
        tap(app.buttons["Emby"].firstMatch, in: app)
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["admin.emby.livetv.tuners"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Tuner Devices"].waitForExistence(timeout: 10))
        let chosenID = "hd+remove &live"
        let chosen = app.buttons["admin.emby.livetv.tuner.hdhomerun.edit.\(chosenID)"].firstMatch
        let peer = app.buttons["admin.emby.livetv.tuner.hdhomerun.edit.peer-hd"].firstMatch
        XCTAssertTrue(chosen.waitForExistence(timeout: 10))
        XCTAssertTrue(peer.exists)
        let initial = try await state()

        let dialog = app.alerts["Delete tuner device"].firstMatch
        @MainActor
        func stage(_ row: XCUIElement, id: String, containing source: String) -> Bool {
            row.swipeLeft()
            let action = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@",
                "admin.emby.livetv.tuner.hdhomerun.delete.\(id)", "Delete tuner device")).firstMatch
            guard action.waitForExistence(timeout: 10) else {
                XCTFail("A configured Emby HDHomeRun tuner should offer explicit removal.")
                return false
            }
            action.tap()
            XCTAssertTrue(dialog.waitForExistence(timeout: 10))
            XCTAssertTrue(dialog.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Same HDHomeRun")).firstMatch.exists)
            XCTAssertTrue(dialog.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", source)).firstMatch.exists)
            return dialog.exists
        }
        guard stage(chosen, id: chosenID, containing: "10.0.0.40") else { return }
        let staged = try await state()
        XCTAssertEqual(staged.configReads, initial.configReads)
        XCTAssertTrue(staged.posts.isEmpty)
        dialog.buttons["Cancel"].tap()
        let canceled = try await state()
        XCTAssertEqual(canceled.configReads, initial.configReads)
        XCTAssertEqual(canceled.hostIds, initial.hostIds)
        XCTAssertTrue(canceled.posts.isEmpty)

        guard stage(chosen, id: chosenID, containing: "10.0.0.40") else { return }
        dialog.buttons["Delete"].tap()
        for _ in 0..<48 where chosen.exists { try await Task.sleep(for: .milliseconds(250)) }
        XCTAssertFalse(chosen.exists)
        XCTAssertTrue(peer.exists)
        XCTAssertTrue(app.staticTexts["Independent playlist"].exists)
        let removed = try await state()
        XCTAssertEqual(removed.posts, [chosenID])
        XCTAssertEqual(removed.hostIds, ["peer-hd", "playlist"])
        XCTAssertEqual(removed.devices, ["peer-hd": "10000002", "playlist": "playlist-device"])
        XCTAssertEqual(removed.configReads, initial.configReads + 2)
        XCTAssertEqual(removed.typeReads, initial.typeReads)
        XCTAssertTrue(removed.unexpected.isEmpty && removed.otherWrites.isEmpty)

        guard stage(peer, id: "peer-hd", containing: "10.0.0.41") else { return }
        _ = try await request("stale")
        dialog.buttons["Delete"].tap()
        XCTAssertTrue(app.staticTexts["Tuner changed on the server"].waitForExistence(timeout: 10))
        let stale = try await state()
        XCTAssertEqual(stale.posts, removed.posts)
        XCTAssertEqual(stale.configReads, removed.configReads + 1)
        XCTAssertEqual(stale.devices["peer-hd"], "10000004")

        tap(app.buttons["admin.emby.livetv.tuners.refresh"].firstMatch, in: app)
        XCTAssertTrue(peer.waitForExistence(timeout: 10))
        guard stage(peer, id: "peer-hd", containing: "10.0.0.41") else { return }
        let beforeDenial = try await state()
        _ = try await request("revoke")
        dialog.buttons["Delete"].tap()
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        let denied = try await state()
        XCTAssertEqual(denied.posts, beforeDenial.posts)
        XCTAssertEqual(denied.configReads, beforeDenial.configReads)
        XCTAssertEqual(denied.hostIds, beforeDenial.hostIds)
        XCTAssertTrue(denied.unexpected.isEmpty && denied.otherWrites.isEmpty)
    }

    @MainActor
    func testEmbyM3UPickerStagesOnlyAReadOnlyValidatedServerFileUntilSave() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_EMBY_M3U_PICKER_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Emby M3U file picker fixture.")
        }
        struct PickerReceipt: Decodable {
            struct Validation: Decodable, Equatable {
                let path: String
                let isFile: Bool
                let validateWriteable: Bool
                enum CodingKeys: String, CodingKey {
                    case path = "Path", isFile = "IsFile", validateWriteable = "ValidateWriteable"
                }
            }
            struct Post: Decodable {
                let url: String
                enum CodingKeys: String, CodingKey { case url = "Url" }
            }
            let browses: [String]
            let validations: [Validation]
            let fileRejects: [String]
            let posts: [Post]
            let unexpected: [String]
            let otherWrites: [Receipt.Write]
        }
        func request(_ action: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("emby-m3u-picker-fixture/\(action)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> PickerReceipt {
            try JSONDecoder().decode(PickerReceipt.self, from: try await request("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        tap(app.buttons["login.type"], in: app)
        tap(app.buttons["Emby"].firstMatch, in: app)
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["admin.emby.livetv.tuners"].firstMatch, in: app)
        tap(app.buttons["admin.emby.livetv.tuners.types"].firstMatch, in: app)
        let types = app.navigationBars["Available Tuner Types"].firstMatch
        XCTAssertTrue(types.waitForExistence(timeout: 10))
        let add = app.buttons["admin.emby.livetv.tuner.m3u.add"].firstMatch
        tap(add, in: app)
        let source = app.textFields["admin.emby.livetv.tuner.m3u.Url"].firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 10))
        let browse = app.buttons["admin.emby.livetv.tuner.m3u.browse"].firstMatch
        guard browse.waitForExistence(timeout: 10) else {
            return XCTFail("The Emby M3U editor should let an administrator browse server files.")
        }
        let manual = "https://playlist.invalid/manual.m3u"
        tap(source, in: app)
        source.typeText(manual)

        let picker = app.navigationBars["Server File"].firstMatch
        let drive = app.buttons["admin.server-path.entry./fixture"].firstMatch
        let folder = app.buttons["admin.server-path.entry./fixture/staging + folder"].firstMatch
        let missing = app.buttons["admin.server-path.entry./fixture/gone.m3u"].firstMatch
        let available = app.buttons["admin.server-path.entry./fixture/new.m3u"].firstMatch

        tap(browse, in: app)
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        XCTAssertTrue(drive.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Remote Spoof"].exists)
        tap(drive, in: app)
        XCTAssertTrue(folder.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Conflicting Row"].exists)
        tap(folder, in: app)
        XCTAssertTrue(app.buttons["admin.server-path.entry./fixture/staging + folder/nested.m3u"].waitForExistence(timeout: 10))
        tap(app.buttons["admin.server-path.parent"].firstMatch, in: app)
        XCTAssertTrue(missing.waitForExistence(timeout: 10))
        tap(missing, in: app)
        XCTAssertTrue(app.staticTexts["Could not validate this server file"].waitForExistence(timeout: 10))
        let invalid = try await state()
        XCTAssertEqual(invalid.fileRejects, ["/fixture/gone.m3u"])
        XCTAssertEqual(invalid.validations.map(\.path), ["/fixture/gone.m3u"])
        XCTAssertTrue(invalid.browses.contains("directory:/fixture/staging + folder"))
        XCTAssertTrue(invalid.browses.contains("parent:/fixture/staging + folder"))
        XCTAssertTrue(invalid.posts.isEmpty)
        tap(app.buttons["admin.server-path.cancel"].firstMatch, in: app)
        XCTAssertTrue(source.waitForExistence(timeout: 10))
        XCTAssertEqual(source.value as? String, manual)

        tap(browse, in: app)
        tap(drive, in: app)
        tap(available, in: app)
        XCTAssertTrue(source.waitForExistence(timeout: 10))
        XCTAssertEqual(source.value as? String, "/fixture/new.m3u")
        let staged = try await state()
        XCTAssertEqual(staged.validations.map(\.path), ["/fixture/gone.m3u", "/fixture/new.m3u"])
        XCTAssertTrue(staged.validations.allSatisfy { $0.isFile && !$0.validateWriteable })
        XCTAssertTrue(staged.posts.isEmpty)
        tap(app.buttons["admin.emby.livetv.tuner.m3u.save"].firstMatch, in: app)
        XCTAssertTrue(types.waitForExistence(timeout: 10))
        let saved = try await state()
        XCTAssertEqual(saved.posts.map(\.url), ["/fixture/new.m3u"])

        tap(add, in: app)
        tap(browse, in: app)
        tap(drive, in: app)
        XCTAssertTrue(available.waitForExistence(timeout: 10))
        let beforeDenial = try await state()
        _ = try await request("revoke")
        tap(available, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        let denied = try await state()
        XCTAssertEqual(denied.validations, beforeDenial.validations)
        XCTAssertEqual(denied.posts.map(\.url), saved.posts.map(\.url))
        XCTAssertTrue(denied.unexpected.isEmpty && denied.otherWrites.isEmpty)
    }

    @MainActor
    func testEmbyHDHomeRunCreatesAndRetargetsOnlyTheConfirmedTuner() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_EMBY_HDHR_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Emby HDHomeRun fixture.")
        }
        struct TunerRow: Decodable {
            struct ProviderData: Decodable { let revision: Int? }
            let id: String?
            let device: String?
            let name: String
            let address: String
            let favorites: Bool?
            let hardware: Bool?
            let count: Int?
            let bitrate: Int?
            let future: ProviderData?
            enum CodingKeys: String, CodingKey {
                case id = "Id", device = "DeviceId", name = "FriendlyName", address = "Url"
                case favorites = "ImportFavoritesOnly", hardware = "AllowHWTranscoding"
                case count = "TunerCount", bitrate = "FallbackMaxStreamingBitrate", future = "ProviderData"
            }
        }
        struct ReceiptData: Decodable {
            let posts: [TunerRow]
            let tuners: [TunerRow]
            let unexpected: [String]
            let otherWrites: [Receipt.Write]
        }
        func command(_ action: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("emby-hdhr-fixture/\(action)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> ReceiptData {
            try JSONDecoder().decode(ReceiptData.self, from: try await command("state"))
        }
        func replace(_ field: XCUIElement, with text: String, in app: XCUIApplication) {
            tap(field, in: app)
            if let current = field.value as? String, !current.isEmpty, current != field.placeholderValue {
                field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
            }
            field.typeText(text)
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        tap(app.buttons["login.type"], in: app)
        tap(app.buttons["Emby"].firstMatch, in: app)
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["admin.emby.livetv.tuners"].firstMatch, in: app)
        let inventory = app.navigationBars["Tuner Devices"].firstMatch
        XCTAssertTrue(inventory.waitForExistence(timeout: 10))
        tap(app.buttons["admin.emby.livetv.tuners.types"].firstMatch, in: app)
        let types = app.navigationBars["Available Tuner Types"].firstMatch
        XCTAssertTrue(types.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["HD Homerun"].waitForExistence(timeout: 10))
        let add = app.buttons["admin.emby.livetv.tuner.hdhomerun.add"].firstMatch
        guard add.waitForExistence(timeout: 10) else {
            return XCTFail("The advertised Emby HDHomeRun type should open a native editor.")
        }
        let editorTitle = app.navigationBars["Add HDHomeRun Tuner"].firstMatch
        let source = app.textFields["admin.emby.livetv.tuner.hdhomerun.Url"].firstMatch
        let name = app.textFields["admin.emby.livetv.tuner.hdhomerun.FriendlyName"].firstMatch
        let favorites = app.switches["admin.emby.livetv.tuner.hdhomerun.ImportFavoritesOnly"].firstMatch
        let hardware = app.switches["admin.emby.livetv.tuner.hdhomerun.AllowHWTranscoding"].firstMatch
        let save = app.buttons["admin.emby.livetv.tuner.hdhomerun.save"].firstMatch

        tap(add, in: app)
        XCTAssertTrue(editorTitle.waitForExistence(timeout: 10))
        XCTAssertTrue(source.waitForExistence(timeout: 10))
        XCTAssertFalse(save.isEnabled)
        replace(source, with: "http://device:secret@10.0.0.60", in: app)
        XCTAssertFalse(save.isEnabled)
        tap(app.buttons["admin.emby.livetv.tuner.hdhomerun.cancel"].firstMatch, in: app)
        XCTAssertTrue(types.waitForExistence(timeout: 10))
        let canceled = try await state()
        XCTAssertTrue(canceled.posts.isEmpty)

        tap(add, in: app)
        XCTAssertTrue(source.waitForExistence(timeout: 10))
        for field in [favorites, hardware] {
            for _ in 0..<3 where !field.isHittable { app.swipeUp() }
            XCTAssertTrue(field.waitForExistence(timeout: 10) && field.isHittable)
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
            XCTAssertEqual(field.value as? String, "1")
        }
        XCTAssertFalse(app.buttons["admin.emby.livetv.tuner.hdhomerun.browse"].exists)
        XCTAssertFalse(app.textFields["admin.emby.livetv.tuner.hdhomerun.TunerCount"].exists)
        XCTAssertFalse(app.textFields["admin.emby.livetv.tuner.hdhomerun.FallbackMaxStreamingBitrate"].exists)
        replace(source, with: "10.0.0.60", in: app)
        replace(name, with: "Created HD receiver", in: app)
        let staged = try await state()
        XCTAssertTrue(staged.posts.isEmpty)
        tap(save, in: app)
        XCTAssertTrue(types.waitForExistence(timeout: 10))
        let created = try await state()
        XCTAssertEqual(created.posts.count, 1)
        let addition = try XCTUnwrap(created.posts.first)
        XCTAssertNil(addition.id)
        XCTAssertNil(addition.device)
        XCTAssertEqual(addition.name, "Created HD receiver")
        XCTAssertEqual(addition.address, "10.0.0.60")
        XCTAssertEqual(addition.favorites, true)
        XCTAssertEqual(addition.hardware, true)
        XCTAssertEqual(created.tuners.first(where: { $0.id == "created-hd" })?.device, "10000004")

        tap(types.buttons["BackButton"].firstMatch, in: app)
        XCTAssertTrue(inventory.waitForExistence(timeout: 10))
        let edit = app.buttons["admin.emby.livetv.tuner.hdhomerun.edit.existing-hd"].firstMatch
        tap(edit, in: app)
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        XCTAssertEqual(source.value as? String, "10.0.0.50")
        XCTAssertEqual(name.value as? String, "Existing HD receiver")
        _ = try await command("concurrent")
        replace(source, with: "http://10.0.0.80", in: app)
        replace(name, with: "Renamed HD receiver", in: app)
        tap(save, in: app)
        XCTAssertTrue(inventory.waitForExistence(timeout: 10))
        let edited = try await state()
        XCTAssertEqual(edited.posts.count, 2)
        let submitted = try XCTUnwrap(edited.posts.last)
        XCTAssertEqual(submitted.id, "existing-hd")
        XCTAssertEqual(submitted.device, "10000001")
        XCTAssertEqual(submitted.count, 4)
        XCTAssertEqual(submitted.bitrate, 27000000)
        XCTAssertEqual(submitted.future?.revision, 2)
        let readback = edited.tuners.first(where: { $0.id == "existing-hd" })
        XCTAssertEqual(readback?.address, "http://10.0.0.80")
        XCTAssertEqual(readback?.device, "10000003")
        XCTAssertEqual(edited.tuners.first(where: { $0.id == "peer-hd" })?.device, "10000002")
        XCTAssertEqual(edited.tuners.first(where: { $0.id == "existing-m3u" })?.name, "Existing playlist")

        tap(edit, in: app)
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        replace(name, with: "Denied change", in: app)
        _ = try await command("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        let denied = try await state()
        XCTAssertEqual(denied.posts.count, edited.posts.count)
        XCTAssertTrue(denied.unexpected.isEmpty && denied.otherWrites.isEmpty)
    }

    @MainActor
    func testEmbyM3UStagesAndSavesOnlyTheSelectedTunerWithFreshAuthorization() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_EMBY_M3U_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Emby M3U fixture.")
        }
        struct TunerRow: Decodable {
            struct ProviderData: Decodable { let revision: Int? }
            let id: String?
            let type: String
            let friendlyName: String?
            let source: String?
            let userAgent: String?
            let count: Int?
            let favorites: Bool?
            let hardware: Bool?
            let share: Bool?
            let providerData: ProviderData?
            enum CodingKeys: String, CodingKey {
                case id = "Id", type = "Type", friendlyName = "FriendlyName", source = "Url", userAgent = "UserAgent"
                case count = "TunerCount", favorites = "ImportFavoritesOnly", hardware = "AllowHWTranscoding"
                case share = "AllowStreamSharing", providerData = "ProviderData"
            }
        }
        struct TunerReceipt: Decodable {
            let posts: [TunerRow]
            let tuners: [TunerRow]
            let unexpected: [String]
            let otherWrites: [Receipt.Write]
        }
        func request(_ action: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("emby-m3u-fixture/\(action)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> TunerReceipt {
            try JSONDecoder().decode(TunerReceipt.self, from: try await request("state"))
        }
        func replace(_ field: XCUIElement, with text: String, in app: XCUIApplication) {
            tap(field, in: app)
            if let current = field.value as? String, !current.isEmpty, current != field.placeholderValue {
                field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
            }
            field.typeText(text)
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        tap(app.buttons["login.type"], in: app)
        tap(app.buttons["Emby"].firstMatch, in: app)
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["admin.emby.livetv.tuners"].firstMatch, in: app)
        let inventory = app.navigationBars["Tuner Devices"].firstMatch
        XCTAssertTrue(inventory.waitForExistence(timeout: 10))
        tap(app.buttons["admin.emby.livetv.tuners.types"].firstMatch, in: app)
        let types = app.navigationBars["Available Tuner Types"].firstMatch
        XCTAssertTrue(types.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["M3U"].waitForExistence(timeout: 10))
        let add = app.buttons["admin.emby.livetv.tuner.m3u.add"].firstMatch
        guard add.waitForExistence(timeout: 10) else {
            return XCTFail("An authorized Emby administrator should be able to open the server-advertised M3U editor.")
        }
        let source = app.textFields["admin.emby.livetv.tuner.m3u.Url"].firstMatch
        let name = app.textFields["admin.emby.livetv.tuner.m3u.FriendlyName"].firstMatch
        let agent = app.textFields["admin.emby.livetv.tuner.m3u.UserAgent"].firstMatch
        let count = app.textFields["admin.emby.livetv.tuner.m3u.TunerCount"].firstMatch
        let favorites = app.switches["admin.emby.livetv.tuner.m3u.ImportFavoritesOnly"].firstMatch
        let hardware = app.switches["admin.emby.livetv.tuner.m3u.AllowHWTranscoding"].firstMatch
        let save = app.buttons["admin.emby.livetv.tuner.m3u.save"].firstMatch

        tap(add, in: app)
        XCTAssertTrue(source.waitForExistence(timeout: 10))
        XCTAssertFalse(save.isEnabled)
        replace(source, with: "/fixture/canceled.m3u", in: app)
        tap(app.buttons["admin.emby.livetv.tuner.m3u.cancel"].firstMatch, in: app)
        XCTAssertTrue(types.waitForExistence(timeout: 10))
        let canceled = try await state()
        XCTAssertTrue(canceled.posts.isEmpty)

        tap(add, in: app)
        XCTAssertTrue(source.waitForExistence(timeout: 10))
        for field in [favorites, hardware] {
            for _ in 0..<3 where !field.isHittable { app.swipeUp() }
            XCTAssertTrue(field.waitForExistence(timeout: 10) && field.isHittable)
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
            XCTAssertEqual(field.value as? String, "1")
        }
        replace(source, with: "/fixture/new.m3u", in: app)
        replace(name, with: "Created Emby playlist", in: app)
        replace(agent, with: "Moonfin fixture agent", in: app)
        replace(count, with: "3", in: app)
        XCTAssertFalse(app.textFields["admin.livetv.tuner.field.FallbackMaxStreamingBitrate"].exists)
        let staged = try await state()
        XCTAssertTrue(staged.posts.isEmpty)
        tap(save, in: app)
        XCTAssertTrue(types.waitForExistence(timeout: 10))
        let created = try await state()
        XCTAssertEqual(created.posts.count, 1)
        let posted = try XCTUnwrap(created.posts.first)
        XCTAssertNil(posted.id)
        XCTAssertEqual(posted.friendlyName, "Created Emby playlist")
        XCTAssertEqual(posted.source, "/fixture/new.m3u")
        XCTAssertEqual(posted.userAgent, "Moonfin fixture agent")
        XCTAssertEqual(posted.count, 3)
        XCTAssertEqual(posted.favorites, true)
        XCTAssertEqual(posted.hardware, true)
        XCTAssertTrue(created.tuners.contains { $0.id == "added-playlist" })

        tap(types.buttons["BackButton"].firstMatch, in: app)
        XCTAssertTrue(inventory.waitForExistence(timeout: 10))
        let edit = app.buttons["admin.emby.livetv.tuner.m3u.edit.existing-playlist"].firstMatch
        tap(edit, in: app)
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        XCTAssertEqual(name.value as? String, "Existing Emby playlist")
        _ = try await request("concurrent")
        replace(name, with: "Renamed Emby playlist", in: app)
        tap(save, in: app)
        XCTAssertTrue(inventory.waitForExistence(timeout: 10))
        let updated = try await state()
        XCTAssertEqual(updated.posts.count, 2)
        XCTAssertEqual(updated.posts.last?.id, "existing-playlist")
        XCTAssertEqual(updated.posts.last?.friendlyName, "Renamed Emby playlist")
        XCTAssertEqual(updated.posts.last?.providerData?.revision, 2)
        XCTAssertEqual(updated.posts.last?.share, false)
        XCTAssertEqual(updated.tuners.first { $0.id == "preserved-network" }?.friendlyName, "Preserved network tuner")

        tap(edit, in: app)
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        replace(name, with: "Denied change", in: app)
        _ = try await request("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        let denied = try await state()
        XCTAssertEqual(denied.posts.count, updated.posts.count)
        XCTAssertTrue(denied.unexpected.isEmpty && denied.otherWrites.isEmpty)
    }

    @MainActor
    func testJellyfinTunerAdministrationCreatesAndEditsOnlyAdvertisedM3U() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_TUNER_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Live TV tuner fixture.")
        }
        struct TunerReceipt: Decodable {
            struct Post: Decodable {
                struct Future: Decodable { let revision: Int }
                let id: String?
                let type: String
                let source: String
                let name: String?
                let deviceID: String?
                let count: Int
                let bitrate: Int
                let share: Bool
                let hardware: Bool
                let future: Future?
                enum CodingKeys: String, CodingKey {
                    case id = "Id", type = "Type", source = "Url", name = "FriendlyName", deviceID = "DeviceId"
                    case count = "TunerCount", bitrate = "FallbackMaxStreamingBitrate"
                    case share = "AllowStreamSharing", hardware = "AllowHWTranscoding", future = "UnknownOptions"
                }
            }
            let reads: Int
            let types: Int
            let posts: [Post]
            let rejected: [String]
            let otherWrites: [Receipt.Write]
        }
        func request(_ action: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("tuner-fixture/\(action)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> TunerReceipt {
            try JSONDecoder().decode(TunerReceipt.self, from: try await request("state"))
        }
        func savedState(_ count: Int) async throws -> TunerReceipt {
            for _ in 0..<20 {
                let receipt = try await state()
                if receipt.posts.count == count { return receipt }
                try await Task.sleep(for: .milliseconds(250))
            }
            return try await state()
        }

        let emby = fixture.path.hasSuffix("/emby")
        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        let route = app.buttons["admin.livetv.tuners"].firstMatch
        if emby {
            let transcoding = app.buttons["admin.emby.encoding.open"].firstMatch
            let branding = app.buttons["admin.branding.open"].firstMatch
            for _ in 0..<5 where !transcoding.exists { app.swipeUp() }
            XCTAssertTrue(transcoding.waitForExistence(timeout: 10))
            XCTAssertFalse(route.exists)
            for _ in 0..<5 where !branding.exists {
                app.swipeUp()
                XCTAssertFalse(route.exists)
            }
            XCTAssertTrue(branding.waitForExistence(timeout: 10))
            XCTAssertFalse(route.exists)
            let receipt = try await state()
            XCTAssertEqual(receipt.reads, 0)
            XCTAssertTrue(receipt.posts.isEmpty && receipt.rejected.isEmpty && receipt.otherWrites.isEmpty)
            return
        }
        for _ in 0..<5 where !route.exists || !route.isHittable { app.swipeUp() }
        guard route.waitForExistence(timeout: 10) else {
            return XCTFail("Jellyfin Server Administration should open its native Live TV tuner inventory. \(app.debugDescription)")
        }
        tap(route, in: app)
        let list = app.navigationBars["Tuner Devices"]
        XCTAssertTrue(list.waitForExistence(timeout: 10))
        let existing = app.buttons["admin.livetv.tuner.edit.m3u-one"].firstMatch
        XCTAssertTrue(existing.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Network tuner"].exists)
        XCTAssertTrue(app.buttons["admin.livetv.tuner.edit.hd-two"].exists)
        let add = app.buttons["admin.livetv.tuner.add"].firstMatch
        tap(add, in: app)
        XCTAssertTrue(app.navigationBars["Add tuner device"].waitForExistence(timeout: 10))
        let source = app.textFields["admin.livetv.tuner.field.Url"].firstMatch
        let name = app.textFields["admin.livetv.tuner.field.FriendlyName"].firstMatch
        let save = app.buttons["admin.livetv.tuner.save"].firstMatch
        let type = app.descendants(matching: .any)["admin.livetv.tuner.type.m3u"].firstMatch
        XCTAssertTrue(type.exists)
        XCTAssertFalse(save.isEnabled)
        tap(source, in: app)
        source.typeText("/srv/tv.m3u")
        tap(name, in: app)
        name.typeText("Second M3U")
        XCTAssertTrue(save.isEnabled)
        let staged = try await state()
        XCTAssertTrue(staged.posts.isEmpty)
        tap(save, in: app)
        let created = try await savedState(1)
        XCTAssertTrue(list.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["admin.livetv.tuner.edit.m3u-created"].waitForExistence(timeout: 10))
        let newTuner = try XCTUnwrap(created.posts.first)
        XCTAssertNil(newTuner.id)
        XCTAssertEqual(newTuner.type, "m3u")
        XCTAssertEqual(newTuner.source, "/srv/tv.m3u")
        XCTAssertEqual(newTuner.name, "Second M3U")
        XCTAssertEqual(newTuner.count, 0)
        XCTAssertEqual(newTuner.bitrate, 30_000_000)
        XCTAssertTrue(newTuner.share)

        tap(existing, in: app)
        XCTAssertTrue(app.navigationBars["Edit tuner device"].waitForExistence(timeout: 10))
        XCTAssertTrue(type.exists)
        XCTAssertFalse(app.buttons["M3U Tuner"].exists)
        XCTAssertEqual(source.value as? String, "https://source.invalid/existing.m3u?token=fixture-reference")
        XCTAssertFalse(save.isEnabled)
        tap(name, in: app)
        name.typeText(" updated")
        _ = try await request("concurrent")
        tap(save, in: app)
        let edited = try await savedState(2)
        XCTAssertTrue(list.waitForExistence(timeout: 10))
        let updated = try XCTUnwrap(edited.posts.last)
        XCTAssertEqual(updated.id, "m3u-one")
        XCTAssertEqual(updated.type, "m3u")
        XCTAssertEqual(updated.name, "Existing playlist updated")
        XCTAssertEqual(updated.deviceID, "fixed-device")
        XCTAssertEqual(updated.count, 2)
        XCTAssertEqual(updated.bitrate, 30_000_000)
        XCTAssertFalse(updated.share)
        XCTAssertTrue(updated.hardware)
        XCTAssertEqual(updated.future?.revision, 2)
        XCTAssertTrue(edited.rejected.isEmpty && edited.otherWrites.isEmpty)

        tap(existing, in: app)
        XCTAssertTrue(app.navigationBars["Edit tuner device"].waitForExistence(timeout: 10))
        tap(name, in: app)
        name.typeText(" denied")
        let beforeRevocation = try await state()
        _ = try await request("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        let revoked = try await state()
        XCTAssertEqual(revoked.reads, beforeRevocation.reads)
        XCTAssertEqual(revoked.types, beforeRevocation.types)
        XCTAssertEqual(revoked.posts.count, beforeRevocation.posts.count)
        XCTAssertTrue(revoked.rejected.isEmpty && revoked.otherWrites.isEmpty)
    }

    @MainActor
    func testEmbyAdvancedCodecsEditOnlyTheSelectedHardwareGroups() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_ENCODING_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated Emby Advanced codec or Jellyfin fixture.")
        }
        struct CodecReceipt: Decodable {
            struct Payload: Decodable {
                struct Codec: Decodable {
                    let id: String
                    let priority: Int
                    let enabled: Bool?
                    let vendor: [String: String]?
                    enum CodingKeys: String, CodingKey {
                        case id = "CodecId", priority = "Priority", enabled = "IsEnabled", vendor = "Vendor"
                    }
                }
                let mode: Int
                let codecs: [Codec]
                let downmix: Double
                enum CodingKeys: String, CodingKey {
                    case mode = "HardwareAccelerationMode", codecs = "CodecConfigurations", downmix = "DownMixAudioBoost"
                }
            }
            let reads: Int
            let posts: [Payload]
            let codecReads: Int?
            let premiere: Int?
            let rejected: [String]
            let otherWrites: [Receipt.Write]
        }
        func command(_ action: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("encoding-fixture/\(action)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> CodecReceipt {
            try JSONDecoder().decode(CodecReceipt.self, from: try await command("state"))
        }
        func savedState() async throws -> CodecReceipt {
            for _ in 0..<20 {
                let receipt = try await state()
                if !receipt.posts.isEmpty { return receipt }
                try await Task.sleep(for: .milliseconds(250))
            }
            return try await state()
        }

        let emby = fixture.path.hasSuffix("/emby")
        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons[emby ? "admin.emby.encoding.open" : "admin.encoding.open"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Transcoding"].waitForExistence(timeout: 10))

        func control(_ id: String, _ action: String) -> XCUIElement {
            let key = "admin.emby.encoding.codec.\(id).\(action)"
            return action == "enabled" ? app.switches[key].firstMatch : app.buttons[key].firstMatch
        }
        let vaapiUp = control("vaapi-h264-dec", "moveUp")
        let qsvUp = control("qsv-h264-dec", "moveUp")
        let hevcUp = control("hevc-dec", "moveUp")
        let hevcDown = control("hevc-dec", "moveDown")
        let encoder = control("qsv-h264-enc", "enabled")
        let newlyDetected = control("av1-dec", "enabled")
        let save = app.buttons["admin.emby.encoding.save"].firstMatch
        if !emby {
            XCTAssertTrue(app.buttons["admin.encoding.field.HardwareAccelerationType"].waitForExistence(timeout: 10))
            XCTAssertFalse(vaapiUp.exists || encoder.exists)
            let untouched = try await state()
            XCTAssertTrue(untouched.posts.isEmpty && untouched.rejected.isEmpty && untouched.otherWrites.isEmpty)
            return
        }
        let mode = app.buttons["admin.emby.encoding.field.HardwareAccelerationMode"].firstMatch
        XCTAssertTrue(mode.waitForExistence(timeout: 10))
        guard vaapiUp.waitForExistence(timeout: 10) else {
            return XCTFail("Emby Advanced should expose a move control for the second H.264 decoder.")
        }
        XCTAssertFalse(qsvUp.isEnabled)
        XCTAssertTrue(vaapiUp.isEnabled)
        XCTAssertFalse(hevcUp.isEnabled || hevcDown.isEnabled)
        XCTAssertEqual(encoder.value as? String, "0")
        XCTAssertEqual(newlyDetected.value as? String, "0")
        XCTAssertFalse(control("libx264", "enabled").exists || control("future-private", "enabled").exists)
        XCTAssertFalse(save.isEnabled)

        tap(vaapiUp, in: app)
        let moved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == false"), object: vaapiUp)
        XCTAssertEqual(XCTWaiter.wait(for: [moved], timeout: 10), .completed)
        XCTAssertTrue(qsvUp.isEnabled)
        XCTAssertFalse(hevcUp.isEnabled || hevcDown.isEnabled)
        let nativeSwitch = encoder.switches.firstMatch
        if nativeSwitch.exists { tap(nativeSwitch, in: app) }
        else { tap(encoder, in: app) }
        XCTAssertEqual(encoder.value as? String, "1")
        XCTAssertTrue(save.isEnabled)
        let draft = try await state()
        XCTAssertEqual(draft.reads, 1)
        XCTAssertEqual(draft.codecReads, 1)
        XCTAssertEqual(draft.premiere, 0)
        XCTAssertTrue(draft.posts.isEmpty)
        _ = try await command("concurrent")
        tap(save, in: app)
        let saved = try await savedState()
        XCTAssertEqual(saved.reads, 2)
        XCTAssertEqual(saved.codecReads, 2)
        XCTAssertEqual(saved.premiere, 0)
        XCTAssertEqual(saved.posts.count, 1)
        let payload = try XCTUnwrap(saved.posts.first)
        XCTAssertEqual(payload.mode, 2)
        XCTAssertEqual(payload.downmix, 1.5)
        let codecs = Dictionary(uniqueKeysWithValues: payload.codecs.map { ($0.id, $0) })
        XCTAssertEqual(codecs["vaapi-h264-dec"]?.priority, 100)
        XCTAssertEqual(codecs["qsv-h264-dec"]?.priority, 99)
        XCTAssertEqual(codecs["qsv-h264-dec"]?.enabled, true)
        XCTAssertEqual(codecs["qsv-h264-enc"]?.enabled, true)
        XCTAssertEqual(codecs["qsv-h264-enc"]?.priority, 50)
        XCTAssertEqual(codecs["hevc-dec"]?.priority, 200)
        XCTAssertEqual(codecs["av1-dec"]?.priority, 0)
        XCTAssertEqual(codecs["av1-dec"]?.enabled, false)
        XCTAssertEqual(codecs["future-private"]?.priority, 777)
        XCTAssertEqual(codecs["future-private"]?.vendor?["Note"], "keep")
        XCTAssertEqual(codecs["qsv-h264-dec"]?.vendor?["Note"], "decoder detail")
        XCTAssertNil(codecs["libx264"])

        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: encoder)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed)
        if nativeSwitch.exists { tap(nativeSwitch, in: app) }
        else { tap(encoder, in: app) }
        XCTAssertEqual(encoder.value as? String, "0")
        _ = try await command("codec-conflict")
        tap(save, in: app)
        let conflict = app.staticTexts["Transcoding Settings Changed on the Server"].firstMatch
        for _ in 0..<5 {
            if conflict.exists { break }
            app.swipeDown(velocity: .fast)
        }
        XCTAssertTrue(conflict.waitForExistence(timeout: 10))
        let changed = try await state()
        XCTAssertEqual(changed.reads, 3)
        XCTAssertEqual(changed.posts.count, 1)
        XCTAssertEqual(changed.codecReads, 3)
        XCTAssertEqual(changed.premiere, 0)
        XCTAssertTrue(changed.rejected.isEmpty && changed.otherWrites.isEmpty)
    }

    @MainActor
    func testEmbyHardwareAccelerationStagesModesAndSavesTheCoupledCodecList() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_ENCODING_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with isolated Emby hardware acceleration or Jellyfin encoding fixtures.")
        }
        struct Receipt: Decodable {
            struct Payload: Decodable {
                struct Codec: Decodable, Equatable {
                    let id: String
                    let priority: Int
                    let enabled: Bool
                    enum CodingKeys: String, CodingKey { case id = "CodecId", priority = "Priority", enabled = "IsEnabled" }
                }
                let mode: Int
                let codecs: [Codec]
                let downmix: Double
                let temp: String
                let softwareToneMap: Bool
                let hardwareToneMap: Bool
                let width: Int
                enum CodingKeys: String, CodingKey {
                    case mode = "HardwareAccelerationMode", codecs = "CodecConfigurations", downmix = "DownMixAudioBoost"
                    case temp = "TranscodingTempPath", softwareToneMap = "EnableSoftwareToneMapping"
                    case hardwareToneMap = "EnableHardwareToneMapping", width = "TranscodingMaxWidth"
                }
            }
            let reads: Int
            let posts: [Payload]
            let codecReads: Int?
            let premiere: Int?
            let rejected: [String]
            let otherWrites: [Write]
            struct Write: Decodable { let method: String }
        }
        func call(_ command: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("encoding-fixture/\(command)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> Receipt {
            try JSONDecoder().decode(Receipt.self, from: try await call("state"))
        }
        func savedState(_ count: Int) async throws -> Receipt {
            for _ in 0..<20 {
                let receipt = try await state()
                if receipt.posts.count == count { return receipt }
                try await Task.sleep(for: .milliseconds(250))
            }
            return try await state()
        }

        let emby = fixture.path.hasSuffix("/emby")
        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons[emby ? "admin.emby.encoding.open" : "admin.encoding.open"].firstMatch, in: app)

        XCTAssertTrue(app.navigationBars["Transcoding"].waitForExistence(timeout: 10))
        let mode = app.buttons["admin.emby.encoding.field.HardwareAccelerationMode"].firstMatch
        if !emby {
            XCTAssertTrue(app.buttons["admin.encoding.field.HardwareAccelerationType"].waitForExistence(timeout: 10))
            XCTAssertFalse(mode.exists)
            let untouched = try await state()
            XCTAssertTrue(untouched.posts.isEmpty && untouched.rejected.isEmpty && untouched.otherWrites.isEmpty)
            return
        }
        guard mode.waitForExistence(timeout: 10) else {
            return XCTFail("Emby Transcoding should show its native hardware acceleration mode selector.")
        }
        func select(_ label: String) -> Bool {
            let option = app.buttons[label].firstMatch
            tap(mode, in: app)
            if !option.waitForExistence(timeout: 3) {
                mode.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5)).tap()
            }
            guard option.waitForExistence(timeout: 5), option.isHittable else { return false }
            option.tap()
            return true
        }
        func waitForMode(_ label: String) -> Bool {
            let matches = NSPredicate(format: "value == %@ OR label CONTAINS %@", label, label)
            return XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: matches, object: mode)], timeout: 10) == .completed
        }
        let save = app.buttons["admin.emby.encoding.save"].firstMatch
        let premiere = app.alerts["Emby Premiere required"]
        XCTAssertTrue(waitForMode("Off"))
        XCTAssertFalse(save.isEnabled)
        let original = try await state()
        XCTAssertEqual(original.codecReads, 0)
        XCTAssertEqual(original.premiere, 0)
        guard select("Advanced") else { return XCTFail("Advanced should be a hardware acceleration option.") }
        XCTAssertTrue(premiere.waitForExistence(timeout: 10))
        tap(premiere.buttons["Cancel"].firstMatch, in: app)
        XCTAssertTrue(waitForMode("Off"))
        XCTAssertFalse(save.isEnabled)
        let cancelled = try await state()
        XCTAssertTrue(cancelled.posts.isEmpty)
        XCTAssertEqual(cancelled.codecReads, 0)
        XCTAssertEqual(cancelled.premiere, 1)

        guard select("Advanced") else { return XCTFail("Advanced should remain available after cancellation.") }
        XCTAssertTrue(premiere.waitForExistence(timeout: 10))
        tap(premiere.buttons["Save anyway"].firstMatch, in: app)
        XCTAssertTrue(waitForMode("Advanced"))
        XCTAssertTrue(app.switches["admin.emby.encoding.codec.qsv-h264-dec.enabled"].waitForExistence(timeout: 10))
        XCTAssertTrue(save.isEnabled)
        let draft = try await state()
        XCTAssertTrue(draft.posts.isEmpty)
        XCTAssertEqual(draft.codecReads, 1)
        XCTAssertEqual(draft.premiere, 2)
        _ = try await call("concurrent")
        tap(save, in: app)
        let advanced = try await savedState(1)
        XCTAssertEqual(advanced.reads, 2)
        XCTAssertEqual(advanced.codecReads, 2)
        XCTAssertEqual(advanced.premiere, 3)
        let first = try XCTUnwrap(advanced.posts.first)
        XCTAssertEqual(first.mode, 2)
        XCTAssertEqual(first.codecs, [
            Receipt.Payload.Codec(id: "qsv-h264-dec", priority: 90, enabled: true),
            Receipt.Payload.Codec(id: "vaapi-h264-dec", priority: 80, enabled: false),
        ])
        XCTAssertEqual(first.downmix, 1.25)
        XCTAssertEqual(first.temp, "/emby/concurrent-cache")
        XCTAssertTrue(first.softwareToneMap && first.hardwareToneMap)
        XCTAssertEqual(first.width, 2560)
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: mode)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed)

        guard select("Automatic") else { return XCTFail("Automatic should be offered after saving Advanced.") }
        XCTAssertTrue(waitForMode("Automatic"))
        XCTAssertFalse(premiere.exists)
        let automaticDraft = try await state()
        XCTAssertEqual(automaticDraft.posts.count, 1)
        tap(save, in: app)
        let automatic = try await savedState(2)
        XCTAssertEqual(automatic.reads, 3)
        XCTAssertEqual(automatic.posts.last?.mode, 1)
        XCTAssertEqual(automatic.posts.last?.codecs, [])
        XCTAssertEqual(automatic.codecReads, advanced.codecReads)
        XCTAssertEqual(automatic.premiere, advanced.premiere)
        XCTAssertTrue(automatic.rejected.isEmpty && automatic.otherWrites.isEmpty)
        let available = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: mode)
        XCTAssertEqual(XCTWaiter.wait(for: [available], timeout: 10), .completed)

        guard select("Off") else { return XCTFail("Off should remain available in Automatic mode.") }
        XCTAssertTrue(waitForMode("Off"))
        _ = try await call("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        let revoked = try await state()
        XCTAssertEqual(revoked.reads, automatic.reads)
        XCTAssertEqual(revoked.posts.count, automatic.posts.count)
        XCTAssertEqual(revoked.codecReads, automatic.codecReads)
        XCTAssertEqual(revoked.premiere, automatic.premiere)
        XCTAssertTrue(revoked.rejected.isEmpty && revoked.otherWrites.isEmpty)
    }

    @MainActor
    func testEmbyToneMappingUsesAdvertisedControlsAndExplicitPremiereChoice() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_ENCODING_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with an isolated Emby tone mapping or Jellyfin regression fixture.")
        }
        struct ToneReceipt: Decodable {
            struct Payload: Decodable {
                let software: Bool
                let hardware: Bool
                let downmix: Double
                let acceleration: Int
                let width: Int
                let temp: String
                enum CodingKeys: String, CodingKey {
                    case software = "EnableSoftwareToneMapping", hardware = "EnableHardwareToneMapping"
                    case downmix = "DownMixAudioBoost", acceleration = "HardwareAccelerationMode"
                    case width = "TranscodingMaxWidth", temp = "TranscodingTempPath"
                }
            }
            let reads: Int
            let posts: [Payload]
            let capabilities: Int?
            let premiere: Int?
            let hardwareOnly: Bool?
            let keyEchoed: Bool?
            let rejected: [String]
            let otherWrites: [Receipt.Write]
        }
        func call(_ command: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("encoding-fixture/\(command)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> ToneReceipt {
            try JSONDecoder().decode(ToneReceipt.self, from: try await call("state"))
        }
        func savedState() async throws -> ToneReceipt {
            for _ in 0..<20 {
                let receipt = try await state()
                if !receipt.posts.isEmpty { return receipt }
                try await Task.sleep(for: .milliseconds(250))
            }
            return try await state()
        }

        let emby = fixture.path.hasSuffix("/emby")
        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons[emby ? "admin.emby.encoding.open" : "admin.encoding.open"].firstMatch, in: app)
        let title = app.navigationBars["Transcoding"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        let software = app.switches["admin.emby.encoding.field.EnableSoftwareToneMapping"].firstMatch
        let hardware = app.switches["admin.emby.encoding.field.EnableHardwareToneMapping"].firstMatch
        let save = app.buttons["admin.emby.encoding.save"].firstMatch
        if !emby {
            XCTAssertTrue(app.switches["admin.encoding.field.AllowHevcEncoding"].waitForExistence(timeout: 10))
            XCTAssertFalse(software.exists || hardware.exists)
            let untouched = try await state()
            XCTAssertEqual(untouched.reads, 1)
            XCTAssertTrue(untouched.posts.isEmpty && untouched.rejected.isEmpty && untouched.otherWrites.isEmpty)
            return
        }

        let scope = try await state()
        let hardwareOnly = try XCTUnwrap(scope.hardwareOnly)
        let visible = hardwareOnly ? hardware : software
        let hidden = hardwareOnly ? software : hardware
        for _ in 0..<6 {
            if visible.exists && visible.isHittable { break }
            app.swipeUp(velocity: .slow)
        }
        guard visible.waitForExistence(timeout: 10) else {
            return XCTFail("Emby Transcoding should show its advertised native tone mapping control.")
        }
        XCTAssertFalse(hidden.exists)
        XCTAssertEqual(visible.value as? String, "0")
        XCTAssertFalse(save.isEnabled)
        XCTAssertEqual(scope.premiere, 0)
        XCTAssertTrue(scope.posts.isEmpty)

        func tapSwitch() {
            let control = visible.switches.firstMatch
            if control.exists { tap(control, in: app) }
            else { tap(visible, in: app) }
        }
        let premiereAlert = app.alerts["Emby Premiere required"]
        tapSwitch()
        XCTAssertTrue(premiereAlert.waitForExistence(timeout: 10))
        tap(premiereAlert.buttons["Cancel"].firstMatch, in: app)
        XCTAssertEqual(visible.value as? String, "0")
        XCTAssertFalse(save.isEnabled)
        let cancelled = try await state()
        XCTAssertEqual(cancelled.capabilities, 1)
        XCTAssertEqual(cancelled.premiere, 1)
        XCTAssertTrue(cancelled.posts.isEmpty)

        if !hardwareOnly { _ = try await call("activate") }
        tapSwitch()
        if hardwareOnly {
            XCTAssertTrue(premiereAlert.waitForExistence(timeout: 10))
            tap(premiereAlert.buttons["Save anyway"].firstMatch, in: app)
        }
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: visible)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 10), .completed)
        XCTAssertTrue(save.isEnabled)
        let draft = try await state()
        XCTAssertEqual(draft.premiere, 2)
        XCTAssertTrue(draft.posts.isEmpty)
        _ = try await call("concurrent")
        tap(save, in: app)
        let saved = try await savedState()
        XCTAssertEqual(saved.reads, 2)
        XCTAssertEqual(saved.capabilities, 2)
        XCTAssertEqual(saved.premiere, 3)
        XCTAssertEqual(saved.posts.count, 1)
        let payload = try XCTUnwrap(saved.posts.first)
        XCTAssertTrue(payload.software && payload.hardware)
        XCTAssertEqual(payload.downmix, 1.25)
        XCTAssertEqual(payload.acceleration, 1)
        XCTAssertEqual(payload.width, 2560)
        XCTAssertEqual(payload.temp, "/emby/concurrent-cache")
        XCTAssertEqual(saved.keyEchoed, false)
        XCTAssertTrue(saved.rejected.isEmpty && saved.otherWrites.isEmpty)

        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: visible)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed)
        _ = try await call("revoke")
        tapSwitch()
        XCTAssertEqual(visible.value as? String, "0")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        let revoked = try await state()
        XCTAssertEqual(revoked.reads, saved.reads)
        XCTAssertEqual(revoked.posts.count, saved.posts.count)
        XCTAssertEqual(revoked.capabilities, saved.capabilities)
        XCTAssertEqual(revoked.premiere, saved.premiere)
        XCTAssertTrue(revoked.rejected.isEmpty && revoked.otherWrites.isEmpty)
    }

    @MainActor
    func testEmbyTranscodingUsesItsWritableTemporaryFolder() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_ENCODING_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1", fixture.path.hasSuffix("/emby") else {
            throw XCTSkip("Run with the isolated Emby paths fixture.")
        }
        struct TempReceipt: Decodable {
            struct Validation: Decodable, Equatable {
                let path: String
                let writable: Bool
                let isFile: Bool?
                enum CodingKeys: String, CodingKey {
                    case path = "Path", writable = "ValidateWriteable", isFile = "IsFile"
                }
            }
            struct Payload: Decodable {
                struct Codec: Decodable {
                    let id: String
                    let priority: Int
                    enum CodingKeys: String, CodingKey { case id = "CodecId", priority = "Priority" }
                }
                let temp: String
                let boost: Double
                let hardware: Int
                let resolution: Int
                let codecs: [Codec]
                let fallbackFont: String
                enum CodingKeys: String, CodingKey {
                    case temp = "TranscodingTempPath", boost = "DownMixAudioBoost", hardware = "HardwareAccelerationMode"
                    case resolution = "TranscodingMaxWidth", codecs = "CodecConfigurations", fallbackFont = "FallbackFontPath"
                }
            }
            let reads: Int
            let posts: [Payload]
            let folderReads: [String]
            let validations: [Validation]
            let writeProbeFailures: [String]
            let rejected: [String]
            let otherWrites: [Receipt.Write]
        }
        func call(_ command: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("encoding-fixture/\(command)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> TempReceipt {
            try JSONDecoder().decode(TempReceipt.self, from: try await call("state"))
        }
        func savedState() async throws -> TempReceipt {
            for _ in 0..<20 {
                let receipt = try await state()
                if !receipt.posts.isEmpty { return receipt }
                try await Task.sleep(for: .milliseconds(250))
            }
            return try await state()
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        tap(app.buttons["login.type"], in: app)
        tap(app.buttons["Emby"].firstMatch, in: app)
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["admin.emby.encoding.open"].firstMatch, in: app)

        let navigationBar = app.navigationBars["Transcoding"]
        XCTAssertTrue(navigationBar.waitForExistence(timeout: 10))
        let temp = app.textFields["admin.emby.encoding.field.TranscodingTempPath"].firstMatch
        guard temp.waitForExistence(timeout: 10) else {
            return XCTFail("Emby Transcoding should show its native temporary folder.")
        }
        let start = "/emby/cache"
        let selected = "/emby/cache/working + scratch"
        let readOnly = "/emby/cache/read-only"
        func expectedChecks(for path: String) -> [TempReceipt.Validation] {
            [TempReceipt.Validation(path: path, writable: false, isFile: false),
             TempReceipt.Validation(path: path, writable: true, isFile: nil)]
        }
        XCTAssertEqual(temp.value as? String, start)
        XCTAssertFalse(app.textFields["admin.encoding.field.TranscodingTempPath"].exists)
        XCTAssertFalse(app.textFields["admin.emby.encoding.field.FallbackFontPath"].exists)
        let save = app.buttons["admin.emby.encoding.save"].firstMatch
        XCTAssertFalse(save.isEnabled)

        let browse = app.buttons["admin.emby.encoding.browse.TranscodingTempPath"].firstMatch
        tap(browse, in: app)
        let sheet = app.navigationBars["Server Folder"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 10))
        tap(app.buttons["Read-Only Local Cache"].firstMatch, in: app)
        XCTAssertTrue(app.staticTexts["No folders to display."].waitForExistence(timeout: 10))
        tap(app.buttons["Use This Folder"].firstMatch, in: app)
        guard app.staticTexts["The server returned HTTP 500."].waitForExistence(timeout: 10), sheet.exists else {
            return XCTFail("Emby must keep a read-only directory out of the writable temporary-folder field.")
        }
        let rejectedPath = try await state()
        XCTAssertEqual(rejectedPath.validations, expectedChecks(for: readOnly))
        XCTAssertEqual(rejectedPath.writeProbeFailures, [readOnly])
        XCTAssertTrue(rejectedPath.posts.isEmpty && rejectedPath.rejected.isEmpty)
        tap(app.buttons["Cancel"].firstMatch, in: app)
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 10))
        XCTAssertEqual(temp.value as? String, start)
        XCTAssertFalse(save.isEnabled)

        tap(browse, in: app)
        XCTAssertTrue(sheet.waitForExistence(timeout: 10))
        tap(app.buttons["Writable Local Cache"].firstMatch, in: app)
        XCTAssertTrue(app.staticTexts["No folders to display."].waitForExistence(timeout: 10))
        tap(app.buttons["Use This Folder"].firstMatch, in: app)
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 10))
        XCTAssertEqual(temp.value as? String, selected)
        XCTAssertTrue(save.isEnabled)

        let draft = try await state()
        XCTAssertEqual(draft.reads, 1)
        XCTAssertEqual(draft.folderReads, [start, readOnly, start, selected])
        XCTAssertEqual(draft.validations, expectedChecks(for: readOnly) + expectedChecks(for: selected))
        XCTAssertEqual(draft.writeProbeFailures, [readOnly])
        XCTAssertTrue(draft.posts.isEmpty && draft.rejected.isEmpty && draft.otherWrites.isEmpty)
        _ = try await call("concurrent")
        tap(save, in: app)
        let saved = try await savedState()
        let boost = app.textFields["admin.emby.encoding.field.DownMixAudioBoost"].firstMatch
        let presented = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1.25"), object: boost)
        XCTAssertEqual(XCTWaiter.wait(for: [presented], timeout: 10), .completed)
        XCTAssertFalse(save.isEnabled)
        XCTAssertEqual(saved.reads, 2)
        XCTAssertEqual(saved.posts.count, 1)
        XCTAssertEqual(saved.validations, expectedChecks(for: readOnly) + expectedChecks(for: selected) + expectedChecks(for: selected))
        XCTAssertEqual(saved.writeProbeFailures, [readOnly])
        let payload = try XCTUnwrap(saved.posts.first)
        XCTAssertEqual(payload.temp, selected)
        XCTAssertEqual(payload.boost, 1.25)
        XCTAssertEqual(payload.hardware, 1)
        XCTAssertEqual(payload.resolution, 2560)
        XCTAssertEqual(payload.codecs.first?.id, "existing-encoder")
        XCTAssertEqual(payload.codecs.first?.priority, 9)
        XCTAssertEqual(payload.fallbackFont, "/emby/provider-private-font")
        XCTAssertTrue(saved.rejected.isEmpty && saved.otherWrites.isEmpty)

        _ = try await call("revoke")
        tap(browse, in: app)
        XCTAssertTrue(sheet.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["This account doesn’t have permission for that action."].waitForExistence(timeout: 10))
        tap(app.buttons["Cancel"].firstMatch, in: app)
        XCTAssertEqual(temp.value as? String, selected)
        let revoked = try await state()
        XCTAssertEqual(revoked.reads, saved.reads)
        XCTAssertEqual(revoked.posts.count, saved.posts.count)
        XCTAssertEqual(revoked.folderReads, saved.folderReads)
        XCTAssertEqual(revoked.validations, saved.validations)
        XCTAssertTrue(revoked.rejected.isEmpty && revoked.otherWrites.isEmpty)
    }

    @MainActor
    func testJellyfinTranscodingPathsUseServerFoldersAndSaveExplicitly() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_ENCODING_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated Jellyfin paths or Emby encoding fixture.")
        }
        struct PathReceipt: Decodable {
            struct Validation: Decodable, Equatable {
                let path: String
                let writable: Bool
                let isFile: Bool
                enum CodingKeys: String, CodingKey {
                    case path = "Path", writable = "ValidateWritable", isFile = "IsFile"
                }
            }
            struct Payload: Decodable {
                let ffmpeg: String
                let temp: String
                let font: String
                let fallback: Bool
                let retention: Int
                let seek: String
                let hardware: String
                enum CodingKeys: String, CodingKey {
                    case ffmpeg = "EncoderAppPathDisplay", temp = "TranscodingTempPath", font = "FallbackFontPath"
                    case fallback = "EnableFallbackFont", retention = "SegmentKeepSeconds"
                    case seek = "HlsAudioSeekStrategy", hardware = "HardwareAccelerationType"
                }
            }
            let reads: Int
            let posts: [Payload]
            let folderReads: [String]?
            let validations: [Validation]?
            let rejected: [String]
            let otherWrites: [Receipt.Write]
        }
        func call(_ command: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("encoding-fixture/\(command)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> PathReceipt {
            try JSONDecoder().decode(PathReceipt.self, from: try await call("state"))
        }

        func savedState() async throws -> PathReceipt {
            for _ in 0..<20 {
                let receipt = try await state()
                if !receipt.posts.isEmpty { return receipt }
                try await Task.sleep(for: .milliseconds(250))
            }
            return try await state()
        }

        let emby = fixture.path.hasSuffix("/emby")
        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons[emby ? "admin.emby.encoding.open" : "admin.encoding.open"].firstMatch, in: app)
        let navigationBar = app.navigationBars["Transcoding"]
        XCTAssertTrue(navigationBar.waitForExistence(timeout: 10))

        func reveal(_ row: XCUIElement) -> Bool {
            for _ in 0..<8 {
                if row.exists, row.isHittable, row.frame.minY > navigationBar.frame.maxY, row.frame.maxY < app.frame.maxY - 28 {
                    return true
                }
                if row.exists, row.frame.minY <= navigationBar.frame.maxY { app.swipeDown(velocity: .slow) }
                else { app.swipeUp(velocity: .slow) }
            }
            return row.isHittable
        }
        func chooseFolder(with browse: XCUIElement, listing name: String) -> Bool {
            guard reveal(browse) else { return false }
            browse.tap()
            let folderSheet = app.navigationBars["Server Folder"]
            guard folderSheet.waitForExistence(timeout: 10) else { return false }
            let folder = app.buttons[name].firstMatch
            guard folder.waitForExistence(timeout: 10), folder.isHittable else { return false }
            folder.tap()
            guard app.staticTexts["No folders to display."].waitForExistence(timeout: 10) else { return false }
            let use = app.buttons["Use This Folder"].firstMatch
            guard use.waitForExistence(timeout: 10), use.isHittable else { return false }
            use.tap()
            return folderSheet.waitForNonExistence(timeout: 10)
        }

        let ffmpeg = app.staticTexts["admin.encoding.field.EncoderAppPathDisplay"].firstMatch
        let temp = app.textFields["admin.encoding.field.TranscodingTempPath"].firstMatch
        let font = app.textFields["admin.encoding.field.FallbackFontPath"].firstMatch
        let fallback = app.switches["admin.encoding.field.EnableFallbackFont"].firstMatch
        let browseTemp = app.buttons["admin.encoding.browse.TranscodingTempPath"].firstMatch
        let browseFont = app.buttons["admin.encoding.browse.FallbackFontPath"].firstMatch
        let save = app.buttons["admin.encoding.save"].firstMatch
        if emby {
            XCTAssertTrue(app.textFields["admin.emby.encoding.field.DownMixAudioBoost"].waitForExistence(timeout: 10))
            XCTAssertFalse(ffmpeg.exists || temp.exists || font.exists || fallback.exists || browseTemp.exists || browseFont.exists)
            let untouched = try await state()
            XCTAssertEqual(untouched.reads, 1)
            XCTAssertTrue(untouched.posts.isEmpty && untouched.rejected.isEmpty && untouched.otherWrites.isEmpty)
            return
        }
        guard reveal(ffmpeg) else { return XCTFail("Jellyfin Transcoding should show its read-only FFmpeg path.") }
        XCTAssertEqual(ffmpeg.label, "/fixture/ffmpeg")
        XCTAssertFalse(app.textFields["admin.encoding.field.EncoderAppPathDisplay"].exists)
        XCTAssertEqual(temp.value as? String, "/encoding/default-temp")
        XCTAssertEqual(font.value as? String, "/encoding/default-font")
        XCTAssertFalse(save.isEnabled)

        guard chooseFolder(with: browseTemp, listing: "Writable Cache") else {
            return XCTFail("Choose the server’s writable transcoding folder.")
        }
        XCTAssertEqual(temp.value as? String, "/encoding/default-temp/cache")
        guard chooseFolder(with: browseFont, listing: "Read Only Fonts") else {
            return XCTFail("Choose the server’s readable font folder.")
        }
        XCTAssertEqual(font.value as? String, "/encoding/default-font/fonts")
        guard reveal(fallback) else { return XCTFail("The fallback-font switch should be reachable.") }
        let nativeSwitch = fallback.switches.firstMatch
        if nativeSwitch.exists && nativeSwitch.isHittable { nativeSwitch.tap() }
        if fallback.value as? String != "1" {
            fallback.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        }
        XCTAssertEqual(fallback.value as? String, "1")
        let draft = try await state()
        let expectedPaths = [
            PathReceipt.Validation(path: "/encoding/default-temp/cache", writable: true, isFile: false),
            PathReceipt.Validation(path: "/encoding/default-font/fonts", writable: false, isFile: false),
        ]
        XCTAssertEqual(draft.reads, 1)
        XCTAssertEqual(draft.validations, expectedPaths)
        XCTAssertEqual(draft.folderReads, [
            "/encoding/default-temp", "/encoding/default-temp/cache",
            "/encoding/default-font", "/encoding/default-font/fonts",
        ])
        XCTAssertTrue(draft.posts.isEmpty && draft.rejected.isEmpty && draft.otherWrites.isEmpty)

        _ = try await call("concurrent")
        tap(save, in: app)
        let saved = try await savedState()
        let updatedFfmpeg = NSPredicate(format: "label == %@", "/fixture/ffmpeg-updated")
        let presented = XCTNSPredicateExpectation(predicate: updatedFfmpeg, object: ffmpeg)
        XCTAssertEqual(XCTWaiter.wait(for: [presented], timeout: 10), .completed)
        XCTAssertFalse(save.isEnabled)
        XCTAssertEqual(saved.reads, 2)
        XCTAssertEqual(saved.posts.count, 1)
        let payload = try XCTUnwrap(saved.posts.first)
        XCTAssertEqual(payload.ffmpeg, "/fixture/ffmpeg-updated")
        XCTAssertEqual(payload.temp, "/encoding/default-temp/cache")
        XCTAssertEqual(payload.font, "/encoding/default-font/fonts")
        XCTAssertTrue(payload.fallback)
        XCTAssertEqual(payload.retention, 330)
        XCTAssertEqual(payload.seek, "TranscodeAudio")
        XCTAssertEqual(payload.hardware, "nvenc")
        XCTAssertEqual(saved.validations, expectedPaths + expectedPaths)
        XCTAssertTrue(saved.rejected.isEmpty && saved.otherWrites.isEmpty)

        guard reveal(browseTemp) else { return XCTFail("The saved temp path should remain available to browse.") }
        browseTemp.tap()
        let folderSheet = app.navigationBars["Server Folder"]
        guard folderSheet.waitForExistence(timeout: 10) else { return XCTFail("The server folder sheet should reopen.") }
        XCTAssertTrue(app.staticTexts["No folders to display."].waitForExistence(timeout: 10))
        let afterCheckout = try await state()
        XCTAssertEqual(afterCheckout.folderReads?.last, "/encoding/default-temp/cache")
        _ = try await call("revoke")
        tap(app.buttons["Use This Folder"].firstMatch, in: app)
        XCTAssertTrue(app.staticTexts["This account doesn’t have permission for that action."].waitForExistence(timeout: 10))
        XCTAssertTrue(folderSheet.exists)
        tap(app.buttons["Cancel"].firstMatch, in: app)
        XCTAssertFalse(save.isEnabled)
        let revoked = try await state()
        XCTAssertEqual(revoked.reads, saved.reads)
        XCTAssertEqual(revoked.posts.count, saved.posts.count)
        XCTAssertEqual(revoked.validations, saved.validations)
        XCTAssertTrue(revoked.rejected.isEmpty && revoked.otherWrites.isEmpty)
    }

    @MainActor
    func testJellyfinStreamingSavesBooleanAndBoundedTimingFields() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_ENCODING_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated Jellyfin streaming or Emby encoding fixture.")
        }
        struct StreamingReceipt: Decodable {
            struct Payload: Decodable {
                struct Future: Decodable { let generation: Int }
                let subtitles: Bool
                let throttle: Bool
                let segmentDeletion: Bool
                let delay: Int
                let keep: Int
                let subtitleTimeout: Int
                let keyframeExtensions: [String]
                let hardwareType: String
                let qsvDevice: String
                let tonePeak: Double
                let audioSeek: String
                let future: Future

                enum CodingKeys: String, CodingKey {
                    case subtitles = "EnableSubtitleExtraction", throttle = "EnableThrottling", segmentDeletion = "EnableSegmentDeletion"
                    case delay = "ThrottleDelaySeconds", keep = "SegmentKeepSeconds", subtitleTimeout = "SubtitleExtractionTimeoutMinutes"
                    case keyframeExtensions = "AllowOnDemandMetadataBasedKeyframeExtractionForExtensions"
                    case hardwareType = "HardwareAccelerationType", qsvDevice = "QsvDevice", tonePeak = "TonemappingPeak"
                    case audioSeek = "HlsAudioSeekStrategy", future = "Future"
                }
            }

            let reads: Int
            let posts: [Payload]
            let rejected: [String]
            let otherWrites: [Receipt.Write]
        }
        func call(_ command: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("encoding-fixture/\(command)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> StreamingReceipt {
            try JSONDecoder().decode(StreamingReceipt.self, from: try await call("state"))
        }
        func savedState() async throws -> StreamingReceipt {
            for _ in 0..<20 {
                let receipt = try await state()
                if !receipt.posts.isEmpty { return receipt }
                try await Task.sleep(for: .milliseconds(250))
            }
            return try await state()
        }

        let emby = fixture.path.hasSuffix("/emby")
        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons[emby ? "admin.emby.encoding.open" : "admin.encoding.open"].firstMatch, in: app)
        let navigationBar = app.navigationBars["Transcoding"]
        XCTAssertTrue(navigationBar.waitForExistence(timeout: 10))
        func reveal(_ target: XCUIElement, down: Bool = true) -> Bool {
            let keyboard = app.keyboards.firstMatch
            func visible() -> Bool {
                target.exists && target.isHittable && target.frame.minY > navigationBar.frame.maxY
                    && target.frame.maxY < (keyboard.exists ? keyboard.frame.minY : app.frame.maxY - 30)
            }
            for _ in 0..<8 {
                if visible() { return true }
                var scrollDown = down
                if target.exists, target.frame.minY <= navigationBar.frame.maxY {
                    scrollDown = false
                } else if target.exists, target.frame.maxY >= (keyboard.exists ? keyboard.frame.minY : app.frame.maxY - 30) {
                    scrollDown = true
                }
                if keyboard.exists || target.exists {
                    let upper = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
                    let lower = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.49))
                    (scrollDown ? lower : upper).press(forDuration: 0.05, thenDragTo: scrollDown ? upper : lower)
                } else if scrollDown { app.swipeUp(velocity: .fast) }
                else { app.swipeDown(velocity: .fast) }
            }
            return target.waitForExistence(timeout: 6) && visible()
        }
        func setSwitch(_ target: XCUIElement, to expected: String) -> Bool {
            guard reveal(target) else { return false }
            if target.value as? String == expected { return true }
            let nativeSwitch = target.switches.firstMatch
            let toggled = NSPredicate(format: "value == %@", expected)
            if nativeSwitch.exists && nativeSwitch.isHittable { nativeSwitch.tap() }
            if XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: toggled, object: target)], timeout: 2) == .completed {
                return true
            }
            target.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
            return XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: toggled, object: target)], timeout: 3) == .completed
        }

        let subtitles = app.switches["admin.encoding.field.EnableSubtitleExtraction"].firstMatch
        let throttle = app.switches["admin.encoding.field.EnableThrottling"].firstMatch
        let deletion = app.switches["admin.encoding.field.EnableSegmentDeletion"].firstMatch
        let delay = app.textFields["admin.encoding.field.ThrottleDelaySeconds"].firstMatch
        let keep = app.textFields["admin.encoding.field.SegmentKeepSeconds"].firstMatch
        let save = app.buttons["admin.encoding.save"].firstMatch
        if emby {
            let embyThrottle = app.switches["admin.emby.encoding.field.EnableThrottling"].firstMatch
            let embySubtitles = app.switches["admin.emby.encoding.field.EnableSubtitleExtraction"].firstMatch
            XCTAssertTrue(embyThrottle.waitForExistence(timeout: 10))
            XCTAssertTrue(embySubtitles.exists)
            XCTAssertFalse(subtitles.exists || throttle.exists || deletion.exists || delay.exists || keep.exists)
            let untouched = try await state()
            XCTAssertEqual(untouched.reads, 1)
            XCTAssertTrue(untouched.posts.isEmpty && untouched.rejected.isEmpty)
            return
        }
        guard reveal(subtitles) else { return XCTFail("Jellyfin Transcoding should show its native Streaming settings.") }
        XCTAssertFalse(save.isEnabled)
        XCTAssertEqual(subtitles.value as? String, "0")
        XCTAssertEqual(throttle.value as? String, "0")
        XCTAssertEqual(deletion.value as? String, "0")
        XCTAssertEqual(delay.value as? String, "60")
        XCTAssertEqual(keep.value as? String, "720")
        guard setSwitch(subtitles, to: "1"), setSwitch(throttle, to: "1"), setSwitch(deletion, to: "1") else {
            return XCTFail("The three Streaming switches should stage their new values.")
        }
        guard reveal(keep) else { return XCTFail("Segment retention should remain accessible.") }
        keep.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5)).tap()
        keep.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3) + "5")
        XCTAssertEqual(keep.value as? String, "5")
        guard reveal(delay, down: false) else { return XCTFail("Throttle delay should remain accessible above the keyboard.") }
        delay.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5)).tap()
        delay.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 2))
        XCTAssertNotEqual(delay.value as? String, "60")

        let draft = try await state()
        XCTAssertEqual(draft.reads, 1)
        XCTAssertTrue(draft.posts.isEmpty && draft.rejected.isEmpty)
        _ = try await call("concurrent")
        tap(save, in: app)
        let saved = try await savedState()
        let payload = try XCTUnwrap(saved.posts.first)
        XCTAssertFalse(save.isEnabled)
        XCTAssertEqual(saved.reads, 2)
        XCTAssertEqual(saved.posts.count, 1)
        XCTAssertTrue(payload.subtitles && payload.throttle && payload.segmentDeletion)
        XCTAssertEqual(payload.delay, 180)
        XCTAssertEqual(payload.keep, 10)
        XCTAssertEqual(payload.subtitleTimeout, 30)
        XCTAssertEqual(payload.keyframeExtensions, ["mkv"])
        XCTAssertEqual(payload.hardwareType, "nvenc")
        XCTAssertEqual(payload.qsvDevice, "concurrent-audio-device")
        XCTAssertEqual(payload.tonePeak, 1000)
        XCTAssertEqual(payload.audioSeek, "TrimCopiedAudio")
        XCTAssertEqual(payload.future.generation, 2)

        guard setSwitch(deletion, to: "0") else { return XCTFail("The next segment deletion change should remain staged.") }
        _ = try await call("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(deletion.exists)
        let revoked = try await state()
        XCTAssertEqual(revoked.reads, saved.reads)
        XCTAssertEqual(revoked.posts.count, saved.posts.count)
        XCTAssertTrue(revoked.rejected.isEmpty && revoked.otherWrites.isEmpty)
    }

    @MainActor
    func testJellyfinAudioSavesExactFieldsAndHonorsProviderCapabilities() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_ENCODING_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated Jellyfin audio or Emby encoding fixture.")
        }
        struct AudioReceipt: Decodable {
            struct Payload: Decodable {
                struct Future: Decodable { let generation: Int }
                let vbr: Bool
                let boost: Double
                let stereo: String
                let seek: String?
                let muxing: Int
                let codecs: [String]
                let hardwareType: String
                let qsvDevice: String
                let tonePeak: Double
                let toneAlgorithm: String
                let vppContrast: Double
                let future: Future

                enum CodingKeys: String, CodingKey {
                    case vbr = "EnableAudioVbr", boost = "DownMixAudioBoost", stereo = "DownMixStereoAlgorithm"
                    case seek = "HlsAudioSeekStrategy", muxing = "MaxMuxingQueueSize"
                    case codecs = "HardwareDecodingCodecs", hardwareType = "HardwareAccelerationType", qsvDevice = "QsvDevice"
                    case tonePeak = "TonemappingPeak", toneAlgorithm = "TonemappingAlgorithm", vppContrast = "VppTonemappingContrast"
                    case future = "Future"
                }
            }

            let reads: Int
            let posts: [Payload]
            let hlsAudioSeekAvailable: Bool
            let rejected: [String]
            let otherWrites: [Receipt.Write]
        }
        func call(_ command: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("encoding-fixture/\(command)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> AudioReceipt {
            try JSONDecoder().decode(AudioReceipt.self, from: try await call("state"))
        }
        func savedState(_ postCount: Int) async throws -> AudioReceipt {
            for _ in 0..<20 {
                let receipt = try await state()
                if receipt.posts.count >= postCount { return receipt }
                try await Task.sleep(for: .milliseconds(250))
            }
            return try await state()
        }

        let emby = fixture.path.hasSuffix("/emby")
        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons[emby ? "admin.emby.encoding.open" : "admin.encoding.open"].firstMatch, in: app)
        let navigationBar = app.navigationBars["Transcoding"]
        XCTAssertTrue(navigationBar.waitForExistence(timeout: 10))
        func reveal(_ target: XCUIElement, down: Bool = true) -> Bool {
            let keyboard = app.keyboards.firstMatch
            func visible() -> Bool {
                target.exists && target.isHittable && target.frame.minY > navigationBar.frame.maxY
                    && target.frame.maxY < (keyboard.exists ? keyboard.frame.minY : app.frame.maxY - 30)
            }
            for _ in 0..<8 {
                if visible() { return true }
                var scrollDown = down
                if target.exists, target.frame.minY <= navigationBar.frame.maxY {
                    scrollDown = false
                } else if target.exists, target.frame.maxY >= (keyboard.exists ? keyboard.frame.minY : app.frame.maxY - 30) {
                    scrollDown = true
                }
                if keyboard.exists || target.exists {
                    let upper = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
                    let lower = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.49))
                    (scrollDown ? lower : upper).press(forDuration: 0.05, thenDragTo: scrollDown ? upper : lower)
                } else if scrollDown { app.swipeUp(velocity: .fast) }
                else { app.swipeDown(velocity: .fast) }
            }
            return target.waitForExistence(timeout: 6) && visible()
        }

        let vbr = app.switches["admin.encoding.field.EnableAudioVbr"].firstMatch
        let boost = app.textFields["admin.encoding.field.DownMixAudioBoost"].firstMatch
        let algorithm = app.descendants(matching: .any)["admin.encoding.field.DownMixStereoAlgorithm"].firstMatch
        let seek = app.descendants(matching: .any)["admin.encoding.field.HlsAudioSeekStrategy"].firstMatch
        let muxing = app.textFields["admin.encoding.field.MaxMuxingQueueSize"].firstMatch
        let save = app.buttons["admin.encoding.save"].firstMatch
        func choose(_ label: String, in picker: XCUIElement) -> Bool {
            guard reveal(picker) else { return false }
            let option = app.buttons[label].firstMatch
            picker.tap()
            if !option.waitForExistence(timeout: 3) {
                picker.coordinate(withNormalizedOffset: CGVector(dx: 0.87, dy: 0.5)).tap()
            }
            guard option.waitForExistence(timeout: 5), option.isHittable else { return false }
            option.tap()
            return true
        }
        func setVbr(_ expected: String) -> Bool {
            guard reveal(vbr) else { return false }
            if vbr.value as? String == expected { return true }
            let nativeSwitch = vbr.switches.firstMatch
            let toggled = NSPredicate(format: "value == %@", expected)
            if nativeSwitch.exists && nativeSwitch.isHittable { nativeSwitch.tap() }
            if XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: toggled, object: vbr)], timeout: 2) == .completed {
                return true
            }
            vbr.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
            return XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: toggled, object: vbr)], timeout: 3) == .completed
        }
        if emby {
            let embyBoost = app.textFields["admin.emby.encoding.field.DownMixAudioBoost"].firstMatch
            XCTAssertTrue(embyBoost.waitForExistence(timeout: 10))
            XCTAssertEqual(embyBoost.value as? String, "2")
            XCTAssertFalse(vbr.exists || boost.exists || algorithm.exists || seek.exists || muxing.exists)
            let untouched = try await state()
            XCTAssertEqual(untouched.reads, 1)
            XCTAssertTrue(untouched.posts.isEmpty && untouched.rejected.isEmpty)
            return
        }
        guard reveal(vbr) else { return XCTFail("Jellyfin Transcoding should show the native Audio settings.") }
        let opened = try await state()
        XCTAssertEqual(opened.reads, 1)
        XCTAssertTrue(opened.posts.isEmpty)
        XCTAssertEqual(vbr.value as? String, "0")
        XCTAssertTrue(algorithm.label.contains("future-stereo") || algorithm.value as? String == "future-stereo")
        XCTAssertFalse(save.isEnabled)
        if opened.hlsAudioSeekAvailable {
            XCTAssertTrue(seek.waitForExistence(timeout: 6))
        } else {
            XCTAssertFalse(seek.exists)
            XCTAssertEqual(boost.value as? String, "2")
            XCTAssertTrue(muxing.exists)
            return
        }

        guard setVbr("1") else { return XCTFail("The native VBR switch should turn on before saving.") }
        guard choose("Transcode audio", in: seek) else { return XCTFail("The HLS picker should offer Transcode audio.") }
        guard reveal(muxing) else { return XCTFail("The muxing queue field should remain accessible.") }
        XCTAssertEqual(muxing.value as? String, "2048")
        muxing.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5)).tap()
        muxing.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4) + "4096")
        XCTAssertEqual(muxing.value as? String, "4096")
        guard reveal(boost, down: false) else { return XCTFail("The downmix field should remain accessible above the keyboard.") }
        XCTAssertEqual(boost.value as? String, "2")
        boost.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5)).tap()
        boost.typeText(XCUIKeyboardKey.delete.rawValue + "0.7")
        XCTAssertEqual(boost.value as? String, "0.7")
        let draft = try await state()
        XCTAssertEqual(draft.reads, 1)
        XCTAssertTrue(draft.posts.isEmpty && draft.rejected.isEmpty)

        _ = try await call("concurrent")
        tap(save, in: app)
        let saved = try await savedState(1)
        XCTAssertFalse(save.isEnabled)
        let payload = try XCTUnwrap(saved.posts.first)
        XCTAssertEqual(saved.reads, 2)
        XCTAssertEqual(saved.posts.count, 1)
        XCTAssertTrue(payload.vbr)
        XCTAssertEqual(payload.boost, 0.7)
        XCTAssertEqual(payload.seek, "TranscodeAudio")
        XCTAssertEqual(payload.muxing, 4096)
        XCTAssertEqual(payload.stereo, "future-stereo")
        XCTAssertEqual(payload.hardwareType, "nvenc")
        XCTAssertEqual(payload.qsvDevice, "concurrent-audio-device")
        XCTAssertEqual(payload.codecs, ["h264", "vc1", "mpeg1video", "future-codec"])
        XCTAssertEqual(payload.tonePeak, 1000)
        XCTAssertEqual(payload.toneAlgorithm, "future-tone")
        XCTAssertEqual(payload.vppContrast, 1.5)
        XCTAssertEqual(payload.future.generation, 2)

        guard choose("RFC 7845", in: algorithm) else { return XCTFail("The downmix picker should offer RFC 7845.") }
        let beforeStereoSave = try await state()
        XCTAssertEqual(beforeStereoSave.posts.count, 1)
        tap(save, in: app)
        let afterStereoSave = try await savedState(2)
        XCTAssertEqual(afterStereoSave.posts.count, 2)
        XCTAssertEqual(afterStereoSave.posts.last?.stereo, "Rfc7845")

        guard choose("Trim copied audio", in: seek) else {
            return XCTFail("The HLS picker should stage a new audio seek strategy.")
        }
        XCTAssertTrue(save.isEnabled)
        _ = try await call("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(vbr.exists)
        let revoked = try await state()
        XCTAssertEqual(revoked.reads, afterStereoSave.reads)
        XCTAssertEqual(revoked.posts.count, afterStereoSave.posts.count)
        XCTAssertTrue(revoked.rejected.isEmpty && revoked.otherWrites.isEmpty)
    }

    @MainActor
    func testJellyfinToneMappingSavesOnlyControlsForTheSelectedBackend() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_ENCODING_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated Jellyfin tone mapping fixture.")
        }
        struct ToneReceipt: Decodable {
            struct Payload: Decodable {
                struct Future: Decodable { let generation: Int }
                let backend: String
                let qsvDevice: String
                let enableTone: Bool
                let enableVpp: Bool
                let vppBrightness: Double
                let vppContrast: Double
                let enableVideoToolbox: Bool
                let algorithm: String
                let range: String
                let mode: String
                let peak: Double
                let parameter: Double
                let desaturation: Double?
                let future: Future

                enum CodingKeys: String, CodingKey {
                    case backend = "HardwareAccelerationType", qsvDevice = "QsvDevice"
                    case enableTone = "EnableTonemapping", enableVpp = "EnableVppTonemapping"
                    case vppBrightness = "VppTonemappingBrightness", vppContrast = "VppTonemappingContrast"
                    case enableVideoToolbox = "EnableVideoToolboxTonemapping", algorithm = "TonemappingAlgorithm"
                    case range = "TonemappingRange", mode = "TonemappingMode", peak = "TonemappingPeak"
                    case parameter = "TonemappingParam", desaturation = "TonemappingDesat", future = "Future"
                }
            }

            let reads: Int
            let posts: [Payload]
            let rejected: [String]
            let otherWrites: [Receipt.Write]
        }
        func call(_ command: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("encoding-fixture/\(command)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> ToneReceipt {
            try JSONDecoder().decode(ToneReceipt.self, from: try await call("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        tap(app.buttons["admin.encoding.open"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Transcoding"].waitForExistence(timeout: 10))
        func reveal(_ target: XCUIElement, down: Bool = true) -> Bool {
            for _ in 0..<7 {
                if target.exists && target.isHittable { return true }
                if down { app.swipeUp(velocity: .fast) }
                else { app.swipeDown(velocity: .fast) }
            }
            return target.waitForExistence(timeout: 6) && target.isHittable
        }

        let backend = app.descendants(matching: .any)["admin.encoding.field.HardwareAccelerationType"].firstMatch
        let brightness = app.textFields["admin.encoding.field.VppTonemappingBrightness"].firstMatch
        let videoToolbox = app.switches["admin.encoding.field.EnableVideoToolboxTonemapping"].firstMatch
        let algorithm = app.descendants(matching: .any)["admin.encoding.field.TonemappingAlgorithm"].firstMatch
        let peak = app.textFields["admin.encoding.field.TonemappingPeak"].firstMatch
        let save = app.buttons["admin.encoding.save"].firstMatch
        guard reveal(brightness) else { return XCTFail("The selected QSV backend should display its VPP tone mapping settings.") }
        XCTAssertEqual(brightness.value as? String, "16")
        XCTAssertFalse(videoToolbox.exists)
        XCTAssertFalse(save.isEnabled)
        brightness.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5)).tap()
        brightness.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 2) + "120")
        XCTAssertEqual(brightness.value as? String, "120")

        guard reveal(backend, down: false) else { return XCTFail("The hardware picker should remain available.") }
        tap(backend, in: app)
        tap(app.buttons["Apple VideoToolBox"].firstMatch, in: app)
        guard reveal(videoToolbox) else { return XCTFail("VideoToolbox should display its own tone mapping switch.") }
        XCTAssertFalse(brightness.exists)
        XCTAssertEqual(videoToolbox.value as? String, "0")
        tap(videoToolbox.switches.firstMatch, in: app)
        XCTAssertTrue(algorithm.label.contains("future-tone") || algorithm.value as? String == "future-tone")
        tap(algorithm, in: app)
        tap(app.buttons["Hable"].firstMatch, in: app)
        guard reveal(peak) else { return XCTFail("The peak field should remain available on VideoToolbox.") }
        XCTAssertEqual(peak.value as? String, "4")
        peak.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5)).tap()
        peak.typeText("00")
        XCTAssertEqual(peak.value as? String, "400")
        let draft = try await state()
        XCTAssertEqual(draft.reads, 1)
        XCTAssertTrue(draft.posts.isEmpty && draft.rejected.isEmpty)
        _ = try await call("concurrent")
        tap(save, in: app)
        let done = app.staticTexts["Transcoding Settings Saved"].firstMatch
        XCTAssertTrue(reveal(done, down: false))
        XCTAssertFalse(save.isEnabled)

        let saved = try await state()
        let payload = try XCTUnwrap(saved.posts.first)
        XCTAssertEqual(saved.reads, 2)
        XCTAssertEqual(saved.posts.count, 1)
        XCTAssertEqual(payload.backend, "videotoolbox")
        XCTAssertTrue(payload.enableVideoToolbox)
        XCTAssertFalse(payload.enableTone)
        XCTAssertTrue(payload.enableVpp)
        XCTAssertEqual(payload.vppBrightness, 16)
        XCTAssertEqual(payload.vppContrast, 1.5)
        XCTAssertEqual(payload.algorithm, "hable")
        XCTAssertEqual(payload.range, "pc")
        XCTAssertEqual(payload.mode, "rgb")
        XCTAssertEqual(payload.peak, 400)
        XCTAssertEqual(payload.parameter, 0.25)
        XCTAssertNil(payload.desaturation)
        XCTAssertEqual(payload.qsvDevice, "concurrent-device")
        XCTAssertEqual(payload.future.generation, 2)

        tap(videoToolbox.switches.firstMatch, in: app)
        _ = try await call("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(videoToolbox.exists)
        let revoked = try await state()
        XCTAssertEqual(revoked.reads, saved.reads)
        XCTAssertEqual(revoked.posts.count, saved.posts.count)
        XCTAssertTrue(revoked.rejected.isEmpty && revoked.otherWrites.isEmpty)
    }

    @MainActor
    func testJellyfinHardwareAccelerationSavesOnlyTheSelectedModeAndCodecs() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_ENCODING_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated Jellyfin hardware or Emby encoding fixture.")
        }
        struct HardwareReceipt: Decodable {
            struct Payload: Decodable {
                struct Future: Decodable { let generation: Int }
                let mode: String
                let codecs: [String]
                let vaapiDevice: String
                let qsvDevice: String
                let intelLowPower: Bool
                let hardwareEncoding: Bool
                let enhancedNvdec: Bool
                let muxing: Int
                let future: Future

                enum CodingKeys: String, CodingKey {
                    case mode = "HardwareAccelerationType", codecs = "HardwareDecodingCodecs"
                    case vaapiDevice = "VaapiDevice", qsvDevice = "QsvDevice", intelLowPower = "EnableIntelLowPowerH264HwEncoder"
                    case hardwareEncoding = "EnableHardwareEncoding", enhancedNvdec = "EnableEnhancedNvdecDecoder"
                    case muxing = "MaxMuxingQueueSize", future = "Future"
                }
            }

            let reads: Int
            let posts: [Payload]
            let rejected: [String]
            let otherWrites: [Receipt.Write]
        }
        func call(_ command: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("encoding-fixture/\(command)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> HardwareReceipt {
            try JSONDecoder().decode(HardwareReceipt.self, from: try await call("state"))
        }

        let emby = fixture.path.hasSuffix("/emby")
        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        let link = app.buttons[emby ? "admin.emby.encoding.open" : "admin.encoding.open"].firstMatch
        tap(link, in: app)
        XCTAssertTrue(app.navigationBars["Transcoding"].waitForExistence(timeout: 10))
        let mode = app.descendants(matching: .any)["admin.encoding.field.HardwareAccelerationType"].firstMatch
        if emby {
            let embyHevc = app.switches["admin.emby.encoding.field.EnableHevcEncoding"].firstMatch
            XCTAssertTrue(embyHevc.waitForExistence(timeout: 10))
            XCTAssertFalse(mode.exists)
            let untouched = try await state()
            XCTAssertEqual(untouched.reads, 1)
            XCTAssertTrue(untouched.posts.isEmpty && untouched.rejected.isEmpty)
            return
        }
        guard mode.waitForExistence(timeout: 8) else {
            return XCTFail("Jellyfin Transcoding should offer the native hardware-acceleration picker.")
        }
        let vaapi = app.textFields["admin.encoding.field.VaapiDevice"].firstMatch
        let qsv = app.textFields["admin.encoding.field.QsvDevice"].firstMatch
        let preferredNative = app.switches["admin.encoding.field.PreferSystemNativeHwDecoder"].firstMatch
        let enhanced = app.switches["admin.encoding.field.EnableEnhancedNvdecDecoder"].firstMatch
        let h264 = app.switches["admin.encoding.codec.h264"].firstMatch
        let mpeg4 = app.switches["admin.encoding.codec.mpeg4"].firstMatch
        let save = app.buttons["admin.encoding.save"].firstMatch
        XCTAssertEqual(vaapi.value as? String, "/dev/dri/renderD128")
        XCTAssertFalse(qsv.exists)
        XCTAssertFalse(save.isEnabled)

        tap(mode, in: app)
        tap(app.buttons["Intel Quicksync (QSV)"].firstMatch, in: app)
        XCTAssertTrue(qsv.waitForExistence(timeout: 8))
        XCTAssertFalse(vaapi.exists)
        XCTAssertNotEqual(qsv.value as? String, "/dev/dri/renderD128")
        for _ in 0..<3 where !preferredNative.exists { app.swipeUp() }
        XCTAssertTrue(preferredNative.exists)

        tap(mode, in: app)
        tap(app.buttons["Nvidia NVENC"].firstMatch, in: app)
        XCTAssertFalse(qsv.exists)
        XCTAssertFalse(preferredNative.exists)
        tap(enhanced.switches.firstMatch, in: app)
        let codecs = app.buttons["Enable hardware decoding for"].firstMatch
        tap(codecs, in: app)
        guard h264.waitForExistence(timeout: 8) else { return XCTFail(app.debugDescription) }
        XCTAssertFalse(app.switches["admin.encoding.codec.mpeg1video"].exists)
        XCTAssertEqual(h264.value as? String, "1")
        XCTAssertEqual(mpeg4.value as? String, "0")
        tap(mpeg4.switches.firstMatch, in: app)
        tap(h264.switches.firstMatch, in: app)
        tap(codecs, in: app)
        let draft = try await state()
        XCTAssertEqual(draft.reads, 1)
        XCTAssertTrue(draft.posts.isEmpty && draft.rejected.isEmpty)

        _ = try await call("concurrent")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Transcoding Settings Saved"].waitForExistence(timeout: 10))
        XCTAssertFalse(save.isEnabled)
        let saved = try await state()
        let payload = try XCTUnwrap(saved.posts.first)
        XCTAssertEqual(saved.reads, 2)
        XCTAssertEqual(saved.posts.count, 1)
        XCTAssertEqual(payload.mode, "nvenc")
        XCTAssertEqual(payload.codecs, ["vc1", "mpeg1video", "future-codec", "mpeg4"])
        XCTAssertEqual(payload.vaapiDevice, "/dev/dri/renderD128")
        XCTAssertEqual(payload.qsvDevice, "concurrent-device")
        XCTAssertTrue(payload.enhancedNvdec && payload.intelLowPower)
        XCTAssertFalse(payload.hardwareEncoding)
        XCTAssertEqual(payload.muxing, 4096)
        XCTAssertEqual(payload.future.generation, 2)

        tap(enhanced.switches.firstMatch, in: app)
        _ = try await call("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(mode.exists)
        let revoked = try await state()
        XCTAssertEqual(revoked.reads, saved.reads)
        XCTAssertEqual(revoked.posts.count, saved.posts.count)
        XCTAssertTrue(revoked.rejected.isEmpty && revoked.otherWrites.isEmpty)
    }

    @MainActor
    func testEmbyTranscodingSavesProviderFieldsAndRetainsUnknownChoices() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_ENCODING_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated Emby or Jellyfin encoding fixture.")
        }
        struct Receipt: Decodable {
            struct Payload: Decodable {
                struct Future: Decodable { let generation: Int }
                struct Codec: Decodable {
                    let id: String
                    let priority: Int

                    enum CodingKeys: String, CodingKey { case id = "CodecId", priority = "Priority" }
                }
                let hevc: Bool
                let jellyfinCanary: Bool
                let throttle: Bool
                let subtitleExtraction: Bool?
                let fontExtraction: Bool?
                let downmixBoost: Double
                let maximumWidth: Int
                let hardwareMode: Int
                let codecs: [Codec]
                let future: Future

                enum CodingKeys: String, CodingKey {
                    case hevc = "EnableHevcEncoding", jellyfinCanary = "AllowHevcEncoding", throttle = "EnableThrottling"
                    case subtitleExtraction = "EnableSubtitleExtraction", fontExtraction = "EnableOnTheFlyAttachmentExtraction"
                    case downmixBoost = "DownMixAudioBoost", maximumWidth = "TranscodingMaxWidth"
                    case hardwareMode = "HardwareAccelerationMode", codecs = "CodecConfigurations", future = "Future"
                }
            }

            let reads: Int
            let posts: [Payload]
            let rejected: [String]
            let otherWrites: [AdministrationMediaSummaryUITests.Receipt.Write]
        }
        func call(_ command: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("encoding-fixture/\(command)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> Receipt {
            try JSONDecoder().decode(Receipt.self, from: try await call("state"))
        }

        let emby = fixture.path.hasSuffix("/emby")
        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        let embyLink = app.buttons["admin.emby.encoding.open"].firstMatch
        let jellyfinLink = app.buttons["admin.encoding.open"].firstMatch
        let link = emby ? embyLink : jellyfinLink
        for _ in 0..<5 where !link.exists { app.swipeUp() }
        guard link.waitForExistence(timeout: 6) else {
            return XCTFail(emby ? "Server Administration should offer Emby Transcoding settings."
                                : "Server Administration should offer Jellyfin Transcoding settings.")
        }
        if emby {
            XCTAssertFalse(jellyfinLink.exists)
        } else {
            XCTAssertFalse(embyLink.exists)
        }
        tap(link, in: app)
        XCTAssertTrue(app.navigationBars["Transcoding"].waitForExistence(timeout: 10))
        let embyHevc = app.switches["admin.emby.encoding.field.EnableHevcEncoding"].firstMatch
        let jellyfinHevc = app.switches["admin.encoding.field.AllowHevcEncoding"].firstMatch
        let maxWidth = app.descendants(matching: .any)["admin.emby.encoding.field.TranscodingMaxWidth"].firstMatch
        let boost = app.textFields["admin.emby.encoding.field.DownMixAudioBoost"].firstMatch
        let save = app.buttons["admin.emby.encoding.save"].firstMatch
        if !emby {
            XCTAssertTrue(jellyfinHevc.waitForExistence(timeout: 10))
            XCTAssertFalse(embyHevc.exists || maxWidth.exists || boost.exists || save.exists)
            let untouched = try await state()
            XCTAssertEqual(untouched.reads, 1)
            XCTAssertTrue(untouched.posts.isEmpty && untouched.rejected.isEmpty)
            return
        }
        XCTAssertTrue(embyHevc.waitForExistence(timeout: 10))
        XCTAssertFalse(jellyfinHevc.exists)
        XCTAssertEqual(embyHevc.value as? String, "0")
        XCTAssertEqual(boost.value as? String, "2")
        XCTAssertTrue(maxWidth.label.contains("2560") || maxWidth.value as? String == "2560")
        XCTAssertFalse(save.isEnabled)
        tap(embyHevc.switches.firstMatch, in: app)
        XCTAssertEqual(embyHevc.value as? String, "1")
        let throttle = app.switches["admin.emby.encoding.field.EnableThrottling"].firstMatch
        tap(throttle.switches.firstMatch, in: app)
        XCTAssertEqual(throttle.value as? String, "1")
        boost.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5)).tap()
        boost.typeText(XCUIKeyboardKey.delete.rawValue + "0.7")
        XCTAssertEqual(boost.value as? String, "0.7")
        let draft = try await state()
        XCTAssertEqual(draft.reads, 1)
        XCTAssertTrue(draft.posts.isEmpty)
        _ = try await call("concurrent")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Transcoding Settings Saved"].waitForExistence(timeout: 10))
        XCTAssertFalse(save.isEnabled)
        let saved = try await state()
        let payload = try XCTUnwrap(saved.posts.first)
        XCTAssertEqual(saved.reads, 2)
        XCTAssertEqual(saved.posts.count, 1)
        XCTAssertTrue(payload.hevc && payload.jellyfinCanary && payload.throttle)
        XCTAssertEqual(payload.downmixBoost, 0.7)
        XCTAssertEqual(payload.maximumWidth, 2560)
        XCTAssertNil(payload.subtitleExtraction)
        XCTAssertNil(payload.fontExtraction)
        XCTAssertEqual(payload.hardwareMode, 2)
        XCTAssertEqual(payload.codecs.first?.id, "existing-encoder")
        XCTAssertEqual(payload.codecs.first?.priority, 9)
        XCTAssertEqual(payload.future.generation, 2)

        tap(maxWidth, in: app)
        tap(app.buttons["1080p"].firstMatch, in: app)
        let beforeResolutionSave = try await state()
        XCTAssertEqual(beforeResolutionSave.posts.count, 1)
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Transcoding Settings Saved"].waitForExistence(timeout: 10))
        XCTAssertFalse(save.isEnabled)
        let afterResolutionSave = try await state()
        XCTAssertEqual(afterResolutionSave.posts.count, 2)
        XCTAssertEqual(afterResolutionSave.posts.last?.maximumWidth, 1920)

        tap(embyHevc.switches.firstMatch, in: app)
        _ = try await call("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(embyHevc.exists)
        let revoked = try await state()
        XCTAssertEqual(revoked.reads, afterResolutionSave.reads)
        XCTAssertEqual(revoked.posts.count, afterResolutionSave.posts.count)
        XCTAssertTrue(revoked.rejected.isEmpty && revoked.otherWrites.isEmpty)
    }

    @MainActor
    func testJellyfinVideoEncodingSavesOnlyExplicitFieldsOverFreshConfiguration() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_ENCODING_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated Jellyfin or Emby encoding fixture.")
        }
        let emby = fixture.path.hasSuffix("/emby")
        struct EncodingReceipt: Decodable {
            struct Configuration: Decodable {
                struct Future: Decodable { let generation: Int }
                let hevc: Bool
                let av1: Bool?
                let preset: String
                let h264: Int
                let h265: Int?
                let threads: Int
                let deinterlace: String
                let doubleRate: Bool?
                let muxing: Int
                let future: Future

                enum CodingKeys: String, CodingKey {
                    case hevc = "AllowHevcEncoding", av1 = "AllowAv1Encoding", preset = "EncoderPreset"
                    case h264 = "H264Crf", h265 = "H265Crf", threads = "EncodingThreadCount"
                    case deinterlace = "DeinterlaceMethod", doubleRate = "DeinterlaceDoubleRate"
                    case muxing = "MaxMuxingQueueSize", future = "Future"
                }
            }

            let reads: Int
            let posts: [Configuration]
            let rejected: [String]
            let otherWrites: [Receipt.Write]
        }
        func call(_ command: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("encoding-fixture/\(command)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> EncodingReceipt {
            try JSONDecoder().decode(EncodingReceipt.self, from: try await call("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        let encoding = app.buttons["admin.encoding.open"].firstMatch
        for _ in 0..<5 where !encoding.exists { app.swipeUp() }
        if emby {
            XCTAssertFalse(encoding.exists, "Emby uses a separate provider contract.")
            let unchanged = try await state()
            XCTAssertEqual(unchanged.reads, 0)
            XCTAssertTrue(unchanged.posts.isEmpty && unchanged.rejected.isEmpty)
            return
        }
        guard encoding.waitForExistence(timeout: 6) else {
            return XCTFail("Server Administration should offer Jellyfin Transcoding settings.")
        }
        tap(encoding, in: app)
        XCTAssertTrue(app.navigationBars["Transcoding"].waitForExistence(timeout: 10))
        let hevc = app.switches["admin.encoding.field.AllowHevcEncoding"].firstMatch
        let preset = app.descendants(matching: .any)["admin.encoding.field.EncoderPreset"].firstMatch
        let crf = app.textFields["admin.encoding.field.H264Crf"].firstMatch
        let threads = app.descendants(matching: .any)["admin.encoding.field.EncodingThreadCount"].firstMatch
        let deinterlace = app.descendants(matching: .any)["admin.encoding.field.DeinterlaceMethod"].firstMatch
        let save = app.buttons["admin.encoding.save"].firstMatch
        XCTAssertTrue(hevc.waitForExistence(timeout: 10))
        XCTAssertEqual(hevc.value as? String, "0")
        XCTAssertFalse(save.isEnabled)
        XCTAssertTrue(deinterlace.label.contains("future-mode") || deinterlace.value as? String == "future-mode")
        tap(hevc.switches.firstMatch, in: app)
        XCTAssertEqual(hevc.value as? String, "1")
        tap(preset, in: app)
        tap(app.buttons["Auto"].firstMatch, in: app)
        tap(threads, in: app)
        tap(app.buttons["Max"].firstMatch, in: app)
        XCTAssertEqual(crf.value as? String, "2")
        crf.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5)).tap()
        crf.typeText(XCUIKeyboardKey.delete.rawValue + "60")
        XCTAssertEqual(crf.value as? String, "60")
        let edited = try await state()
        XCTAssertEqual(edited.reads, 1)
        XCTAssertTrue(edited.posts.isEmpty)

        _ = try await call("concurrent")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Transcoding Settings Saved"].waitForExistence(timeout: 10))
        XCTAssertFalse(save.isEnabled)
        XCTAssertEqual(crf.value as? String, "51")
        let saved = try await state()
        let payload = try XCTUnwrap(saved.posts.first)
        XCTAssertEqual(saved.posts.count, 1)
        XCTAssertEqual(saved.reads, 2)
        XCTAssertTrue(payload.hevc)
        XCTAssertNil(payload.av1)
        XCTAssertEqual(payload.preset, "auto")
        XCTAssertEqual(payload.h264, 51)
        XCTAssertNil(payload.h265)
        XCTAssertEqual(payload.threads, 0)
        XCTAssertEqual(payload.deinterlace, "future-mode")
        XCTAssertNil(payload.doubleRate)
        XCTAssertEqual(payload.muxing, 4096)
        XCTAssertEqual(payload.future.generation, 2)

        tap(hevc.switches.firstMatch, in: app)
        _ = try await call("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(hevc.exists)
        let revoked = try await state()
        XCTAssertEqual(revoked.reads, saved.reads)
        XCTAssertEqual(revoked.posts.count, saved.posts.count)
        XCTAssertTrue(revoked.rejected.isEmpty)
        XCTAssertTrue(revoked.otherWrites.isEmpty)
        _ = try await call("restore")
        tap(app.buttons["Retry"].firstMatch, in: app)
        XCTAssertTrue(hevc.waitForExistence(timeout: 10))
        XCTAssertEqual(hevc.value as? String, "1")
        XCTAssertFalse(save.isEnabled)
    }

    @MainActor
    func testGeneralSettingsSavesOnlyAuthorizedProviderFieldsOverFreshConfiguration() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_GENERAL_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated Jellyfin or Emby General Settings fixture.")
        }
        let emby = fixture.path.hasSuffix("/emby")
        struct GeneralReceipt: Decodable {
            struct Configuration: Decodable {
                struct Future: Decodable { let generation: Int }
                let server: String
                let display: String
                let quickConnect: Bool
                let banner: String?
                let metadataLanguage: String?
                let metadataCountry: String
                let resume: Int
                let future: Future

                enum CodingKeys: String, CodingKey {
                    case server = "ServerName", display = "UICulture", quickConnect = "QuickConnectAvailable", banner = "BannerText"
                    case metadataLanguage = "PreferredMetadataLanguage", metadataCountry = "MetadataCountryCode"
                    case resume = "MinResumePct", future = "Future"
                }
            }

            let reads: Int
            let posts: [Configuration]
            let optionReads: [String]
            let rejected: [String]
            let otherWrites: [Receipt.Write]
        }
        func call(_ command: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("general-fixture/\(command)"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> GeneralReceipt {
            try JSONDecoder().decode(GeneralReceipt.self, from: try await call("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        let general = app.buttons["admin.general.open"].firstMatch
        for _ in 0..<5 where !general.exists { app.swipeUp() }
        XCTAssertTrue(general.waitForExistence(timeout: 6), "Server Administration should offer General Settings for Jellyfin and Emby.")
        tap(general, in: app)
        XCTAssertTrue(app.navigationBars["General Settings"].waitForExistence(timeout: 10))
        let name = app.textFields["admin.general.field.ServerName"].firstMatch
        let banner = app.textFields["admin.general.field.BannerText"].firstMatch
        let quickConnect = app.switches["admin.general.field.QuickConnectAvailable"].firstMatch
        let save = app.buttons["admin.general.save"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        XCTAssertEqual(name.value as? String, "Original Server")
        XCTAssertFalse(save.isEnabled)
        XCTAssertEqual(quickConnect.exists, !emby)
        XCTAssertEqual(banner.exists, emby)

        let language = app.descendants(matching: .any)["admin.general.field.UICulture"].firstMatch
        tap(language, in: app)
        XCTAssertFalse(app.buttons["Duplicate French"].exists)
        tap(app.buttons["Fixture French"].firstMatch, in: app)
        XCTAssertTrue(app.textFields["admin.general.field.PreferredMetadataLanguage"].exists,
                      "Unavailable culture options should leave the native text field available.")

        if emby {
            XCTAssertEqual(banner.value as? String, "A")
            banner.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5)).tap()
            banner.typeText(XCUIKeyboardKey.delete.rawValue)
        } else {
            XCTAssertEqual(quickConnect.value as? String, "1")
            tap(quickConnect.switches.firstMatch, in: app)
            XCTAssertEqual(quickConnect.value as? String, "0")
        }
        tap(name, in: app)
        name.typeText(" Updated")
        let draftName = try XCTUnwrap(name.value as? String)
        XCTAssertTrue(draftName.contains("Updated"))
        let edited = try await state()
        XCTAssertEqual(edited.reads, 1)
        XCTAssertTrue(edited.posts.isEmpty)
        XCTAssertEqual(Set(edited.optionReads), ["/Localization/Options", "/Localization/Cultures", "/Localization/Countries"])

        _ = try await call("concurrent")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["General Settings Saved"].waitForExistence(timeout: 10))
        XCTAssertFalse(save.isEnabled)
        let saved = try await state()
        let payload = try XCTUnwrap(saved.posts.first)
        XCTAssertEqual(saved.posts.count, 1)
        XCTAssertEqual(saved.reads, 2)
        XCTAssertEqual(payload.server, draftName)
        XCTAssertEqual(payload.display, "fr-FR")
        XCTAssertEqual(payload.quickConnect, emby)
        XCTAssertEqual(payload.banner, emby ? nil : "A")
        XCTAssertNil(payload.metadataLanguage)
        XCTAssertEqual(payload.metadataCountry, "US")
        XCTAssertEqual(payload.resume, 9)
        XCTAssertEqual(payload.future.generation, 2)

        tap(name, in: app)
        name.typeText(" Revoked")
        _ = try await call("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(name.exists)
        let revoked = try await state()
        XCTAssertEqual(revoked.reads, saved.reads)
        XCTAssertEqual(revoked.posts.count, saved.posts.count)
        XCTAssertTrue(revoked.rejected.isEmpty)
        XCTAssertTrue(revoked.otherWrites.isEmpty)
        _ = try await call("restore")
        tap(app.buttons["Retry"].firstMatch, in: app)
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        XCTAssertEqual(name.value as? String, draftName)
        XCTAssertFalse(save.isEnabled)
    }

    @MainActor
    func testBrandingRequiresExplicitSavesAndPreservesFreshConfiguration() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_BRANDING_FIXTURE_URL"],
              let fixture = URL(string: input), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated Jellyfin or Emby branding fixture.")
        }
        let emby = fixture.path.hasSuffix("/emby")
        struct BrandingReceipt: Decodable {
            struct Payload: Decodable {
                struct Extra: Decodable { let generation: Int }
                let disclaimer: String
                let css: String?
                let splash: Bool?
                let location: String
                let extra: Extra

                enum CodingKeys: String, CodingKey {
                    case disclaimer = "LoginDisclaimer", css = "CustomCss", splash = "SplashscreenEnabled"
                    case location = "SplashscreenLocation", extra = "ExtraSetting"
                }
            }

            let reads: Int
            let posts: [Payload]
            let rejected: [String]
            let otherWrites: [Receipt.Write]
        }
        func call(_ command: String) async throws -> Data {
            let url = fixture.appendingPathComponent("branding-fixture/\(command)")
            let (data, response) = try await URLSession.shared.data(from: url)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> BrandingReceipt {
            try JSONDecoder().decode(BrandingReceipt.self, from: try await call("state"))
        }

        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        if emby {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        let branding = app.buttons["admin.branding.open"].firstMatch
        for _ in 0..<5 where !branding.exists { app.swipeUp() }
        XCTAssertTrue(branding.waitForExistence(timeout: 6), "Server Administration should open Branding for both legacy servers.")
        tap(branding, in: app)
        let screen = app.navigationBars["Branding"]
        XCTAssertTrue(screen.waitForExistence(timeout: 10))
        let disclaimer = app.textViews["admin.branding.disclaimer"].firstMatch
        let css = app.textViews["admin.branding.css"].firstMatch
        let save = app.buttons["admin.branding.save"].firstMatch
        let splash = app.switches["admin.branding.splash.enabled"].firstMatch
        let saveSplash = app.buttons["admin.branding.splash.save"].firstMatch
        XCTAssertTrue(disclaimer.waitForExistence(timeout: 10))
        XCTAssertEqual(disclaimer.value as? String, "Hello")
        XCTAssertFalse(save.isEnabled)
        XCTAssertEqual(splash.exists, !emby)
        XCTAssertEqual(saveSplash.exists, !emby)
        if emby {
            XCTAssertFalse(app.buttons["admin.branding.splash.choose"].exists)
            XCTAssertFalse(app.buttons["admin.branding.splash.remove"].exists)
        }
        tap(disclaimer, in: app)
        disclaimer.typeText(" from Moonfin")
        let editedDisclaimer = try XCTUnwrap(disclaimer.value as? String)
        XCTAssertTrue(editedDisclaimer.contains("from Moonfin"))
        XCTAssertTrue(editedDisclaimer.contains("Hello"))
        XCTAssertTrue(save.isEnabled)
        let edited = try await state()
        XCTAssertEqual(edited.reads, 1)
        XCTAssertTrue(edited.posts.isEmpty)

        if !emby {
            tap(app.buttons["admin.branding.keyboard.done"].firstMatch, in: app)
            tap(splash.switches.firstMatch, in: app)
            XCTAssertEqual(splash.value as? String, "1")
            XCTAssertTrue(saveSplash.isEnabled)
            let toggled = try await state()
            XCTAssertTrue(toggled.posts.isEmpty)
            tap(saveSplash, in: app)
            XCTAssertTrue(app.staticTexts["Splash Screen Setting Saved"].waitForExistence(timeout: 10))
            let independent = try await state()
            XCTAssertEqual(independent.posts.count, 1)
            XCTAssertEqual(independent.posts.first?.disclaimer, "Hello")
            XCTAssertNil(independent.posts.first?.css)
            XCTAssertEqual(independent.posts.first?.splash, true)
            XCTAssertTrue(app.staticTexts["No custom splashscreen"].waitForExistence(timeout: 8))
            XCTAssertTrue(save.isEnabled, "Saving the splash setting must leave the web draft pending.")
        }

        _ = try await call("change-other")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Branding Saved"].waitForExistence(timeout: 10))
        XCTAssertFalse(save.isEnabled)
        let saved = try await state()
        XCTAssertEqual(saved.posts.count, emby ? 1 : 2)
        XCTAssertEqual(saved.posts.last?.disclaimer, editedDisclaimer)
        XCTAssertEqual(saved.posts.last?.css, "body { color: teal; }")
        XCTAssertEqual(saved.posts.last?.splash, emby ? nil : true)
        XCTAssertEqual(saved.posts.last?.location, "/synthetic/config/login.png")
        XCTAssertEqual(saved.posts.last?.extra.generation, 2)

        tap(css, in: app)
        css.typeText(" /* draft */")
        _ = try await call("revoke")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(disclaimer.exists)
        let revoked = try await state()
        XCTAssertEqual(revoked.reads, saved.reads)
        XCTAssertEqual(revoked.posts.count, saved.posts.count)
        XCTAssertTrue(revoked.rejected.isEmpty)
        XCTAssertTrue(revoked.otherWrites.isEmpty)
        _ = try await call("restore")
        tap(app.buttons["Retry"].firstMatch, in: app)
        XCTAssertTrue(disclaimer.waitForExistence(timeout: 10))
        XCTAssertEqual(disclaimer.value as? String, editedDisclaimer)
        XCTAssertFalse(save.isEnabled)
    }

    @MainActor
    func testAnalyticsRendersScopedOwnAndParentArtworkWithoutChangingEditorIdentity() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_LIBRARY_ANALYTICS_FIXTURE_URL"],
              let fixture = URL(string: raw), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated analytics row artwork fixture.")
        }
        struct ArtworkReceipt: Decodable {
            struct Read: Decodable { let query: [String: [String]] }
            let reads: [Read]
            let artwork: [String]
            let held: Bool
            let metadataReads: [String]
            let rejected: [String]
            let writes: [Receipt.Write]

            var pages: [String] {
                reads.compactMap { entry in
                    guard let library = entry.query["ParentId"]?.first, let start = entry.query["StartIndex"]?.first else { return nil }
                    return "\(library):\(start)"
                }
            }
        }
        func call(_ path: String) async throws -> Data {
            let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent(path))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func state() async throws -> ArtworkReceipt {
            try JSONDecoder().decode(ArtworkReceipt.self, from: try await call("artwork-fixture/state"))
        }

        let app = openFixtureAnalytics(fixture)
        func renderedColor(_ rowArtwork: XCUIElement, verticalOffset: CGFloat = 0) throws -> [UInt8] {
            let frame = rowArtwork.frame
            return try screenshotColor(in: app, at: CGPoint(x: frame.midX, y: frame.midY + verticalOffset))
        }
        func colorMatches(_ observed: [UInt8], _ expected: [UInt8]) -> Bool {
            zip(observed, expected).allSatisfy { abs(Int($0.0) - Int($0.1)) < 18 }
        }

        tap(app.buttons["admin.analytics.library.tv1"], in: app)
        tap(app.buttons["admin.analytics.metric.episodes"], in: app)
        let episodes = app.navigationBars["Episodes"]
        XCTAssertTrue(episodes.waitForExistence(timeout: 10))
        let own = app.descendants(matching: .any)["admin.analytics.artwork.episode-own"].firstMatch
        let series = app.descendants(matching: .any)["admin.analytics.artwork.episode-parent"].firstMatch
        let missing = app.descendants(matching: .any)["admin.analytics.artwork.placeholder.episode-placeholder"].firstMatch
        XCTAssertTrue(own.waitForExistence(timeout: 10), "The result must render the episode’s own Primary image.")
        XCTAssertEqual(own.value as? String, "80 by 45 pixels")
        XCTAssertEqual(own.frame.width / own.frame.height, 16 / 9, accuracy: 0.05)
        XCTAssertTrue(colorMatches(try renderedColor(own), [0x30, 0x75, 0xB2]))
        XCTAssertTrue(missing.exists, "Malformed optional image data must leave a usable result with a placeholder.")
        XCTAssertEqual(missing.frame.width / missing.frame.height, 16 / 9, accuracy: 0.05)
        for _ in 0..<30 {
            if try await state().held { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        let held = try await state()
        XCTAssertTrue(held.held)
        XCTAssertFalse(series.exists)
        XCTAssertEqual(held.pages, ["tv1:0", "tv1:300"])
        XCTAssertEqual(Set(held.artwork), ["episode-own", "exact-series"])
        _ = try await call("artwork-fixture/revoke-and-release")
        XCTAssertTrue(app.staticTexts["Administrator Access Required"].waitForExistence(timeout: 10))
        XCTAssertFalse(own.exists)
        XCTAssertFalse(series.exists)
        let revoked = try await state()
        XCTAssertEqual(revoked.artwork, held.artwork)
        XCTAssertEqual(revoked.pages, held.pages)
        XCTAssertTrue(revoked.metadataReads.isEmpty)

        _ = try await call("codec-fixture/restore")
        tap(app.buttons["Retry"].firstMatch, in: app)
        XCTAssertTrue(series.waitForExistence(timeout: 10))
        XCTAssertEqual(series.value as? String, "48 by 72 pixels")
        let seriesColor: [UInt8] = [0x8B, 0x42, 0x5A]
        XCTAssertTrue(colorMatches(try renderedColor(series), seriesColor))
        XCTAssertFalse(colorMatches(try renderedColor(series, verticalOffset: -30), seriesColor),
                       "The portrait server image must be clipped to the episode’s 45-point landscape frame.")
        let recovered = try await state()
        XCTAssertEqual(recovered.pages, revoked.pages)
        let late = app.buttons["admin.analytics.item.episode-parent"].firstMatch
        tap(late, in: app)
        let editor = app.navigationBars["Edit Metadata"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        let title = app.textFields["metadata.field.Name"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.value as? String, "Later Episode")
        tap(editor.buttons["Cancel"], in: app)
        XCTAssertTrue(episodes.waitForExistence(timeout: 10))
        let edited = try await state()
        XCTAssertEqual(edited.pages, recovered.pages + ["tv1:300"])
        XCTAssertEqual(edited.metadataReads, ["/Users/admin/Items/episode-parent", "/Items/episode-parent/MetadataEditor"])

        tap(episodes.buttons["BackButton"].firstMatch, in: app)
        tap(app.navigationBars["Television"].buttons["BackButton"].firstMatch, in: app)
        tap(app.buttons["admin.analytics.library.music1"], in: app)
        tap(app.buttons["admin.analytics.metric.songs"], in: app)
        let album = app.descendants(matching: .any)["admin.analytics.artwork.audio-album"].firstMatch
        XCTAssertTrue(album.waitForExistence(timeout: 10))
        XCTAssertEqual(album.value as? String, "56 by 56 pixels")
        XCTAssertEqual(album.frame.width / album.frame.height, 1, accuracy: 0.05)
        XCTAssertTrue(colorMatches(try renderedColor(album), [0x3F, 0x82, 0x65]))
        let final = try await state()
        XCTAssertEqual(final.pages.last, "music1:0")
        XCTAssertEqual(final.artwork.last, "exact-album")
        XCTAssertTrue(final.rejected.isEmpty)
        XCTAssertTrue(final.writes.isEmpty)
    }

    @MainActor
    private func openFixtureAnalytics(_ fixture: URL) -> XCUIApplication {
        let app = launch()
        let address = app.textFields["login.address"]
        for _ in 0..<25 {
            if address.exists && address.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        connect("admin", fixture: fixture, in: app)
        openAdmin(in: app)
        let analytics = app.descendants(matching: .any)["admin.analytics.open"].firstMatch
        for _ in 0..<5 {
            if analytics.exists && analytics.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(analytics.waitForExistence(timeout: 10), "Server Administration needs Content Analytics. \(app.debugDescription)")
        tap(analytics, in: app)
        XCTAssertTrue(app.navigationBars["Content Analytics"].waitForExistence(timeout: 10))
        return app
    }

    @MainActor
    private func analyticsMetric(_ name: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["admin.analytics.metric.\(name)"].firstMatch
    }

    private static let bookQuery = [
        "IncludeItemTypes": ["Book"], "Recursive": ["true"], "Limit": ["1"], "EnableTotalRecordCount": ["true"],
    ]

    private struct Receipt: Decodable {
        struct Read: Decodable, Equatable {
            let profile: String
            let path: String
            let query: [String: [String]]
        }

        struct Write: Decodable {
            let method: String
            let path: String
        }

        let reads: [Read]
        let writes: [Write]
        let held: Bool
        let finished: Bool
    }

    private func fixtureURL() throws -> URL {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_MEDIA_SUMMARY_FIXTURE_URL"],
              let fixture = URL(string: address), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated administrator Media Summary fixture.")
        }
        return fixture
    }

    private func receipt(_ fixture: URL, until condition: (Receipt) -> Bool) async throws -> Receipt {
        let url = fixture.appendingPathComponent("admin-fixture/state")
        for _ in 0..<40 {
            let (data, response) = try await URLSession.shared.data(from: url)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let state = try JSONDecoder().decode(Receipt.self, from: data)
            if condition(state) { return state }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw NSError(domain: "Media Summary fixture", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "Expected read-only administrator traffic never arrived."])
    }

    @MainActor
    private func launch() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        return app
    }

    @MainActor
    private func connect(_ username: String, fixture: URL, in app: XCUIApplication, password: String? = nil) {
        func tapLoginControl(_ control: XCUIElement) {
            let keyboard = app.keyboards.firstMatch
            let lowerForm = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.52))
            let upperForm = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.21))
            if keyboard.exists {
                // The keyboard can obscure a row even when its first XCTest hit test says it is visible.
                lowerForm.press(forDuration: 0.05, thenDragTo: upperForm)
            }
            for _ in 0..<8 where keyboard.exists {
                if control.exists && control.isHittable {
                    let frame = control.frame
                    if !frame.isEmpty, app.frame.contains(frame), !keyboard.frame.intersects(frame) { break }
                }
                lowerForm.press(forDuration: 0.05, thenDragTo: upperForm)
            }
            tap(control, in: app)
        }

        var inputs = [(app.textFields["login.address"], fixture.absoluteString), (app.textFields["login.username"], username)]
        if let password {
            inputs.append((app.secureTextFields["login.password"], password))
        }
        for (field, value) in inputs {
            tapLoginControl(field)
            field.typeText(value)
        }
        tapLoginControl(app.buttons["login.signIn"])
    }

    @MainActor
    private func openSettings(in app: XCUIApplication) {
        let gear = app.buttons["gearshape"].firstMatch
        let sidebar = app.buttons["Show Sidebar"].firstMatch
        if !gear.exists, sidebar.exists && sidebar.isHittable { sidebar.tap() }
        tap(gear, in: app)
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 12), app.debugDescription)
    }

    @MainActor
    private func openAdmin(in app: XCUIApplication) {
        openSettings(in: app)
        tap(app.buttons["Server Administration"], in: app)
        XCTAssertTrue(app.navigationBars["Server Administration"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Operations"].waitForExistence(timeout: 10), app.debugDescription)
    }

    @MainActor
    private func metric(_ name: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["admin.media-summary.\(name)"].firstMatch
    }

    @MainActor
    private func tap(_ target: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<7 where !target.exists || !target.isHittable { app.swipeUp() }
        for _ in 0..<7 where !target.exists || !target.isHittable { app.swipeDown() }
        XCTAssertTrue(target.waitForExistence(timeout: 10) && target.isHittable, app.debugDescription)
        target.tap()
    }
}
#endif
