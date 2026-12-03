import XCTest

#if os(iOS)
final class MoonbaseGamesUITests: XCTestCase {
    @MainActor
    func testPlayStationDualShockMovesBothSticksAndReleasesThem() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_GAME_UI_FIXTURE"] == "1", let address = environment["MOONFIN_GAMES_FIXTURE_URL"] else {
            throw XCTSkip("Run with the signed Moonbase Games and PlayStation controller fixtures.")
        }
        let initialOrientation = XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = initialOrientation }
        let app = openGameLibrary(from: address, launchArguments: ["-moonfin.games.touchController.pcsx_rearmed", "NO"])
        tap(app.buttons["games.system.psx"])
        tap(app.buttons["games.game.analog-quest"])
        tap(app.buttons["games.play"].firstMatch)
        let picture = app.images["games.frame"]
        let left = app.descendants(matching: .any)["games.touch.stick.left"].firstMatch
        let right = app.descendants(matching: .any)["games.touch.stick.right"].firstMatch
        XCTAssertTrue(picture.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(left.exists)

        tap(app.buttons["games.coreSettings"])
        tap(app.buttons["games.touchControllerMode.517"])
        tap(app.buttons["games.closeCoreSettings"])
        XCTAssertTrue(left.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(right.exists)
        XCTAssertGreaterThanOrEqual(left.frame.width, 44)
        XCTAssertGreaterThanOrEqual(right.frame.width, 44)
        XCTAssertLessThan(try centerGamePixel(picture)[2], 100)

        let leftCenter = left.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let rightCenter = right.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        leftCenter.press(forDuration: 0.10, thenDragTo: leftCenter.withOffset(CGVector(dx: 24, dy: 0)),
                         withVelocity: .slow, thenHoldForDuration: 0.18)
        rightCenter.press(forDuration: 0.10, thenDragTo: rightCenter.withOffset(CGVector(dx: 0, dy: -24)),
                          withVelocity: .slow, thenHoldForDuration: 0.18)
        let after = try centerGamePixel(picture)
        XCTAssertGreaterThan(after[2], 150, "The signed core observed positive left X and negative right Y independently.")
        XCTAssertLessThan(after[1], 20, "The core’s live axes are neutral after the fingers lift.")

        tap(app.buttons["games.coreSettings"])
        tap(app.buttons["games.touchControllerMode.1"])
        tap(app.buttons["games.closeCoreSettings"])
        XCTAssertTrue(left.waitForNonExistence(timeout: 8))
        XCTAssertTrue(right.waitForNonExistence(timeout: 8))
    }

    @MainActor
    func testSlidingBetweenNativeTouchButtonsReachesTheCore() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_GAME_UI_FIXTURE"] == "1", let address = environment["MOONFIN_GAMES_FIXTURE_URL"] else {
            throw XCTSkip("Run with the signed Moonbase Games fixture core and its touch input trace.")
        }
        let initialOrientation = XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = initialOrientation }
        let app = openGameLibrary(from: address)
        openGame(in: app)
        tap(app.buttons["games.play"].firstMatch)
        let picture = app.images["games.frame"]
        let a = app.buttons["games.touch.a"]
        let b = app.buttons["games.touch.b"]
        XCTAssertTrue(a.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(b.isHittable)
        let before = try centerGamePixel(picture)
        XCTAssertLessThan(before[2], 100)

        let source = a.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let target = b.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        source.press(forDuration: 0.18, thenDragTo: target, withVelocity: .slow, thenHoldForDuration: 0.12)

        let after = try centerGamePixel(picture)
        XCTAssertGreaterThan(after[2], 150, "The fixture records both A and B in the blue channel after a sliding touch.")
        XCTAssertLessThan(after[1], 20, "Lifting the finger releases the last held game button.")
    }

    @MainActor
    private func centerGamePixel(_ picture: XCUIElement) throws -> [UInt8] {
        let image = try XCTUnwrap(picture.screenshot().image.cgImage)
        let center = CGRect(x: image.width / 2, y: image.height / 2, width: 1, height: 1)
        let pixel = try XCTUnwrap(image.cropping(to: center))
        var rgba = [UInt8](repeating: 0, count: 4)
        try rgba.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return rgba
    }

    @MainActor
    func testNativeTouchPadResizesAroundTheGameOnRotation() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_GAME_UI_FIXTURE"] == "1", let address = environment["MOONFIN_GAMES_FIXTURE_URL"] else {
            throw XCTSkip("Embed the simulator game core and run with the local Moonbase Games fixture.")
        }
        let device = XCUIDevice.shared
        let priorOrientation = device.orientation
        device.orientation = .portrait
        defer { device.orientation = priorOrientation }
        let app = openGameLibrary(from: address)
        openGame(in: app)
        tap(app.buttons["games.play"].firstMatch)

        let picture = app.images["games.frame"]
        let up = app.buttons["games.touch.up"]
        let a = app.buttons["games.touch.a"]
        XCTAssertTrue(up.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(picture.exists && a.exists, app.debugDescription)
        XCTAssertFalse(app.buttons["games.touch.x"].exists)
        XCTAssertFalse(app.buttons["games.touch.l"].exists)
        XCTAssertGreaterThanOrEqual(up.frame.width, 44)
        XCTAssertGreaterThanOrEqual(a.frame.height, 44)
        XCTAssertGreaterThanOrEqual(up.frame.minY, picture.frame.maxY - 1)
        XCTAssertGreaterThanOrEqual(a.frame.minY, picture.frame.maxY - 1)

        let portraitScreenshot = XCTAttachment(screenshot: app.screenshot())
        portraitScreenshot.name = "Touch controls in portrait"
        portraitScreenshot.lifetime = .keepAlways
        add(portraitScreenshot)

        device.orientation = .landscapeLeft
        let arranged = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            up.frame.maxX <= picture.frame.minX + 1 && a.frame.minX >= picture.frame.maxX - 1
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [arranged], timeout: 10), .completed, app.debugDescription)
        XCTAssertGreaterThanOrEqual(up.frame.width, 44)
        XCTAssertGreaterThanOrEqual(a.frame.height, 44)
        let landscapeScreenshot = XCTAttachment(screenshot: app.screenshot())
        landscapeScreenshot.name = "Touch controls in landscape"
        landscapeScreenshot.lifetime = .keepAlways
        add(landscapeScreenshot)
    }

    @MainActor
    func testControllerMappingSheet() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_GAME_UI_FIXTURE"] == "1", let address = environment["MOONFIN_GAMES_FIXTURE_URL"] else {
            throw XCTSkip("Embed the simulator game core and run with the local Moonbase Games fixture.")
        }
        let app = openGameLibrary(from: address)
        openGame(in: app)
        tap(app.buttons["games.play"].firstMatch)
        XCTAssertTrue(app.images["games.frame"].waitForExistence(timeout: 15), app.debugDescription)
        tap(app.buttons["games.controllerMappings"])
        XCTAssertTrue(app.navigationBars["Controller Mapping"].waitForExistence(timeout: 8), app.debugDescription)
        let device = app.buttons["games.controllerMappings.device.0"]
        if device.waitForExistence(timeout: 3) {
            tap(device)
            let south = app.buttons["games.controllerMappings.button.1000"]
            tap(south)
            tap(app.buttons["games.controllerMappings.action.5"])
            XCTAssertEqual(south.value as? String, "D-pad Down", app.debugDescription)
            tap(app.buttons["games.controllerMappings.reset"])
            XCTAssertEqual(south.value as? String, "B", app.debugDescription)
            let back = app.navigationBars.buttons.matching(NSPredicate(
                format: "identifier == %@ AND label == %@", "BackButton", "Controller Mapping"
            )).firstMatch
            tap(back)
        } else {
            XCTAssertTrue(app.descendants(matching: .any)["games.controllerMappings.empty"].firstMatch.exists,
                          app.debugDescription)
        }
        tap(app.buttons["games.controllerMappings.done"])
        XCTAssertTrue(app.navigationBars["Controller Mapping"].waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.images["games.frame"].exists, app.debugDescription)
    }

    @MainActor
    func testRestartsWithCoreSettingsAndResetsThemToTheirSavedDefaults() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_GAME_UI_FIXTURE"] == "1", let address = environment["MOONFIN_GAMES_FIXTURE_URL"] else {
            throw XCTSkip("Embed the simulator game core and run with the local Moonbase Games fixture.")
        }
        let app = openGameLibrary(from: address)
        openGame(in: app)
        let play = app.descendants(matching: .any)["games.play"].firstMatch
        let frame = app.images["games.frame"]
        let settings = app.descendants(matching: .any)["games.coreSettings"].firstMatch
        let speed = app.descendants(matching: .any)["games.coreOption.stub_speed"].firstMatch
        tap(play)
        XCTAssertTrue(frame.waitForExistence(timeout: 15), app.debugDescription)
        tap(settings)
        tap(speed)
        tap(app.buttons["games.coreChoice.fast"].firstMatch)
        XCTAssertTrue(speed.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(speed.value as? String, "fast")

        tap(app.buttons["games.restartCore"].firstMatch, scrolling: app)
        tap(app.alerts.buttons["Restart"].firstMatch)
        reveal(speed, in: app, towardTop: true)
        XCTAssertTrue(speed.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(speed.value as? String, "fast")

        tap(app.buttons["games.resetCoreSettings"].firstMatch, scrolling: app)
        tap(app.alerts.buttons["Reset and Restart"].firstMatch)
        reveal(speed, in: app, towardTop: true)
        XCTAssertTrue(speed.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(speed.value as? String, "normal")
        tap(app.buttons["games.closeCoreSettings"].firstMatch)
        tap(app.buttons["games.close"])
        XCTAssertTrue(frame.waitForNonExistence(timeout: 10))
        tap(play)
        XCTAssertTrue(frame.waitForExistence(timeout: 15), app.debugDescription)
        tap(settings)
        XCTAssertTrue(speed.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(speed.value as? String, "normal")
    }

    @MainActor
    func testSpanishGameActionsUseTranslationsBeforeAndAfterAutosave() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_GAME_UI_FIXTURE"] == "1", let address = environment["MOONFIN_GAMES_FIXTURE_URL"] else {
            throw XCTSkip("Embed the simulator game core and run with the local Moonbase Games fixture.")
        }
        let app = openGameLibrary(from: address, homeTitle: "Inicio", settingsTitle: "Ajustes",
            launchArguments: ["-AppleLanguages", "(es)", "-AppleLocale", "es_ES"])
        openGame(in: app)

        let play = app.buttons["games.play"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(play.label, "Reproducir")
        tap(play)
        let frame = app.images["games.frame"]
        XCTAssertTrue(frame.waitForExistence(timeout: 15), app.debugDescription)
        tap(app.buttons["games.close"])
        XCTAssertTrue(frame.waitForNonExistence(timeout: 10))

        let continueGame = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "games.play", "Continuar")).firstMatch
        XCTAssertTrue(continueGame.waitForExistence(timeout: 15), app.debugDescription)
        let fresh = app.buttons["games.startFresh"].firstMatch
        XCTAssertTrue(fresh.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(fresh.label, "Empezar de nuevo")
    }

    @MainActor
    func testBrowsesGamesAndLinksAndUnlinksRommFromSettings() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_GAMES_FIXTURE_URL"] else {
            throw XCTSkip("Run this opt-in test with the local Moonbase Games fixture.")
        }
        let app = openGameLibrary(from: address)
        let system = app.buttons["games.system.nes"]
        XCTAssertTrue(system.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(system.label.contains("2 games") || system.value as? String == "2 games" ||
                      app.staticTexts["2 games"].exists, system.debugDescription)
        openGame(in: app)
        XCTAssertTrue(app.staticTexts["A short adventure through the woods."].waitForExistence(timeout: 10))
        let year = app.descendants(matching: .any)["games.detail.year"].firstMatch
        reveal(year, in: app)
        XCTAssertTrue(year.exists, app.debugDescription)
        XCTAssertTrue(year.label.contains("1989") || year.value as? String == "1989" ||
                      year.staticTexts["1989"].exists, year.debugDescription)

        tap(app.navigationBars.buttons.firstMatch)
        tap(app.navigationBars.buttons.firstMatch)
        tap(app.buttons["romm.account"])
        tap(app.buttons["romm.link"])
        XCTAssertTrue(app.staticTexts["ABCD1234"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Linked as fixture-viewer"].waitForExistence(timeout: 15))
        tap(app.buttons["romm.unlink"])
        tap(app.alerts.buttons["Unlink"])
        XCTAssertTrue(app.buttons["romm.link"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testPlaysAndClosesAGameWithTheBundledFixtureCore() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_GAME_UI_FIXTURE"] == "1", let address = environment["MOONFIN_GAMES_FIXTURE_URL"] else {
            throw XCTSkip("Embed the simulator game core and run with the local Moonbase Games fixture.")
        }
        let app = openGameLibrary(from: address)
        openGame(in: app)
        let play = app.descendants(matching: .any)["games.play"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 25), app.debugDescription)
        play.tap()
        let frame = app.images["games.frame"]
        XCTAssertTrue(frame.waitForExistence(timeout: 15), app.debugDescription)
        tap(app.buttons["games.close"])
        XCTAssertTrue(frame.waitForNonExistence(timeout: 10))
        let continueGame = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "games.play", "Continue")).firstMatch
        tap(continueGame)
        XCTAssertTrue(frame.waitForExistence(timeout: 15), app.debugDescription)
        tap(app.buttons["games.pause"])
        XCTAssertEqual(app.buttons["games.pause"].label, "Resume")
        tap(app.buttons["games.pause"])
        XCTAssertEqual(app.buttons["games.pause"].label, "Pause")
        let discs = app.descendants(matching: .any)["games.discs"].firstMatch
        tap(discs)
        XCTAssertTrue(app.sheets.staticTexts["Fixture Disc 1 is inserted."].firstMatch.waitForExistence(timeout: 10))
        tap(app.sheets.buttons["Eject Disc"].firstMatch)
        tap(discs)
        XCTAssertTrue(app.sheets.staticTexts["The disc tray is open."].firstMatch.waitForExistence(timeout: 10))
        tap(app.sheets.buttons["Insert Fixture Disc 2"].firstMatch)
        tap(discs)
        let inserted = app.sheets.staticTexts["Fixture Disc 2 is inserted."].firstMatch
        XCTAssertTrue(inserted.waitForExistence(timeout: 10))
        let cancel = app.sheets.buttons["Cancel"].firstMatch
        if cancel.exists {
            cancel.tap()
        } else {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.75)).tap()
        }
        XCTAssertTrue(inserted.waitForNonExistence(timeout: 10))
        tap(app.descendants(matching: .any)["games.saves"].firstMatch)
        tap(app.sheets.buttons["Save State"].firstMatch)
        XCTAssertTrue(app.alerts.staticTexts["Game state saved to Moonbase."].waitForExistence(timeout: 10))
        tap(app.alerts.buttons["OK"].firstMatch)
        tap(app.descendants(matching: .any)["games.saves"].firstMatch)
        tap(app.sheets.buttons["Load State"].firstMatch)
        XCTAssertTrue(app.alerts.staticTexts["Game state loaded."].waitForExistence(timeout: 10))
        tap(app.alerts.buttons["OK"].firstMatch)
        tap(app.buttons["games.close"])
        XCTAssertTrue(frame.waitForNonExistence(timeout: 10))
        tap(continueGame)
        XCTAssertTrue(frame.waitForExistence(timeout: 15), app.debugDescription)
        tap(app.descendants(matching: .any)["games.saves"].firstMatch)
        tap(app.sheets.buttons["Load Manual Checkpoint"].firstMatch)
        XCTAssertTrue(app.alerts.staticTexts["Manual checkpoint loaded."].waitForExistence(timeout: 10))
        tap(app.alerts.buttons["OK"].firstMatch)
        tap(app.buttons["games.close"])
        XCTAssertTrue(frame.waitForNonExistence(timeout: 10))

        let fresh = app.descendants(matching: .any)["games.startFresh"].firstMatch
        tap(fresh)
        XCTAssertTrue(frame.waitForExistence(timeout: 15), app.debugDescription)
        tap(app.buttons["games.close"])
        tap(app.sheets.buttons["Close Without Saving"].firstMatch)
        XCTAssertTrue(frame.waitForNonExistence(timeout: 10))
        XCTAssertTrue(continueGame.waitForExistence(timeout: 10))
    }

    @MainActor
    func testGameCoreSettingsPersistAcrossSessions() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_GAME_UI_FIXTURE"] == "1", let address = environment["MOONFIN_GAMES_FIXTURE_URL"] else {
            throw XCTSkip("Embed the simulator game core and run with the local Moonbase Games fixture.")
        }
        let app = openGameLibrary(from: address)
        openGame(in: app)
        let play = app.descendants(matching: .any)["games.play"].firstMatch
        tap(play)
        let frame = app.images["games.frame"]
        XCTAssertTrue(frame.waitForExistence(timeout: 15), app.debugDescription)

        let settings = app.descendants(matching: .any)["games.coreSettings"].firstMatch
        let speed = app.descendants(matching: .any)["games.coreOption.stub_speed"].firstMatch
        tap(settings)
        XCTAssertTrue(speed.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(speed.value as? String, "normal")
        tap(speed)
        tap(app.buttons["games.coreChoice.fast"].firstMatch)
        XCTAssertTrue(speed.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(speed.value as? String, "fast")
        tap(app.buttons["games.closeCoreSettings"].firstMatch)

        tap(app.buttons["games.close"])
        XCTAssertTrue(frame.waitForNonExistence(timeout: 10))
        tap(play)
        XCTAssertTrue(frame.waitForExistence(timeout: 15), app.debugDescription)
        tap(settings)
        XCTAssertTrue(speed.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(speed.value as? String, "fast")
        tap(app.buttons["games.closeCoreSettings"].firstMatch)
        tap(app.buttons["games.close"])
        XCTAssertTrue(frame.waitForNonExistence(timeout: 10))
    }

    @MainActor
    func testOpensARelatedGamesFullDetailsAndReturnsToTheOriginalGame() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_GAMES_FIXTURE_URL"] else {
            throw XCTSkip("Start the local Moonbase Games fixture.")
        }
        let app = openGameLibrary(from: address)
        openGame(in: app)
        let owl = app.descendants(matching: .any)["games.related.owl"].firstMatch
        tap(owl, scrolling: app)
        XCTAssertTrue(app.navigationBars["Night Owl"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Explore the treetops after dark."].waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["games.related.owl"].exists)
        tap(app.navigationBars.buttons.firstMatch)
        XCTAssertTrue(app.navigationBars["Forest Fox"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(owl.waitForExistence(timeout: 10))
    }

    @MainActor
    func testPlayingAGamePopulatesDownloadedGamesAndAllowsRemoval() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_GAME_UI_FIXTURE"] == "1", let address = environment["MOONFIN_GAMES_FIXTURE_URL"] else {
            throw XCTSkip("Embed the simulator game core and run with the local Moonbase Games fixture.")
        }
        let app = openGameLibrary(from: address)
        openGame(in: app)
        tap(app.descendants(matching: .any)["games.play"].firstMatch)
        let frame = app.images["games.frame"]
        XCTAssertTrue(frame.waitForExistence(timeout: 15), app.debugDescription)
        tap(app.buttons["games.close"])
        XCTAssertTrue(frame.waitForNonExistence(timeout: 10))

        let settings = app.navigationBars["Settings"]
        for _ in 0..<4 where !settings.exists { tap(app.navigationBars.buttons.firstMatch) }
        XCTAssertTrue(settings.waitForExistence(timeout: 10), app.debugDescription)
        tap(app.descendants(matching: .any)["settings.downloadedGames"].firstMatch, scrolling: app)
        XCTAssertTrue(app.navigationBars["Downloaded Games"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Forest Fox"].waitForExistence(timeout: 10), app.debugDescription)
        tap(app.buttons["games.download.remove.fox"].firstMatch)
        tap(app.alerts.buttons["Remove"].firstMatch)
        XCTAssertTrue(app.staticTexts["No Downloaded Games"].waitForExistence(timeout: 10), app.debugDescription)
    }

    @MainActor
    private func openGameLibrary(from address: String, homeTitle: String = "Home", settingsTitle: String = "Settings",
                                 launchArguments: [String] = []) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO"] + launchArguments
        app.launch()
        let addressField = app.textFields["login.address"]
        if !addressField.waitForExistence(timeout: 5) {
            // Simulator keychain entries can survive earlier fixture installations.
            for _ in 0..<16 {
                if addressField.exists { break }
                app.swipeUp()
            }
        }
        type(address, into: addressField, in: app)
        type("viewer", into: app.textFields["login.username"], in: app)
        tap(app.buttons["login.signIn"], scrolling: app)
        XCTAssertTrue(app.navigationBars[homeTitle].waitForExistence(timeout: 10), app.debugDescription)
        let tabBarSettings = app.tabBars.buttons[settingsTitle].firstMatch
        let topTabsSettings = app.buttons.matching(NSPredicate(
            format: "identifier == %@ AND label == %@", "gearshape", settingsTitle
        )).firstMatch
        let settings = tabBarSettings.exists ? tabBarSettings : topTabsSettings
        let settingsBar = app.navigationBars[settingsTitle]
        XCTAssertTrue(settings.waitForExistence(timeout: 10), app.debugDescription)
        settings.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        if !settingsBar.waitForExistence(timeout: 3) {
            XCUIDevice.shared.press(.home)
            app.activate()
            settings.tap()
        }
        if !settingsBar.waitForExistence(timeout: 8) {
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.lifetime = .keepAlways
            add(screenshot)
            XCTFail(app.debugDescription)
        }
        tap(app.descendants(matching: .any)["games.settings"].firstMatch, scrolling: app)
        tap(app.buttons["games.library.retro"])
        return app
    }

    @MainActor
    private func openGame(in app: XCUIApplication) {
        tap(app.buttons["games.system.nes"])
        tap(app.buttons["games.game.fox"])
    }

    @MainActor
    private func tap(_ element: XCUIElement, scrolling app: XCUIApplication? = nil) {
        if let app { reveal(element, in: app) }
        XCTAssertTrue(element.waitForExistence(timeout: 25), element.debugDescription)
        element.tap()
    }

    @MainActor
    private func type(_ value: String, into element: XCUIElement, in app: XCUIApplication) {
        tap(element, scrolling: app)
        element.typeText(value)
    }

    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication, towardTop: Bool = false) {
        for _ in 0..<5 where !element.isHittable {
            let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.23))
            let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.54))
            let start = towardTop ? top : bottom
            start.press(forDuration: 0.02, thenDragTo: towardTop ? bottom : top)
        }
    }
}
#endif
