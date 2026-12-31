#if os(iOS)
import Vision
import XCTest

@MainActor
final class PlaybackEpisodeBrowserUITests: XCTestCase {
    private struct Receipt: Decodable {
        struct Event: Decodable {
            let event: String
            let item: String
            let ticks: Int64?
            let paused: Bool?
            let source: String?
            let session: String?
            let subtitle: Int?
            let method: String?
        }

        let events: [Event]

        var transport: [String] {
            events.filter { ["negotiate", "start", "stop"].contains($0.event) }.map { "\($0.event)/\($0.item)" }
        }
    }

    func testJellyfinEpisodePickerKeepsPlaybackOnDeniedSelectionAndResumesTheAuthorizedEpisode() async throws {
        let address = try fixture("MOONFIN_EPISODE_BROWSER_FIXTURE_URL")
        let app = openPlayer(at: address, provider: "Jellyfin")
        let initial = try await receipt(at: address) { $0.transport.last == "start/episode-current" }
        let openEpisodes = app.buttons["playback.episodes.open"]
        let selectedSeason = app.buttons["playback.episodes.season.season-2"]

        XCTAssertTrue(openEpisodes.waitForExistence(timeout: 10), "Playing a series episode should expose Episodes.")
        openEpisodes.tap()
        let current = app.buttons["playback.episodes.item.episode-current"]
        XCTAssertTrue(current.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["playback.episodes.item.episode-mid"].exists)
        XCTAssertFalse(app.buttons["playback.episodes.item.episode-picked"].exists)
        current.tap()
        XCTAssertTrue(current.waitForNonExistence(timeout: 8))
        let afterCurrent = try await receipt(at: address)
        XCTAssertEqual(afterCurrent.transport, initial.transport)

        openEpisodes.tap()
        XCTAssertTrue(selectedSeason.waitForExistence(timeout: 8))
        selectedSeason.tap()
        let denied = app.buttons["playback.episodes.item.episode-denied"]
        let picked = app.buttons["playback.episodes.item.episode-picked"]
        XCTAssertTrue(picked.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["playback.episodes.item.episode-missing"].exists)
        XCTAssertFalse(app.buttons["playback.episodes.item.episode-unaired"].exists)
        XCTAssertFalse(app.buttons["playback.episodes.item.foreign-episode"].exists)
        tap(denied)
        XCTAssertTrue(app.descendants(matching: .any)["playback.episodes.selection-error"].firstMatch.waitForExistence(timeout: 8))
        let afterDenied = try await receipt(at: address) { $0.events.contains { $0.event == "details" && $0.item == "episode-denied" } }
        XCTAssertEqual(afterDenied.transport, initial.transport)

        tap(picked)
        XCTAssertTrue(picked.waitForNonExistence(timeout: 8))
        let afterPick = try await receipt(at: address) { $0.transport.last == "start/episode-picked" }
        XCTAssertEqual(afterPick.transport, initial.transport + ["stop/episode-current", "negotiate/episode-picked", "start/episode-picked"])
        XCTAssertEqual(Double(afterPick.events.last(where: { $0.event == "start" })?.ticks ?? 0), 70_000_000, accuracy: 1_000_000)

        let queue = app.buttons["playback.queue"]
        tap(queue)
        XCTAssertTrue(app.buttons["playback.queue.item.episode-next"].waitForExistence(timeout: 8))
        tap(app.navigationBars["Playback Queue"].buttons["Done"])

        openEpisodesSheet(in: app)
        let planDenied = app.buttons["playback.episodes.item.episode-plan-denied"]
        tap(planDenied)
        XCTAssertTrue(app.staticTexts["Playback Unavailable"].waitForExistence(timeout: 10), app.debugDescription)
        let failedPlan = try await receipt(at: address) { $0.transport.last == "negotiate/episode-plan-denied" }
        XCTAssertEqual(failedPlan.transport, afterPick.transport + ["stop/episode-picked", "negotiate/episode-plan-denied"])
        tap(app.alerts["Playback Unavailable"].buttons["Close Player"])
        XCTAssertTrue(app.buttons["detail.play-container"].waitForExistence(timeout: 8))
    }

    func testEmbyEpisodePickerWorksWhenSeasonIndexIsDeniedAndStartsUnwatchedEpisodeAtZero() async throws {
        let address = try fixture("MOONFIN_EPISODE_BROWSER_DENIED_INDEX_FIXTURE_URL")
        let app = openPlayer(at: address, provider: "Emby")
        let initial = try await receipt(at: address) { $0.transport.last == "start/episode-current" }

        tap(app.buttons["playback.episodes.open"])
        let current = app.buttons["playback.episodes.item.episode-current"]
        XCTAssertTrue(current.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["playback.episodes.season.season-2"].exists)
        tap(app.navigationBars["Episodes"].buttons["Done"])
        XCTAssertTrue(current.waitForNonExistence(timeout: 8))
        let afterDismissal = try await receipt(at: address)
        XCTAssertEqual(afterDismissal.transport, initial.transport)

        openEpisodesSheet(in: app)
        tap(app.buttons["playback.episodes.item.episode-mid"])
        let afterPick = try await receipt(at: address) { $0.transport.last == "start/episode-mid" }
        XCTAssertEqual(afterPick.transport, initial.transport + ["stop/episode-current", "negotiate/episode-mid", "start/episode-mid"])
        XCTAssertEqual(Double(afterPick.events.last(where: { $0.event == "start" })?.ticks ?? -1), 0, accuracy: 1_000_000)
        tap(app.revealPlayerCloseControl())
    }

    func testEmbyOffersTheNativeIntroButtonAndSeeksToItsAuthorizedChapter() async throws {
        let address = try fixture("MOONFIN_PROVIDER_MARKER_EMBY_URL")
        let app = openPlayer(at: address, provider: "Emby")
        let intro = app.buttons["Skip Intro"]
        XCTAssertTrue(intro.waitForExistence(timeout: 8), app.debugDescription)
        intro.tap()
        XCTAssertTrue(intro.waitForNonExistence(timeout: 8))
        tap(app.revealPlayerCloseControl())
        let reports = try await receipt(at: address) { $0.transport.last == "stop/episode-current" }
        let position = try XCTUnwrap(reports.events.last(where: { $0.event == "stop" })?.ticks)
        XCTAssertGreaterThanOrEqual(position, 80_000_000)
        XCTAssertLessThan(position, 180_000_000, "The skip must use the selected edition’s chapter, not the default marker.")
    }

    func testStockJellyfinBrowsesItsAuthorizedEpisodesAndPlaysTheSecondEpisode() throws {
        let env = ProcessInfo.processInfo.environment
        guard let rawAddress = env["MOONFIN_LIVE_JELLYFIN_URL"],
              let address = URL(string: rawAddress), address.host == "127.0.0.1",
              let username = env["MOONFIN_LIVE_JELLYFIN_USER"], let password = env["MOONFIN_LIVE_JELLYFIN_PASSWORD"],
              let library = env["MOONFIN_LIVE_EPISODE_BROWSER_LIBRARY"], let seriesID = env["MOONFIN_LIVE_EPISODE_BROWSER_SERIES"],
              let first = env["MOONFIN_LIVE_EPISODE_BROWSER_FIRST"], let second = env["MOONFIN_LIVE_EPISODE_BROWSER_SECOND"],
              let secondTitle = env["MOONFIN_LIVE_EPISODE_BROWSER_SECOND_TITLE"] else {
            throw XCTSkip("Run the disposable stock Jellyfin episode-browser suite.")
        }
        let app = signIn(at: address, provider: "Jellyfin", username: username, password: password)
        let libraries = app.tabBars.buttons["Libraries"].firstMatch
        tap(libraries.exists ? libraries : app.buttons["Libraries"].firstMatch)
        tap(app.buttons["catalog.library.\(library)"].firstMatch)
        tap(app.buttons["catalog.item.\(seriesID)"].firstMatch)
        tap(app.buttons["detail.play-container"])

        let open = app.buttons["playback.episodes.open"]
        tap(open)
        XCTAssertTrue(app.buttons["playback.episodes.item.\(first)"].waitForExistence(timeout: 10), app.debugDescription)
        tap(app.buttons["playback.episodes.item.\(second)"])
        let queue = app.buttons["playback.queue"]
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", secondTitle), object: queue)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 15), .completed, app.debugDescription)
        XCTAssertTrue(app.buttons["playback.speed"].waitForExistence(timeout: 12), app.debugDescription)
        tap(app.revealPlayerCloseControl())
        XCTAssertTrue(app.buttons["detail.play-container"].waitForExistence(timeout: 8))
    }

    private struct StockCreditsFixture: Decodable {
        struct Marker: Decodable {
            let item: String
            let type: String
            let start: Int64
            let end: Int64

            enum CodingKeys: String, CodingKey {
                case item = "ItemId", type = "Type", start = "StartTicks", end = "EndTicks"
            }
        }

        let version: String
        let series: String
        let episode: String
        let source: String
        let introStart: Int64
        let introEnd: Int64
        let edlStart: Int64
        let markerType: String
        let runtime: Int64
        let next: String?
        let nextSource: String?
        let nextTitle: String?
        let nextEdlStart: Int64?
        let watchedViewer: String?
        let watchedThreshold: Int64?
        let countdownCutStart: Int64?
        let countdownCutEnd: Int64?
        let replacementCutEnd: Int64?
        let replacementMarkerEnd: Int64?
        let typedMarkers: [Marker]?
        let successorMarkers: [Marker]?
        let markerEditEnd: Int64?
    }

    private struct StockCreditsReadback: Decodable, Equatable {
        let current: Bool
        let successor: Bool
        let otherViewerCurrent: Bool

        static let unplayed = Self(current: false, successor: false, otherViewerCurrent: false)
    }

    private struct StockCreditsReceipt: Decodable {
        struct Event: Decodable {
            let kind: String
            let item: String
            let source: String
            let session: String?
            let ticks: Int64?
            let paused: Bool?
            let status: Int?
            let method: String?
            let viewer: String?
            let verb: String?
        }

        let transport: [Event]
    }

    // Flutter's viewer seek fence suppresses Ask for the landed marker occurrence.
    @MainActor
    func testStockJellyfinManualSeeksFenceAskMarkersButKeepAutomaticCredits() async throws {
        let environment = ProcessInfo.processInfo.environment
        let address = try fixture("MOONFIN_IPHONE_SEEK_MARKERS_URL")
        let password = try XCTUnwrap(environment["MOONFIN_IPHONE_SEEK_MARKERS_PASSWORD"])
        let stock = try JSONDecoder().decode(StockCreditsFixture.self,
            from: await stockCreditsResponse("intro-episode", at: address))
        let successorTitle = try XCTUnwrap(stock.nextTitle)
        let credits = try XCTUnwrap(stock.typedMarkers?.first { $0.type == "Outro" })
        XCTAssertEqual(stock.edlStart, 60_000_000)
        XCTAssertEqual(stock.markerEditEnd, 180_000_000)
        XCTAssertEqual(stock.introStart, 120_000_000)
        XCTAssertEqual(stock.introEnd, 340_000_000)
        XCTAssertEqual(credits.item, stock.episode)
        XCTAssertEqual(credits.start, 410_000_000)
        XCTAssertEqual(credits.end, 500_000_000)

        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "lastUsed",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-resumePlayback", "YES",
                               "-applyEDL", "YES", "-maximumBitrate", "0", "-playback.skipForwardSeconds", "10",
                               "-siloMediaSegmentActions", "intro:askToSkip,outro:skip",
                               "-autoplayNextEpisode", "NO", "-replace_skip_outro_with_next_up", "NO",
                               "-playback.nextUpDisplay", "extended", "-playback.nextUpTimeout", "0"]
        app.launch()
        defer { app.terminate() }
        authenticate(in: app, at: address, provider: "Jellyfin", username: "viewer", password: password)
        let passwordSheet = app.sheets["Save Password?"]
        let decline = passwordSheet.buttons["Not Now"]
        if passwordSheet.exists, decline.isHittable {
            decline.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(passwordSheet.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10), app.debugDescription)

        let searchTab = app.tabBars.buttons["Search"].firstMatch
        tap(searchTab.exists ? searchTab : app.buttons["Search"].firstMatch)
        let search = app.searchFields.firstMatch
        tap(search)
        search.typeText("Anchor House")
        tap(app.buttons["catalog.item.\(stock.series)"].firstMatch)
        let play = app.buttons["detail.play-container"].firstMatch
        reveal(play, in: app)
        tap(play)

        let opened = try await stockCreditsReceipt(at: address) { events in
            events.contains { $0.kind == "start" && $0.item == stock.episode }
                && events.contains { $0.kind == "segments" && $0.item == stock.episode && $0.status == 200 }
        }
        let start = try XCTUnwrap(opened.first { $0.kind == "start" })
        let session = try XCTUnwrap(start.session)
        XCTAssertEqual(start.source, stock.source)
        XCTAssertEqual(start.ticks, stock.edlStart)
        XCTAssertEqual(start.method, "DirectPlay")
        XCTAssertEqual(start.status, 204)
        XCTAssertTrue(opened.contains { $0.kind == "edl" && $0.source == stock.source && $0.status == 200 })
        XCTAssertTrue(opened.contains { $0.kind == "media" && $0.source == stock.source && $0.status == 206 })

        let intro = app.buttons["Skip Intro"].firstMatch
        let outro = app.buttons["Skip Credits"].firstMatch
        let next = app.buttons["playback.next-up.play"].firstMatch
        let transport = app.buttons.matching(NSPredicate(format: "identifier == %@", "Play/Pause")).firstMatch
        let timeline = app.buttons["playback.timeline.open"].firstMatch
        let nativeForward = app.buttons.matching(NSPredicate(format: "identifier == %@", "Skip Forward")).firstMatch
        let pictureRight = app.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.58))

        func receipt() async throws -> [StockCreditsReceipt.Event] {
            try await stockCreditsReceipt(at: address) { !$0.isEmpty }
        }
        func setPaused(_ paused: Bool) async throws {
            let count = try await receipt().count
            if !transport.isHittable {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.41)).tap()
            }
            XCTAssertTrue(transport.waitForExistence(timeout: 4), app.debugDescription)
            let frame = transport.frame
            XCTAssertFalse(frame.isEmpty)
            XCTAssertTrue(app.frame.contains(frame.origin))
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)).tap()
            _ = try await stockCreditsReceipt(at: address) { events in
                events.dropFirst(count).contains {
                    $0.kind == "progress" && $0.session == session && $0.source == stock.source
                        && $0.paused == paused && $0.status == 204
                }
            }
        }
        func verifyPosition(_ expected: Int64, since count: Int) async throws {
            let events = try await stockCreditsReceipt(at: address) { events in
                events.dropFirst(count).contains { event in
                    event.kind == "progress" && event.session == session && event.item == stock.episode
                        && event.source == stock.source && event.paused == true
                        && event.ticks.map { abs($0 - expected) <= 500_000 } == true
                }
            }
            XCTAssertFalse(events.contains { $0.item == stock.next && ($0.kind == "start" || $0.kind == "media") })
        }
        func chapter(_ index: Int, title: String) {
            if !timeline.waitForExistence(timeout: 3) { _ = app.revealPlayerCloseControl() }
            tap(timeline)
            let chapter = app.buttons["playback.timeline.chapter.\(index)"].firstMatch
            reveal(chapter, in: app)
            XCTAssertTrue(chapter.label.contains(title), chapter.debugDescription)
            tap(chapter)
            XCTAssertTrue(chapter.waitForNonExistence(timeout: 8), app.debugDescription)
        }
        func verifyNoAsk() {
            XCTAssertFalse(intro.waitForExistence(timeout: 1.6), "The deliberate landing must stay clear after the seek fence.")
            XCTAssertFalse(next.exists, "A deliberate seek must not start an unrelated Next Up offer.")
        }

        try await setPaused(true)
        var count = try await receipt().count
        chapter(1, title: "Intro")
        try await verifyPosition(stock.introStart, since: count)
        verifyNoAsk()

        count = try await receipt().count
        chapter(0, title: "Cold Open")
        try await verifyPosition(stock.edlStart, since: count)

        count = try await receipt().count
        if nativeForward.exists {
            XCTAssertFalse(nativeForward.frame.insetBy(dx: -16, dy: -16).contains(pictureRight.screenPoint))
        }
        pictureRight.doubleTap()
        let feedback = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        feedback.name = "iPhone seek marker picture double tap"
        feedback.lifetime = .keepAlways
        add(feedback)
        try await verifyPosition(try XCTUnwrap(stock.markerEditEnd), since: count)
        verifyNoAsk()
        try await setPaused(false)
        XCTAssertFalse(intro.waitForExistence(timeout: 2), "Continuing within the same sought Intro must not re-offer Ask.")
        try await setPaused(true)

        count = try await receipt().count
        chapter(0, title: "Cold Open")
        try await verifyPosition(stock.edlStart, since: count)
        try await setPaused(false)
        XCTAssertTrue(intro.waitForExistence(timeout: 10), "Natural entry after leaving the marker offers Ask again.")
        try await setPaused(true)

        count = try await receipt().count
        chapter(3, title: "Credits")
        try await verifyPosition(credits.end, since: count)
        XCTAssertFalse(outro.exists, "Automatic Credits still runs when chapter navigation lands in the marker.")
        let watched = try await stockCreditsReceipt(at: address) { events in
            events.contains {
                $0.kind == "watched" && $0.item == stock.episode && $0.status.map { (200..<300).contains($0) } == true
            }
        }
        let mutations = watched.filter { $0.kind == "watched" }
        XCTAssertEqual(mutations.map(\.item), [stock.episode])
        XCTAssertEqual(mutations.compactMap(\.viewer), [try XCTUnwrap(stock.watchedViewer)])
        XCTAssertEqual(mutations.compactMap(\.verb), ["POST"])
        let readback = try await stockCreditsReadback(at: address)
        XCTAssertEqual(readback, StockCreditsReadback(current: true, successor: false, otherViewerCurrent: false))
        XCTAssertFalse(next.exists)

        try await setPaused(false)
        XCTAssertTrue(next.waitForExistence(timeout: 23), app.debugDescription)
        XCTAssertTrue(next.label.contains(successorTitle))
        // The preview can first appear one second before natural EOF.
        try await Task.sleep(for: .milliseconds(1200))
        tap(app.revealPlayerCloseControl())
        let stopped = try await stockCreditsReceipt(at: address) {
            $0.contains { $0.kind == "stop" && $0.session == session && $0.status == 204 }
        }
        let stops = stopped.filter { $0.kind == "stop" }
        XCTAssertEqual(stops.count, 1)
        XCTAssertEqual(stops.first?.item, stock.episode)
        XCTAssertEqual(stops.first?.source, stock.source)
        XCTAssertEqual(stops.first?.ticks, stock.runtime)
        XCTAssertFalse(stopped.contains { $0.item == stock.next && ($0.kind == "start" || $0.kind == "media") })
    }

    func testStockJellyfinCreditsWatchedOnIPhone() async throws {
        let environment = ProcessInfo.processInfo.environment
        let address = try fixture("MOONFIN_IPHONE_CREDITS_URL")
        let scenario = try XCTUnwrap(environment["MOONFIN_IPHONE_CREDITS_CASE"])
        let password = try XCTUnwrap(environment["MOONFIN_IPHONE_CREDITS_PASSWORD"])
        let stock = try JSONDecoder().decode(StockCreditsFixture.self,
            from: await stockCreditsResponse("intro-episode", at: address))
        let intro = scenario == "activate"
        let automatic = ["watched-auto", "watched-auto-refuse", "watched-auto-stale"].contains(scenario)
        let disabled = scenario == "watched-auto-off"
        let stale = scenario == "watched-auto-stale"
        let backsOut = scenario == "watched-cancel"
        let refuses = ["watched-refuse", "watched-auto-refuse"].contains(scenario)
        let marks = !intro && !disabled && !stale && !backsOut
        let expectsWatched = marks && !refuses
        let seeks = !disabled && !stale && !backsOut
        let threshold = stock.runtime * (stock.watchedThreshold ?? 95) / 100
        XCTAssertTrue(stock.version.hasPrefix("12.4"))
        XCTAssertEqual(stock.markerType, intro ? "Intro" : "Outro")
        XCTAssertEqual(stock.introStart, 40_000_000)
        XCTAssertEqual(stock.edlStart, 60_000_000)
        XCTAssertEqual(stock.introEnd, 360_000_000)
        XCTAssertLessThan(stock.introEnd, threshold)
        if !intro {
            XCTAssertEqual(stock.watchedThreshold, 95)
            let initial = try await stockCreditsReadback(at: address)
            XCTAssertEqual(initial, .unplayed)
        }

        let action = automatic ? "skip" : disabled ? "doNothing" : "askToSkip"
        let app = signIn(at: address, provider: "Jellyfin", username: "viewer", password: password,
                         playbackArguments: ["-applyEDL", "YES", "-maximumBitrate", "0",
                                             "-siloMediaSegmentActions", "intro:askToSkip,outro:\(action)",
                                             "-autoplayNextEpisode", "NO", "-playback.nextUpDisplay", "extended",
                                             "-playback.nextUpTimeout", "0"])
        defer { app.terminate() }
        let passwordSheet = app.sheets["Save Password?"]
        let decline = passwordSheet.buttons["Not Now"]
        if passwordSheet.exists, decline.isHittable {
            decline.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(passwordSheet.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10), app.debugDescription)
        let searchTab = app.tabBars.buttons["Search"].firstMatch
        tap(searchTab.exists ? searchTab : app.buttons["Search"].firstMatch)
        let search = app.searchFields.firstMatch
        tap(search)
        search.typeText("Anchor House")
        tap(app.buttons["catalog.item.\(stock.series)"].firstMatch)
        let play = app.buttons["detail.play-container"].firstMatch
        reveal(play, in: app)
        tap(play)

        let opened = try await stockCreditsReceipt(at: address) { events in
            events.contains { $0.kind == "start" && $0.item == stock.episode }
                && events.contains {
                    $0.item == stock.episode && $0.kind == (stale ? "segments-held" : "segments")
                }
        }
        let start = try XCTUnwrap(opened.first { $0.kind == "start" })
        let session = try XCTUnwrap(start.session)
        XCTAssertEqual(start.item, stock.episode)
        XCTAssertEqual(start.source, stock.source)
        XCTAssertEqual(start.ticks, stock.edlStart)
        XCTAssertEqual(start.method, "DirectPlay")
        XCTAssertEqual(start.status, 204)
        XCTAssertTrue(opened.contains { $0.kind == "edl" && $0.source == stock.source && $0.status == 200 })
        XCTAssertTrue(opened.contains { $0.kind == "media" && $0.source == stock.source && $0.status == 206 })

        let marker = app.buttons[intro ? "Skip Intro" : "Skip Credits"].firstMatch
        let nextUp = app.buttons["playback.next-up.play"].firstMatch
        let nativeTransport = app.buttons.matching(NSPredicate(format: "identifier == %@", "Play/Pause"))
        let nativePause = nativeTransport.matching(NSPredicate(format: "label == %@", "Pause")).firstMatch
        let nativePlay = nativeTransport.matching(NSPredicate(format: "label == %@", "Play")).firstMatch
        func pauseOriginal() async throws -> StockCreditsReceipt.Event {
            PlaybackChromeUITests.tapNativeTransport(nativePause, until: nativePlay, in: app)
            let paused = try await stockCreditsReceipt(at: address) {
                $0.contains { $0.kind == "progress" && $0.session == session && $0.paused == true }
            }
            return try XCTUnwrap(paused.last { $0.kind == "progress" && $0.session == session && $0.paused == true })
        }

        if stale {
            XCTAssertFalse(marker.exists)
            XCTAssertFalse(opened.contains { $0.kind == "segments" || $0.kind == "watched" })
            _ = try await pauseOriginal()
            openEpisodesSheet(in: app)
            let successor = try XCTUnwrap(stock.next)
            let successorSource = try XCTUnwrap(stock.nextSource)
            tap(app.buttons["playback.episodes.item.\(successor)"])
            let switched = try await stockCreditsReceipt(at: address) {
                $0.contains { $0.kind == "start" && $0.item == successor }
            }
            let oldStop = try XCTUnwrap(switched.first { $0.kind == "stop" && $0.session == session })
            let newStart = try XCTUnwrap(switched.first { $0.kind == "start" && $0.item == successor })
            XCTAssertEqual(oldStop.source, stock.source)
            XCTAssertEqual(oldStop.status, 204)
            XCTAssertLessThan(try XCTUnwrap(oldStop.ticks), stock.introEnd)
            XCTAssertEqual(newStart.source, successorSource)
            XCTAssertEqual(newStart.ticks, 0)
            XCTAssertNotEqual(newStart.session, session)
            XCTAssertFalse(switched.contains { $0.kind == "segments" && $0.item == stock.episode })

            _ = try await stockCreditsResponse("release-auto-marker", at: address, method: "POST", status: 204)
            let settled = try await stockCreditsReceipt(at: address) {
                $0.contains { $0.kind == "segments" && $0.item == stock.episode && $0.status == 200 }
                    && $0.contains { $0.kind == "progress" && $0.session == newStart.session && ($0.ticks ?? 0) > 0 }
            }
            let progress = try XCTUnwrap(settled.last { $0.kind == "progress" && $0.session == newStart.session })
            XCTAssertEqual(progress.source, successorSource)
            XCTAssertLessThan(try XCTUnwrap(progress.ticks), stock.introEnd)
            XCTAssertFalse(settled.contains { $0.kind == "watched" || ($0.session == session && $0.ticks == stock.introEnd) })
            tap(app.revealPlayerCloseControl())
            _ = try await stockCreditsReceipt(at: address) { $0.contains { $0.kind == "stop" && $0.session == newStart.session } }
            let readback = try await stockCreditsReadback(at: address)
            XCTAssertEqual(readback, .unplayed)
            return
        }

        let pausedAt: Int64
        if automatic || disabled {
            let progress = try await stockCreditsReceipt(at: address) { events in
                let reachesTarget = events.contains {
                    $0.kind == "progress" && $0.session == session && $0.source == stock.source && $0.paused == false
                        && (automatic ? $0.ticks == stock.introEnd : ($0.ticks ?? 0) > stock.edlStart + 10_000_000)
                }
                return reachesTarget && (!marks || events.contains { $0.kind == (refuses ? "watched-request" : "watched") })
            }
            if automatic {
                let seek = try XCTUnwrap(progress.first { $0.kind == "progress" && $0.session == session && $0.ticks == stock.introEnd })
                XCTAssertEqual(seek.source, stock.source)
                XCTAssertEqual(seek.item, stock.episode)
                XCTAssertEqual(seek.status, 204)
                XCTAssertEqual(seek.paused, false)
            }
            XCTAssertFalse(marker.exists)
            let pause = try await pauseOriginal()
            pausedAt = try XCTUnwrap(pause.ticks)
        } else {
            XCTAssertTrue(marker.waitForExistence(timeout: 8), app.debugDescription)
            let paused = try await pauseOriginal()
            XCTAssertEqual(paused.source, stock.source)
            let observed = try XCTUnwrap(paused.ticks)
            XCTAssertGreaterThanOrEqual(observed, stock.edlStart)
            XCTAssertLessThan(observed, stock.introEnd)
            let beforeSkip = try await stockCreditsReceipt(at: address)
            XCTAssertFalse(beforeSkip.contains { $0.kind == "watched" || $0.kind == "watched-request" })
            if seeks {
                tap(marker)
                XCTAssertTrue(marker.waitForNonExistence(timeout: 5), app.debugDescription)
                let jumped = try await stockCreditsReceipt(at: address) {
                    $0.contains { $0.kind == "progress" && $0.session == session && $0.ticks == stock.introEnd && $0.paused == true }
                        && (!marks || $0.contains { $0.kind == (refuses ? "watched-request" : "watched") })
                }
                let landing = try XCTUnwrap(jumped.first {
                    $0.kind == "progress" && $0.session == session && $0.ticks == stock.introEnd && $0.paused == true
                })
                XCTAssertEqual(landing.source, stock.source)
                XCTAssertEqual(landing.item, stock.episode)
                XCTAssertEqual(landing.status, 204)
                pausedAt = stock.introEnd
            } else {
                pausedAt = observed
            }
        }

        XCTAssertGreaterThanOrEqual(pausedAt, seeks ? stock.introEnd : stock.edlStart)
        XCTAssertLessThan(pausedAt, seeks ? threshold : stock.introEnd)
        XCTAssertTrue(nativePlay.exists)
        XCTAssertFalse(nextUp.exists)
        let beforeClose = try await stockCreditsReceipt(at: address)
        XCTAssertFalse(beforeClose.contains { $0.kind == "stop" || $0.item == stock.next })
        if !intro {
            let readback = try await stockCreditsReadback(at: address)
            XCTAssertEqual(readback, StockCreditsReadback(current: expectsWatched, successor: false, otherViewerCurrent: false))
        }
        if refuses {
            let held = beforeClose.filter { $0.kind == "watched-request" }
            XCTAssertEqual(held.map(\.item), [stock.episode])
            XCTAssertEqual(held.first?.viewer, stock.watchedViewer)
            XCTAssertFalse(beforeClose.contains { $0.kind == "watched" })
            _ = try await stockCreditsResponse("release-credits-watched", at: address, method: "POST", status: 204)
            let refused = try await stockCreditsReceipt(at: address) { $0.contains { $0.kind == "watched" } }
            XCTAssertEqual(refused.first { $0.kind == "watched" }?.status, 401)
        }

        tap(app.revealPlayerCloseControl())
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        let finished = try await stockCreditsReceipt(at: address) { $0.contains { $0.kind == "stop" && $0.session == session } }
        let stops = finished.filter { $0.kind == "stop" }
        XCTAssertEqual(stops.count, 1)
        let stop = try XCTUnwrap(stops.first)
        XCTAssertEqual(stop.session, session)
        XCTAssertEqual(stop.source, stock.source)
        XCTAssertEqual(stop.status, 204)
        XCTAssertEqual(stop.ticks, pausedAt)
        XCTAssertEqual(finished.filter { $0.kind == "start" }.compactMap(\.session), [session])
        XCTAssertFalse(finished.contains { $0.item == stock.next })
        let mutations = finished.filter { $0.kind == "watched" }
        XCTAssertEqual(mutations.map(\.item), marks ? [stock.episode] : [])
        XCTAssertEqual(mutations.compactMap(\.viewer), marks ? [try XCTUnwrap(stock.watchedViewer)] : [])
        XCTAssertEqual(mutations.compactMap(\.verb), marks ? ["POST"] : [])
        if expectsWatched { XCTAssertTrue((200..<300).contains(try XCTUnwrap(mutations.first?.status))) }
        if !intro {
            let readback = try await stockCreditsReadback(at: address)
            XCTAssertEqual(readback, StockCreditsReadback(current: expectsWatched, successor: false, otherViewerCurrent: false))
        }
    }

    private func stockCreditsResponse(_ route: String, at address: URL, method: String = "GET",
                                      status: Int = 200) async throws -> Data {
        var request = URLRequest(url: address.appending(path: "fixture/" + route))
        request.httpMethod = method
        let (data, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, status)
        return data
    }

    private func stockCreditsReadback(at address: URL) async throws -> StockCreditsReadback {
        try JSONDecoder().decode(StockCreditsReadback.self, from: await stockCreditsResponse("credits-watched", at: address))
    }

    private func stockCreditsReceipt(at address: URL, timeout: Duration = .seconds(12),
                                     until condition: ([StockCreditsReceipt.Event]) -> Bool = { _ in true }) async throws
        -> [StockCreditsReceipt.Event] {
        let deadline = ContinuousClock.now + timeout
        var events: [StockCreditsReceipt.Event]
        repeat {
            events = try JSONDecoder().decode(StockCreditsReceipt.self,
                from: await stockCreditsResponse("intro-transport", at: address)).transport
            if condition(events) { return events }
            try await Task.sleep(for: .milliseconds(150))
        } while ContinuousClock.now < deadline
        XCTFail("The stock fixture did not observe the expected marker or watched state. Last events: \(events.map { "\($0.kind):\($0.ticks ?? 0)" })")
        return events
    }

    func testStockJellyfinSkipCountdownOnIPhone() async throws {
        let environment = ProcessInfo.processInfo.environment
        let address = try fixture("MOONFIN_IPHONE_SKIP_COUNTDOWN_URL")
        let scenario = try XCTUnwrap(environment["MOONFIN_IPHONE_SKIP_COUNTDOWN_CASE"])
        let password = try XCTUnwrap(environment["MOONFIN_IPHONE_SKIP_COUNTDOWN_PASSWORD"])
        let stock = try JSONDecoder().decode(StockCreditsFixture.self,
            from: await stockCreditsResponse("intro-episode", at: address))
        let usesSettings = scenario == "skip-phone-settings"
        let jumpsEdit = scenario == "skip-phone-edit"
        let progressOnly = scenario == "skip-phone-progress"
        let hidesCountdown = scenario == "skip-phone-none"
        let credits = progressOnly || hidesCountdown
        XCTAssertTrue(stock.version.hasPrefix("12.4"))
        XCTAssertEqual(stock.markerType, credits ? "Outro" : "Intro")
        XCTAssertEqual(stock.introStart, 40_000_000)
        XCTAssertEqual(stock.introEnd, 360_000_000)
        XCTAssertEqual(stock.edlStart, 60_000_000)

        continueAfterFailure = false
        var playbackArguments = ["-applyEDL", "YES", "-maximumBitrate", "0",
                                 "-siloMediaSegmentActions", "intro:askToSkip,outro:askToSkip",
                                 "-autoplayNextEpisode", "NO", "-replace_skip_outro_with_next_up", "NO"]
        if progressOnly || hidesCountdown {
            playbackArguments += ["-playback.mediaSegmentCountdown", progressOnly ? "progressBar" : "none"]
        }
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "lastUsed",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-resumePlayback", "YES"] + playbackArguments
        app.launch()
        defer { app.terminate() }
        authenticate(in: app, at: address, provider: "Jellyfin", username: "viewer", password: password)
        let passwordSheet = app.sheets["Save Password?"]
        let decline = passwordSheet.buttons["Not Now"]
        if passwordSheet.exists, decline.isHittable {
            decline.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(passwordSheet.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10), app.debugDescription)

        if usesSettings {
            let setting = openStockIPhoneSkipCountdownSettings(in: app)
            XCTAssertEqual(setting.value as? String, "Both")
            for (key, title) in [("progressBar", "Progress Bar"), ("none", "None"), ("both", "Both"), ("timer", "Timer")] {
                tap(setting)
                let choice = app.buttons["playback.marker-settings.countdown." + key]
                tap(choice)
                XCTAssertTrue(choice.isSelected, app.debugDescription)
                tap(app.navigationBars["Media Segment Countdown"].buttons.firstMatch)
                XCTAssertTrue(setting.waitForExistence(timeout: 6), app.debugDescription)
                XCTAssertEqual(setting.value as? String, title)
            }
            app.terminate()
            app.launch()
            XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertEqual(openStockIPhoneSkipCountdownSettings(in: app).value as? String, "Timer")
            app.terminate()
            app.launch()
            XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10), app.debugDescription)
        }

        let searchTab = app.tabBars.buttons["Search"].firstMatch
        tap(searchTab.exists ? searchTab : app.buttons["Search"].firstMatch)
        let search = app.searchFields.firstMatch
        tap(search)
        search.typeText("Anchor House")
        tap(app.buttons["catalog.item.\(stock.series)"].firstMatch)
        let play = app.buttons["detail.play-container"].firstMatch
        reveal(play, in: app)
        tap(play)

        let opened = try await stockCreditsReceipt(at: address) { events in
            events.contains { $0.kind == "start" && $0.item == stock.episode }
                && events.contains { $0.kind == "segments" && $0.item == stock.episode && $0.status == 200 }
        }
        let start = try XCTUnwrap(opened.first { $0.kind == "start" })
        let session = try XCTUnwrap(start.session)
        XCTAssertEqual(start.source, stock.source)
        XCTAssertEqual(start.ticks, stock.edlStart)
        XCTAssertEqual(start.method, "DirectPlay")
        XCTAssertEqual(start.status, 204)
        XCTAssertTrue(opened.contains { $0.kind == "edl" && $0.source == stock.source && $0.status == 200 })
        XCTAssertTrue(opened.contains { $0.kind == "media" && $0.source == stock.source && $0.status == 206 })

        let skip = app.buttons[credits ? "Skip Credits" : "Skip Intro"].firstMatch
        let dismiss = app.buttons["playback.marker.dismiss"]
        let native = app.buttons.matching(NSPredicate(format: "identifier == %@", "Play/Pause"))
        let nativePause = native.matching(NSPredicate(format: "label == %@", "Pause")).firstMatch
        let nativePlay = native.matching(NSPredicate(format: "label == %@", "Play")).firstMatch

        func pauseOriginal(after events: [StockCreditsReceipt.Event]) async throws -> [StockCreditsReceipt.Event] {
            PlaybackChromeUITests.tapNativeTransport(nativePause, until: nativePlay, in: app)
            return try await stockCreditsReceipt(at: address) {
                $0.dropFirst(events.count).contains { $0.kind == "progress" && $0.session == session && $0.paused == true }
            }
        }

        func readTimer() throws -> Int {
            let value = try XCTUnwrap(skip.value as? String)
            XCTAssertTrue(value.hasPrefix("Ends in "), value)
            return try XCTUnwrap(Int(value.split(separator: ":").last ?? ""))
        }

        XCTAssertTrue(skip.waitForExistence(timeout: 6), app.debugDescription)
        var paused = try await pauseOriginal(after: opened)
        var position = try XCTUnwrap(paused.last { $0.kind == "progress" && $0.session == session && $0.paused == true }?.ticks)
        XCTAssertGreaterThanOrEqual(position, stock.edlStart)
        XCTAssertLessThan(position, stock.introEnd)
        let initialValue = skip.value as? String ?? ""
        if hidesCountdown {
            XCTAssertTrue(initialValue.isEmpty, initialValue)
        } else if progressOnly {
            let expected = Double(stock.introEnd - position) / Double(stock.introEnd - stock.introStart) * 100
            XCTAssertTrue(initialValue.hasSuffix("%"), initialValue)
            XCTAssertEqual(Double(try XCTUnwrap(Int(initialValue.dropLast()))), expected, accuracy: 1.0)
        } else {
            XCTAssertLessThanOrEqual(abs(try readTimer() - Int((stock.introEnd - position) / 10_000_000)), 1)
        }
        try await Task.sleep(for: .milliseconds(750))
        XCTAssertEqual(skip.value as? String ?? "", initialValue, "The countdown should hold while native playback is paused.")

        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "iPhone Jellyfin Skip Countdown \(scenario)"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        let close = app.playerCloseControl
        let nativeScrubber = app.sliders.matching(
            NSPredicate(format: "identifier != %@", "playback.videoTimeline.slider")
        ).firstMatch
        XCTAssertTrue(skip.isHittable)
        XCTAssertTrue(dismiss.isHittable)
        XCTAssertTrue(nativePlay.isHittable)
        XCTAssertTrue(close.exists)
        XCTAssertTrue(nativeScrubber.isHittable)
        for markerControl in [skip, dismiss] {
            XCTAssertTrue(app.frame.contains(markerControl.frame), "\(markerControl) falls outside the picture viewport.")
            XCTAssertFalse(markerControl.frame.intersects(nativePlay.frame), "The marker should leave native Play available.")
            XCTAssertFalse(markerControl.frame.intersects(close.frame), "The marker should leave native Close available.")
            XCTAssertFalse(markerControl.frame.intersects(nativeScrubber.frame), "The marker should leave native seek available.")
        }
        XCTAssertFalse(skip.frame.intersects(dismiss.frame))

        if jumpsEdit {
            let cutStart = try XCTUnwrap(stock.countdownCutStart)
            let cutEnd = try XCTUnwrap(stock.countdownCutEnd)
            let before = try readTimer()
            XCTAssertLessThan(position, cutStart)
            PlaybackChromeUITests.tapNativeTransport(nativePlay, until: nativePause, in: app)
            let reached = try await stockCreditsReceipt(at: address, timeout: .seconds(18)) {
                $0.dropFirst(paused.count).contains {
                    guard $0.kind == "progress", $0.session == session, $0.source == stock.source,
                          let ticks = $0.ticks else { return false }
                    return (cutEnd..<(cutEnd + 10_000_000)).contains(ticks)
                }
            }
            paused = try await pauseOriginal(after: reached)
            position = try XCTUnwrap(paused.last { $0.kind == "progress" && $0.session == session && $0.paused == true }?.ticks)
            XCTAssertGreaterThanOrEqual(position, cutEnd)
            let after = try readTimer()
            XCTAssertLessThanOrEqual(abs(after - Int((stock.introEnd - position) / 10_000_000)), 1)
            XCTAssertGreaterThanOrEqual(before - after, Int((cutEnd - cutStart) / 10_000_000))
            let editScreenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            editScreenshot.name = "iPhone Jellyfin Skip Countdown after EDL cut"
            editScreenshot.lifetime = .keepAlways
            add(editScreenshot)
        }

        if progressOnly {
            PlaybackChromeUITests.tapNativeTransport(nativePlay, until: nativePause, in: app)
            let resumed = try await stockCreditsReceipt(at: address) {
                $0.dropFirst(paused.count).contains { $0.kind == "progress" && $0.session == session && $0.paused == false }
            }
            let resume = try XCTUnwrap(resumed.dropFirst(paused.count).first { $0.kind == "progress" && $0.session == session })
            XCTAssertEqual(resume.source, stock.source)
            XCTAssertEqual(Double(try XCTUnwrap(resume.ticks)), Double(position), accuracy: 2_500_000)
            tap(dismiss)
            XCTAssertTrue(skip.waitForNonExistence(timeout: 3), app.debugDescription)
            XCTAssertFalse(dismiss.exists)
            let dismissed = try await stockCreditsReceipt(at: address)
            XCTAssertFalse(dismissed.dropFirst(resumed.count).contains { $0.paused == true })
            paused = try await pauseOriginal(after: dismissed)
            let nextPosition = try XCTUnwrap(paused.last { $0.kind == "progress" && $0.session == session && $0.paused == true }?.ticks)
            XCTAssertGreaterThan(nextPosition, position)
            XCTAssertLessThan(nextPosition, stock.introEnd)
            position = nextPosition
        } else if jumpsEdit {
            tap(dismiss)
            XCTAssertTrue(skip.waitForNonExistence(timeout: 3), app.debugDescription)
            XCTAssertFalse(dismiss.exists)
            XCTAssertTrue(nativePlay.exists)
        } else if !hidesCountdown {
            tap(skip)
            XCTAssertTrue(skip.waitForNonExistence(timeout: 5), app.debugDescription)
            let seek = try await stockCreditsReceipt(at: address) {
                $0.contains { $0.kind == "progress" && $0.session == session && $0.source == stock.source
                    && $0.ticks == stock.introEnd && $0.paused == true }
            }
            XCTAssertFalse(seek.contains { $0.kind.hasPrefix("stop") })
            position = stock.introEnd
        }

        for _ in 0..<3 where !close.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.6)).tap()
            _ = close.waitForExistence(timeout: 2)
        }
        tap(close)
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        let finished = try await stockCreditsReceipt(at: address) { $0.contains { $0.kind == "stop" && $0.session == session } }
        XCTAssertFalse(finished.contains { $0.item == stock.next })
        XCTAssertEqual(finished.filter { $0.kind == "start" }.map { $0.source }, [stock.source])
        XCTAssertFalse(finished.contains { $0.kind == "watched" })
        if progressOnly || jumpsEdit || hidesCountdown {
            XCTAssertFalse(finished.contains { $0.ticks == stock.introEnd })
        }
        let stop = try XCTUnwrap(finished.first { $0.kind == "stop" && $0.session == session })
        XCTAssertEqual(stop.status, 204)
        XCTAssertEqual(stop.source, stock.source)
        XCTAssertEqual(stop.ticks, position)
    }

    private func openStockIPhoneSkipCountdownSettings(in app: XCUIApplication) -> XCUIElement {
        let settings = app.tabBars.buttons["Settings"].firstMatch
        tap(settings.exists ? settings : app.buttons["Settings"].firstMatch)
        let search = app.searchFields.firstMatch
        tap(search)
        search.typeText("Skip Segments")
        tap(app.buttons["settings.search.result.skip-segments"].firstMatch)
        let countdown = app.descendants(matching: .any)["playback.marker-settings.countdown"].firstMatch
        XCTAssertTrue(countdown.waitForExistence(timeout: 6), "Jellyfin iPhone should offer Media Segment Countdown for active Skip prompts or Next Up.")
        return countdown
    }

    func testStockJellyfinSkipAutoHideOnIPhone() async throws {
        let environment = ProcessInfo.processInfo.environment
        let address = try fixture("MOONFIN_IPHONE_SKIP_AUTO_HIDE_URL")
        let password = try XCTUnwrap(environment["MOONFIN_IPHONE_SKIP_AUTO_HIDE_PASSWORD"])
        let scenario = try XCTUnwrap(environment["MOONFIN_IPHONE_SKIP_AUTO_HIDE_CASE"])
        let stock = try JSONDecoder().decode(StockCreditsFixture.self,
            from: await stockCreditsResponse("intro-episode", at: address))
        let editSettings = scenario == "hide-phone-settings"
        let off = scenario == "hide-phone-off"
        let fiveSeconds = scenario == "hide-phone-five"
        let selects = scenario == "hide-phone-skip"
        let dismisses = scenario == "hide-phone-dismiss"
        let replacesMarker = scenario == "hide-phone-replacement"
        let moving = scenario == "hide-phone-moving"
        let usesPausedDescription = !selects && !moving
        XCTAssertTrue(stock.version.hasPrefix("12.4"))
        XCTAssertEqual(stock.markerType, selects ? "Outro" : "Intro")
        XCTAssertEqual(stock.introStart, 40_000_000)
        XCTAssertEqual(stock.edlStart, 60_000_000)
        XCTAssertEqual(stock.introEnd, replacesMarker ? 160_000_000 : 360_000_000)

        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "lastUsed",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-resumePlayback", "YES",
                               "-siloMediaSegmentActions", "intro:askToSkip,outro:askToSkip",
                               "-applyEDL", "YES", "-maximumBitrate", "0", "-autoplayNextEpisode", "NO",
                               "-replace_skip_outro_with_next_up", "NO"]
        if !editSettings && !off {
            app.launchArguments += ["-playback.mediaSegmentAutoHide", fiveSeconds ? "s5" : "s10"]
        }
        app.launch()
        defer { app.terminate() }
        authenticate(in: app, at: address, provider: "Jellyfin", username: "viewer", password: password)
        let passwordSheet = app.sheets["Save Password?"]
        let decline = passwordSheet.buttons["Not Now"]
        if passwordSheet.exists, decline.isHittable {
            decline.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(passwordSheet.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10), app.debugDescription)

        if usesPausedDescription {
            let settings = app.tabBars.buttons["Settings"].firstMatch
            tap(settings.exists ? settings : app.buttons["Settings"].firstMatch)
            let description = app.switches["settings.playback.pauseDescription"]
            reveal(description, in: app, attempts: 10)
            XCTAssertTrue(description.waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertEqual(description.value as? String, "0")
            description.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
            XCTAssertEqual(description.value as? String, "1")
        }
        if editSettings {
            let setting = openStockIPhoneAutoHideRow(in: app)
            XCTAssertEqual(setting.value as? String, "Off")
            tap(setting)
            let five = app.buttons["playback.marker-settings.autoHide.s5"]
            let ten = app.buttons["playback.marker-settings.autoHide.s10"]
            tap(five)
            XCTAssertTrue(five.isSelected)
            app.terminate()
            app.launch()
            XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10), app.debugDescription)

            let settings = app.tabBars.buttons["Settings"].firstMatch
            tap(settings.exists ? settings : app.buttons["Settings"].firstMatch)
            let search = app.searchFields.firstMatch
            tap(search)
            search.typeText("Auto Hide Skip Button")
            tap(app.buttons["settings.search.result.skip-auto-hide"].firstMatch)
            XCTAssertTrue(five.waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertTrue(five.isSelected)
            tap(ten)
            XCTAssertTrue(ten.isSelected)
            app.terminate()
            app.launch()
            XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertEqual(openStockIPhoneAutoHideRow(in: app).value as? String, "10s")
        }

        let searchTab = app.tabBars.buttons["Search"].firstMatch
        tap(searchTab.exists ? searchTab : app.buttons["Search"].firstMatch)
        let search = app.searchFields.firstMatch
        tap(search)
        search.typeText("Anchor House")
        tap(app.buttons["catalog.item.\(stock.series)"].firstMatch)
        let play = app.buttons["detail.play-container"].firstMatch
        reveal(play, in: app)
        tap(play)

        let opened = try await stockCreditsReceipt(at: address) { events in
            events.contains { $0.kind == "start" && $0.item == stock.episode }
                && events.contains { $0.kind == "segments" && $0.item == stock.episode && $0.status == 200 }
        }
        let start = try XCTUnwrap(opened.first { $0.kind == "start" })
        let session = try XCTUnwrap(start.session)
        XCTAssertEqual(start.source, stock.source)
        XCTAssertEqual(start.ticks, stock.edlStart)
        XCTAssertEqual(start.method, "DirectPlay")
        XCTAssertEqual(start.status, 204)
        XCTAssertTrue(opened.contains { $0.kind == "edl" && $0.source == stock.source && $0.status == 200 })
        XCTAssertTrue(opened.contains { $0.kind == "media" && $0.source == stock.source && $0.status == 206 })

        let intro = app.buttons["playback.marker.intro"].firstMatch
        let credits = app.buttons["playback.marker.outro"].firstMatch
        let dismiss = app.buttons["playback.marker.dismiss"].firstMatch
        let actions = app.buttons["playback.information.open"].firstMatch
        let pausedDescription = app.staticTexts["playback.pauseDescription.text"]
        let supplementalPlay = app.buttons["playback.pauseDescription.play"]
        let uncoveredPicture = app.coordinate(withNormalizedOffset: usesPausedDescription
            ? CGVector(dx: 0.26, dy: 0.47) : CGVector(dx: 0.53, dy: 0.41))
        let native = app.buttons.matching(NSPredicate(format: "identifier == %@", "Play/Pause"))
        let nativePause = native.matching(NSPredicate(format: "label == %@", "Pause")).firstMatch
        let nativePlay = native.matching(NSPredicate(format: "label == %@", "Play")).firstMatch
        let firstMarker = selects ? credits : intro
        XCTAssertTrue(firstMarker.waitForExistence(timeout: 7), app.debugDescription)
        let firstShown = ContinuousClock.now

        func pauseOriginal() async throws -> Int64 {
            PlaybackChromeUITests.tapNativeTransport(nativePause, until: nativePlay, in: app)
            let paused = try await stockCreditsReceipt(at: address) {
                $0.contains { $0.kind == "progress" && $0.session == session && $0.paused == true }
            }
            let event = try XCTUnwrap(paused.last { $0.kind == "progress" && $0.session == session && $0.paused == true })
            XCTAssertEqual(event.source, stock.source)
            return try XCTUnwrap(event.ticks)
        }

        func controlsAreDrawn() -> Bool {
            let frame = actions.frame
            return !frame.isEmpty && app.showsPlaybackControl(in: frame)
        }

        func waitForChrome(visible: Bool, timeout: TimeInterval) {
            let appearance = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                controlsAreDrawn() == visible
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [appearance], timeout: timeout), .completed, app.debugDescription)
        }

        func waitForPausedControlsToHide() {
            XCTAssertTrue(pausedDescription.waitForExistence(timeout: 9), app.debugDescription)
            XCTAssertEqual(pausedDescription.label, "A quiet night at Anchor House.")
            waitForChrome(visible: false, timeout: 2)
        }

        func revealChrome() {
            XCTAssertFalse(controlsAreDrawn())
            uncoveredPicture.tap()
            waitForChrome(visible: true, timeout: 3)
            if usesPausedDescription {
                XCTAssertTrue(pausedDescription.waitForNonExistence(timeout: 3), app.debugDescription)
                XCTAssertTrue(supplementalPlay.isHittable, app.debugDescription)
            } else {
                XCTAssertTrue(nativePause.isHittable, app.debugDescription)
            }
        }

        func screenshot(_ name: String) {
            let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            image.name = name
            image.lifetime = .keepAlways
            add(image)
        }

        var marker = firstMarker
        var markerShown = firstShown
        if replacesMarker {
            XCTAssertTrue(credits.waitForExistence(timeout: 14), app.debugDescription)
            marker = credits
            markerShown = ContinuousClock.now
            XCTAssertFalse(intro.exists)
            XCTAssertLessThan(firstShown.duration(to: markerShown), .seconds(11))
            let replacementCut = try XCTUnwrap(stock.replacementCutEnd)
            let crossed = try await stockCreditsReceipt(at: address) {
                $0.contains { $0.kind == "progress" && $0.session == session && $0.source == stock.source
                    && $0.ticks == replacementCut && $0.paused == false }
            }
            XCTAssertFalse(crossed.contains { $0.kind == "stop" || $0.kind == "watched" })
        }

        if moving {
            waitForChrome(visible: false, timeout: 8)
            XCTAssertTrue(marker.isHittable, "The pending prompt should survive the native OSD idle deadline.")
            XCTAssertTrue(marker.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(dismiss.exists)
            XCTAssertFalse(nativePause.exists)
            screenshot("Moving playback after the marker cooldown")
            revealChrome()
            XCTAssertTrue(marker.isHittable)
            XCTAssertTrue(dismiss.isHittable)
            screenshot("Moving playback after one picture tap")
        }
        let pausedAt = try await pauseOriginal()
        XCTAssertGreaterThanOrEqual(pausedAt, replacesMarker ? try XCTUnwrap(stock.replacementCutEnd) : stock.edlStart)
        XCTAssertLessThan(pausedAt, replacesMarker ? try XCTUnwrap(stock.replacementMarkerEnd) : stock.introEnd)
        XCTAssertTrue(marker.exists)
        let close = app.playerCloseControl

        if selects || dismisses {
            if selects { tap(marker) } else { tap(dismiss) }
            XCTAssertLessThan(markerShown.duration(to: .now), .seconds(10))
            XCTAssertTrue(marker.waitForNonExistence(timeout: 5), app.debugDescription)
            XCTAssertFalse(dismiss.exists)
        } else if fiveSeconds {
            // Native controls can remain visible while the marker deadline runs.
            try await Task.sleep(until: markerShown + .milliseconds(4800), clock: .continuous)
            XCTAssertTrue(actions.isHittable)
            XCTAssertTrue(marker.isHittable)
            waitForPausedControlsToHide()
            XCTAssertTrue(marker.waitForNonExistence(timeout: 3), app.debugDescription)
            XCTAssertFalse(dismiss.exists)
            screenshot("Five Seconds expired with native controls hidden")
            revealChrome()
            XCTAssertTrue(marker.waitForExistence(timeout: 3), app.debugDescription)
            XCTAssertTrue(dismiss.isHittable)
        } else if !moving {
            waitForPausedControlsToHide()
            if off {
                try await Task.sleep(until: markerShown + .seconds(11), clock: .continuous)
                XCTAssertFalse(controlsAreDrawn())
                XCTAssertTrue(marker.isHittable, app.debugDescription)
                XCTAssertTrue(dismiss.isHittable)
                screenshot("Off preserves the paused prompt without native controls")
            } else {
                let beforeExpiry = replacesMarker ? max(firstShown + .seconds(11), markerShown + .seconds(4))
                    : markerShown + .seconds(6)
                try await Task.sleep(until: beforeExpiry, clock: .continuous)
                XCTAssertFalse(controlsAreDrawn())
                XCTAssertTrue(marker.isHittable, "The old prompt's deadline must not hide its replacement.")
                screenshot(replacesMarker ? "Replacement Credits survive the original Intro deadline" : "Ten Seconds remains visible after five")
                XCTAssertTrue(marker.waitForNonExistence(timeout: 7), app.debugDescription)
                let elapsed = markerShown.duration(to: .now)
                XCTAssertGreaterThanOrEqual(elapsed, .seconds(7))
                XCTAssertLessThanOrEqual(elapsed, .seconds(13))
                XCTAssertFalse(dismiss.exists)
                screenshot(replacesMarker ? "Replacement Credits after their own deadline" : "Ten Seconds expired with native controls hidden")
            }
            revealChrome()
            XCTAssertTrue(marker.isHittable, app.debugDescription)
            XCTAssertTrue(dismiss.isHittable)
            if editSettings {
                waitForPausedControlsToHide()
                XCTAssertFalse(marker.exists, "Revealing the controls must not restart the ten-second cooldown.")
                revealChrome()
            }
        }

        if dismisses {
            waitForPausedControlsToHide()
            revealChrome()
            try await Task.sleep(until: markerShown + .seconds(11), clock: .continuous)
            XCTAssertFalse(marker.exists, "Touch Dismiss should remain dismissed when controls return.")
            XCTAssertFalse(dismiss.exists)
        }

        let finalPosition: Int64
        if selects {
            let selected = try await stockCreditsReceipt(at: address) {
                $0.contains { $0.kind == "progress" && $0.session == session && $0.source == stock.source
                    && $0.ticks == stock.introEnd && $0.paused == true }
                    && $0.contains { $0.kind == "watched" && $0.item == stock.episode && $0.status == 200 }
            }
            let watched = selected.filter { $0.kind == "watched" }
            XCTAssertEqual(watched.map(\.item), [stock.episode])
            XCTAssertEqual(watched.map(\.verb), ["POST"])
            XCTAssertFalse(selected.contains { $0.kind.hasPrefix("stop") })
            finalPosition = stock.introEnd
        } else {
            let unchanged = try await stockCreditsReceipt(at: address)
            XCTAssertFalse(unchanged.contains { $0.kind.hasPrefix("stop") || $0.kind == "watched" })
            let latest = try XCTUnwrap(unchanged.last { $0.kind == "progress" && $0.session == session })
            XCTAssertEqual(latest.source, stock.source)
            XCTAssertEqual(latest.ticks, pausedAt)
            XCTAssertEqual(latest.paused, true)
            finalPosition = pausedAt
        }
        for _ in 0..<3 where !close.isHittable {
            uncoveredPicture.tap()
            _ = close.waitForExistence(timeout: 2)
        }
        tap(close)
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        let stopped = try await stockCreditsReceipt(at: address) { $0.contains { $0.kind == "stop" && $0.session == session } }
        let exact = stopped.filter { $0.kind == "stop" }
        XCTAssertEqual(exact.map(\.session), [session])
        XCTAssertEqual(exact.first?.source, stock.source)
        XCTAssertEqual(exact.first?.ticks, finalPosition)
        XCTAssertEqual(exact.first?.status, 204)
        XCTAssertEqual(stopped.filter { $0.kind == "watched" }.map(\.item), selects ? [stock.episode] : [])
    }

    private func openStockIPhoneAutoHideRow(in app: XCUIApplication) -> XCUIElement {
        if !app.navigationBars["Settings"].exists {
            let settings = app.tabBars.buttons["Settings"].firstMatch
            tap(settings.exists ? settings : app.buttons["Settings"].firstMatch)
        }
        let segments = app.descendants(matching: .any)["settings.playback.skipSegments"].firstMatch
        reveal(segments, in: app, attempts: 10)
        tap(segments)
        let autoHide = app.descendants(matching: .any)["playback.marker-settings.autoHide"].firstMatch
        XCTAssertTrue(autoHide.waitForExistence(timeout: 6), "Jellyfin iPhone Skip Segments should offer Auto Hide Skip Button.")
        return autoHide
    }

    func testStockJellyfinNextUpCountdownStyleOnIPhone() async throws {
        let environment = ProcessInfo.processInfo.environment
        let address = try fixture("MOONFIN_IPHONE_NEXT_UP_STYLE_URL")
        let scenario = try XCTUnwrap(environment["MOONFIN_IPHONE_NEXT_UP_STYLE_CASE"])
        let password = try XCTUnwrap(environment["MOONFIN_IPHONE_NEXT_UP_STYLE_PASSWORD"])
        let stock = try JSONDecoder().decode(StockCreditsFixture.self,
            from: await stockCreditsResponse("intro-episode", at: address))
        let successor = try XCTUnwrap(stock.next)
        let successorSource = try XCTUnwrap(stock.nextSource)
        let successorTitle = try XCTUnwrap(stock.nextTitle)
        let selectsTimer = scenario == "next-phone-timer"
        let crossesEdit = scenario == "next-phone-default"
        let progressOnly = scenario == "next-phone-progress"
        let hidesDecoration = scenario == "next-phone-none"
        let timeoutOff = scenario == "next-phone-off"
        let terminal = scenario == "next-phone-terminal"
        let autoplay = crossesEdit || hidesDecoration
        let timeout = timeoutOff ? 0 : hidesDecoration ? 10 : progressOnly ? 16 : 28
        XCTAssertTrue(stock.version.hasPrefix("12.4"))
        XCTAssertEqual(stock.markerType, "Outro")
        XCTAssertEqual(stock.edlStart, terminal ? 560_000_000 : 60_000_000)
        XCTAssertEqual(stock.introEnd, terminal ? stock.runtime : 360_000_000)

        continueAfterFailure = false
        func launchArguments(markerActions: String) -> [String] {
            var arguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "lastUsed",
                             "-alwaysAuthenticateSavedProfiles", "NO", "-resumePlayback", "YES",
                             "-applyEDL", "YES", "-maximumBitrate", "0",
                             "-autoplayNextEpisode", autoplay ? "YES" : "NO",
                             "-playback.nextUpDisplay", selectsTimer ? "minimal" : "extended",
                             "-playback.nextUpTimeout", String(timeout * 1_000),
                             "-replace_skip_outro_with_next_up", terminal ? "NO" : "YES",
                             "-siloMediaSegmentActions", markerActions]
            if progressOnly || hidesDecoration {
                arguments += ["-playback.mediaSegmentCountdown", progressOnly ? "progressBar" : "none"]
            }
            if let autoHide = environment["MOONFIN_IPHONE_TEST_SKIP_AUTO_HIDE"] {
                arguments += ["-playback.mediaSegmentAutoHide", autoHide]
            }
            return arguments
        }
        let asksForCredits = "intro:doNothing,outro:askToSkip"
        let app = XCUIApplication()
        app.launchArguments = launchArguments(markerActions: selectsTimer ? "intro:doNothing,outro:doNothing" : asksForCredits)
        app.launch()
        defer { app.terminate() }
        authenticate(in: app, at: address, provider: "Jellyfin", username: "viewer", password: password)
        let passwordSheet = app.sheets["Save Password?"]
        let decline = passwordSheet.buttons["Not Now"]
        if passwordSheet.exists, decline.isHittable {
            decline.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(passwordSheet.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10), app.debugDescription)

        if selectsTimer {
            let setting = openStockIPhoneSkipCountdownSettings(in: app)
            XCTAssertEqual(setting.value as? String, "Both")
            tap(setting)
            let choice = app.buttons["playback.marker-settings.countdown.timer"]
            tap(choice)
            XCTAssertTrue(choice.isSelected, app.debugDescription)
            app.terminate()
            app.launch()
            XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertEqual(openStockIPhoneSkipCountdownSettings(in: app).value as? String, "Timer")
            app.terminate()
            app.launchArguments = launchArguments(markerActions: asksForCredits)
            app.launch()
            XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10), app.debugDescription)
        }

        let searchTab = app.tabBars.buttons["Search"].firstMatch
        tap(searchTab.exists ? searchTab : app.buttons["Search"].firstMatch)
        let search = app.searchFields.firstMatch
        tap(search)
        search.typeText("Anchor House")
        tap(app.buttons["catalog.item.\(stock.series)"].firstMatch)
        let play = app.buttons["detail.play-container"].firstMatch
        reveal(play, in: app)
        tap(play)
        let opened = try await stockCreditsReceipt(at: address) { events in
            events.contains { $0.kind == "start" && $0.item == stock.episode }
                && events.contains { $0.kind == "segments" && $0.item == stock.episode && $0.status == 200 }
        }
        let start = try XCTUnwrap(opened.first { $0.kind == "start" })
        let session = try XCTUnwrap(start.session)
        XCTAssertEqual(start.source, stock.source)
        XCTAssertEqual(start.ticks, stock.edlStart)
        XCTAssertEqual(start.method, "DirectPlay")
        XCTAssertEqual(start.status, 204)
        XCTAssertTrue(opened.contains { $0.kind == "edl" && $0.source == stock.source && $0.status == 200 })
        XCTAssertTrue(opened.contains { $0.kind == "media" && $0.source == stock.source && $0.status == 206 })

        let next = app.buttons["playback.next-up.play"].firstMatch
        let title = app.staticTexts.matching(NSPredicate(format: "label == %@", successorTitle)).firstMatch
        let timer = app.staticTexts["playback.next-up.countdown"].firstMatch
        let episode = app.staticTexts["playback.next-up.episode-number"].firstMatch
        let dismiss = app.buttons["playback.next-up.dismiss"].firstMatch
        let native = app.buttons.matching(NSPredicate(format: "identifier == %@", "Play/Pause"))
        let nativePause = native.matching(NSPredicate(format: "label == %@", "Pause")).firstMatch
        let nativePlay = native.matching(NSPredicate(format: "label == %@", "Play")).firstMatch

        func timerSeconds() -> Int? {
            guard timer.exists, timer.label.hasPrefix("Ends in ") else { return nil }
            let time = timer.label.dropFirst("Ends in ".count).split(separator: ":")
            guard let seconds = Int(time.last ?? "") else { return nil }
            return time.count == 2 ? 60 * (Int(time[0]) ?? 0) + seconds : seconds
        }

        func progressPercent() -> Int? {
            guard let value = next.value as? String, value.hasSuffix("%") else { return nil }
            return Int(value.dropLast())
        }

        func pauseOriginal() async throws -> StockCreditsReceipt.Event {
            PlaybackChromeUITests.tapNativeTransport(nativePause, until: nativePlay, in: app)
            let paused = try await stockCreditsReceipt(at: address) {
                $0.contains { $0.kind == "progress" && $0.session == session && $0.paused == true }
            }
            let event = try XCTUnwrap(paused.last { $0.kind == "progress" && $0.session == session && $0.paused == true })
            XCTAssertEqual(event.source, stock.source)
            return event
        }

        XCTAssertTrue(next.waitForExistence(timeout: terminal ? 15 : 8), app.debugDescription)
        let firstOfferObservation = ContinuousClock.now
        XCTAssertEqual(next.label, "Play Next, \(successorTitle)")
        XCTAssertTrue(next.isHittable)
        XCTAssertTrue(dismiss.isHittable)
        XCTAssertTrue(title.exists)
        XCTAssertEqual(title.label, successorTitle, "VoiceOver should retain the full episode title.")
        XCTAssertEqual(episode.exists, !selectsTimer)
        XCTAssertFalse(app.buttons["Skip Credits"].firstMatch.exists)
        if selectsTimer {
            XCTAssertLessThan(title.frame.height, 25, "The minimal card should use a single visual title line.")
        }
        if crossesEdit {
            XCTAssertGreaterThan(title.frame.height, 30, "The extended card should wrap the long episode title.")
        }

        let initialTimer = timerSeconds()
        let initialProgress = progressPercent()
        switch scenario {
        case "next-phone-default", "next-phone-terminal":
            XCTAssertNotNil(initialTimer)
            XCTAssertNotNil(initialProgress)
        case "next-phone-timer":
            XCTAssertNotNil(initialTimer)
            XCTAssertNil(initialProgress)
        case "next-phone-progress":
            XCTAssertFalse(timer.exists)
            XCTAssertNotNil(initialProgress)
        default:
            XCTAssertFalse(timer.exists)
            XCTAssertNil(initialProgress)
        }
        if let initialTimer {
            XCTAssertGreaterThan(initialTimer, 0)
            XCTAssertLessThanOrEqual(initialTimer, timeout)
            XCTAssertLessThanOrEqual(timer.frame.midY, title.frame.minY, "Timer belongs in the card heading.")
            XCTAssertFalse(timer.frame.intersects(dismiss.frame))
        }
        XCTAssertFalse(title.frame.intersects(next.frame))
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "iPhone Jellyfin Next Up \(scenario)"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let original = try await stockCreditsReceipt(at: address)
        XCTAssertFalse(original.contains { $0.item == successor })
        if !terminal {
            XCTAssertFalse(original.contains { $0.kind.hasPrefix("stop") || $0.kind == "watched" })
        }

        if crossesEdit {
            let cutStart = try XCTUnwrap(stock.countdownCutStart)
            let cutEnd = try XCTUnwrap(stock.countdownCutEnd)
            let pause = try await pauseOriginal()
            XCTAssertLessThan(try XCTUnwrap(pause.ticks), cutStart)
            let pausedTimer = try XCTUnwrap(timerSeconds())
            let pausedPercent = try XCTUnwrap(progressPercent())
            try await Task.sleep(for: .milliseconds(1250))
            XCTAssertLessThan(try XCTUnwrap(timerSeconds()), pausedTimer)
            XCTAssertLessThan(try XCTUnwrap(progressPercent()), pausedPercent)
            let stillPaused = try await stockCreditsReceipt(at: address)
            XCTAssertEqual(stillPaused.last { $0.kind == "progress" && $0.session == session }?.ticks, pause.ticks)
            PlaybackChromeUITests.tapNativeTransport(nativePlay, until: nativePause, in: app)
            let crossed = try await stockCreditsReceipt(at: address, timeout: .seconds(20)) {
                $0.contains { $0.kind == "progress" && $0.session == session && $0.source == stock.source && $0.ticks == cutEnd }
            }
            XCTAssertFalse(crossed.contains { $0.kind.hasPrefix("stop") || $0.item == successor })
            XCTAssertLessThan(try XCTUnwrap(timerSeconds()), pausedTimer)
        } else if progressOnly {
            let first = try XCTUnwrap(initialProgress)
            try await Task.sleep(for: .milliseconds(900))
            XCTAssertLessThan(try XCTUnwrap(progressPercent()), first)
            let pause = try await pauseOriginal()
            let ticks = try XCTUnwrap(pause.ticks)
            XCTAssertGreaterThanOrEqual(ticks, stock.edlStart)
            XCTAssertLessThan(ticks, stock.introEnd)
            tap(app.buttons["playback-close"])
            XCTAssertTrue(next.waitForNonExistence(timeout: 6), app.debugDescription)
            try await Task.sleep(until: firstOfferObservation + .seconds(timeout + 1), clock: .continuous)
            let dismissed = try await stockCreditsReceipt(at: address)
            XCTAssertFalse(dismissed.contains { $0.kind.hasPrefix("stop") || $0.item == successor || $0.kind == "watched" })
            XCTAssertFalse(next.exists)
            PlaybackChromeUITests.tapNativeTransport(nativePlay, until: nativePause, in: app)
            let resumed = try await stockCreditsReceipt(at: address) {
                $0.dropFirst(dismissed.count).contains { $0.kind == "progress" && $0.session == session && $0.paused == false }
            }
            let resume = try XCTUnwrap(resumed.dropFirst(dismissed.count).first {
                $0.kind == "progress" && $0.session == session && $0.paused == false
            })
            XCTAssertEqual(resume.source, stock.source)
            XCTAssertEqual(Double(try XCTUnwrap(resume.ticks)), Double(ticks), accuracy: 2_500_000)
            return
        } else if timeoutOff {
            let observationSeconds = environment["MOONFIN_IPHONE_TEST_SKIP_AUTO_HIDE"] == nil ? 2 : 7
            try await Task.sleep(for: .seconds(observationSeconds))
            XCTAssertTrue(next.exists)
            XCTAssertFalse(timer.exists)
            XCTAssertNil(progressPercent())
        }

        if !autoplay {
            tap(next)
        }
        let waiting = try await stockCreditsReceipt(at: address, timeout: .seconds(timeout + 4)) {
            $0.contains { $0.kind == "stop-request" }
        }
        let requests = waiting.filter { $0.kind == "stop-request" }
        XCTAssertEqual(requests.map(\.item), [stock.episode])
        XCTAssertEqual(requests.first?.source, stock.source)
        XCTAssertEqual(requests.first?.session, session)
        XCTAssertEqual(requests.first?.ticks, stock.runtime)
        XCTAssertFalse(waiting.contains { $0.kind == "stop" || $0.item == successor })
        if crossesEdit, let initialTimer {
            let elapsed = firstOfferObservation.duration(to: .now)
            XCTAssertGreaterThanOrEqual(elapsed, .seconds(max(0, initialTimer - 3)))
            XCTAssertLessThanOrEqual(elapsed, .seconds(initialTimer + 2))
        }
        if hidesDecoration {
            XCTAssertGreaterThanOrEqual(firstOfferObservation.duration(to: .now), .seconds(timeout - 4))
        }
        try await Task.sleep(for: .milliseconds(350))
        let held = try await stockCreditsReceipt(at: address)
        XCTAssertFalse(held.contains { $0.kind == "stop" || $0.item == successor })
        _ = try await stockCreditsResponse("release-marker-stop", at: address, method: "POST", status: 204)
        if selectsTimer {
            XCTAssertTrue(app.alerts["Playback Unavailable"].waitForExistence(timeout: 8), app.debugDescription)
            let refused = try await stockCreditsReceipt(at: address) {
                $0.contains { $0.kind == "stop" && $0.session == session }
            }
            XCTAssertEqual(refused.first { $0.kind == "stop" }?.status, 401)
            XCTAssertFalse(refused.contains { $0.item == successor || $0.kind == "watched" })
        } else {
            let advanced = try await stockCreditsReceipt(at: address) {
                $0.contains { $0.kind == "start" && $0.item == successor }
            }
            let transitions = advanced.filter { ["negotiate", "start", "stop"].contains($0.kind) }
            XCTAssertEqual(transitions.map(\.kind), ["negotiate", "start", "stop", "negotiate", "start"])
            XCTAssertEqual(transitions.map(\.item), [stock.episode, stock.episode, stock.episode, successor, successor])
            let stop = try XCTUnwrap(transitions.first { $0.kind == "stop" })
            XCTAssertEqual(stop.status, 204)
            XCTAssertEqual(stop.session, session)
            XCTAssertEqual(stop.source, stock.source)
            XCTAssertEqual(stop.ticks, stock.runtime)
            let nextStart = try XCTUnwrap(transitions.last)
            XCTAssertEqual(nextStart.source, successorSource)
            XCTAssertEqual(nextStart.ticks, 0)
            XCTAssertEqual(nextStart.method, "DirectPlay")
            XCTAssertNotEqual(nextStart.session, session)
            XCTAssertTrue(advanced.contains { $0.kind == "media" && $0.item == successor && $0.source == successorSource })
        }
    }

    func testStockJellyfinRecapCommercialAndPreviewActionsOnIPhone() async throws {
        continueAfterFailure = false
        let environment = ProcessInfo.processInfo.environment
        let address = try fixture("MOONFIN_IPHONE_TYPED_MARKERS_URL")
        let password = try XCTUnwrap(environment["MOONFIN_IPHONE_TYPED_MARKERS_PASSWORD"])
        let stock = try JSONDecoder().decode(StockCreditsFixture.self,
            from: await stockCreditsResponse("intro-episode", at: address))
        let markers = try XCTUnwrap(stock.typedMarkers)
        let recap = try XCTUnwrap(markers.first { $0.type == "Recap" })
        let commercial = try XCTUnwrap(markers.first { $0.type == "Commercial" })
        let disabledPreview = try XCTUnwrap(markers.first { $0.type == "Preview" })
        let preview = try XCTUnwrap(stock.successorMarkers?.first { $0.type == "Preview" })
        let successor = try XCTUnwrap(stock.next)
        let successorSource = try XCTUnwrap(stock.nextSource)
        let successorEDL = try XCTUnwrap(stock.nextEdlStart)
        let editedRecapEnd = try XCTUnwrap(stock.markerEditEnd)
        XCTAssertEqual(markers.map(\.item), Array(repeating: stock.episode, count: 3))
        XCTAssertEqual(preview.item, successor)
        XCTAssertEqual(recap.end, commercial.start)
        XCTAssertEqual(editedRecapEnd, 210_000_000)
        XCTAssertEqual(commercial.end, 310_000_000)
        XCTAssertEqual(preview.end, 180_000_000)
        XCTAssertEqual(stock.edlStart, 60_000_000)
        XCTAssertEqual(successorEDL, 70_000_000)

        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "lastUsed",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-resumePlayback", "NO", "-applyEDL", "YES",
                               "-maximumBitrate", "0", "-autoplayNextEpisode", "NO", "-playback.nextUpDisplay", "extended",
                               "-playback.nextUpTimeout", "0", "-replace_skip_outro_with_next_up", "YES"]
        app.launch()
        defer { app.terminate() }
        authenticate(in: app, at: address, provider: "Jellyfin", username: "viewer", password: password)
        let passwordSheet = app.sheets["Save Password?"]
        let decline = passwordSheet.buttons["Not Now"]
        if passwordSheet.exists, decline.isHittable {
            decline.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(passwordSheet.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10), app.debugDescription)

        func openMarkerSettings() {
            let settings = app.tabBars.buttons["Settings"].firstMatch
            tap(settings.exists ? settings : app.buttons["Settings"].firstMatch)
            let search = app.searchFields.firstMatch
            tap(search)
            search.typeText("Skip Segments")
            tap(app.buttons["settings.search.result.skip-segments"].firstMatch)
            XCTAssertTrue(app.navigationBars["Skip Segments"].waitForExistence(timeout: 6), app.debugDescription)
        }

        func picker(_ kind: String) -> XCUIElement {
            app.descendants(matching: .any)["playback.marker-settings." + kind].firstMatch
        }

        func choose(_ title: String, for kind: String) {
            let row = picker(kind)
            tap(row)
            tap(app.buttons[title].firstMatch)
            XCTAssertEqual(row.value as? String, title)
        }

        func playExactEpisode(_ title: String, id: String) {
            let searchTab = app.tabBars.buttons["Search"].firstMatch
            tap(searchTab.exists ? searchTab : app.buttons["Search"].firstMatch)
            let search = app.searchFields.firstMatch
            tap(search)
            search.typeText(title)
            tap(app.buttons["catalog.item.\(id)"].firstMatch)
            let play = app.buttons["detail.play"].firstMatch
            reveal(play, in: app)
            tap(play)
        }

        func exactStart(after index: Int, item: String, source: String, edl: Int64) async throws -> String {
            let opened = try await stockCreditsReceipt(at: address) { events in
                let phase = events.dropFirst(index)
                return phase.contains { $0.kind == "start" && $0.item == item }
                    && phase.contains { $0.kind == "segments" && $0.item == item && $0.status == 200 }
            }.dropFirst(index)
            let start = try XCTUnwrap(opened.first { $0.kind == "start" })
            XCTAssertEqual(start.item, item)
            XCTAssertEqual(start.source, source)
            XCTAssertEqual(start.ticks, edl)
            XCTAssertEqual(start.method, "DirectPlay")
            XCTAssertEqual(start.status, 204)
            XCTAssertTrue(opened.contains { $0.kind == "edl" && $0.item == item && $0.source == source && $0.status == 200 })
            XCTAssertTrue(opened.contains { $0.kind == "media" && $0.item == item && $0.source == source && $0.status == 206 })
            return try XCTUnwrap(start.session)
        }

        func verifyClose(after index: Int, session: String, item: String, source: String,
                         position: Range<Int64>) async throws -> Int {
            tap(app.revealPlayerCloseControl())
            let finished = try await stockCreditsReceipt(at: address) {
                $0.contains { $0.kind == "stop" && $0.session == session }
            }
            let phase = finished.dropFirst(index)
            let stops = phase.filter { $0.kind == "stop" }
            XCTAssertEqual(stops.map(\.item), [item])
            XCTAssertEqual(stops.map(\.source), [source])
            XCTAssertEqual(stops.map(\.session), [session])
            XCTAssertEqual(stops.map(\.status), [204])
            XCTAssertTrue(position.contains(try XCTUnwrap(stops.first?.ticks)))
            XCTAssertFalse(phase.contains { $0.kind == "watched" || $0.item != item })
            let readback = try await stockCreditsReadback(at: address)
            XCTAssertEqual(readback, .unplayed)
            return finished.count
        }

        openMarkerSettings()
        choose("Ask to Skip", for: "recap")
        choose("Skip Automatically", for: "commercial")
        XCTAssertEqual(picker("preview").value as? String, "Do Nothing")
        choose("Do Nothing", for: "intro")
        choose("Do Nothing", for: "credits")

        playExactEpisode("Morning Watch", id: stock.episode)
        let session = try await exactStart(after: 0, item: stock.episode, source: stock.source, edl: stock.edlStart)
        let recapButton = app.buttons["playback.marker.recap"].firstMatch
        let commercialButton = app.buttons["playback.marker.commercial"].firstMatch
        let previewButton = app.buttons["playback.marker.preview"].firstMatch
        let nextUp = app.buttons["playback.next-up.play"].firstMatch
        XCTAssertTrue(recapButton.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(recapButton.label, "Skip Recap")
        XCTAssertFalse(nextUp.exists)
        let beforeAsk = try await stockCreditsReceipt(at: address)
        XCTAssertFalse(beforeAsk.contains { $0.kind == "progress" && ($0.ticks ?? 0) >= recap.end })
        tap(recapButton)
        let edited = try await stockCreditsReceipt(at: address) { events in
            events.contains { $0.kind == "progress" && $0.session == session && $0.ticks == editedRecapEnd }
                && events.contains { $0.kind == "progress" && $0.session == session && $0.ticks == commercial.end }
        }
        let jumps = edited.filter {
            $0.kind == "progress" && $0.session == session && ($0.ticks == editedRecapEnd || $0.ticks == commercial.end)
        }
        XCTAssertEqual(jumps.first?.ticks, editedRecapEnd)
        XCTAssertEqual(jumps.last?.ticks, commercial.end)
        XCTAssertTrue(jumps.allSatisfy { $0.item == stock.episode && $0.source == stock.source && $0.status == 204 })
        XCTAssertFalse(recapButton.exists)
        XCTAssertFalse(commercialButton.exists)
        _ = try await stockCreditsReceipt(at: address, timeout: .seconds(16)) {
            $0.contains { $0.kind == "progress" && $0.session == session && $0.paused == false
                && (disabledPreview.start..<disabledPreview.end).contains($0.ticks ?? 0) }
        }
        XCTAssertFalse(previewButton.exists)
        XCTAssertFalse(nextUp.exists)
        let closedOriginal = try await verifyClose(after: 0, session: session, item: stock.episode, source: stock.source,
                                                    position: disabledPreview.start..<disabledPreview.end)

        app.terminate()
        app.launch()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10), app.debugDescription)
        openMarkerSettings()
        XCTAssertEqual(picker("recap").value as? String, "Ask to Skip")
        XCTAssertEqual(picker("commercial").value as? String, "Skip Automatically")
        choose("Ask to Skip", for: "preview")
        let title = try XCTUnwrap(stock.nextTitle)
        playExactEpisode(title, id: successor)
        let previewSession = try await exactStart(after: closedOriginal, item: successor, source: successorSource, edl: successorEDL)
        XCTAssertNotEqual(previewSession, session)
        XCTAssertTrue(previewButton.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(previewButton.label, "Skip Preview")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "The exact second episode offers Skip Preview at its edited original position"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        XCTAssertFalse(nextUp.exists)
        tap(previewButton)
        _ = try await stockCreditsReceipt(at: address) {
            $0.contains { $0.kind == "progress" && $0.session == previewSession && $0.item == successor
                && $0.source == successorSource && $0.status == 204 && $0.ticks == preview.end }
        }
        XCTAssertTrue(previewButton.waitForNonExistence(timeout: 3))
        XCTAssertFalse(nextUp.exists)
        _ = try await verifyClose(after: closedOriginal, session: previewSession, item: successor,
                                  source: successorSource, position: preview.end..<stock.runtime)
    }

    func testStockJellyfinAutomaticCreditsSeekThenOfferNextUpOnIPhone() async throws {
        continueAfterFailure = false
        let environment = ProcessInfo.processInfo.environment
        let address = try fixture("MOONFIN_IPHONE_EARLY_NEXT_URL")
        let password = try XCTUnwrap(environment["MOONFIN_IPHONE_EARLY_NEXT_PASSWORD"])
        let stock = try JSONDecoder().decode(StockCreditsFixture.self,
            from: await stockCreditsResponse("intro-episode", at: address))
        let successor = try XCTUnwrap(stock.next)
        let successorSource = try XCTUnwrap(stock.nextSource)
        let successorEDL = try XCTUnwrap(stock.nextEdlStart)
        let viewer = try XCTUnwrap(stock.watchedViewer)
        XCTAssertEqual(stock.markerType, "Outro")
        XCTAssertEqual(stock.edlStart, 60_000_000)
        XCTAssertEqual(stock.introEnd, 360_000_000)
        XCTAssertEqual(stock.runtime, 650_000_000)
        XCTAssertEqual(successorEDL, 70_000_000)
        let initial = try await stockCreditsReadback(at: address)
        XCTAssertEqual(initial, .unplayed)

        let app = XCUIApplication()
        let settings = ["-finishedWelcome", "YES", "-startupAccountBehavior", "lastUsed",
                        "-alwaysAuthenticateSavedProfiles", "NO", "-resumePlayback", "NO", "-applyEDL", "YES",
                        "-maximumBitrate", "0", "-autoplayNextEpisode", "YES", "-playback.nextUpDisplay", "extended",
                        "-playback.nextUpTimeout", "10000", "-siloMediaSegmentActions", "intro:askToSkip,outro:skip"]
        func playOriginal() {
            XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10), app.debugDescription)
            let searchTab = app.tabBars.buttons["Search"].firstMatch
            tap(searchTab.exists ? searchTab : app.buttons["Search"].firstMatch)
            let search = app.searchFields.firstMatch
            tap(search)
            search.typeText("Morning Watch")
            tap(app.buttons["catalog.item.\(stock.episode)"].firstMatch)
            let play = app.buttons["detail.play"].firstMatch
            reveal(play, in: app)
            tap(play)
        }

        func verifySkip(after previous: Int) async throws -> String {
            let events = try await stockCreditsReceipt(at: address) { events in
                let latest = events.dropFirst(previous)
                guard let start = latest.first(where: { $0.kind == "start" && $0.item == stock.episode }) else {
                    return false
                }
                return latest.contains {
                    $0.kind == "progress" && $0.session == start.session && $0.ticks == stock.introEnd && $0.status == 204
                } && latest.contains { $0.kind == "watched" && $0.item == stock.episode && $0.status == 200 }
            }.dropFirst(previous)
            let start = try XCTUnwrap(events.first { $0.kind == "start" })
            let session = try XCTUnwrap(start.session)
            XCTAssertEqual(start.source, stock.source)
            XCTAssertEqual(start.ticks, stock.edlStart)
            XCTAssertEqual(start.method, "DirectPlay")
            XCTAssertEqual(start.status, 204)
            XCTAssertTrue(events.contains { $0.kind == "segments" && $0.item == stock.episode && $0.status == 200 })
            XCTAssertTrue(events.contains { $0.kind == "edl" && $0.item == stock.episode && $0.source == stock.source && $0.status == 200 })
            XCTAssertTrue(events.contains { $0.kind == "media" && $0.item == stock.episode && $0.source == stock.source && $0.status == 206 })
            XCTAssertTrue(events.contains {
                $0.kind == "progress" && $0.item == stock.episode && $0.source == stock.source && $0.session == session
                    && $0.ticks == stock.introEnd && $0.paused == false && $0.status == 204
            })
            let watched = events.filter { $0.kind == "watched" }
            XCTAssertEqual(watched.map(\.item), [stock.episode])
            XCTAssertEqual(watched.map(\.viewer), [viewer])
            XCTAssertEqual(watched.map(\.verb), ["POST"])
            let readback = try await stockCreditsReadback(at: address)
            XCTAssertEqual(readback, .init(current: true, successor: false, otherViewerCurrent: false))
            XCTAssertFalse(app.buttons["Skip Credits"].exists)
            return session
        }

        app.launchArguments = settings + ["-replace_skip_outro_with_next_up", "YES"]
        app.launch()
        defer { app.terminate() }
        authenticate(in: app, at: address, provider: "Jellyfin", username: "viewer", password: password)
        let passwordSheet = app.sheets["Save Password?"]
        let decline = passwordSheet.buttons["Not Now"]
        if passwordSheet.exists, decline.isHittable {
            decline.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(passwordSheet.waitForNonExistence(timeout: 5))
        playOriginal()
        let originalSession = try await verifySkip(after: 0)
        let next = app.buttons["playback.next-up.play"].firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 5), "Automatic Credits should offer the exact successor after its seek.")
        XCTAssertTrue(next.label.contains(try XCTUnwrap(stock.nextTitle)), next.label)
        XCTAssertTrue(app.descendants(matching: .any)["playback.next-up.countdown"].firstMatch.exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Automatic Credits lands on the original tail with the early Next Up countdown"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        let held = try await stockCreditsReceipt(at: address, timeout: .seconds(15)) {
            $0.contains { $0.kind == "stop-request" && $0.session == originalSession }
        }
        let pending = held.filter { $0.kind == "stop-request" }
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending.first?.item, stock.episode)
        XCTAssertEqual(pending.first?.source, stock.source)
        XCTAssertEqual(pending.first?.ticks, stock.runtime)
        XCTAssertFalse(held.contains { $0.kind == "stop" || $0.item == successor })
        _ = try await stockCreditsResponse("release-marker-stop", at: address, method: "POST", status: 204)

        let advanced = try await stockCreditsReceipt(at: address) {
            $0.contains { $0.kind == "start" && $0.item == successor }
        }
        let transitions = advanced.filter { ["negotiate", "start", "stop"].contains($0.kind) }
        XCTAssertEqual(transitions.map(\.kind), ["negotiate", "start", "stop", "negotiate", "start"])
        XCTAssertEqual(transitions.map(\.item), [stock.episode, stock.episode, stock.episode, successor, successor])
        let originalStop = try XCTUnwrap(transitions.first { $0.kind == "stop" })
        XCTAssertEqual(originalStop.session, originalSession)
        XCTAssertEqual(originalStop.source, stock.source)
        XCTAssertEqual(originalStop.ticks, stock.runtime)
        XCTAssertEqual(originalStop.status, 204)
        let successorStart = try XCTUnwrap(transitions.last)
        let successorSession = try XCTUnwrap(successorStart.session)
        XCTAssertEqual(successorStart.source, successorSource)
        XCTAssertEqual(successorStart.method, "DirectPlay")
        XCTAssertEqual(successorStart.ticks, successorEDL)
        XCTAssertNotEqual(successorSession, originalSession)
        XCTAssertTrue(advanced.contains { $0.kind == "edl" && $0.item == successor && $0.source == successorSource && $0.status == 200 })
        tap(app.revealPlayerCloseControl())
        let finished = try await stockCreditsReceipt(at: address) {
            $0.contains { $0.kind == "stop" && $0.session == successorSession }
        }
        let stops = finished.filter { $0.kind == "stop" }
        XCTAssertEqual(stops.map(\.session), [originalSession, successorSession])
        XCTAssertEqual(stops.map(\.source), [stock.source, successorSource])
        XCTAssertEqual(stops.map(\.status), [204, 204])
        XCTAssertEqual(finished.filter { $0.kind == "watched" }.map(\.item), [stock.episode])

        app.terminate()
        app.launchArguments = settings + ["-replace_skip_outro_with_next_up", "NO"]
        app.launch()
        let disabledStart = try await stockCreditsReceipt(at: address).count
        playOriginal()
        let disabledSession = try await verifySkip(after: disabledStart)
        XCTAssertNotEqual(disabledSession, originalSession)
        XCTAssertFalse(next.waitForExistence(timeout: 3), "Automatic Credits still seeks when the early offer is disabled.")
        tap(app.revealPlayerCloseControl())
        let disabled = try await stockCreditsReceipt(at: address) {
            $0.contains { $0.kind == "stop" && $0.session == disabledSession }
        }.dropFirst(disabledStart)
        let disabledStop = try XCTUnwrap(disabled.first { $0.kind == "stop" })
        XCTAssertEqual(disabledStop.source, stock.source)
        XCTAssertEqual(disabledStop.status, 204)
        let stoppedAt = try XCTUnwrap(disabledStop.ticks)
        XCTAssertGreaterThan(stoppedAt, stock.introEnd)
        XCTAssertLessThan(stoppedAt, stock.runtime)
        XCTAssertEqual(disabled.filter { $0.kind == "stop" }.map(\.session), [disabledSession])
        XCTAssertEqual(disabled.filter { $0.kind == "watched" }.map(\.item), [stock.episode])
        XCTAssertFalse(disabled.contains { $0.item == successor })
    }

    func testStockJellyfinEarlyNextUpOnIPhone() async throws {
        let environment = ProcessInfo.processInfo.environment
        let address = try fixture("MOONFIN_IPHONE_EARLY_NEXT_URL")
        let scenario = try XCTUnwrap(environment["MOONFIN_IPHONE_EARLY_NEXT_CASE"])
        let password = try XCTUnwrap(environment["MOONFIN_IPHONE_EARLY_NEXT_PASSWORD"])
        let stock = try JSONDecoder().decode(StockCreditsFixture.self,
            from: await stockCreditsResponse("intro-episode", at: address))
        let editsSettings = scenario == "early-settings"
        let off = scenario == "early-off"
        let automatic = scenario == "early-auto"
        let noSuccessor = scenario == "early-no-next"
        let refusesStop = scenario == "early-refuse"
        let countdown = scenario == "early-iphone-countdown"
        let advances = ["early-next", "early-refuse", "early-iphone-countdown"].contains(scenario)
        XCTAssertEqual(stock.markerType, "Outro")
        XCTAssertEqual(stock.edlStart, 60_000_000)
        XCTAssertEqual(stock.introEnd, 360_000_000)

        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "lastUsed",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-resumePlayback", "YES", "-applyEDL", "YES",
                               "-maximumBitrate", "0", "-autoplayNextEpisode", countdown ? "YES" : "NO",
                               "-playback.nextUpDisplay", "extended", "-playback.nextUpTimeout", countdown ? "10000" : "0",
                               "-siloMediaSegmentActions", automatic ? "intro:askToSkip,outro:skip" : "intro:askToSkip,outro:askToSkip"]
        if !editsSettings {
            app.launchArguments += ["-replace_skip_outro_with_next_up", off || automatic ? "NO" : "YES"]
        }
        if let autoHide = environment["MOONFIN_IPHONE_TEST_SKIP_AUTO_HIDE"] {
            app.launchArguments += ["-playback.mediaSegmentAutoHide", autoHide]
        }
        app.launch()
        defer { app.terminate() }
        authenticate(in: app, at: address, provider: "Jellyfin", username: "viewer", password: password)

        let passwordSheet = app.sheets["Save Password?"]
        let decline = passwordSheet.buttons["Not Now"]
        if passwordSheet.exists, decline.isHittable {
            decline.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(passwordSheet.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10), app.debugDescription)

        if editsSettings {
            let toggle = openStockIPhoneEarlyNextUpSettings(in: app)
            XCTAssertEqual(toggle.value as? String, "0")
            tap(toggle.switches.firstMatch.exists ? toggle.switches.firstMatch : toggle)
            XCTAssertEqual(toggle.value as? String, "1")
            app.terminate()
            app.launch()
            XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertEqual(openStockIPhoneEarlyNextUpSettings(in: app).value as? String, "1")
        }

        let searchTab = app.tabBars.buttons["Search"].firstMatch
        tap(searchTab.exists ? searchTab : app.buttons["Search"].firstMatch)
        let search = app.searchFields.firstMatch
        tap(search)
        search.typeText("Anchor House")
        tap(app.buttons["catalog.item.\(stock.series)"].firstMatch)
        let play = app.buttons["detail.play-container"].firstMatch
        reveal(play, in: app)
        tap(play)

        let opened = try await stockCreditsReceipt(at: address) { events in
            events.contains { $0.kind == "start" && $0.item == stock.episode }
                && events.contains { $0.kind == "segments" && $0.item == stock.episode && $0.status == 200 }
        }
        let start = try XCTUnwrap(opened.first { $0.kind == "start" })
        let session = try XCTUnwrap(start.session)
        XCTAssertEqual(start.item, stock.episode)
        XCTAssertEqual(start.source, stock.source)
        XCTAssertEqual(start.ticks, stock.edlStart)
        XCTAssertEqual(start.method, "DirectPlay")
        XCTAssertEqual(start.status, 204)
        XCTAssertTrue(opened.contains { $0.kind == "edl" && $0.source == stock.source && $0.status == 200 })
        XCTAssertTrue(opened.contains { $0.kind == "media" && $0.source == stock.source && $0.status == 206 })

        let next = app.buttons["playback.next-up.play"].firstMatch
        let credits = app.buttons["Skip Credits"].firstMatch
        let native = app.buttons.matching(NSPredicate(format: "identifier == %@", "Play/Pause"))
        let nativePause = native.matching(NSPredicate(format: "label == %@", "Pause")).firstMatch
        let nativePlay = native.matching(NSPredicate(format: "label == %@", "Play")).firstMatch

        func pauseOriginal() async throws -> StockCreditsReceipt.Event {
            PlaybackChromeUITests.tapNativeTransport(nativePause, until: nativePlay, in: app)
            let paused = try await stockCreditsReceipt(at: address) {
                $0.contains { $0.kind == "progress" && $0.session == session && $0.paused == true }
            }
            let pause = try XCTUnwrap(paused.last { $0.kind == "progress" && $0.session == session && $0.paused == true })
            XCTAssertEqual(pause.source, stock.source)
            return pause
        }

        if off || noSuccessor || automatic {
            if noSuccessor { XCTAssertNil(stock.next) }
            if automatic {
                let skipped = try await stockCreditsReceipt(at: address) {
                    $0.contains { $0.kind == "progress" && $0.session == session && $0.ticks == stock.introEnd && $0.paused == false }
                        && $0.contains { $0.kind == "watched" && $0.item == stock.episode && $0.status == 200 }
                }
                XCTAssertEqual(skipped.filter { $0.kind == "watched" }.map(\.item), [stock.episode])
                XCTAssertFalse(credits.exists)
            } else {
                XCTAssertTrue(credits.waitForExistence(timeout: 8), app.debugDescription)
            }
            XCTAssertFalse(next.exists)
            let pause = try await pauseOriginal()
            let position = try XCTUnwrap(pause.ticks)
            XCTAssertGreaterThanOrEqual(position, automatic ? stock.introEnd : stock.edlStart)
            if !automatic { XCTAssertLessThan(position, stock.introEnd) }
            tap(app.revealPlayerCloseControl())
            XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
            let finished = try await stockCreditsReceipt(at: address) {
                $0.contains { $0.kind == "stop" && $0.session == session }
            }
            XCTAssertEqual(finished.filter { $0.kind == "watched" }.map(\.item), automatic ? [stock.episode] : [])
            XCTAssertEqual(finished.first { $0.kind == "stop" }?.ticks, position)
            XCTAssertFalse(finished.contains { $0.item == stock.next })
            return
        }

        let successor = try XCTUnwrap(stock.next)
        let successorSource = try XCTUnwrap(stock.nextSource)
        XCTAssertTrue(next.waitForExistence(timeout: 8), "The eligible successor should replace the playable Credits offer.")
        XCTAssertTrue(next.label.contains("Evening Watch"), next.label)
        XCTAssertTrue(next.isEnabled)
        XCTAssertFalse(credits.exists)
        let beforeChoice = try await stockCreditsReceipt(at: address)
        XCTAssertFalse(beforeChoice.contains {
            $0.kind == "watched" || $0.kind.hasPrefix("stop") || $0.item == successor || $0.ticks == stock.introEnd
        })

        if advances {
            if countdown {
                XCTAssertTrue(app.descendants(matching: .any)["playback.next-up.countdown"].firstMatch.exists)
            } else {
                let pause = try await pauseOriginal()
                XCTAssertLessThan(try XCTUnwrap(pause.ticks), stock.introEnd)
                tap(next)
            }
            let waiting = try await stockCreditsReceipt(at: address) {
                $0.contains { $0.kind == "stop-request" }
            }
            let pending = waiting.filter { $0.kind == "stop-request" }
            XCTAssertEqual(pending.count, 1)
            XCTAssertEqual(pending.first?.item, stock.episode)
            XCTAssertEqual(pending.first?.source, stock.source)
            XCTAssertEqual(pending.first?.session, session)
            XCTAssertEqual(pending.first?.ticks, stock.runtime)
            try await Task.sleep(for: .milliseconds(350))
            let held = try await stockCreditsReceipt(at: address)
            XCTAssertFalse(held.contains { $0.kind == "watched" || $0.kind == "stop" || $0.item == successor })
            _ = try await stockCreditsResponse("release-marker-stop", at: address, method: "POST", status: 204)
            if refusesStop {
                XCTAssertTrue(app.alerts["Playback Unavailable"].waitForExistence(timeout: 8), app.debugDescription)
                let refused = try await stockCreditsReceipt(at: address) {
                    $0.contains { $0.kind == "stop" && $0.session == session }
                }
                XCTAssertEqual(refused.first { $0.kind == "stop" }?.status, 401)
                XCTAssertFalse(refused.contains { $0.item == successor || $0.kind == "watched" })
                return
            }
            let openedNext = try await stockCreditsReceipt(at: address) {
                $0.contains { $0.kind == "start" && $0.item == successor }
            }
            let transitions = openedNext.filter { ["negotiate", "start", "stop"].contains($0.kind) }
            XCTAssertEqual(transitions.map(\.kind), ["negotiate", "start", "stop", "negotiate", "start"])
            XCTAssertEqual(transitions.map(\.item), [stock.episode, stock.episode, stock.episode, successor, successor])
            let originalStop = try XCTUnwrap(transitions.first { $0.kind == "stop" })
            XCTAssertEqual(originalStop.status, 204)
            XCTAssertEqual(originalStop.session, session)
            XCTAssertEqual(originalStop.source, stock.source)
            XCTAssertEqual(originalStop.ticks, stock.runtime)
            let startedNext = try XCTUnwrap(transitions.last)
            XCTAssertEqual(startedNext.source, successorSource)
            XCTAssertEqual(startedNext.ticks, 0)
            XCTAssertNotEqual(startedNext.session, session)
            XCTAssertEqual(startedNext.method, "DirectPlay")
            XCTAssertTrue(openedNext.contains { $0.kind == "media" && $0.item == successor && $0.source == successorSource })
            return
        }

        let pause = try await pauseOriginal()
        let position = try XCTUnwrap(pause.ticks)
        XCTAssertGreaterThanOrEqual(position, stock.edlStart)
        XCTAssertLessThan(position, stock.introEnd)
        if scenario == "early-back" { tap(app.buttons["playback-close"]) }
        else { tap(app.buttons["playback.next-up.dismiss"].firstMatch) }
        XCTAssertTrue(next.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(credits.exists)
        XCTAssertTrue(nativePlay.exists)
        let dismissed = try await stockCreditsReceipt(at: address)
        XCTAssertFalse(dismissed.contains { $0.kind == "watched" || $0.kind.hasPrefix("stop") || $0.item == successor })
        PlaybackChromeUITests.tapNativeTransport(nativePlay, until: nativePause, in: app)
        let resumed = try await stockCreditsReceipt(at: address) {
            $0.dropFirst(dismissed.count).contains { $0.kind == "progress" && $0.session == session && $0.paused == false }
        }
        let resume = try XCTUnwrap(resumed.dropFirst(dismissed.count).first {
            $0.kind == "progress" && $0.session == session && $0.paused == false
        })
        XCTAssertEqual(resume.source, stock.source)
        XCTAssertEqual(Double(try XCTUnwrap(resume.ticks)), Double(position), accuracy: 2_500_000)
        XCTAssertFalse(next.exists)
        XCTAssertFalse(credits.exists)
        PlaybackChromeUITests.tapNativeTransport(nativePause, until: nativePlay, in: app)
        let close = app.playerCloseControl
        for _ in 0..<3 where !close.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.6)).tap()
            _ = close.waitForExistence(timeout: 2)
        }
        tap(close)
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        let closed = try await stockCreditsReceipt(at: address) { $0.contains { $0.kind == "stop" && $0.session == session } }
        XCTAssertFalse(closed.contains { $0.kind == "watched" || $0.item == successor })
        let stop = try XCTUnwrap(closed.first { $0.kind == "stop" && $0.session == session })
        XCTAssertEqual(stop.status, 204)
        XCTAssertLessThan(try XCTUnwrap(stop.ticks), stock.introEnd)
    }

    private func openStockIPhoneEarlyNextUpSettings(in app: XCUIApplication) -> XCUIElement {
        let settings = app.tabBars.buttons["Settings"].firstMatch
        tap(settings.exists ? settings : app.buttons["Settings"].firstMatch)
        let search = app.searchFields.firstMatch
        tap(search)
        search.typeText("Replace Skip Credits")
        let result = app.buttons["settings.search.result.replace-credits-with-next-up"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 5), "Jellyfin iPhone needs the normal Replace Skip Credits setting.")
        tap(result)
        let toggle = app.switches["settings.playback.replaceCreditsWithNextUp"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 6))
        return toggle
    }

    func testStockJellyfinPlaybackAutomationBelongsToEachSignedInProfile() throws {
        let env = ProcessInfo.processInfo.environment
        guard let rawAddress = env["MOONFIN_LIVE_JELLYFIN_URL"],
              let address = URL(string: rawAddress), address.host == "127.0.0.1",
              let first = env["MOONFIN_LIVE_AUTOMATION_FIRST_USER"], let second = env["MOONFIN_LIVE_AUTOMATION_SECOND_USER"],
              let library = env["MOONFIN_LIVE_EPISODE_BROWSER_LIBRARY"],
              let series = env["MOONFIN_LIVE_EPISODE_BROWSER_SERIES"],
              let successor = env["MOONFIN_LIVE_EPISODE_BROWSER_SECOND_TITLE"] else {
            throw XCTSkip("Run the disposable two-user Jellyfin playback-automation suite.")
        }
        let app = signIn(at: address, provider: "Jellyfin", username: first, playbackArguments: [])
        openAutomationSettings(in: app)
        let autoplay = automationSetting("settings.autoplayNextEpisode", in: app)
        if autoplay.value as? String == "1" {
            let control = autoplay.switches.firstMatch
            if control.exists { tap(control) }
            else { autoplay.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap() }
        }
        XCTAssertEqual(autoplay.value as? String, "0")
        pickAutomationChoice("Minimal", setting: "settings.playback.nextUpDisplay", in: app)
        pickAutomationChoice("Off", setting: "settings.playback.nextUpTimeout", in: app)
        pickAutomationChoice("After 3 Episodes", setting: "settings.stillWatching", in: app)
        expectValue("Minimal", on: automationSetting("settings.playback.nextUpDisplay", in: app))

        openAccountSwitch(in: app)
        authenticate(in: app, at: address, provider: "Jellyfin", username: second)
        openAutomationSettings(in: app)
        expectValue("Extended", on: automationSetting("settings.playback.nextUpDisplay", in: app))
        expectValue("7 seconds", on: automationSetting("settings.playback.nextUpTimeout", in: app))
        XCTAssertEqual(automationSetting("settings.autoplayNextEpisode", in: app).value as? String, "1")
        pickAutomationChoice("Disabled", setting: "settings.playback.nextUpDisplay", in: app)

        app.terminate()
        app.launch()
        selectSavedFixtureProfile(first, in: app)
        openAutomationSettings(in: app)
        expectValue("Minimal", on: automationSetting("settings.playback.nextUpDisplay", in: app))
        expectValue("Off", on: automationSetting("settings.playback.nextUpTimeout", in: app))
        XCTAssertEqual(automationSetting("settings.autoplayNextEpisode", in: app).value as? String, "0")
        let stillWatching = automationSetting("settings.stillWatching", in: app)
        XCTAssertTrue((stillWatching.value as? String)?.contains("3 Episodes") == true)
        playStockFixtureSeries(library: library, series: series, in: app)
        let manualNext = app.buttons["playback.next-up.play"]
        XCTAssertTrue(manualNext.waitForExistence(timeout: 16), app.debugDescription)
        XCTAssertTrue(manualNext.label.contains(successor))
        XCTAssertFalse(app.staticTexts["playback.next-up.episode-number"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["playback.next-up.countdown"].firstMatch.exists)
        tap(app.revealPlayerCloseControl())

        openAutomationSettings(in: app)
        openAccountSwitch(in: app)
        selectSavedFixtureProfile(second, in: app)
        openAutomationSettings(in: app)
        expectValue("Disabled", on: automationSetting("settings.playback.nextUpDisplay", in: app))
        playStockFixtureSeries(library: library, series: series, in: app)
        expectValue(successor, on: app.buttons["playback.queue"])
        XCTAssertFalse(manualNext.exists)
        XCTAssertTrue(app.buttons["playback.speed"].waitForExistence(timeout: 10), app.debugDescription)
        tap(app.revealPlayerCloseControl())
    }

    private func selectSavedFixtureProfile(_ name: String, in app: XCUIApplication) {
        let profile = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        reveal(profile, in: app, attempts: 22)
        tap(profile)
    }

    private func openAutomationSettings(in app: XCUIApplication) {
        selectAutomationTab("Settings", in: app)
    }

    private func selectAutomationTab(_ name: String, in app: XCUIApplication) {
        let tab = UIDevice.current.userInterfaceIdiom == .pad
            ? app.buttons.matching(NSPredicate(format: "label == %@", name)).firstMatch
            : app.tabBars.buttons[name].firstMatch
        for _ in 0..<4 where !tab.isHittable { app.swipeDown() }
        XCTAssertTrue(tab.isHittable, app.debugDescription)
        let destination = app.navigationBars[name]
        tab.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        if !destination.waitForExistence(timeout: 3) {
            XCUIDevice.shared.press(.home)
            app.activate()
            tap(tab)
        }
        XCTAssertTrue(destination.waitForExistence(timeout: 8), app.debugDescription)
    }

    private func openAccountSwitch(in app: XCUIApplication) {
        let button = app.buttons["Switch or Add Account"].firstMatch
        for _ in 0..<8 where !button.isHittable { app.swipeDown() }
        tap(button)
    }

    private func automationSetting(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        let setting = app.descendants(matching: .any)[identifier].firstMatch
        for _ in 0..<6 where !setting.isHittable { app.swipeUp() }
        for _ in 0..<7 where !setting.isHittable { app.swipeDown() }
        XCTAssertTrue(setting.isHittable, app.debugDescription)
        return setting
    }

    private func pickAutomationChoice(_ name: String, setting identifier: String, in app: XCUIApplication) {
        tap(automationSetting(identifier, in: app))
        tap(app.buttons[name].firstMatch)
    }

    private func playStockFixtureSeries(library: String, series: String, in app: XCUIApplication) {
        selectAutomationTab("Libraries", in: app)
        tap(app.buttons["catalog.library.\(library)"].firstMatch)
        tap(app.buttons["catalog.item.\(series)"].firstMatch)
        tap(app.buttons["detail.play-container"])
        XCTAssertTrue(app.descendants(matching: .any)["playback-screen"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
    }

    func testCarriesExplicitAudioAndFullCaptionsToNewAuthorizedStreamIDs() async throws {
        let address = try fixture("MOONFIN_EPISODE_TRACK_CARRY_FIXTURE_URL")
        let app = openPlayer(at: address, provider: "Jellyfin")
        let initial = try await receipt(at: address) { $0.transport.last == "start/episode-current" }
        let audio = app.buttons["playback.audioTracks"]
        let subtitle = app.buttons["playback.externalSubtitles"]

        expectValue("English", on: audio)
        let japanese = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Japanese")).firstMatch
        openPlayerControl(audio, revealing: japanese, in: app)
        tap(japanese)
        expectValue("Japanese", on: audio)
        let french = app.buttons["French Full Captions"].firstMatch
        openPlayerControl(subtitle, revealing: french, in: app)
        tap(french)
        let oldCue = app.staticTexts.matching(NSPredicate(format: "label == %@", "Full French cue from the first episode")).firstMatch
        XCTAssertTrue(oldCue.waitForExistence(timeout: 8), app.debugDescription)

        pickSecondSeasonEpisode("episode-picked", in: app)
        let changed = try await receipt(at: address) { $0.transport.last == "start/episode-picked" }
        XCTAssertEqual(changed.transport, initial.transport + ["stop/episode-current", "negotiate/episode-picked", "start/episode-picked"])
        let oldStart = try XCTUnwrap(changed.events.first(where: { $0.event == "start" && $0.item == "episode-current" })?.ticks)
        let oldStop = try XCTUnwrap(changed.events.first(where: { $0.event == "stop" && $0.item == "episode-current" })?.ticks)
        let newStart = try XCTUnwrap(changed.events.first(where: { $0.event == "start" && $0.item == "episode-picked" })?.ticks)
        XCTAssertEqual(Double(oldStart), 20_000_000, accuracy: 1_000_000)
        XCTAssertGreaterThan(oldStop, oldStart)
        XCTAssertEqual(Double(newStart), 70_000_000, accuracy: 1_000_000)
        expectValue("Japanese", on: audio)
        expectValue("French Full Captions", on: subtitle)
        let newCue = app.staticTexts.matching(NSPredicate(format: "label == %@", "Full French cue from the second episode")).firstMatch
        XCTAssertTrue(newCue.waitForExistence(timeout: 8), app.debugDescription)
        let delivered = try await receipt(at: address)
        XCTAssertEqual(delivered.events.filter { $0.event == "caption" }.map(\.item),
                       ["episode-current/12", "episode-picked/32"])
        tap(app.revealPlayerCloseControl())
    }

    func testStockPlexEpisodePickerCarriesTheExplicitAudioToTheReorderedDirectFile() async throws {
        try await verifyStockPlexEpisodePicker(fixture: "MOONFIN_STOCK_PLEX_EPISODE_AUDIO_URL")
    }

    func testStockPlexCappedEpisodePickerCarriesExplicitAudioAfterConfirmedOldStop() async throws {
        try await verifyStockCappedEpisodeAudio(.chosen)
    }

    func testStockPlexCappedEpisodePickerKeepsSavedAudioForAmbiguousChoices() async throws {
        try await verifyStockCappedEpisodeAudio(.ambiguous)
    }

    func testStockPlexCappedEpisodePickerKeepsSavedAudioWhenNoChoiceWasMade() async throws {
        try await verifyStockCappedEpisodeAudio(.untouched)
    }

    func testStockPlexCappedEpisodePickerKeepsPrimarySubtitlesOffAndPreservesTheSavedTrackForReopen() async throws {
        try await verifyStockCappedEpisodeAudio(.untouched, carriesSubtitleOff: true)
    }

    func testStockPlexCappedEpisodePickerCarriesPrimarySubtitlesOffWithExplicitAudio() async throws {
        try await verifyStockCappedEpisodeAudio(.chosen, carriesSubtitleOff: true)
    }

    func testStockPlexCappedEpisodePickerRendersTheNamedSRTAndPreservesItsSavedCaption() async throws {
        try await verifyStockCappedEpisodeAudio(.chosen, namedSubtitle: .chosen)
    }

    func testStockPlexCappedEpisodePickerKeepsTheSavedSRTWhenNamedFullCaptionsAreAmbiguous() async throws {
        try await verifyStockCappedEpisodeAudio(.untouched, namedSubtitle: .ambiguous)
    }

    func testStockPlexCappedEpisodePickerRestoresTheSavedSRTWhenTheChosenSidecarIsUnavailable() async throws {
        try await verifyStockCappedEpisodeAudio(.untouched, namedSubtitle: .unavailable)
    }

    func testStockPlexCappedEpisodePickerReportsRefusedAudioWithoutOpeningAnEncoder() async throws {
        try await verifyStockCappedEpisodeAudio(.preferenceRefused)
    }

    func testStockPlexCappedEpisodePickerDoesNotOpenAfterRefusedOldEncoderRelease() async throws {
        try await verifyStockCappedEpisodeAudio(.releaseRefused)
    }

    func testStockPlexCappedEpisodePickerDoesNotOpenAfterRefusedOldTimelineStop() async throws {
        try await verifyStockCappedEpisodeAudio(.stopRefused)
    }

    func testStockPlexDirectSplitEpisodePickerWaitsForStopAndResumesThePickedOriginal() async throws {
        try await verifyStockPlexDirectEpisodePicker(.splitToSplit, refusesStop: false)
    }

    func testStockPlexDirectSplitEpisodePickerKeepsTheChosenEpisodeUnopenedWhenStopIsRefused() async throws {
        try await verifyStockPlexDirectEpisodePicker(.splitToSplit, refusesStop: true)
    }

    func testStockPlexDirectEpisodePickerSingleToSplitWaitsForStopAndUsesTheSavedBookmark() async throws {
        try await verifyStockPlexDirectEpisodePicker(.singleToSplit, refusesStop: false)
    }

    func testStockPlexDirectEpisodePickerSingleToSplitKeepsTheChosenEpisodeUnopenedWhenStopIsRefused() async throws {
        try await verifyStockPlexDirectEpisodePicker(.singleToSplit, refusesStop: true)
    }

    func testStockPlexDirectEpisodePickerSplitToSingleWaitsForStopAndUsesTheSavedBookmark() async throws {
        try await verifyStockPlexDirectEpisodePicker(.splitToSingle, refusesStop: false)
    }

    func testStockPlexDirectEpisodePickerSplitToSingleKeepsTheChosenEpisodeUnopenedWhenStopIsRefused() async throws {
        try await verifyStockPlexDirectEpisodePicker(.splitToSingle, refusesStop: true)
    }

    func testStockPlexDirectEpisodePickerCarriesExplicitSubtitleOffAcrossTheSplitFiles() async throws {
        try await verifyStockPlexDirectEpisodePicker(.singleToSplit, refusesStop: false, splitSubtitles: .off)
    }

    func testStockPlexDirectEpisodePickerKeepsTheSplitFilesSavedSubtitlesWithoutAnExplicitChoice() async throws {
        try await verifyStockPlexDirectEpisodePicker(.singleToSplit, refusesStop: false, splitSubtitles: .saved)
    }

    func testStockPlexDirectEpisodePickerDoesNotCarrySubtitleOffAfterARefusedStop() async throws {
        try await verifyStockPlexDirectEpisodePicker(.singleToSplit, refusesStop: true, splitSubtitles: .off)
    }

    private enum StockDirectSplitSubtitles {
        case off, saved

        var fixture: String { "MOONFIN_STOCK_PLEX_MANUAL_DIRECT_SPLIT_SUBTITLE_OFF_URL" }
    }

    private enum StockDirectEpisodeShapes {
        case splitToSplit, singleToSplit, splitToSingle
    }

    private func verifyStockPlexDirectEpisodePicker(_ shapes: StockDirectEpisodeShapes, refusesStop: Bool,
                                                   splitSubtitles: StockDirectSplitSubtitles? = nil) async throws {
        if splitSubtitles != nil { continueAfterFailure = false }
        let address = try fixture(splitSubtitles?.fixture ?? (shapes == .splitToSplit
                                  ? "MOONFIN_STOCK_PLEX_DIRECT_SPLIT_NEXT_UP_URL"
                                  : "MOONFIN_STOCK_PLEX_MANUAL_DIRECT_MIXED_URL"))
        let (data, response) = try await URLSession.shared.data(from: address.appending(path: "fixture/episode-audio"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let stock = try JSONDecoder().decode(StockPlexEpisodeAudio.self, from: data)
        XCTAssertEqual(stock.episodes.count, 2)
        let first = try XCTUnwrap(stock.episodes.first)
        let next = try XCTUnwrap(stock.episodes.last)
        XCTAssertEqual(first.splitParts?.count, shapes == .singleToSplit ? nil : 2)
        XCTAssertEqual(next.splitParts?.count, shapes == .splitToSingle ? nil : 2)
        XCTAssertEqual(next.bookmark, 65_000)
        let originalPart = first.splitParts?.last?.part ?? first.part
        let selectedPart = next.splitParts?.last?.part ?? next.part
        let successorIDs = Set(next.splitParts?.map { $0.part } ?? [next.part])
        let playbackArguments = ["-autoplayNextEpisode", "NO", "-playback.nextUpDisplay", "disabled",
                                 "-playback.skipBackSeconds", "60"]
        let app = openStockPlexEpisode(at: address, stock: stock, episode: first, playbackArguments: playbackArguments)
        defer { app.terminate() }
        try await captureSplitDirectPicture(channel: 2, name: "Original Direct picture before Episodes selection")
        let pause = app.buttons["Pause"].firstMatch
        if !pause.exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.60)).tap() }
        tap(pause)
        let playing = try await stockNextUpState(at: address) { rows in
            rows.contains { $0.event == "part" && $0.item == originalPart }
                && rows.contains { $0.event == "paused" && $0.item == first.id }
        }
        let old = try XCTUnwrap(playing.first { $0.event == "playing" && $0.item == first.id })
        let parked = try XCTUnwrap(playing.last { $0.event == "paused" && $0.item == first.id }?.time.flatMap(Double.init))
        XCTAssertEqual(old.time, "62000")
        XCTAssertEqual(Set(playing.filter { $0.event == "part" }.map(\.item)), [originalPart])

        if let splitSubtitles {
            expectCaption(try XCTUnwrap(first.cue), in: app)
            if splitSubtitles == .off {
                let subtitles = app.buttons["playback.externalSubtitles"]
                chooseNativeCaption("Off", on: subtitles, in: app)
                XCTAssertTrue(app.staticTexts["playback.subtitleText"].waitForNonExistence(timeout: 5))
            }
        }
        openEpisodesSheet(in: app)
        let browser = app.navigationBars["Episodes"]
        let target = app.buttons["playback.episodes.item.\(next.id)"]
        if !refusesStop {
            tap(app.buttons["playback.episodes.item.\(first.id)"])
            XCTAssertTrue(browser.waitForNonExistence(timeout: 8))
            openEpisodesSheet(in: app)
            tap(app.buttons["playback.episodes.season.\(next.season)"])
            XCTAssertTrue(target.waitForExistence(timeout: 8))
            tap(browser.buttons["Done"])
            XCTAssertTrue(browser.waitForNonExistence(timeout: 8))
            let unchanged = try await stockNextUpState(at: address)
            XCTAssertFalse(unchanged.contains { $0.event == "stop-requested" || $0.item == next.id
                || ($0.event == "part" && successorIDs.contains($0.item)) })
            openEpisodesSheet(in: app)
        }
        if !target.exists { tap(app.buttons["playback.episodes.season.\(next.season)"]) }
        tap(target)
        XCTAssertTrue(browser.waitForNonExistence(timeout: 8))

        let requested = try await stockNextUpState(at: address) { rows in
            rows.contains { $0.event == "stop-requested" && $0.session == old.session }
        }
        let stop = try XCTUnwrap(requested.first { $0.event == "stop-requested" && $0.item == first.id })
        XCTAssertEqual(stop.session, old.session)
        XCTAssertEqual(try XCTUnwrap(stop.time.flatMap(Double.init)), parked, accuracy: 750)
        XCTAssertFalse(requested.contains { $0.event == "part" && successorIDs.contains($0.item) })
        if refusesStop {
            let unavailable = app.alerts["Playback Unavailable"]
            XCTAssertTrue(unavailable.waitForExistence(timeout: 8))
            XCTAssertTrue(unavailable.staticTexts["Plex couldn’t confirm that the previous episode stopped."].exists)
            let blocked = try await stockNextUpState(at: address) { rows in
                rows.contains { $0.event == "stop-rejected" && $0.item == first.id }
            }
            XCTAssertEqual(blocked.filter { $0.event == "stop-requested" && $0.item == first.id }.count, 1)
            XCTAssertFalse(blocked.contains { $0.item == next.id || ($0.event == "part" && successorIDs.contains($0.item)) })
            XCTAssertFalse(blocked.contains { $0.event.contains("encoder") || $0.event.contains("preference-write") })
            return
        }
        XCTAssertFalse(requested.contains { $0.event == "stopped" })
        try await markStockNextUp(at: address, path: "fixture/next-up-release-stop")
        let launched = try await stockNextUpState(at: address) { rows in
            rows.contains { $0.event == "playing" && $0.item == next.id }
                && rows.contains { $0.event == "part" && $0.item == selectedPart }
        }
        let stopped = try XCTUnwrap(launched.first { $0.event == "stopped" && $0.session == old.session })
        let firstRead = try XCTUnwrap(launched.first { $0.event == "part" && successorIDs.contains($0.item) })
        XCTAssertEqual(firstRead.item, selectedPart)
        XCTAssertLessThan(try XCTUnwrap(stopped.recordedAt), try XCTUnwrap(firstRead.recordedAt))
        XCTAssertEqual(launched.filter { $0.event == "stop-requested" && $0.item == first.id }.count, 1)
        XCTAssertEqual(launched.filter { $0.event == "stopped" && $0.item == first.id }.count, 1)
        let successor = try XCTUnwrap(launched.first { $0.event == "playing" && $0.item == next.id })
        XCTAssertEqual(successor.time, "65000")
        XCTAssertNotEqual(successor.session, old.session)
        XCTAssertEqual(Set(launched.filter { $0.event == "part" && successorIDs.contains($0.item) }.map(\.item)), [selectedPart])
        XCTAssertFalse(launched.contains { $0.event.contains("encoder") || $0.event.contains("preference-write") })
        try await captureSplitDirectPicture(channel: shapes == .splitToSingle ? 0 : 1,
                                            name: "Picked Direct original at the saved bookmark")
        if let splitSubtitles {
            try await verifyPickedSplitSubtitles(splitSubtitles, app: app, address: address, stock: stock,
                                                 picked: next, session: successor.session, arguments: playbackArguments)
        } else {
            tap(app.revealPlayerCloseControl())
        }
    }

    private func verifyPickedSplitSubtitles(_ choice: StockDirectSplitSubtitles, app: XCUIApplication, address: URL,
                                            stock: StockPlexEpisodeAudio, picked: StockPlexEpisodeAudio.Episode,
                                            session: String?, arguments: [String]) async throws {
        let parts = try XCTUnwrap(picked.splitParts)
        let first = try XCTUnwrap(parts.first)
        let second = try XCTUnwrap(parts.last)
        let expectedCaptions = try Set(parts.map { try XCTUnwrap($0.caption) })
        XCTAssertEqual(expectedCaptions.count, 2)
        if choice == .off { XCTAssertNotNil(second.embeddedCue) }
        try await verifySplitSubtitle(choice, part: second, app: app)

        app.typeKey("j", modifierFlags: [])
        _ = try await stockNextUpState(at: address) { $0.contains { $0.event == "part" && $0.item == first.part } }
        try await captureSplitDirectPicture(channel: 0, name: "First split file after backward seek")
        try await verifySplitSubtitle(choice, part: first, app: app)
        let switched = try await stockNextUpState(at: address)
        XCTAssertEqual(Set(switched.filter { $0.event == "playing" && $0.item == picked.id }.compactMap(\.session)),
                       [try XCTUnwrap(session)])
        let requested = Set(switched.filter { $0.event == "caption" }.map(\.item)).intersection(expectedCaptions)
        XCTAssertEqual(requested, choice == .off ? [] : expectedCaptions)
        XCTAssertFalse(switched.contains { $0.event.contains("encoder") || $0.event.contains("preference-write") })

        tap(app.revealPlayerCloseControl())
        _ = try await stockNextUpState(at: address) {
            $0.contains { $0.event == "stopped" && $0.item == picked.id && $0.session == session
                && ($0.time.flatMap(Int.init) ?? 0) < first.duration }
        }
        if choice == .off {
            app.terminate()
            let reopened = openStockPlexEpisode(at: address, stock: stock, episode: picked, playbackArguments: arguments)
            defer { reopened.terminate() }
            expectCaption(first.cue, in: reopened)
            captureStockToolbar("Saved split caption after independent reopen")
            let saved = try await stockNextUpState(at: address)
            XCTAssertTrue(saved.contains { $0.event == "caption" && $0.item == first.caption })
            XCTAssertFalse(saved.contains { $0.event.contains("encoder") || $0.event.contains("preference-write") })
        }
    }

    private func verifySplitSubtitle(_ choice: StockDirectSplitSubtitles, part: StockPlexEpisodeAudio.Episode.SplitPart,
                                     app: XCUIApplication) async throws {
        if choice == .saved {
            expectCaption(part.cue, in: app)
            captureStockToolbar("Saved caption on split file \(part.part)")
            return
        }
        let subtitles = app.buttons["playback.externalSubtitles"]
        if !subtitles.isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.60)).tap() }
        expectValue("Off", on: subtitles)
        for _ in 0..<3 {
            XCTAssertFalse(app.staticTexts["playback.subtitleText"].exists)
            let screenshot = XCUIScreen.main.screenshot()
            let text = try recognizeNativeCaption(in: screenshot).joined(separator: " ")
            XCTAssertFalse(text.localizedCaseInsensitiveContains(part.cue), text)
            if let embeddedCue = part.embeddedCue {
                XCTAssertFalse(text.localizedCaseInsensitiveContains(embeddedCue), text)
            }
            try await Task.sleep(for: .milliseconds(650))
        }
        captureStockToolbar("Explicit Off with no external or native cue on split file \(part.part)")
    }

    func testStockPlexManualCappedSingleToSplitRejectsTheStaleSelectedOriginal() async throws {
        try await verifyStockPlexManualCappedSingleToSplit(.staleOriginal)
    }

    func testStockPlexManualCappedSingleToSplitWaitsForOldReleaseAndResumesFileTwo() async throws {
        try await verifyStockPlexManualCappedSingleToSplit(.confirmed)
    }

    func testStockPlexManualCappedSingleToSplitBlocksAfterARefusedOldTimeline() async throws {
        try await verifyStockPlexManualCappedSingleToSplit(.timelineRefused)
    }

    func testStockPlexManualCappedSingleToSplitBlocksAfterARefusedOldEncoder() async throws {
        try await verifyStockPlexManualCappedSingleToSplit(.encoderRefused)
    }

    private enum StockManualCappedSingleToSplit {
        case confirmed, staleOriginal, timelineRefused, encoderRefused
    }

    private func verifyStockPlexManualCappedSingleToSplit(_ mode: StockManualCappedSingleToSplit) async throws {
        let address = try fixture("MOONFIN_STOCK_PLEX_MANUAL_CAPPED_MIXED_URL")
        let (data, response) = try await URLSession.shared.data(from: address.appending(path: "fixture/episode-audio"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let stock = try JSONDecoder().decode(StockPlexEpisodeAudio.self, from: data)
        XCTAssertEqual(stock.episodes.count, 2)
        let first = try XCTUnwrap(stock.episodes.first)
        let next = try XCTUnwrap(stock.episodes.last)
        XCTAssertNil(first.splitParts)
        let nextParts = try XCTUnwrap(next.splitParts)
        XCTAssertEqual(nextParts.count, 2)
        XCTAssertEqual(nextParts.first?.duration, 42_000)
        let selectedPart = try XCTUnwrap(nextParts.last)
        XCTAssertEqual(next.bookmark, 65_000)
        let app = openStockPlexEpisode(at: address, stock: stock, episode: first, maximumBitrate: 4_000_000,
                                       playbackArguments: ["-autoplayNextEpisode", "NO", "-playback.nextUpDisplay", "disabled"])
        defer { app.terminate() }

        try await expectNativeCaption(try XCTUnwrap(first.cue), capture: "Old single saved capped caption")
        try await captureSplitDirectPicture(channel: 2, name: "Old capped single picture")
        let pause = app.buttons["Pause"].firstMatch
        if !pause.exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.60)).tap() }
        tap(pause)
        let opening = try await stockNextUpState(at: address) { rows in
            rows.contains { $0.event == "paused" && $0.item == first.id }
                && rows.contains { $0.event == "encoder-first-segment" && $0.item == first.id }
        }
        let logical = try XCTUnwrap(opening.first { $0.event == "playing" && $0.item == first.id })
        let encoder = try XCTUnwrap(opening.first { $0.event == "encoder-started" && $0.item == first.id })
        let bookmark = try XCTUnwrap(opening.last { $0.event == "paused" && $0.item == first.id }?.time.flatMap(Double.init))
        XCTAssertEqual(logical.time, "62000")
        XCTAssertEqual(encoder.session, logical.session)
        XCTAssertTrue(opening.contains { $0.event == "encoder-selected-part" && $0.session == encoder.session && $0.time == first.part })

        func confirmedAbsence(in rows: [StockPlexEpisodeAudio.Event]) throws -> StockPlexEpisodeAudio.Event {
            let receipt = try XCTUnwrap(rows.first { $0.event == "encoder-release-receipt" && $0.session == encoder.session })
            let releasedAt = try XCTUnwrap(receipt.recordedAt)
            return try XCTUnwrap(rows.first {
                $0.event == "encoder-authenticated-playlist" && $0.session == encoder.session && $0.time == "404"
                    && ($0.recordedAt ?? 0) > releasedAt
            })
        }

        openEpisodesSheet(in: app)
        let target = app.buttons["playback.episodes.item.\(next.id)"]
        if !target.exists { tap(app.buttons["playback.episodes.season.\(next.season)"]) }
        tap(target)
        XCTAssertTrue(app.navigationBars["Episodes"].waitForNonExistence(timeout: 8))
        let stopping = try await stockNextUpState(at: address) { rows in
            rows.contains { $0.event == "stop-requested" && $0.session == logical.session }
        }
        let stop = try XCTUnwrap(stopping.first { $0.event == "stop-requested" && $0.session == logical.session })
        XCTAssertEqual(try XCTUnwrap(stop.time.flatMap(Double.init)), bookmark, accuracy: 750)
        XCTAssertFalse(stopping.contains { $0.event == "encoder-decision-requested" && $0.item == next.id })

        if mode == .timelineRefused {
            _ = try await stockNextUpState(at: address) { rows in
                rows.contains { $0.event == "stop-rejected" && $0.item == first.id }
                    && rows.contains { $0.event == "encoder-release-requested" && $0.session == encoder.session }
            }
            try await markStockNextUp(at: address, path: "fixture/next-up-release-encoder")
        } else {
            XCTAssertFalse(stopping.contains { $0.event == "encoder-release-requested" && $0.session == encoder.session })
            try await markStockNextUp(at: address, path: "fixture/next-up-release-stop")
            let releasing = try await stockNextUpState(at: address) { rows in
                rows.contains { $0.event == "encoder-release-requested" && $0.session == encoder.session }
            }
            let accepted = try XCTUnwrap(releasing.first { $0.event == "stopped" && $0.session == logical.session })
            let release = try XCTUnwrap(releasing.first { $0.event == "encoder-release-requested" && $0.session == encoder.session })
            XCTAssertLessThan(try XCTUnwrap(accepted.recordedAt), try XCTUnwrap(release.recordedAt))
            XCTAssertFalse(releasing.contains { $0.event == "encoder-decision-requested" && $0.item == next.id })
            if mode == .encoderRefused {
                _ = try await stockNextUpState(at: address) { rows in
                    rows.contains { $0.event == "encoder-release-rejected" && $0.session == encoder.session }
                }
            } else {
                try await markStockNextUp(at: address, path: "fixture/next-up-release-encoder")
            }
        }

        if mode != .confirmed {
            let unavailable = app.alerts["Playback Unavailable"]
            XCTAssertTrue(unavailable.waitForExistence(timeout: 8))
            let message = mode == .staleOriginal
                ? "Plex couldn’t confirm capped playback for this episode. Reopen the episode to play it."
                : "Plex couldn’t confirm that the previous episode stopped."
            XCTAssertTrue(unavailable.staticTexts[message].exists)
            let blocked = try await stockNextUpState(at: address)
            if mode == .staleOriginal {
                let listing = try XCTUnwrap(blocked.first { $0.event == "picked-stale-original-listed" && $0.item == next.id })
                let confirmation = try XCTUnwrap(blocked.first { $0.event == "picked-stale-original-confirmed" && $0.item == next.id })
                let absence = try confirmedAbsence(in: blocked)
                let absentAt = try XCTUnwrap(absence.recordedAt)
                XCTAssertEqual(listing.time, selectedPart.part)
                XCTAssertEqual(confirmation.time, selectedPart.part)
                XCTAssertLessThan(try XCTUnwrap(confirmation.recordedAt), try XCTUnwrap(stop.recordedAt))
                XCTAssertTrue(blocked.contains {
                    $0.event == "picked-fresh-rendition-read" && $0.item == next.id && ($0.recordedAt ?? 0) > absentAt
                })
            }
            XCTAssertEqual(blocked.filter { $0.event == "stop-requested" && $0.item == first.id }.count, 1)
            XCTAssertEqual(blocked.filter { $0.event == "encoder-release-requested" && $0.session == encoder.session }.count, 1)
            XCTAssertFalse(blocked.contains {
                ($0.item == next.id && ($0.event.hasPrefix("encoder-") || $0.event == "playing"))
                    || $0.event.contains("preference-write") || $0.event == "part"
            })
            return
        }

        let started = try await stockNextUpState(at: address) { rows in
            rows.contains { $0.event == "playing" && $0.item == next.id }
                && rows.contains { $0.event == "encoder-first-segment" && $0.item == next.id }
        }
        let absent = try confirmedAbsence(in: started)
        let decision = try XCTUnwrap(started.first { $0.event == "encoder-decision-requested" && $0.item == next.id })
        let playing = try XCTUnwrap(started.first { $0.event == "playing" && $0.item == next.id })
        XCTAssertLessThan(try XCTUnwrap(absent.recordedAt), try XCTUnwrap(decision.recordedAt))
        XCTAssertEqual(decision.time, "4000")
        XCTAssertEqual(playing.time, "65000")
        XCTAssertNotEqual(playing.session, decision.session)
        XCTAssertNotEqual(playing.session, logical.session)
        XCTAssertEqual(started.filter { $0.event == "stop-requested" && $0.item == first.id }.count, 1)
        XCTAssertEqual(started.filter { $0.event == "encoder-release-requested" && $0.session == encoder.session }.count, 1)
        XCTAssertTrue(started.contains { $0.event == "encoder-selected-part" && $0.session == decision.session && $0.time == selectedPart.part })
        XCTAssertTrue(started.contains {
            $0.event == "encoder-audio-confirmed" && $0.session == decision.session && $0.time == String(selectedPart.defaultAudioID)
        })
        XCTAssertTrue(started.contains {
            $0.event == "encoder-split-caption-confirmed" && $0.session == decision.session && $0.time == String(selectedPart.savedSubtitleID)
        })
        XCTAssertFalse(started.contains { $0.event.contains("preference-write") || $0.event == "part" })
        try await expectNativeCaption("2 file 2", capture: "Picked capped second file saved caption")
        try await captureSplitDirectPicture(channel: 1, name: "Picked capped second original at the bookmark")
        tap(app.revealPlayerCloseControl())
    }

    func testStockPlexCappedSplitEpisodePickerWaitsForTheActiveChildAndResumesFileTwo() async throws {
        try await verifyStockCappedSplitEpisode(.confirmed)
    }

    func testStockPlexCappedSplitEpisodePickerLeavesSuccessorClosedWhenOldTimelineIsRefused() async throws {
        try await verifyStockCappedSplitEpisode(.timelineRefused)
    }

    func testStockPlexCappedSplitEpisodePickerLeavesSuccessorClosedWhenOldChildReleaseIsRefused() async throws {
        try await verifyStockCappedSplitEpisode(.releaseRefused)
    }

    func testStockPlexCappedSplitEpisodePickerVerifiesTheReplacementChildAfterASameFileBurnChange() async throws {
        try await verifyStockCappedSplitEpisode(.replacement)
    }

    private enum StockCappedSplitEpisode {
        case confirmed, replacement, timelineRefused, releaseRefused

        var expectsSuccess: Bool { self == .confirmed || self == .replacement }
    }

    private func verifyStockCappedSplitEpisode(_ mode: StockCappedSplitEpisode) async throws {
        let address = try fixture("MOONFIN_STOCK_PLEX_MANUAL_CAPPED_SPLIT_URL")
        let (data, response) = try await URLSession.shared.data(from: address.appending(path: "fixture/episode-audio"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let stock = try JSONDecoder().decode(StockPlexEpisodeAudio.self, from: data)
        XCTAssertEqual(stock.episodes.count, 2)
        let first = try XCTUnwrap(stock.episodes.first)
        let next = try XCTUnwrap(stock.episodes.last)
        let firstFiles = try XCTUnwrap(first.splitParts)
        let nextFiles = try XCTUnwrap(next.splitParts)
        XCTAssertEqual(firstFiles.count, 2)
        XCTAssertEqual(nextFiles.count, 2)
        XCTAssertEqual(firstFiles.first?.duration, 32_000)
        XCTAssertEqual(nextFiles.first?.duration, 42_000)
        let originalFile = try XCTUnwrap(firstFiles.last)
        let destinationFile = try XCTUnwrap(nextFiles.last)
        let app = openStockPlexEpisode(at: address, stock: stock, episode: first, maximumBitrate: 4_000_000,
                                       playbackArguments: ["-autoplayNextEpisode", "NO", "-playback.nextUpDisplay", "disabled"])
        defer { app.terminate() }

        try await expectNativeCaption(originalFile.cue, capture: "Split original file two")
        let openings = try await stockNextUpState(at: address) { rows in
            rows.contains { $0.event == "encoder-started" && $0.item == first.id }
        }
        let initial = try XCTUnwrap(openings.first { $0.event == "encoder-started" && $0.item == first.id })
        let expectedOldCaption: Int
        if mode == .replacement {
            let alternate = try XCTUnwrap(originalFile.alternateSubtitleTitle)
            expectedOldCaption = try XCTUnwrap(originalFile.alternateSubtitleID)
            chooseNativeCaption(alternate, on: app.buttons["playback.externalSubtitles"], in: app)
            try await expectNativeCaption(try XCTUnwrap(originalFile.alternateCue), capture: "Split replacement burn")
        } else {
            expectedOldCaption = originalFile.savedSubtitleID
        }
        let pause = app.buttons["Pause"].firstMatch
        if !pause.exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.60)).tap() }
        tap(pause)
        let playing = try await stockNextUpState(at: address) { rows in
            rows.contains { $0.event == "paused" && $0.item == first.id }
                && rows.contains { $0.event == "encoder-first-segment" && $0.item == first.id }
        }
        let logical = try XCTUnwrap(playing.first { $0.event == "playing" && $0.item == first.id })
        let old = try XCTUnwrap(playing.last { $0.event == "encoder-started" && $0.item == first.id })
        let playingPosition = try XCTUnwrap(playing.last { $0.event == "paused" && $0.item == first.id }?.time.flatMap(Int.init))
        XCTAssertEqual(logical.time, "62000")
        XCTAssertNotEqual(old.session, logical.session)
        XCTAssertTrue(playing.contains { $0.event == "encoder-selected-part" && $0.session == old.session && $0.time == originalFile.part })
        XCTAssertTrue(playing.contains { $0.event == "encoder-audio-confirmed" && $0.session == old.session && $0.time == String(originalFile.defaultAudioID) })
        XCTAssertTrue(playing.contains { $0.event == "encoder-split-caption-confirmed" && $0.session == old.session && $0.time == String(expectedOldCaption) })
        if mode == .replacement {
            XCTAssertNotEqual(old.session, initial.session)
            XCTAssertTrue(playing.contains { $0.event == "split-caption-verified-readback" && $0.item == first.id && $0.time == String(expectedOldCaption) })
            XCTAssertEqual(playing.filter { $0.event == "encoder-release-requested" && $0.item == first.id }.map(\.session),
                           [initial.session])
            XCTAssertFalse(playing.contains { $0.event == "stopped" })
        }

        openEpisodesSheet(in: app)
        let episodeBrowser = app.navigationBars["Episodes"]
        if mode == .confirmed {
            tap(app.buttons["playback.episodes.item.\(first.id)"])
            XCTAssertTrue(episodeBrowser.waitForNonExistence(timeout: 8))
            openEpisodesSheet(in: app)
            tap(app.buttons["playback.episodes.season.\(next.season)"])
            XCTAssertTrue(app.buttons["playback.episodes.item.\(next.id)"].waitForExistence(timeout: 8))
            tap(episodeBrowser.buttons["Done"])
            XCTAssertTrue(episodeBrowser.waitForNonExistence(timeout: 8))
            let unchanged = try await stockNextUpState(at: address)
            XCTAssertFalse(unchanged.contains { $0.event == "stop-requested" || $0.item == next.id })
            openEpisodesSheet(in: app)
        }
        let target = app.buttons["playback.episodes.item.\(next.id)"]
        if !target.exists { tap(app.buttons["playback.episodes.season.\(next.season)"]) }
        tap(target)
        XCTAssertTrue(episodeBrowser.waitForNonExistence(timeout: 8))

        let requested = try await stockNextUpState(at: address) { rows in
            rows.contains { $0.event == "stop-requested" && $0.item == first.id }
        }
        let stopRequest = try XCTUnwrap(requested.first { $0.event == "stop-requested" && $0.item == first.id })
        XCTAssertEqual(stopRequest.session, logical.session)
        XCTAssertEqual(try XCTUnwrap(stopRequest.time.flatMap(Double.init)), Double(playingPosition), accuracy: 750)
        XCTAssertFalse(requested.contains { $0.item == next.id })
        if mode != .timelineRefused {
            try await markStockNextUp(at: address, path: "fixture/next-up-release-stop")
        }
        let releasing = try await stockNextUpState(at: address) { rows in
            rows.contains { $0.event == "encoder-release-requested" && $0.session == old.session }
        }
        XCTAssertEqual(releasing.filter { $0.event == "encoder-release-requested" && $0.session == old.session }.count, 1)
        if mode.expectsSuccess {
            XCTAssertEqual(releasing.filter { $0.event == "stopped" && $0.session == logical.session }.count, 1)
            XCTAssertFalse(releasing.contains { $0.item == next.id })
        }
        if mode != .releaseRefused {
            try await markStockNextUp(at: address, path: "fixture/next-up-release-encoder")
        }

        if !mode.expectsSuccess {
            let unavailable = app.alerts["Playback Unavailable"]
            XCTAssertTrue(unavailable.waitForExistence(timeout: 10), unavailable.debugDescription)
            XCTAssertTrue(unavailable.staticTexts["Plex couldn’t confirm that the previous episode stopped."].exists)
            let refused = try await stockNextUpState(at: address)
            let reason = mode == .timelineRefused ? "stop-rejected" : "encoder-release-rejected"
            XCTAssertTrue(refused.contains { $0.event == reason && $0.item == first.id })
            XCTAssertEqual(refused.filter { $0.event == "stop-requested" }.count, 1)
            XCTAssertEqual(refused.filter { $0.event == "encoder-release-requested" }.count, 1)
            XCTAssertFalse(refused.contains { $0.item == next.id || $0.event.contains("preference-write") })
            return
        }

        let resumed = try await stockNextUpState(at: address) { rows in
            rows.contains { $0.event == "playing" && $0.item == next.id }
                && rows.contains { $0.event == "encoder-first-segment" && $0.item == next.id }
        }
        let playback = try XCTUnwrap(resumed.first { $0.event == "playing" && $0.item == next.id })
        let freshEncoder = try XCTUnwrap(resumed.first { $0.event == "encoder-started" && $0.item == next.id })
        XCTAssertEqual(playback.time, "65000")
        XCTAssertNotEqual(playback.session, logical.session)
        XCTAssertNotEqual(freshEncoder.session, old.session)
        XCTAssertNotEqual(freshEncoder.session, playback.session)
        try await expectNativeCaption("2 file 2", capture: "Split selected file two")
        XCTAssertTrue(resumed.contains { $0.event == "encoder-selected-part" && $0.session == freshEncoder.session && $0.time == destinationFile.part })
        XCTAssertTrue(resumed.contains { $0.event == "encoder-audio-confirmed" && $0.session == freshEncoder.session && $0.time == String(destinationFile.defaultAudioID) })
        XCTAssertTrue(resumed.contains { $0.event == "encoder-split-caption-confirmed" && $0.session == freshEncoder.session && $0.time == String(destinationFile.savedSubtitleID) })
        let release = try XCTUnwrap(resumed.firstIndex { $0.event == "encoder-release-receipt" && $0.session == old.session })
        let file = try XCTUnwrap(resumed.firstIndex { $0.event == "encoder-decision-requested" && $0.item == next.id })
        let absence = try XCTUnwrap(resumed.firstIndex { $0.event == "encoder-authenticated-playlist" && $0.session == old.session && $0.time == "404" })
        XCTAssertLessThan(release, absence)
        XCTAssertLessThan(absence, file)
        let writes = resumed.filter { $0.event.contains("preference-write") }
        XCTAssertEqual(writes.map(\.item), mode == .replacement ? [originalFile.part] : [])
        XCTAssertEqual(writes.map(\.time), mode == .replacement ? [String(expectedOldCaption)] : [])
        tap(app.revealPlayerCloseControl())
        let finished = try await stockNextUpState(at: address) { rows in
            rows.contains { $0.event == "stopped" && $0.session == playback.session }
        }
        XCTAssertEqual(finished.filter { $0.event == "stopped" && $0.session == logical.session }.count, 1)
        let oldReleases = finished.filter { $0.event == "encoder-release-requested" && $0.item == first.id }
        XCTAssertEqual(oldReleases.map(\.session), mode == .replacement ? [initial.session, old.session] : [old.session])
    }

    private enum StockCappedEpisodeAudio {
        case chosen, ambiguous, untouched, preferenceRefused, releaseRefused, stopRefused
    }

    private enum StockManualCappedNamedSubtitle {
        case chosen, ambiguous, unavailable
    }

    private func verifyStockCappedEpisodeAudio(_ mode: StockCappedEpisodeAudio, carriesSubtitleOff: Bool = false,
                                               namedSubtitle: StockManualCappedNamedSubtitle? = nil) async throws {
        let address = try fixture("MOONFIN_STOCK_PLEX_MANUAL_CAPPED_EPISODE_AUDIO_URL")
        let (data, response) = try await URLSession.shared.data(from: address.appending(path: "fixture/episode-audio"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let stock = try JSONDecoder().decode(StockPlexEpisodeAudio.self, from: data)
        XCTAssertEqual(stock.episodes.count, 2)
        let first = try XCTUnwrap(stock.episodes.first)
        let second = try XCTUnwrap(stock.episodes.last)
        let app = openStockPlexEpisode(at: address, stock: stock, episode: first, maximumBitrate: 4_000_000,
                                       playbackArguments: ["-autoplayNextEpisode", "NO", "-playback.nextUpDisplay", "disabled"])
        defer { app.terminate() }

        let originalCue = try XCTUnwrap(first.cue)
        expectCaption(originalCue, in: app)
        try await expectNativeCaption(originalCue)
        let originalPlayback = try await stockNextUpState(at: address) { events in
            events.contains { $0.event == "playing" && $0.item == first.id }
        }
        let original = try XCTUnwrap(originalPlayback.first { $0.event == "playing" && $0.item == first.id })
        XCTAssertEqual(original.time, "70000")

        let subtitles = app.buttons["playback.externalSubtitles"]
        if carriesSubtitleOff {
            chooseNativeCaption("Off", on: subtitles, in: app)
            XCTAssertTrue(app.staticTexts["playback.subtitleText"].waitForNonExistence(timeout: 5))
        }
        let selectedOriginal: StockPlexEpisodeAudio.Episode.Caption?
        if namedSubtitle != nil {
            let original = try XCTUnwrap(first.alternates?.first { !$0.forced })
            let cue = try XCTUnwrap(original.cue)
            chooseNativeCaption(original.title, on: subtitles, in: app)
            expectCaption(cue, in: app)
            try await expectNativeCaption(cue)
            selectedOriginal = original
        } else {
            selectedOriginal = nil
        }
        let audio = app.buttons["playback.audioTracks"]
        if mode != .untouched {
            let selected = try XCTUnwrap(first.alternateAudioTitle)
            let choice = app.buttons[selected].firstMatch
            openPlayerControl(audio, revealing: choice, in: app)
            tap(choice)
            expectValue(selected, on: audio)
            if let original = selectedOriginal { expectCaption(try XCTUnwrap(original.cue), in: app) }
            if carriesSubtitleOff {
                expectValue("Off", on: subtitles)
                XCTAssertFalse(app.staticTexts["playback.subtitleText"].exists)
            }
        }
        let nativePause = app.buttons["Pause"].firstMatch
        if !nativePause.exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.60)).tap()
        }
        tap(nativePause)
        let ready = try await stockNextUpState(at: address) { events in
            events.contains { $0.event == "paused" && $0.item == first.id }
                && events.filter { $0.event == "encoder-first-segment" && $0.item == first.id }.count == (mode == .untouched ? 1 : 2)
        }
        let paused = try XCTUnwrap(ready.last { $0.event == "paused" && $0.item == first.id })
        let active = try XCTUnwrap(ready.last { $0.event == "encoder-started" && $0.item == first.id })
        let oldParts = mode == .untouched ? [] : [first.part]
        if let selectedOriginal {
            XCTAssertTrue(ready.contains { $0.event == "caption" && $0.item == selectedOriginal.route })
        }
        let episodes = app.navigationBars["Episodes"]
        let current = app.buttons["playback.episodes.item.\(first.id)"]
        let destination = app.buttons["playback.episodes.item.\(second.id)"]

        if mode == .chosen || carriesSubtitleOff {
            openEpisodesSheet(in: app)
            tap(current)
            XCTAssertTrue(episodes.waitForNonExistence(timeout: 8))
            openEpisodesSheet(in: app)
            tap(app.buttons["playback.episodes.season.\(second.season)"])
            XCTAssertTrue(destination.waitForExistence(timeout: 8))
            tap(episodes.buttons["Done"])
            XCTAssertTrue(episodes.waitForNonExistence(timeout: 8))
            let dismissed = try await stockNextUpState(at: address)
            XCTAssertFalse(dismissed.contains { $0.event == "stop-requested" || $0.item == second.id })
            XCTAssertEqual(dismissed.filter { $0.event == "preference-write" }.map(\.item), oldParts)
            if carriesSubtitleOff { XCTAssertFalse(app.staticTexts["playback.subtitleText"].exists) }
            if let selectedOriginal { expectCaption(try XCTUnwrap(selectedOriginal.cue), in: app) }
        }
        openEpisodesSheet(in: app)
        if !destination.exists { tap(app.buttons["playback.episodes.season.\(second.season)"]) }
        tap(destination)
        XCTAssertTrue(episodes.waitForNonExistence(timeout: 8))

        let stopping = try await stockNextUpState(at: address) { events in
            events.contains { $0.event == "stop-requested" && $0.item == first.id }
        }
        let stopRequest = try XCTUnwrap(stopping.first { $0.event == "stop-requested" && $0.item == first.id })
        XCTAssertEqual(stopRequest.session, original.session)
        XCTAssertEqual(Double(stopRequest.time ?? "") ?? 0, Double(paused.time ?? "") ?? 0, accuracy: 750)
        XCTAssertFalse(stopping.contains { $0.item == second.id })
        if mode != .stopRefused {
            XCTAssertFalse(stopping.contains { $0.event == "stopped" && $0.item == first.id })
            try await markStockNextUp(at: address, path: "fixture/next-up-release-stop")
        }

        if mode == .stopRefused || mode == .releaseRefused {
            let unavailable = app.alerts["Playback Unavailable"]
            XCTAssertTrue(unavailable.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(unavailable.staticTexts["Plex couldn’t confirm that the previous episode stopped."].exists)
            let rejected = try await stockNextUpState(at: address, timeout: .seconds(5)) { events in
                events.contains { $0.event == (mode == .stopRefused ? "stop-rejected" : "encoder-release-rejected") }
            }
            XCTAssertEqual(rejected.filter { $0.event == "stop-requested" && $0.item == first.id }.count, 1)
            XCTAssertFalse(rejected.contains { $0.item == second.id })
            XCTAssertEqual(rejected.filter { $0.event == "preference-write" }.map(\.item), oldParts)
            tap(unavailable.buttons["Close Player"])
            XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 8))
            return
        }
        let awaitingRelease = try await stockNextUpState(at: address) { events in
            events.contains { $0.event == "stopped" && $0.item == first.id }
                && events.contains { $0.event == "encoder-release-requested" && $0.session == active.session }
        }
        XCTAssertFalse(awaitingRelease.contains { $0.item == second.id })
        XCTAssertEqual(awaitingRelease.filter { $0.event == "preference-write" }.map(\.item), oldParts)
        XCTAssertEqual(awaitingRelease.filter { $0.event == "stopped" && $0.item == first.id }.count, 1)
        try await markStockNextUp(at: address, path: "fixture/next-up-release-encoder")

        if mode == .preferenceRefused {
            let unavailable = app.alerts["Playback Unavailable"]
            XCTAssertTrue(unavailable.waitForExistence(timeout: 12), app.debugDescription)
            XCTAssertTrue(unavailable.staticTexts["Plex couldn’t verify the selected audio for this file."].exists)
            let rejected = try await stockNextUpState(at: address) { events in
                events.contains { $0.event == "refused-audio-readback" && $0.item == second.id }
            }
            XCTAssertTrue(rejected.contains { $0.event == "encoder-scoped-absence" && $0.session == active.session })
            XCTAssertEqual(rejected.filter { $0.event == "preference-write" }.map(\.item), oldParts + [second.part])
            XCTAssertFalse(rejected.contains {
                $0.item == second.id && ["encoder-decision-requested", "encoder-started", "playing"].contains($0.event)
            })
            return
        }

        let started = try await stockNextUpState(at: address) { events in
            events.contains { $0.event == "playing" && $0.item == second.id }
                && events.contains { $0.event == "encoder-first-segment" && $0.item == second.id }
        }
        let resumed = try XCTUnwrap(started.first { $0.event == "playing" && $0.item == second.id })
        XCTAssertEqual(resumed.time, "65000")
        XCTAssertNotEqual(resumed.session, original.session)
        XCTAssertEqual(Set(started.filter { $0.event == "playing" }.map(\.item)), [first.id, second.id])
        let successorCue = try XCTUnwrap(second.cue)
        if carriesSubtitleOff {
            let playingAtCue = try await stockNextUpState(at: address) { events in
                events.contains { $0.event == "playing" && $0.item == second.id && (Int($0.time ?? "") ?? 0) >= 66_000 }
            }
            let picture = XCUIScreen.main.screenshot()
            let capture = XCTAttachment(screenshot: picture)
            capture.name = "Manual capped episode with primary subtitles off"
            capture.lifetime = .keepAlways
            add(capture)
            XCTAssertFalse(try recognizeNativeCaption(in: picture).joined(separator: " ").localizedCaseInsensitiveContains(successorCue))
            XCTAssertFalse(app.staticTexts["playback.subtitleText"].exists)
            XCTAssertFalse(playingAtCue.contains { $0.event == "caption" && $0.item == second.caption })
            if !subtitles.exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.60)).tap() }
            XCTAssertTrue(subtitles.waitForExistence(timeout: 5))
            XCTAssertEqual(subtitles.value as? String, "Off")
        } else if let namedSubtitle, let original = selectedOriginal {
            try await verifyStockManualNamedCaption(namedSubtitle, from: original, in: second, at: address, app: app)
        } else {
            expectCaption(successorCue, in: app)
            try await expectNativeCaption(successorCue)
            let caption = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            caption.name = "Manual capped episode with its saved caption"
            caption.lifetime = .keepAlways
            add(caption)
        }
        let expectedAudio = try XCTUnwrap(mode == .chosen ? second.alternateAudioID : second.defaultAudioID)
        XCTAssertEqual(started.first { $0.event == "encoder-audio-confirmed" && $0.item == second.id }?.time, String(expectedAudio))
        XCTAssertEqual(started.filter { $0.event == "preference-write" }.map(\.item),
                       mode == .chosen ? oldParts + [second.part] : oldParts)
        let decision = try XCTUnwrap(started.firstIndex { $0.event == "encoder-decision-requested" && $0.item == second.id })
        let absence = try XCTUnwrap(started.firstIndex { $0.event == "encoder-scoped-absence" && $0.session == active.session })
        XCTAssertLessThan(absence, decision)
        if mode == .chosen {
            let write = try XCTUnwrap(started.firstIndex { $0.event == "preference-write" && $0.item == second.part })
            let readback = try XCTUnwrap(started.firstIndex { $0.event == "carried-audio-readback" && $0.item == second.id })
            XCTAssertLessThan(absence, write)
            XCTAssertLessThan(write, readback)
            XCTAssertLessThan(readback, decision)
        }
        XCTAssertFalse(started.contains { $0.event == "unexpected-preference-write" })
        tap(app.revealPlayerCloseControl())
        if carriesSubtitleOff || namedSubtitle == .chosen {
            let selectedSession = try XCTUnwrap(resumed.session)
            let stopped = try await stockNextUpState(at: address) { events in
                events.contains { $0.event == "stopped" && $0.item == second.id && $0.session == selectedSession }
            }
            XCTAssertFalse(stopped.contains { $0.event == "caption" && $0.item == second.caption })
            app.terminate()

            let reopened = openStockPlexEpisode(at: address, stock: stock, episode: second, maximumBitrate: 4_000_000,
                                                playbackArguments: ["-resumePlayback", "NO"])
            defer { reopened.terminate() }
            expectCaption(successorCue, in: reopened)
            try await expectNativeCaption(successorCue)
            let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            capture.name = "Ordinary capped reopen with the saved caption"
            capture.lifetime = .keepAlways
            add(capture)
            let reopenedEvents = try await stockNextUpState(at: address) { events in
                events.contains { $0.event == "playing" && $0.item == second.id && $0.session != selectedSession }
            }
            let fresh = try XCTUnwrap(reopenedEvents.first {
                $0.event == "playing" && $0.item == second.id && $0.session != selectedSession
            })
            XCTAssertEqual(fresh.time, "0")
            XCTAssertTrue(reopenedEvents.contains { $0.event == "caption" && $0.item == second.caption })
            XCTAssertEqual(reopenedEvents.first {
                $0.event == "encoder-audio-confirmed" && $0.item == second.id && $0.session == fresh.session
            }?.time, String(expectedAudio))
            XCTAssertEqual(reopenedEvents.filter { $0.event == "preference-write" }.map(\.item),
                           mode == .chosen ? oldParts + [second.part] : [])
            XCTAssertFalse(reopenedEvents.contains { $0.event == "unexpected-preference-write" })
            tap(reopened.revealPlayerCloseControl())
        }
    }

    private func verifyStockManualNamedCaption(_ selection: StockManualCappedNamedSubtitle,
                                               from original: StockPlexEpisodeAudio.Episode.Caption,
                                               in episode: StockPlexEpisodeAudio.Episode, at address: URL,
                                               app: XCUIApplication) async throws {
        let alternatives = try XCTUnwrap(episode.alternates)
        let full = alternatives.filter { !$0.forced }
        let forced = alternatives.filter(\.forced)
        XCTAssertEqual(full.count, selection == .ambiguous ? 2 : 1)
        XCTAssertEqual(forced.count, 1)
        XCTAssertEqual(Set(full.map(\.title)), [original.title])
        XCTAssertFalse(full.contains { $0.route == original.route })
        let match = try XCTUnwrap(full.first)
        let savedRoute = try XCTUnwrap(episode.caption)
        let expectedCue = try XCTUnwrap(selection == .chosen ? match.cue : episode.cue)
        let expectedTitle = selection == .chosen ? match.title : "English"
        let subtitle = app.staticTexts["playback.subtitleText"]
        XCTAssertTrue(subtitle.waitForExistence(timeout: 8))
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "Manual capped episode named subtitle result"
        attachment.lifetime = .keepAlways
        add(attachment)
        expectCaption(expectedCue, in: app)
        try await expectNativeCaption(expectedCue)
        expectValue(expectedTitle, on: app.buttons["playback.externalSubtitles"])

        let latest = try await stockNextUpState(at: address)
        let episodeRoutes = Set(alternatives.map(\.route) + [savedRoute])
        let requests = latest.filter { $0.event == "caption" && episodeRoutes.contains($0.item) }.map(\.item)
        switch selection {
        case .chosen: XCTAssertEqual(requests, [match.route])
        case .ambiguous: XCTAssertEqual(requests, [savedRoute])
        case .unavailable: XCTAssertEqual(requests, [match.route, savedRoute])
        }
    }

    func testStockPlexEpisodePickerKeepsExplicitPrimarySubtitlesOff() async throws {
        try await verifyStockPlexEpisodePicker(fixture: "MOONFIN_STOCK_PLEX_EPISODE_SUBTITLE_OFF_URL", selectsPrimaryOff: true)
    }

    func testStockPlexEpisodePickerRendersTheChosenSRTOnTheReplacementFile() async throws {
        try await verifyStockPlexEpisodePicker(fixture: "MOONFIN_STOCK_PLEX_EPISODE_SUBTITLE_CARRY_URL", selectsNamedCaption: true)
    }

    func testStockPlexDirectChangesTheRenderedNativeCaptionInTheSamePlayingFile() async throws {
        try await verifyStockPlexDirectCaptionChange(choosesJapanese: true, minimumSwitchTime: 82_000)
    }

    func testStockPlexDirectRendersTheFirstInteractiveFullCaptionChoice() async throws {
        try await verifyStockPlexDirectCaptionChange(choosesJapanese: false, minimumSwitchTime: 62_000)
    }

    private func verifyStockPlexDirectCaptionChange(choosesJapanese: Bool, minimumSwitchTime: Int) async throws {
        let address = try fixture("MOONFIN_STOCK_PLEX_EPISODE_EMBEDDED_CARRY_URL")
        let (data, response) = try await URLSession.shared.data(from: address.appending(path: "fixture/episode-audio"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let stock = try JSONDecoder().decode(StockPlexEpisodeAudio.self, from: data)
        let original = try XCTUnwrap(stock.episodes.first)
        let embedded = try XCTUnwrap(original.embedded)
        let app = openStockPlexEpisode(at: address, stock: stock, episode: original,
                                       playbackArguments: ["-autoplayNextEpisode", "NO", "-playback.nextUpDisplay", "disabled"])
        defer { app.terminate() }

        let audio = app.buttons["playback.audioTracks"]
        if choosesJapanese {
            let japanese = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Japanese")).firstMatch
            openPlayerControl(audio, revealing: japanese, in: app)
            tap(japanese)
            expectValue("Japanese", on: audio)
        }

        let captions = app.buttons["playback.externalSubtitles"]
        chooseNativeCaption("English", on: captions, in: app)
        try await expectNativeCaption(embedded.defaultCue, capture: "Original full English")
        let before = try await stockNextUpState(at: address, timeout: .seconds(30)) { rows in
            rows.contains { $0.event == "playing" && $0.item == original.id && (Int($0.time ?? "") ?? 0) >= minimumSwitchTime }
        }
        let active = try XCTUnwrap(before.first { $0.event == "playing" && $0.item == original.id })
        let position = try XCTUnwrap(before.last { $0.event == "playing" && $0.item == original.id }?.time.flatMap(Int.init))
        XCTAssertEqual(active.time, "62000")

        chooseNativeCaption("French", on: captions, in: app)
        try await expectNativeCaption(embedded.chosenCue, capture: "Same-file full French")
        let current = try await stockNextUpState(at: address) { rows in
            rows.contains { $0.event == "playing" && $0.session == active.session && (Int($0.time ?? "") ?? 0) > position }
        }
        XCTAssertEqual(Set(current.filter { $0.event == "playing" }.compactMap(\.session)), [try XCTUnwrap(active.session)])
        XCTAssertEqual(Set(current.filter { $0.event == "part" }.map(\.item)), [original.part])
        XCTAssertFalse(current.contains { $0.event == "stopped" || $0.event == "caption" || $0.event == "preference-write" })
        expectValue("French", on: captions)
        expectValue(choosesJapanese ? "Japanese" : "English", on: audio)

        tap(app.revealPlayerCloseControl())
        let stopped = try await stockNextUpState(at: address) { rows in
            rows.contains { $0.event == "stopped" && $0.session == active.session }
        }
        XCTAssertEqual(stopped.filter { $0.event == "stopped" }.map(\.session), [active.session])
    }

    func testStockPlexEpisodePickerRendersTheChosenNativeEmbeddedCaptionOnTheReplacementFile() async throws {
        try await verifyStockPlexEpisodePicker(fixture: "MOONFIN_STOCK_PLEX_EPISODE_EMBEDDED_CARRY_URL", selectsEmbeddedCaption: true)
    }

    func testStockPlexPortraitEpisodeToolbarKeepsAirPlayAndSpeedSeparate() async throws {
        XCUIDevice.shared.orientation = .portrait
        let app = try await openStockPlexToolbarEpisode(showsTimeline: true)
        try await verifyStockPlexToolbarFrames(in: app, landscape: false)
    }

    func testStockPlexPortraitTimelineLeavesTheEpisodeAudioMenuVisibleAndUsable() async throws {
        XCUIDevice.shared.orientation = .portrait
        let app = try await openStockPlexToolbarEpisode(showsTimeline: true)
        defer { app.terminate() }
        let audio = app.buttons["playback.audioTracks"]
        let timeline = app.sliders["playback.videoTimeline.slider"]
        let nativePause = app.buttons["Pause"].firstMatch
        try await expectToolbar("The crowded episode should show the optional timeline and audio action.") {
            timeline.exists && audio.exists
        }

        let labels = ["aboveRight", "belowLeft", "belowRight"].map { app.staticTexts["playback.videoTimeline." + $0] }
        let card = labels.filter(\.exists).reduce(timeline.frame) { $0.union($1.frame) }.insetBy(dx: -16, dy: -10)
        let audioFrame = audio.frame
        let audioWasDrawn = app.showsPlaybackControl(in: audioFrame)
        captureStockToolbar("Portrait timeline and audio before the tap")
        let hit = audio.coordinate(withNormalizedOffset: CGVector(dx: 0.62, dy: 0.50))
        hit.tap()
        let japanese = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Japanese")).firstMatch
        let menuOpened = japanese.waitForExistence(timeout: 4)
        captureStockToolbar("Portrait audio action after the tap")
        XCTAssertFalse(card.intersects(audioFrame), "Timeline card \(card) covers Audio Track \(audioFrame).")
        XCTAssertTrue(audioWasDrawn, "Audio Track is in the hierarchy, but its visible glyph is covered.")
        guard menuOpened else {
            XCTFail("Tapping the Audio Track glyph should open the alternate audio menu.")
            return
        }
        tap(japanese)
        expectValue("Japanese", on: audio)

        try await expectToolbar("Native controls, the app timeline, and audio should hide together.", timeout: 10) {
            !nativePause.exists && !timeline.exists && !app.showsPlaybackControl(in: audioFrame)
        }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.60)).tap()
        try await expectToolbar("One picture tap should show native Pause, the optional slider, and the visible audio action.") {
            nativePause.exists && timeline.exists && audio.exists && app.showsPlaybackControl(in: audio.frame)
        }
    }

    func testStockPlexLandscapeEpisodeToolbarKeepsAirPlayAndSpeedSeparate() async throws {
        let app = try await openStockPlexToolbarEpisode(showsTimeline: true)
        defer { XCUIDevice.shared.orientation = .portrait }
        XCUIDevice.shared.orientation = .landscapeLeft
        try await verifyStockPlexToolbarFrames(in: app, landscape: true)
    }

    func testStockPlexEpisodeAirPlayTapDoesNotOpenSpeed() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = try await openStockPlexToolbarEpisode(showsTimeline: true)
        let route = app.descendants(matching: .any)["playback.airPlay"].firstMatch
        let nativeButton = route.buttons["AirPlay"].firstMatch
        let speed = app.buttons["playback.speed"]
        try await expectToolbar("AirPlay's native button and Speed should be hittable.") {
            nativeButton.isHittable && speed.isHittable
        }

        // This right-hand part of the native button previously landed inside Speed.
        nativeButton.coordinate(withNormalizedOffset: CGVector(dx: 0.80, dy: 0.50)).tap()
        XCTAssertFalse(app.buttons["1.5×"].firstMatch.exists, "AirPlay opened the Speed menu.")
    }

    func testStockPlexEpisodeSpeedAndOneTapPlayerChrome() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = try await openStockPlexToolbarEpisode(showsTimeline: true)
        let route = app.descendants(matching: .any)["playback.airPlay"].firstMatch
        let speed = app.buttons["playback.speed"]
        let close = app.buttons["playback-close"]
        let nativePause = app.buttons["Pause"].firstMatch
        let picture = app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.60))
        try await expectToolbar("AirPlay, Speed, and Close should be hittable.") {
            route.isHittable && speed.isHittable && close.isHittable
        }
        let closeFrame = close.frame
        let frames = [route.frame, speed.frame, closeFrame]
        speed.tap()
        tap(app.buttons["1.5×"].firstMatch)
        expectValue("1.5×", on: speed)

        func showsActions(_ visible: Bool) -> Bool {
            guard let pixels = app.screenshot().image.cgImage else { return false }
            return frames.allSatisfy { app.showsPlaybackControl(in: $0, screenshot: pixels) == visible }
        }
        try await expectToolbar("Moonfin actions should hide with native transport.", timeout: 9) {
            !nativePause.exists && showsActions(false)
        }
        captureStockToolbar("Stock episode controls hidden together")
        picture.tap()
        try await expectToolbar("A single tap should reveal native transport and Moonfin actions.") {
            nativePause.exists && showsActions(true)
        }
        captureStockToolbar("Stock episode controls revealed in one tap")
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: closeFrame.midX - app.frame.minX, dy: closeFrame.midY - app.frame.minY)).tap()
        try await expectToolbar("One Close tap should return to the original Details.") {
            app.buttons["detail.play"].isHittable
        }
    }

    func testStockPlexPlaybackOffersOneAirPlayAndCloseWithNativeTransport() async throws {
        XCUIDevice.shared.orientation = .portrait
        let app = try await openStockPlexToolbarEpisode()
        try await revealSystemVideoControls(in: app)
        assertOnlySystemVideoActions(in: app)
        XCTAssertTrue(app.buttons["playback.speed"].isHittable)
        XCTAssertTrue(app.buttons["playback.queue"].isHittable)
        let route = app.buttons["AirPlay"].firstMatch
        XCTAssertTrue(route.isHittable)
        captureStockToolbar("Native transport and video toolbar actions")
        route.tap()
        XCTAssertFalse(app.buttons["1.5×"].firstMatch.exists)
    }

    func testStockPlexSystemCloseReturnsToOriginalDetails() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = try await openStockPlexToolbarEpisode()
        try await revealSystemVideoControls(in: app)
        try await verifyOneTapSystemVideoActionsAfterIdle(in: app)
        captureStockToolbar("Before Apple Close tap")
        app.buttons["Close Button"].firstMatch.tap()
        captureStockToolbar("After Apple Close tap")
        try await expectToolbar("Apple Close should return to the original episode details.") {
            app.buttons["detail.play"].isHittable
        }
    }

    func testJellyfinSystemCloseReportsOneStopForTheCurrentEpisode() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let address = try fixture("MOONFIN_EPISODE_TRACK_CARRY_FIXTURE_URL")
        let app = openPlayer(at: address, provider: "Jellyfin")
        try await revealSystemVideoControls(in: app)
        let started = try await receipt(at: address) { $0.transport.contains("start/episode-current") }
        XCTAssertEqual(started.transport, ["negotiate/episode-current", "start/episode-current"])
        try await verifyOneTapSystemVideoActionsAfterIdle(in: app)
        captureStockToolbar("Before Apple Close on Jellyfin")
        app.buttons["Close Button"].firstMatch.tap()
        captureStockToolbar("After Apple Close on Jellyfin")
        let stopped = try await receipt(at: address) { $0.transport.contains("stop/episode-current") }
        XCTAssertEqual(stopped.transport, ["negotiate/episode-current", "start/episode-current", "stop/episode-current"])
        try await expectToolbar("Apple Close should return to the original Jellyfin episode details.") {
            app.buttons["detail.play-container"].isHittable
        }
    }

    func testStockPlexCappedHLSKeepsOneSystemRouteAndClose() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let endpoint = try fixture("MOONFIN_STOCK_PLEX_TIMELINE_URL")
        let inspector = try fixture("MOONFIN_STOCK_PLEX_TIMELINE_INSPECTOR")
        struct StockTitle: Decodable { let item: String }
        let (data, response) = try await URLSession.shared.data(from: inspector.appending(path: "fixture/title"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let title = try JSONDecoder().decode(StockTitle.self, from: data)
        let app = XCUIApplication()
        app.launchArguments += ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                                "-alwaysAuthenticateSavedProfiles", "NO", "-mergeOpenServerLibraries", "NO",
                                "-preferredStartupAccount", "plex|\(endpoint.absoluteString)|plex-stock-timeline",
                                "-maximumBitrate", "8000000", "-resumePlayback", "YES"]
        app.launch()
        selectAutomationTab("Home", in: app)
        tap(app.buttons["catalog.item.\(title.item)"].firstMatch)
        let play = app.buttons["detail.play"]
        for _ in 0..<6 where !play.isHittable { app.swipeDown() }
        tap(play)

        try await revealSystemVideoControls(in: app)
        assertOnlySystemVideoActions(in: app)
        tap(app.buttons["playback.information.open"])
        let method = app.descendants(matching: .any)["playback.information.method"].firstMatch
        XCTAssertTrue(method.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(method.value as? String, "Transcoding")
        tap(app.buttons["Done"].firstMatch)
        try await verifyOneTapSystemVideoActionsAfterIdle(in: app)
        app.buttons["Close Button"].firstMatch.tap()
        try await expectToolbar("Apple Close should return from capped Plex to the original Details.") { play.isHittable }
    }

    private func assertOnlySystemVideoActions(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let routes = app.buttons.matching(NSPredicate(format: "identifier == %@", "AirPlay"))
            .allElementsBoundByIndex.filter(\.isHittable)
        let closes = [app.buttons["Close Button"].firstMatch, app.buttons["playback-close"]]
            .filter { $0.exists && $0.isHittable }
        XCTAssertEqual(routes.count, 1, "AirPlay action frames: \(routes.map(\.frame))", file: file, line: line)
        XCTAssertEqual(closes.count, 1, "Close action frames: \(closes.map(\.frame))", file: file, line: line)
    }

    private func verifyOneTapSystemVideoActionsAfterIdle(in app: XCUIApplication) async throws {
        let nativePause = app.buttons["Pause"].firstMatch
        let nativeClose = app.buttons["Close Button"].firstMatch
        let appClose = app.buttons["playback-close"]
        let appRoute = app.descendants(matching: .any)["playback.airPlay"].firstMatch
        try await expectToolbar("AVKit transport should hide while the video plays.", timeout: 9) {
            !nativePause.exists && !nativeClose.exists
        }
        captureStockToolbar("Native video actions after idle")
        XCTAssertFalse(appClose.exists || appRoute.exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.60)).tap()
        try await expectToolbar("One tap should reveal AVKit transport.") {
            XCTAssertFalse(appClose.exists || appRoute.exists, "A picture tap exposed a second action during AVKit's transition.")
            return nativePause.exists && nativeClose.exists
        }
        assertOnlySystemVideoActions(in: app)
    }

    private func revealSystemVideoControls(in app: XCUIApplication) async throws {
        let systemClose = app.buttons["Close Button"].firstMatch
        let nativePause = app.buttons["Pause"].firstMatch
        try await expectToolbar("The player should be ready before revealing native controls.") {
            app.buttons["playback.information.open"].isHittable
        }
        if !nativePause.exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.60)).tap()
        }
        try await expectToolbar("Standard Close and Pause should be visible in AVKit.") {
            systemClose.isHittable && nativePause.isHittable
        }
    }

    private func verifyStockPlexToolbarFrames(in app: XCUIApplication, landscape: Bool) async throws {
        let window = app.windows.firstMatch
        try await expectToolbar("The playback window should use the requested orientation.") {
            let frame = window.frame
            return landscape ? frame.width > frame.height : frame.width < frame.height
        }
        let route = app.descendants(matching: .any)["playback.airPlay"].firstMatch
        let speed = app.buttons["playback.speed"]
        let close = app.buttons["playback-close"]
        let timeline = app.sliders["playback.videoTimeline.slider"]
        let controls = [app.buttons["playback.episodes.open"], app.buttons["playback.audioTracks"],
                        app.buttons["playback.externalSubtitles"], app.buttons["playback.information.open"], route,
                        app.buttons["playback.queue"], speed, app.buttons["playback.videoFit"], close]
        if !close.isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.60)).tap() }
        try await expectToolbar("The optional timeline and all nine app actions should be present.") {
            timeline.exists && controls.allSatisfy(\.exists)
        }
        let frame = window.frame
        let pairs = controls.map { ($0.identifier, $0.frame) }
        print("Stock episode toolbar in \(frame) with frames \(pairs).")
        captureStockToolbar(landscape ? "Stock episode toolbar in landscape" : "Stock episode toolbar in portrait")
        XCTAssertFalse(route.frame.intersects(speed.frame), "AirPlay \(route.frame) overlaps Speed \(speed.frame).")
        for (index, control) in pairs.enumerated() {
            XCTAssertTrue(frame.contains(control.1), "\(control.0) is outside the playback window: \(control.1).")
            for adjacent in pairs.dropFirst(index + 1) where !(control.0 == "playback.airPlay" && adjacent.0 == "playback.speed") {
                XCTAssertFalse(control.1.intersects(adjacent.1), "\(control.0) \(control.1) overlaps \(adjacent.0) \(adjacent.1).")
            }
        }
        XCTAssertGreaterThanOrEqual(close.frame.width, 44)
        XCTAssertGreaterThanOrEqual(close.frame.height, 44)
    }

    private func captureStockToolbar(_ name: String) {
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    private func expectToolbar(_ message: String, timeout: TimeInterval = 7, until condition: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(timeout)
        repeat {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < end
        XCTAssertTrue(condition(), message)
    }

    func testStockPlexCountdownStartsBeforeEOFAndKeepsOneDeadline() async throws {
        let address = try fixture("MOONFIN_STOCK_PLEX_NEXT_UP_URL")
        let (app, first, next) = try await startStockPlexNextUp(at: address)
        let finished = try await stockNextUpState(at: address, until: { events in
            events.contains { $0.event == "playing" && $0.item == next.id }
        })
        let preview = try XCTUnwrap(finished.first { $0.event == "preview-observed" }?.recordedAt)
        let stopping = try XCTUnwrap(finished.first { $0.event == "stop-requested" && $0.item == first.id }?.recordedAt)
        let successor = try XCTUnwrap(finished.first { $0.event == "part" && $0.item == next.part }?.recordedAt)
        XCTAssertGreaterThan(stopping - preview, 0.35, "The actual countdown should appear before Plex receives EOF Stop.")
        XCTAssertGreaterThan(successor - preview, 5.7)
        XCTAssertLessThan(successor - preview, 8.0, "Natural EOF must preserve the starting countdown deadline.")
        XCTAssertLessThan(successor - stopping, 6.8, "EOF must not start a fresh seven-second countdown.")
        try assertOneStockSuccessor(finished, after: first, next: next)
        try await revealSystemVideoControls(in: app)
        app.buttons["Close Button"].firstMatch.tap()
    }

    func testStockPlexExpiredPreviewWaitsForTheConfirmedOldStop() async throws {
        let address = try fixture("MOONFIN_STOCK_PLEX_NEXT_UP_HELD_URL")
        let (app, first, next) = try await startStockPlexNextUp(at: address)
        let waiting = try await stockNextUpState(at: address, until: { events in
            events.contains { $0.event == "stop-requested" && $0.item == first.id }
        })
        let preview = try XCTUnwrap(waiting.first { $0.event == "preview-observed" }?.recordedAt)
        let stopping = try XCTUnwrap(waiting.first { $0.event == "stop-requested" && $0.item == first.id }?.recordedAt)
        XCTAssertGreaterThan(stopping - preview, 0.35, "The held Stop should follow the already-visible countdown.")
        try await Task.sleep(for: .milliseconds(7_400))
        let stillWaiting = try await stockNextUpState(at: address)
        XCTAssertFalse(stillWaiting.contains { $0.event == "part" && $0.item == next.part })
        XCTAssertEqual(stillWaiting.filter { $0.event == "stop-requested" && $0.item == first.id }.count, 1)
        XCTAssertFalse(stillWaiting.contains { $0.event == "stopped" && $0.item == first.id })
        try await markStockNextUp(at: address, path: "fixture/next-up-release-stop")
        let finished = try await stockNextUpState(at: address, until: { events in
            events.contains { $0.event == "playing" && $0.item == next.id }
        })
        try assertOneStockSuccessor(finished, after: first, next: next)
        try await revealSystemVideoControls(in: app)
        app.buttons["Close Button"].firstMatch.tap()
    }

    func testStockPlexRejectedPreviewStopLeavesTheSuccessorUnopened() async throws {
        let address = try fixture("MOONFIN_STOCK_PLEX_NEXT_UP_REJECTED_URL")
        let (app, first, next) = try await startStockPlexNextUp(at: address)
        _ = try await stockNextUpState(at: address, until: { events in
            events.contains { $0.event == "stop-rejected" && $0.item == first.id }
        })
        try await Task.sleep(for: .milliseconds(7_400))
        let events = try await stockNextUpState(at: address)
        XCTAssertEqual(events.filter { $0.event == "stop-requested" && $0.item == first.id }.count, 1)
        XCTAssertFalse(events.contains { $0.event == "stopped" && $0.item == first.id })
        XCTAssertFalse(events.contains { $0.event == "part" && $0.item == next.part })
        XCTAssertFalse(events.contains { $0.event == "playing" && $0.item == next.id })
        tap(app.buttons["playback.next-up.dismiss"])
    }

    func testStockPlexOrdinaryCappedEpisodeRendersTheExactSavedCaption() async throws {
        continueAfterFailure = false
        let address = try fixture("MOONFIN_STOCK_PLEX_NEXT_UP_CAPPED_RELEASE_REJECTED_URL")
        let (data, response) = try await URLSession.shared.data(from: address.appending(path: "fixture/episode-audio"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let stock = try JSONDecoder().decode(StockPlexEpisodeAudio.self, from: data)
        let episode = try XCTUnwrap(stock.episodes.last)
        let app = openStockPlexEpisode(at: address, stock: stock, episode: episode, maximumBitrate: 4_000_000,
                                      playbackArguments: ["-resumePlayback", "NO"])
        defer { app.terminate() }
        let events = try await stockNextUpState(at: address) { events in
            events.contains { $0.event == "playing" && $0.item == episode.id && (Int($0.time ?? "") ?? 0) >= 1_000 }
        }
        XCTAssertEqual(events.first { $0.event == "playing" && $0.item == episode.id }?.time, "0")
        XCTAssertTrue(events.contains { $0.event == "caption" && $0.item == episode.caption })
        let cue = try XCTUnwrap(episode.cue)
        expectCaption(cue, in: app)
        try await expectNativeCaption(cue)

        let subtitles = app.buttons["playback.externalSubtitles"]
        let off = app.buttons["Off"].firstMatch
        openPlayerControl(subtitles, revealing: off, in: app)
        tap(off)
        expectValue("Off", on: subtitles)
        XCTAssertTrue(app.staticTexts["playback.subtitleText"].waitForNonExistence(timeout: 5))
        let completed = try await stockNextUpState(at: address)
        XCTAssertFalse(completed.contains { $0.event == "preference-write" })
    }

    func testStockPlexOrdinaryCappedAudioCanSwitchTheExactFileAndKeepItsCaption() async throws {
        try await verifyStockCappedAudioSwitch(rejected: false)
    }

    func testStockPlexOrdinaryCappedAudioRefusalKeepsTheActiveStream() async throws {
        try await verifyStockCappedAudioSwitch(rejected: true)
    }

    private func verifyStockCappedAudioSwitch(rejected: Bool) async throws {
        continueAfterFailure = false
        let address = try fixture(rejected ? "MOONFIN_STOCK_PLEX_CAPPED_AUDIO_SWITCH_REJECTED_URL"
                                  : "MOONFIN_STOCK_PLEX_CAPPED_AUDIO_SWITCH_URL")
        let (data, response) = try await URLSession.shared.data(from: address.appending(path: "fixture/episode-audio"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let stock = try JSONDecoder().decode(StockPlexEpisodeAudio.self, from: data)
        let episode = try XCTUnwrap(stock.episodes.last)
        let app = openStockPlexEpisode(at: address, stock: stock, episode: episode, maximumBitrate: 4_000_000,
                                      playbackArguments: ["-resumePlayback", "NO"])
        defer { app.terminate() }
        let started = try await stockNextUpState(at: address) { events in
            events.contains { $0.event == "encoder-first-segment" && $0.item == episode.id }
                && events.contains { $0.event == "playing" && $0.item == episode.id && (Int($0.time ?? "") ?? 0) >= 1_000 }
        }
        let original = try XCTUnwrap(started.first { $0.event == "encoder-started" && $0.item == episode.id })
        let cue = try XCTUnwrap(episode.cue)
        expectCaption(cue, in: app)
        try await expectNativeCaption(cue)

        let audio = app.buttons["playback.audioTracks"]
        let picture = app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.60))
        if !audio.isHittable { picture.tap() }
        XCTAssertTrue(audio.waitForExistence(timeout: 6), "The capped file has Japanese and English source audio.")
        let originalAudioTitle = try XCTUnwrap(episode.defaultAudioTitle)
        let alternateAudioTitle = try XCTUnwrap(episode.alternateAudioTitle)
        func expectAudio(_ title: String) {
            let picked = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", title), object: audio)
            XCTAssertEqual(XCTWaiter.wait(for: [picked], timeout: 8), .completed, audio.debugDescription)
        }
        expectAudio(originalAudioTitle)

        let transport = app.buttons.matching(NSPredicate(format: "identifier == %@", "Play/Pause"))
        let nativePause = transport.matching(NSPredicate(format: "label == %@", "Pause")).firstMatch
        let nativePlay = transport.matching(NSPredicate(format: "label == %@", "Play")).firstMatch
        let pausedTime: Int
        if rejected {
            pausedTime = 0
        } else {
            PlaybackChromeUITests.tapNativeTransport(nativePause, until: nativePlay, in: app)
            let paused = try await stockNextUpState(at: address) { events in
                events.contains { $0.event == "paused" && $0.session == original.session && (Int($0.time ?? "") ?? 0) >= 1_000 }
            }
            pausedTime = try XCTUnwrap(Int(paused.last { $0.event == "paused" }?.time ?? ""))
        }
        let english = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "English")).firstMatch
        openPlayerControl(audio, revealing: english, in: app)
        tap(english)

        let finalEncoder: StockPlexEpisodeAudio.Event
        if rejected {
            finalEncoder = original
            let failure = app.alerts["Audio Track Unavailable"]
            XCTAssertTrue(failure.waitForExistence(timeout: 8))
            XCTAssertTrue(failure.staticTexts["Plex couldn’t verify the selected audio for this file."].exists,
                          failure.debugDescription)
            tap(failure.buttons["OK"])
            expectAudio(originalAudioTitle)
            let rejectedEvents = try await stockNextUpState(at: address) { events in
                guard let write = events.first(where: { $0.event == "preference-write" })?.recordedAt else { return false }
                return events.contains { $0.event == "playing" && $0.session == original.session && ($0.recordedAt ?? 0) > write }
            }
            XCTAssertEqual(rejectedEvents.filter { $0.event == "encoder-started" }.map(\.session), [original.session])
            XCTAssertFalse(rejectedEvents.contains { $0.event == "encoder-release-requested" })
        } else {
            expectAudio(alternateAudioTitle)
            let completed = try await stockNextUpState(at: address) { events in
                events.contains { $0.event == "encoder-first-segment" && $0.session != original.session }
                    && events.contains { $0.event == "encoder-release-receipt" && $0.session == original.session }
            }
            let release = try XCTUnwrap(completed.first { $0.event == "encoder-release-receipt" && $0.session == original.session })
            let replacement = try XCTUnwrap(completed.first { $0.event == "encoder-started" && $0.session != original.session })
            finalEncoder = replacement
            XCTAssertEqual(replacement.item, episode.id)
            XCTAssertEqual(completed.filter { $0.event == "encoder-release-requested" }.map(\.session), [original.session])
            XCTAssertTrue(completed.contains {
                $0.event == "encoder-audio-confirmed" && $0.session == replacement.session && $0.time == episode.alternateAudioID.map(String.init)
            })
            if !nativePlay.exists && !nativePause.exists {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.41)).tap()
            }
            XCTAssertTrue(nativePlay.waitForExistence(timeout: 4), "Switching the track must leave the previously paused player paused.")
            expectCaption(cue, in: app)
            try await expectNativeCaption(cue)
            PlaybackChromeUITests.tapNativeTransport(nativePlay, until: nativePause, in: app)
            let resumed = try await stockNextUpState(at: address) { events in
                events.contains { $0.event == "playing" && $0.session == original.session
                    && ($0.recordedAt ?? 0) > (release.recordedAt ?? 0) && (Int($0.time ?? "") ?? 0) >= pausedTime }
            }
            let firstResumed = try XCTUnwrap(resumed.first { $0.event == "playing" && ($0.recordedAt ?? 0) > (release.recordedAt ?? 0) })
            XCTAssertEqual(firstResumed.session, original.session)
            XCTAssertEqual(try XCTUnwrap(Double(firstResumed.time ?? "")), Double(pausedTime), accuracy: 1_500)
        }
        expectCaption(cue, in: app)
        try await expectNativeCaption(cue)
        let completed = try await stockNextUpState(at: address)
        let writes = completed.filter { $0.event == "preference-write" }
        XCTAssertEqual(writes.map(\.item), [episode.part])
        XCTAssertEqual(writes.map(\.time), [try XCTUnwrap(episode.alternateAudioID).description])
        XCTAssertFalse(completed.contains { $0.event == "stopped" || $0.event == "unexpected-preference-write" })
        tap(app.revealPlayerCloseControl())
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 8))
        let ended = try await stockNextUpState(at: address) { events in
            events.contains { $0.event == "stopped" && $0.session == original.session }
                && events.contains { $0.event == "encoder-release-receipt" && $0.session == finalEncoder.session }
        }
        let stops = ended.filter { $0.event == "stopped" }
        XCTAssertEqual(stops.map(\.session), [original.session])
        XCTAssertGreaterThanOrEqual(Int(stops.first?.time ?? "") ?? 0, max(1_000, pausedTime))
        let released = ended.filter { $0.event == "encoder-release-requested" }
        XCTAssertEqual(released.map(\.session), rejected ? [original.session] : [original.session, finalEncoder.session])
    }

    func testStockPlexCappedNextUpCarriesExplicitAudioAfterTheExactEncoderEnds() async throws {
        try await verifyStockCappedNextUpAudio(fixture: "MOONFIN_STOCK_PLEX_CAPPED_NEXT_UP_AUDIO_URL",
                                             carriesAudio: true)
    }

    func testStockPlexCappedNextUpCarriesLocalSubtitleOffAndLeavesTheSavedCaptionForReopen() async throws {
        try await verifyStockCappedNextUpAudio(fixture: "MOONFIN_STOCK_PLEX_CAPPED_NEXT_UP_AUDIO_URL",
                                             carriesAudio: true, carriesSubtitleOff: true)
    }

    func testStockPlexCappedNextUpRendersTheNamedSRTAndPreservesTheSavedCaptionForReopen() async throws {
        try await verifyStockCappedNextUpAudio(fixture: "MOONFIN_STOCK_PLEX_CAPPED_NEXT_UP_NAMED_SRT_URL",
                                             carriesAudio: true, namedSubtitle: .chosen)
    }

    func testStockPlexCappedNextUpUsesTheSavedSRTWhenNamedFullCaptionsAreAmbiguous() async throws {
        try await verifyStockCappedNextUpAudio(fixture: "MOONFIN_STOCK_PLEX_CAPPED_NEXT_UP_AMBIGUOUS_SRT_URL",
                                             carriesAudio: true, namedSubtitle: .ambiguous)
    }

    func testStockPlexCappedNextUpRendersTheExactFullEmbeddedChoiceAndReopensWithItsSavedCaption() async throws {
        try await verifyStockPlexCappedEmbeddedCarry(.chosen, fixture: "MOONFIN_STOCK_PLEX_CAPPED_NEXT_UP_EMBEDDED_URL")
    }

    func testStockPlexCappedNextUpAmbiguousEmbeddedChoiceKeepsTheSavedSRT() async throws {
        try await verifyStockPlexCappedEmbeddedCarry(.ambiguous, fixture: "MOONFIN_STOCK_PLEX_CAPPED_NEXT_UP_EMBEDDED_AMBIGUOUS_URL")
    }

    func testStockPlexCappedNextUpForcedOnlyEmbeddedChoiceKeepsTheSavedSRT() async throws {
        try await verifyStockPlexCappedEmbeddedCarry(.forcedOnly, fixture: "MOONFIN_STOCK_PLEX_CAPPED_NEXT_UP_EMBEDDED_FORCED_URL")
    }

    func testStockPlexCappedNextUpUntouchedEmbeddedChoiceKeepsTheSavedSRT() async throws {
        try await verifyStockPlexCappedEmbeddedCarry(.untouched, fixture: "MOONFIN_STOCK_PLEX_CAPPED_NEXT_UP_EMBEDDED_URL")
    }

    func testStockPlexCappedNextUpRefusedEmbeddedSelectionKeepsTheSavedSRTForReopen() async throws {
        try await verifyStockPlexCappedEmbeddedCarry(.refused, fixture: "MOONFIN_STOCK_PLEX_CAPPED_NEXT_UP_EMBEDDED_REFUSED_URL")
    }

    func testStockPlexCappedEpisodePickerBurnsTheExactFullEmbeddedChoiceAndPreservesItForReopen() async throws {
        try await verifyStockPlexCappedEmbeddedCarry(.chosen, fixture: "MOONFIN_STOCK_PLEX_MANUAL_CAPPED_EMBEDDED_URL", fromPicker: true)
    }

    func testStockPlexCappedEpisodePickerKeepsSavedSRTForAmbiguousFullEmbeddedChoices() async throws {
        try await verifyStockPlexCappedEmbeddedCarry(.ambiguous, fixture: "MOONFIN_STOCK_PLEX_MANUAL_CAPPED_EMBEDDED_URL", fromPicker: true)
    }

    func testStockPlexCappedEpisodePickerKeepsSavedSRTForForcedOnlyEmbeddedChoices() async throws {
        try await verifyStockPlexCappedEmbeddedCarry(.forcedOnly, fixture: "MOONFIN_STOCK_PLEX_MANUAL_CAPPED_EMBEDDED_URL", fromPicker: true)
    }

    func testStockPlexCappedEpisodePickerKeepsTheSavedCaptionWhenNoChoiceWasMade() async throws {
        try await verifyStockPlexCappedEmbeddedCarry(.untouched, fixture: "MOONFIN_STOCK_PLEX_MANUAL_CAPPED_EMBEDDED_URL", fromPicker: true)
    }

    func testStockPlexCappedEpisodePickerKeepsTheSavedSRTForReopenAfterARefusedEmbeddedChoice() async throws {
        try await verifyStockPlexCappedEmbeddedCarry(.refused, fixture: "MOONFIN_STOCK_PLEX_MANUAL_CAPPED_EMBEDDED_URL", fromPicker: true)
    }

    private enum StockCappedEmbeddedCarry {
        case chosen, ambiguous, forcedOnly, untouched, refused
    }

    private func verifyStockPlexCappedEmbeddedCarry(_ selection: StockCappedEmbeddedCarry, fixture name: String,
                                                    fromPicker: Bool = false) async throws {
        let address = try fixture(name)
        let prepareOriginal: @MainActor (XCUIApplication, StockPlexEpisodeAudio.Episode) async throws -> Void = { [self] app, first in
            let saved = try XCTUnwrap(first.cue)
            expectCaption(saved, in: app)
            try await expectNativeCaption(saved)
            if selection != .untouched {
                let embedded = try XCTUnwrap(first.embedded)
                let label = try XCTUnwrap(embedded.fullTitle)
                let streamID = try XCTUnwrap(embedded.fullIDs.first)
                chooseNativeCaption(label, on: app.buttons["playback.externalSubtitles"], in: app)
                try await expectNativeCaption(embedded.chosenCue)
                XCTAssertFalse(app.staticTexts["playback.subtitleText"].exists)
                let selected = try await stockNextUpState(at: address) { events in
                    events.contains { $0.event == "encoder-caption-confirmed" && $0.item == first.id && $0.time == "burn:\(streamID)" }
                }
                let original = try XCTUnwrap(selected.first { $0.event == "playing" && $0.item == first.id })
                XCTAssertEqual(original.time, "62000")
            }
        }
        let app: XCUIApplication
        let first: StockPlexEpisodeAudio.Episode
        let next: StockPlexEpisodeAudio.Episode
        let pausedTime: Int?
        if fromPicker {
            let (data, response) = try await URLSession.shared.data(from: address.appending(path: "fixture/episode-audio"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let stock = try JSONDecoder().decode(StockPlexEpisodeAudio.self, from: data)
            first = try XCTUnwrap(stock.episodes.first)
            next = try XCTUnwrap(stock.episodes.last)
            app = openStockPlexEpisode(at: address, stock: stock, episode: first, maximumBitrate: 4_000_000,
                                       playbackArguments: ["-autoplayNextEpisode", "NO", "-playback.nextUpDisplay", "disabled"])
            try await prepareOriginal(app, first)
            let beforePause = try await stockNextUpState(at: address)
            let priorPauses = beforePause.filter { $0.event == "paused" && $0.item == first.id }.count
            let pause = app.buttons["Pause"].firstMatch
            if !pause.exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.60)).tap() }
            tap(pause)
            let paused = try await stockNextUpState(at: address) { events in
                events.filter { $0.event == "paused" && $0.item == first.id }.count > priorPauses
                    && events.filter { $0.event == "encoder-first-segment" && $0.item == first.id }.count == (selection == .untouched ? 1 : 2)
            }
            let pauseEvent = try XCTUnwrap(paused.last { $0.event == "paused" && $0.item == first.id })
            pausedTime = try XCTUnwrap(pauseEvent.time.flatMap(Int.init))
            XCTAssertEqual(paused.first { $0.event == "playing" && $0.item == first.id }?.time, "62000")
            if selection == .chosen {
                openEpisodesSheet(in: app)
                tap(app.buttons["playback.episodes.item.\(first.id)"])
                let episodes = app.navigationBars["Episodes"]
                XCTAssertTrue(episodes.waitForNonExistence(timeout: 8))
                openEpisodesSheet(in: app)
                tap(app.buttons["playback.episodes.season.\(next.season)"])
                XCTAssertTrue(app.buttons["playback.episodes.item.\(next.id)"].waitForExistence(timeout: 8))
                tap(episodes.buttons["Done"])
                XCTAssertTrue(episodes.waitForNonExistence(timeout: 8))
                let dismissed = try await stockNextUpState(at: address)
                XCTAssertFalse(dismissed.contains { $0.event == "stop-requested" || $0.item == next.id })
                expectValue(try XCTUnwrap(first.embedded?.fullTitle), on: app.buttons["playback.externalSubtitles"])
            }
            openEpisodesSheet(in: app)
            let destination = app.buttons["playback.episodes.item.\(next.id)"]
            if !destination.exists { tap(app.buttons["playback.episodes.season.\(next.season)"]) }
            tap(destination)
            XCTAssertTrue(app.navigationBars["Episodes"].waitForNonExistence(timeout: 8))
        } else {
            (app, first, next) = try await startStockPlexNextUp(at: address, previewWait: 75,
                                                               maximumBitrate: 4_000_000) { [self] app, first in
                try await prepareOriginal(app, first)
                chooseStockPlexSpeed("1.5×", in: app)
            }
            pausedTime = nil
        }
        defer { app.terminate() }

        let waiting = try await stockNextUpState(at: address) { events in
            events.contains { $0.event == "stop-requested" && $0.item == first.id }
        }
        let active = try XCTUnwrap(waiting.last { $0.event == "encoder-started" && $0.item == first.id })
        let oldWrites = selection == .untouched ? [] : [first.part]
        XCTAssertEqual(waiting.filter { $0.event == "caption-preference-write" }.map(\.item), oldWrites)
        XCTAssertFalse(waiting.contains { $0.item == next.id || $0.event == "stopped" })
        try await markStockNextUp(at: address, path: "fixture/next-up-release-stop")
        let release = try await stockNextUpState(at: address) { events in
            events.contains { $0.event == "encoder-release-requested" && $0.session == active.session }
        }
        let oldStop = try XCTUnwrap(release.first { $0.event == "stopped" && $0.item == first.id })
        if let pausedTime {
            XCTAssertEqual(Double(oldStop.time ?? "") ?? 0, Double(pausedTime), accuracy: 750)
            XCTAssertEqual(oldStop.session, waiting.first { $0.event == "playing" && $0.item == first.id }?.session)
        } else {
            XCTAssertEqual(oldStop.time, "120000")
        }
        try await Task.sleep(for: .milliseconds(950))
        let held = try await stockNextUpState(at: address)
        XCTAssertFalse(held.contains { $0.item == next.id || ($0.event == "caption-preference-write" && $0.item == next.part) })
        try await markStockNextUp(at: address, path: "fixture/next-up-release-encoder")

        let savedCue = try XCTUnwrap(next.cue)
        if selection == .refused {
            let unavailable = app.alerts["Playback Unavailable"]
            XCTAssertTrue(unavailable.waitForExistence(timeout: 12), unavailable.debugDescription)
            let refused = try await stockNextUpState(at: address) { events in
                events.contains { $0.event == "refused-caption-readback" && $0.item == next.id }
            }
            XCTAssertEqual(refused.filter { $0.event == "caption-preference-write" }.map(\.item), [first.part, next.part])
            XCTAssertTrue(refused.contains { $0.event == "encoder-scoped-absence" && $0.session == active.session })
            XCTAssertFalse(refused.contains { $0.item == next.id && ["encoder-decision-requested", "encoder-started", "playing"].contains($0.event) })
            try await reopenStockCappedEmbeddedSuccessor(app, address: address, episode: next, cue: savedCue, locallyRendered: true,
                                                        capture: fromPicker ? "Ordinary capped embedded reopen" : nil)
            if fromPicker {
                let reopened = try await stockNextUpState(at: address)
                XCTAssertEqual(reopened.first { $0.event == "playing" && $0.item == next.id }?.time, "0")
                XCTAssertEqual(reopened.filter { $0.event == "caption-preference-write" }.map(\.item), [first.part, next.part])
            }
            return
        }

        let started = try await stockNextUpState(at: address) { events in
            events.contains { $0.event == "playing" && $0.item == next.id }
                && events.contains { $0.event == "encoder-first-segment" && $0.item == next.id }
        }
        let absence = try XCTUnwrap(started.firstIndex { $0.event == "encoder-scoped-absence" && $0.session == active.session })
        let decision = try XCTUnwrap(started.firstIndex { $0.event == "encoder-decision-requested" && $0.item == next.id })
        let play = try XCTUnwrap(started.first { $0.event == "playing" && $0.item == next.id })
        XCTAssertEqual(play.time, fromPicker ? "65000" : "0")
        XCTAssertNotEqual(play.session, oldStop.session)
        XCTAssertLessThan(absence, decision)
        let audio = try XCTUnwrap(next.defaultAudioID)
        XCTAssertTrue(started.contains { $0.event == "encoder-audio-confirmed" && $0.session == play.session && $0.time == String(audio) })
        XCTAssertFalse(started.contains { $0.event == "preference-write" || $0.event == "unexpected-preference-write" })

        let embedded = try XCTUnwrap(next.embedded)
        if selection == .chosen {
            XCTAssertEqual(embedded.fullIDs.count, 1)
            XCTAssertEqual(embedded.forcedIDs.count, 1)
            let named = try XCTUnwrap(embedded.fullIDs.first)
            XCTAssertNotEqual(named, try XCTUnwrap(first.embedded?.fullIDs.first))
            if fromPicker {
                try await expectNativeCaption(embedded.chosenCue, capture: "Manual capped embedded selected result")
            }
            let write = try XCTUnwrap(started.firstIndex { $0.event == "caption-preference-write" && $0.item == next.part })
            let readback = try XCTUnwrap(started.firstIndex { $0.event == "caption-preference-readback" && $0.item == next.id })
            XCTAssertEqual(started.filter { $0.event == "caption-preference-write" }.map(\.item), [first.part, next.part])
            XCTAssertEqual(started[write].time, String(named))
            XCTAssertLessThan(absence, write)
            XCTAssertLessThan(write, readback)
            XCTAssertLessThan(readback, decision)
            XCTAssertTrue(started.contains { $0.event == "encoder-caption-confirmed" && $0.session == play.session && $0.time == "burn:\(named)" })
            XCTAssertFalse(started.contains { $0.event == "caption" && $0.item == next.caption })
            if !fromPicker { try await expectNativeCaption(embedded.chosenCue) }
            XCTAssertFalse(app.staticTexts["playback.subtitleText"].exists)
            expectValue(try XCTUnwrap(embedded.fullTitle), on: app.buttons["playback.externalSubtitles"])

            tap(app.revealPlayerCloseControl())
            _ = try await stockNextUpState(at: address) { events in
                events.contains { $0.event == "stopped" && $0.item == next.id && $0.session == play.session }
            }
            try await reopenStockCappedEmbeddedSuccessor(app, address: address, episode: next,
                                                        cue: embedded.chosenCue, locallyRendered: false,
                                                        capture: fromPicker ? "Ordinary capped embedded reopen" : nil)
            let reopened = try await stockNextUpState(at: address) { events in
                events.contains { $0.event == "playing" && $0.item == next.id && $0.session != play.session }
            }
            XCTAssertEqual(reopened.filter { $0.event == "caption-preference-write" }.map(\.item), [first.part, next.part])
            XCTAssertFalse(reopened.contains { $0.event == "caption" && $0.item == next.caption })
            if fromPicker {
                let ordinary = try XCTUnwrap(reopened.first { $0.event == "playing" && $0.item == next.id && $0.session != play.session })
                XCTAssertEqual(ordinary.time, "0")
                XCTAssertTrue(reopened.contains {
                    $0.event == "encoder-caption-confirmed" && $0.session == ordinary.session && $0.time == "burn:\(named)"
                })
                XCTAssertTrue(reopened.contains {
                    $0.event == "encoder-audio-confirmed" && $0.session == ordinary.session && $0.time == String(audio)
                })
            }
        } else {
            if selection == .ambiguous { XCTAssertEqual(embedded.fullIDs.count, 2) }
            if selection == .forcedOnly {
                XCTAssertTrue(embedded.fullIDs.isEmpty)
                XCTAssertEqual(embedded.forcedIDs.count, 1)
            }
            XCTAssertEqual(started.filter { $0.event == "caption-preference-write" }.map(\.item), oldWrites)
            XCTAssertTrue(started.contains { $0.event == "caption" && $0.item == next.caption })
            expectCaption(savedCue, in: app)
            try await expectNativeCaption(savedCue, capture: fromPicker ? "Manual capped embedded selected result" : nil)
            if fromPicker { tap(app.revealPlayerCloseControl()) }
        }
    }

    private func reopenStockCappedEmbeddedSuccessor(_ app: XCUIApplication, address: URL, episode: StockPlexEpisodeAudio.Episode,
                                                    cue: String, locallyRendered: Bool, capture: String? = nil) async throws {
        app.terminate()
        let (data, response) = try await URLSession.shared.data(from: address.appending(path: "fixture/episode-audio"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let stock = try JSONDecoder().decode(StockPlexEpisodeAudio.self, from: data)
        let reopened = openStockPlexEpisode(at: address, stock: stock, episode: episode, maximumBitrate: 4_000_000,
                                          playbackArguments: ["-resumePlayback", "NO"])
        defer { reopened.terminate() }
        if locallyRendered { expectCaption(cue, in: reopened) }
        try await expectNativeCaption(cue, capture: capture)
        if !locallyRendered { XCTAssertFalse(reopened.staticTexts["playback.subtitleText"].exists) }
    }

    func testStockPlexCappedNextUpAmbiguousAudioKeepsTheSavedAudioAndCaption() async throws {
        try await verifyStockCappedNextUpAudio(fixture: "MOONFIN_STOCK_PLEX_CAPPED_NEXT_UP_AMBIGUOUS_AUDIO_URL")
    }

    func testStockPlexCappedNextUpFailedEncoderReleaseNeverWritesSuccessorAudio() async throws {
        try await verifyStockCappedNextUpAudio(fixture: "MOONFIN_STOCK_PLEX_CAPPED_NEXT_UP_AUDIO_RELEASE_REJECTED_URL",
                                             rejectsRelease: true)
    }

    func testStockPlexCappedNextUpRefusedPreferenceShowsAnErrorWithoutStartingTheSuccessor() async throws {
        try await verifyStockCappedNextUpAudio(fixture: "MOONFIN_STOCK_PLEX_CAPPED_NEXT_UP_AUDIO_PREFERENCE_REJECTED_URL",
                                             rejectsPreference: true)
    }

    private enum StockCappedNextUpNamedSubtitle {
        case chosen, ambiguous
    }

    private func verifyStockCappedNextUpAudio(fixture name: String, carriesAudio: Bool = false, carriesSubtitleOff: Bool = false,
                                            namedSubtitle: StockCappedNextUpNamedSubtitle? = nil,
                                            rejectsRelease: Bool = false, rejectsPreference: Bool = false) async throws {
        let address = try fixture(name)
        let (app, first, next) = try await startStockPlexNextUp(at: address, maximumBitrate: 4_000_000) { [self] app, first in
            let audio = app.buttons["playback.audioTracks"]
            expectValue(try XCTUnwrap(first.defaultAudioTitle), on: audio)
            let subtitles = app.buttons["playback.externalSubtitles"]
            if carriesSubtitleOff {
                let cue = try XCTUnwrap(first.cue)
                expectCaption(cue, in: app)
                try await expectNativeCaption(cue)
                chooseNativeCaption("Off", on: subtitles, in: app)
                XCTAssertTrue(app.staticTexts["playback.subtitleText"].waitForNonExistence(timeout: 5))
            }
            let selected = try XCTUnwrap(first.alternateAudioTitle)
            let choice = app.buttons[selected].firstMatch
            openPlayerControl(audio, revealing: choice, in: app)
            tap(choice)
            expectValue(selected, on: audio)
            if carriesSubtitleOff {
                expectValue("Off", on: subtitles)
                XCTAssertFalse(app.staticTexts["playback.subtitleText"].exists)
            }
            if namedSubtitle != nil {
                let saved = try XCTUnwrap(first.cue)
                expectCaption(saved, in: app)
                try await expectNativeCaption(saved)
                let named = try XCTUnwrap(first.alternates?.first { !$0.forced })
                let cue = try XCTUnwrap(named.cue)
                chooseNativeCaption(named.title, on: subtitles, in: app)
                expectCaption(cue, in: app)
                try await expectNativeCaption(cue)
            }
            chooseStockPlexSpeed("1.5×", in: app)
        }
        defer { app.terminate() }
        let stoppedRequest = try await stockNextUpState(at: address) { events in
            events.contains { $0.event == "stop-requested" && $0.item == first.id }
        }
        let oldEncoder = try XCTUnwrap(stoppedRequest.last { $0.event == "encoder-started" && $0.item == first.id })
        let oldAudio = try XCTUnwrap(first.alternateAudioID)
        XCTAssertTrue(stoppedRequest.contains {
            $0.event == "encoder-audio-confirmed" && $0.session == oldEncoder.session && $0.time == String(oldAudio)
        })
        XCTAssertEqual(stoppedRequest.filter { $0.event == "preference-write" }.map(\.item), [first.part])
        XCTAssertFalse(stoppedRequest.contains { $0.event == "stopped" || $0.item == next.id })
        try await markStockNextUp(at: address, path: "fixture/next-up-release-stop")
        if rejectsRelease {
            _ = try await stockNextUpState(at: address) { events in
                events.contains { $0.event == "encoder-release-rejected" && $0.session == oldEncoder.session }
            }
            try await Task.sleep(for: .milliseconds(1_500))
            let refused = try await stockNextUpState(at: address)
            XCTAssertEqual(refused.filter { $0.event == "preference-write" }.map(\.item), [first.part])
            XCTAssertFalse(refused.contains { $0.item == next.id })
            XCTAssertFalse(refused.contains { $0.event == "unexpected-preference-write" })
            return
        }

        let held = try await stockNextUpState(at: address) { events in
            events.contains { $0.event == "encoder-release-requested" && $0.session == oldEncoder.session }
        }
        let stop = try XCTUnwrap(held.first { $0.event == "stopped" && $0.item == first.id })
        XCTAssertEqual(stop.time, "120000")
        XCTAssertNotEqual(stop.session, oldEncoder.session, "The explicit audio switch changed the encoder, while Stop uses the original title session.")
        try await Task.sleep(for: .milliseconds(1_000))
        let beforeRelease = try await stockNextUpState(at: address)
        XCTAssertEqual(beforeRelease.filter { $0.event == "preference-write" }.map(\.item), [first.part])
        XCTAssertFalse(beforeRelease.contains { $0.item == next.id })
        try await markStockNextUp(at: address, path: "fixture/next-up-release-encoder")
        if rejectsPreference {
            let unavailable = app.alerts["Playback Unavailable"]
            XCTAssertTrue(unavailable.waitForExistence(timeout: 12), unavailable.debugDescription)
            XCTAssertTrue(unavailable.staticTexts["Plex couldn’t verify the selected audio for this file."].exists,
                          unavailable.debugDescription)
            let rejected = try await stockNextUpState(at: address) { events in
                events.contains { $0.event == "refused-audio-readback" && $0.item == next.id }
            }
            XCTAssertEqual(rejected.filter { $0.event == "preference-write" }.map(\.item), [first.part, next.part])
            XCTAssertTrue(rejected.contains { $0.event == "encoder-scoped-absence" && $0.session == oldEncoder.session })
            XCTAssertFalse(rejected.contains {
                $0.item == next.id && ["encoder-decision-requested", "encoder-started", "playing"].contains($0.event)
            })
            return
        }

        let started = try await stockNextUpState(at: address) { events in
            events.contains { $0.event == "playing" && $0.item == next.id }
                && events.contains { $0.event == "encoder-first-segment" && $0.item == next.id }
        }
        let absence = try XCTUnwrap(started.firstIndex { $0.event == "encoder-scoped-absence" && $0.session == oldEncoder.session })
        let decision = try XCTUnwrap(started.firstIndex { $0.event == "encoder-decision-requested" && $0.item == next.id })
        let plays = started.filter { $0.event == "playing" && $0.item == next.id }
        XCTAssertEqual(plays.first?.time, "0")
        XCTAssertEqual(Set(plays.compactMap(\.session)).count, 1)
        XCTAssertNotEqual(plays.first?.session, stop.session)
        XCTAssertLessThan(absence, decision)
        let cue = try XCTUnwrap(next.cue)
        if carriesSubtitleOff {
            let progressing = try await stockNextUpState(at: address) { events in
                events.contains { $0.event == "playing" && $0.item == next.id && (Int($0.time ?? "") ?? 0) >= 1_000 }
            }
            let picture = XCUIScreen.main.screenshot()
            let proof = XCTAttachment(screenshot: picture)
            proof.name = "Capped Next Up after Subtitle Off"
            proof.lifetime = .keepAlways
            add(proof)
            XCTAssertFalse(try recognizeNativeCaption(in: picture).joined(separator: " ").localizedCaseInsensitiveContains(cue))
            XCTAssertFalse(app.staticTexts["playback.subtitleText"].exists)
            let subtitles = app.buttons["playback.externalSubtitles"]
            if !subtitles.exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.60)).tap() }
            expectValue("Off", on: subtitles)
            XCTAssertFalse(progressing.contains { $0.event == "caption" && $0.item == next.caption })
        } else if namedSubtitle == .chosen {
            let full = try XCTUnwrap(next.alternates?.filter { !$0.forced })
            let forcedCaptions = try XCTUnwrap(next.alternates?.filter(\.forced))
            XCTAssertEqual(full.count, 1)
            XCTAssertEqual(forcedCaptions.count, 1)
            let named = try XCTUnwrap(full.first)
            let forced = try XCTUnwrap(forcedCaptions.first)
            let previous = try XCTUnwrap(first.alternates?.first { !$0.forced })
            XCTAssertEqual(named.title, previous.title)
            XCTAssertNotEqual(named.route, previous.route)
            let chosenCue = try XCTUnwrap(named.cue)
            expectCaption(chosenCue, in: app)
            try await expectNativeCaption(chosenCue)
            expectValue(named.title, on: app.buttons["playback.externalSubtitles"])
            let requests = try await stockNextUpState(at: address)
            XCTAssertTrue(requests.contains { $0.event == "caption" && $0.item == named.route })
            XCTAssertFalse(requests.contains { $0.event == "caption" && ($0.item == next.caption || $0.item == forced.route) })
        } else {
            XCTAssertTrue(started.contains { $0.event == "caption" && $0.item == next.caption })
            expectCaption(cue, in: app)
            try await expectNativeCaption(cue)
            if namedSubtitle == .ambiguous {
                let alternates = try XCTUnwrap(next.alternates)
                let full = alternates.filter { !$0.forced }
                XCTAssertEqual(full.count, 2)
                XCTAssertEqual(Set(full.map(\.title)).count, 1)
                XCTAssertEqual(alternates.filter(\.forced).count, 1)
                let requestRoutes = Set(alternates.map(\.route))
                let latest = try await stockNextUpState(at: address)
                XCTAssertFalse(latest.contains { $0.event == "caption" && requestRoutes.contains($0.item) })
            }
        }
        XCTAssertFalse(started.contains { $0.event == "unexpected-preference-write" })

        let expectedAudio = try XCTUnwrap(carriesAudio ? next.alternateAudioID : next.defaultAudioID)
        XCTAssertEqual(started.first { $0.event == "encoder-audio-confirmed" && $0.item == next.id }?.time,
                       String(expectedAudio), "The initial successor encoder should deliver the authorized matching track or its saved default.")
        let writes = started.filter { $0.event == "preference-write" }
        XCTAssertEqual(writes.map(\.item), carriesAudio ? [first.part, next.part] : [first.part])
        if carriesAudio {
            let write = try XCTUnwrap(started.firstIndex { $0.event == "preference-write" && $0.item == next.part })
            let readback = try XCTUnwrap(started.firstIndex { $0.event == "carried-audio-readback" && $0.item == next.id })
            XCTAssertEqual(writes.last?.time, String(expectedAudio))
            XCTAssertLessThan(absence, write)
            XCTAssertLessThan(write, readback)
            XCTAssertLessThan(readback, decision)
        }
        if carriesSubtitleOff || namedSubtitle == .chosen {
            let successorSession = try XCTUnwrap(plays.first?.session)
            tap(app.revealPlayerCloseControl())
            let beforeReopen = try await stockNextUpState(at: address) { events in
                events.contains { $0.event == "stopped" && $0.item == next.id && $0.session == successorSession }
            }
            XCTAssertFalse(beforeReopen.contains { $0.event == "caption" && $0.item == next.caption })
            app.terminate()

            let (data, response) = try await URLSession.shared.data(from: address.appending(path: "fixture/episode-audio"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let stock = try JSONDecoder().decode(StockPlexEpisodeAudio.self, from: data)
            let reopened = openStockPlexEpisode(at: address, stock: stock, episode: next, maximumBitrate: 4_000_000,
                                              playbackArguments: ["-resumePlayback", "NO"])
            defer { reopened.terminate() }
            expectCaption(cue, in: reopened)
            try await expectNativeCaption(cue)
            let reopenedEvents = try await stockNextUpState(at: address) { events in
                events.contains { $0.event == "playing" && $0.item == next.id && $0.session != successorSession }
            }
            XCTAssertTrue(reopenedEvents.contains { $0.event == "caption" && $0.item == next.caption })
            XCTAssertEqual(reopenedEvents.filter { $0.event == "preference-write" }.map(\.item), writes.map(\.item))
            XCTAssertFalse(reopenedEvents.contains { $0.event == "unexpected-preference-write" })
        }
    }

    func testStockPlexDirectNextUpFromSplitToSingleKeepsThePreviewDeadline() async throws {
        try await verifyStockPlexMixedDirectNextUp(openingSplit: true, refusesStop: false)
    }

    func testStockPlexDirectNextUpFromSingleToSplitKeepsThePreviewDeadline() async throws {
        try await verifyStockPlexMixedDirectNextUp(openingSplit: false, refusesStop: false)
    }

    func testStockPlexDirectNextUpFromSplitToSingleBlocksAfterARefusedStop() async throws {
        try await verifyStockPlexMixedDirectNextUp(openingSplit: true, refusesStop: true)
    }

    func testStockPlexDirectNextUpFromSingleToSplitBlocksAfterARefusedStop() async throws {
        try await verifyStockPlexMixedDirectNextUp(openingSplit: false, refusesStop: true)
    }

    private func verifyStockPlexMixedDirectNextUp(openingSplit: Bool, refusesStop: Bool) async throws {
        let address = try fixture("MOONFIN_STOCK_PLEX_DIRECT_MIXED_NEXT_UP_URL")
        let (data, response) = try await URLSession.shared.data(from: address.appending(path: "fixture/episode-audio"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let stock = try JSONDecoder().decode(StockPlexEpisodeAudio.self, from: data)
        XCTAssertEqual(stock.episodes.count, 2)
        let first = try XCTUnwrap(stock.episodes.first)
        let next = try XCTUnwrap(stock.episodes.last)
        XCTAssertEqual(first.splitParts?.count, openingSplit ? 2 : nil)
        XCTAssertEqual(next.splitParts?.count, openingSplit ? nil : 2)
        let oldOriginal = first.splitParts?.last?.part ?? first.part
        let firstFreshOriginal = next.splitParts?.first?.part ?? next.part
        let freshOriginals = Set(next.splitParts?.map(\.part) ?? [next.part])
        let sourceDuration = try XCTUnwrap(first.runtime)
        XCTAssertEqual(next.bookmark, 65_000)
        let app = openStockPlexEpisode(at: address, stock: stock, episode: first,
                                       playbackArguments: ["-autoplayNextEpisode", "YES", "-playback.nextUpDisplay", "extended",
                                                           "-playback.nextUpTimeout", "7000"])
        defer { app.terminate() }
        try await captureSplitDirectPicture(channel: 2, name: openingSplit ? "Closing split original" : "Closing single original")
        let opening = try await stockNextUpState(at: address) { rows in
            rows.contains { $0.event == "part" && $0.item == oldOriginal }
                && rows.contains { $0.event == "playing" && $0.item == first.id }
        }
        let previous = try XCTUnwrap(opening.first { $0.event == "playing" && $0.item == first.id })
        XCTAssertEqual(previous.time, "62000")
        XCTAssertEqual(Set(opening.filter { $0.event == "part" }.map(\.item)), [oldOriginal])

        let play = app.buttons["playback.next-up.play"]
        try await expectToolbar("The old Direct original should show its mixed Next Up card.", timeout: 80) { play.exists }
        let armed = nextUpCountdown(in: app).exists
        try await markStockNextUp(at: address, path: "fixture/next-up-preview-observed")
        XCTAssertTrue(armed, "The countdown must start while the old original is playing.")
        let waiting = try await stockNextUpState(at: address) { rows in
            rows.contains { $0.event == "stop-requested" && $0.session == previous.session }
        }
        let marker = try XCTUnwrap(waiting.first { $0.event == "preview-observed" }?.recordedAt)
        let stop = try XCTUnwrap(waiting.first { $0.event == "stop-requested" && $0.item == first.id })
        let stopAt = try XCTUnwrap(stop.recordedAt)
        XCTAssertGreaterThan(stopAt - marker, 0.30)
        XCTAssertEqual(stop.session, previous.session)
        XCTAssertEqual(try XCTUnwrap(stop.time.flatMap(Double.init)), Double(sourceDuration), accuracy: 2)
        XCTAssertFalse(waiting.contains { $0.event == "part" && freshOriginals.contains($0.item) })

        if refusesStop {
            _ = try await stockNextUpState(at: address) { rows in
                rows.contains { $0.event == "stop-rejected" && $0.item == first.id }
            }
            try await Task.sleep(for: .milliseconds(7_400))
            let blocked = try await stockNextUpState(at: address)
            XCTAssertEqual(blocked.filter { $0.event == "stop-requested" && $0.item == first.id }.count, 1)
            XCTAssertFalse(blocked.contains { $0.item == next.id || ($0.event == "part" && freshOriginals.contains($0.item)) })
            XCTAssertFalse(blocked.contains { $0.event.contains("encoder") || $0.event.contains("preference-write") })
            return
        }
        try await markStockNextUp(at: address, path: "fixture/next-up-release-stop")
        guard armed else { return }
        let launched = try await stockNextUpState(at: address) { rows in
            rows.contains { $0.event == "part" && $0.item == firstFreshOriginal }
                && rows.contains { $0.event == "playing" && $0.item == next.id }
        }
        let confirmed = try XCTUnwrap(launched.first { $0.event == "stopped" && $0.session == previous.session })
        let newRead = try XCTUnwrap(launched.first { $0.event == "part" && freshOriginals.contains($0.item) })
        let firstReadAt = try XCTUnwrap(newRead.recordedAt)
        XCTAssertEqual(newRead.item, firstFreshOriginal)
        XCTAssertLessThan(try XCTUnwrap(confirmed.recordedAt), firstReadAt)
        XCTAssertGreaterThan(firstReadAt - marker, 5.5)
        XCTAssertLessThan(firstReadAt - marker, 8.35)
        XCTAssertLessThan(firstReadAt - stopAt, 6.90, "EOF must preserve the preview deadline.")
        XCTAssertEqual(launched.filter { $0.event == "stop-requested" && $0.item == first.id }.count, 1)
        XCTAssertEqual(launched.filter { $0.event == "stopped" && $0.item == first.id }.count, 1)
        let fresh = try XCTUnwrap(launched.first { $0.event == "playing" && $0.item == next.id })
        XCTAssertEqual(fresh.time, "0")
        XCTAssertNotEqual(fresh.session, previous.session)
        XCTAssertFalse(launched.contains { $0.event.contains("encoder") || $0.event.contains("preference-write") })
        try await captureSplitDirectPicture(channel: 0, name: openingSplit ? "Fresh single original" : "First fresh split original")
        tap(app.revealPlayerCloseControl())
    }

    func testStockPlexDirectSplitNextUpKeepsTheDeadlineAndWaitsForTheLogicalStop() async throws {
        try await verifyStockPlexDirectSplitNextUp(.timed)
    }

    func testStockPlexDirectSplitNextUpLeavesEverySuccessorOriginalUnopenedWhenStopIsRefused() async throws {
        try await verifyStockPlexDirectSplitNextUp(.timelineRefused)
    }

    func testStockPlexDirectSplitPlayNowKeepsZeroTimeoutAndVerifiesTheNextOriginal() async throws {
        try await verifyStockPlexDirectSplitNextUp(.playNow)
    }

    private enum StockDirectSplitNextUp {
        case timed, timelineRefused, playNow
    }

    private func verifyStockPlexDirectSplitNextUp(_ mode: StockDirectSplitNextUp) async throws {
        let address = try fixture("MOONFIN_STOCK_PLEX_DIRECT_SPLIT_NEXT_UP_URL")
        let (data, response) = try await URLSession.shared.data(from: address.appending(path: "fixture/episode-audio"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let stock = try JSONDecoder().decode(StockPlexEpisodeAudio.self, from: data)
        XCTAssertEqual(stock.episodes.count, 2)
        let first = try XCTUnwrap(stock.episodes.first)
        let next = try XCTUnwrap(stock.episodes.last)
        let originalFiles = try XCTUnwrap(first.splitParts)
        let successorFiles = try XCTUnwrap(next.splitParts)
        let oldFinal = try XCTUnwrap(originalFiles.last)
        let nextFirst = try XCTUnwrap(successorFiles.first)
        let originalDuration = originalFiles.reduce(0) { $0 + $1.duration }
        let successorIDs = Set(successorFiles.map(\.part))
        let app = openStockPlexEpisode(at: address, stock: stock, episode: first,
                                       playbackArguments: ["-autoplayNextEpisode", "YES", "-playback.nextUpDisplay", "extended",
                                                           "-playback.nextUpTimeout", mode == .playNow ? "0" : "7000"])
        defer { app.terminate() }
        try await captureSplitDirectPicture(channel: 2, name: "Old final Direct original")
        let opening = try await stockNextUpState(at: address) { events in
            events.contains { $0.event == "part" && $0.item == oldFinal.part }
                && events.contains { $0.event == "playing" && $0.item == first.id }
        }
        let old = try XCTUnwrap(opening.first { $0.event == "playing" && $0.item == first.id })
        XCTAssertEqual(old.time, "62000")
        XCTAssertEqual(Set(opening.filter { $0.event == "part" }.map(\.item)), [oldFinal.part])

        let play = app.buttons["playback.next-up.play"]
        let countdown = nextUpCountdown(in: app)
        try await expectToolbar("The verified final Direct original should show its Next Up card.", timeout: 80) {
            mode == .playNow ? play.exists : countdown.exists
        }
        try await markStockNextUp(at: address, path: "fixture/next-up-preview-observed")
        if mode == .playNow {
            XCTAssertFalse(countdown.exists, "The zero timer must keep the pre-end card untimed.")
        }
        let waiting = try await stockNextUpState(at: address) { rows in
            rows.contains { $0.event == "stop-requested" && $0.session == old.session }
        }
        let previewAt = try XCTUnwrap(waiting.first { $0.event == "preview-observed" }?.recordedAt)
        let stop = try XCTUnwrap(waiting.first { $0.event == "stop-requested" && $0.item == first.id })
        let stopAt = try XCTUnwrap(stop.recordedAt)
        XCTAssertEqual(stop.session, old.session)
        XCTAssertEqual(try XCTUnwrap(stop.time.flatMap(Double.init)), Double(originalDuration), accuracy: 2)
        XCTAssertFalse(waiting.contains { $0.event == "part" && successorIDs.contains($0.item) })
        if mode == .playNow {
            XCTAssertFalse(countdown.exists, "The zero timer must remain untimed at EOF.")
            tap(play)
        } else {
            XCTAssertGreaterThan(stopAt - previewAt, 0.30, "The countdown should begin on the final Direct original before EOF.")
        }

        if mode == .timelineRefused {
            _ = try await stockNextUpState(at: address) { rows in
                rows.contains { $0.event == "stop-rejected" && $0.item == first.id }
            }
            try await Task.sleep(for: .milliseconds(7_400))
            let blocked = try await stockNextUpState(at: address)
            XCTAssertEqual(blocked.filter { $0.event == "stop-requested" && $0.item == first.id }.count, 1)
            XCTAssertFalse(blocked.contains { $0.item == next.id || ($0.event == "part" && successorIDs.contains($0.item)) })
            XCTAssertFalse(blocked.contains { $0.event.contains("encoder") || $0.event.contains("preference-write") })
            return
        }

        try await markStockNextUp(at: address, path: "fixture/next-up-release-stop")
        let launched = try await stockNextUpState(at: address) { rows in
            rows.contains { $0.event == "playing" && $0.item == next.id }
                && rows.contains { $0.event == "part" && $0.item == nextFirst.part }
        }
        let confirmed = try XCTUnwrap(launched.first { $0.event == "stopped" && $0.session == old.session })
        let freshPart = try XCTUnwrap(launched.first { $0.event == "part" && successorIDs.contains($0.item) })
        let firstRead = try XCTUnwrap(freshPart.recordedAt)
        XCTAssertEqual(freshPart.item, nextFirst.part)
        XCTAssertLessThan(try XCTUnwrap(confirmed.recordedAt), firstRead)
        XCTAssertEqual(launched.filter { $0.event == "stop-requested" && $0.item == first.id }.count, 1)
        XCTAssertEqual(launched.filter { $0.event == "stopped" && $0.item == first.id }.count, 1)
        let successor = try XCTUnwrap(launched.first { $0.event == "playing" && $0.item == next.id })
        XCTAssertEqual(successor.time, "0")
        XCTAssertNotEqual(successor.session, old.session)
        XCTAssertFalse(launched.contains { $0.event.contains("encoder") || $0.event.contains("preference-write") })
        if mode == .timed {
            XCTAssertGreaterThan(firstRead - previewAt, 5.5)
            XCTAssertLessThan(firstRead - previewAt, 8.35)
            XCTAssertLessThan(firstRead - stopAt, 6.90, "EOF must preserve time already elapsed on the visible countdown.")
        }
        try await captureSplitDirectPicture(channel: 0, name: "Successor first Direct original")
        tap(app.revealPlayerCloseControl())
    }

    private func stockVideoPixel(_ screenshot: XCUIScreenshot) throws -> [UInt8] {
        let frame = try XCTUnwrap(screenshot.image.cgImage)
        let area = CGRect(x: Int(Double(frame.width) * 0.82), y: Int(Double(frame.height) * 0.55), width: 12, height: 12)
        let sample = try XCTUnwrap(frame.cropping(to: area))
        var rgba = [UInt8](repeating: 0, count: 4)
        try rgba.withUnsafeMutableBytes { pixels in
            let context = try XCTUnwrap(CGContext(data: pixels.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                                  bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return rgba
    }

    private func captureSplitDirectPicture(channel: Int, name: String) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < deadline {
            let screenshot = XCUIScreen.main.screenshot()
            let rgba = try stockVideoPixel(screenshot)
            let otherChannels = (0..<3).filter { $0 != channel }.map { Int(rgba[$0]) }
            if Int(rgba[channel]) > (otherChannels.max() ?? 0) + 40 {
                let attachment = XCTAttachment(screenshot: screenshot)
                attachment.name = name
                attachment.lifetime = .keepAlways
                add(attachment)
                return
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTFail("No visible video frame matched \(name).")
    }

    func testStockPlexCappedNextUpFromSingleToSplitConfirmsThePreviousEncoder() async throws {
        try await verifyStockPlexMixedCappedNextUp(openingSplit: false, outcome: .timed)
    }

    func testStockPlexCappedNextUpFromSplitToSingleConfirmsThePreviousEncoder() async throws {
        try await verifyStockPlexMixedCappedNextUp(openingSplit: true, outcome: .timed)
    }

    func testStockPlexCappedNextUpFromSingleToSplitBlocksAfterARefusedTimeline() async throws {
        try await verifyStockPlexMixedCappedNextUp(openingSplit: false, outcome: .timelineRefused)
    }

    func testStockPlexCappedNextUpFromSplitToSingleBlocksAfterARefusedEncoderRelease() async throws {
        try await verifyStockPlexMixedCappedNextUp(openingSplit: true, outcome: .encoderRefused)
    }

    private enum StockMixedCappedOutcome {
        case timed, timelineRefused, encoderRefused
    }

    private func verifyStockPlexMixedCappedNextUp(openingSplit: Bool, outcome: StockMixedCappedOutcome) async throws {
        let address = try fixture("MOONFIN_STOCK_PLEX_CAPPED_MIXED_NEXT_UP_URL")
        let (data, response) = try await URLSession.shared.data(from: address.appending(path: "fixture/episode-audio"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let stock = try JSONDecoder().decode(StockPlexEpisodeAudio.self, from: data)
        XCTAssertEqual(stock.episodes.count, 2)
        let first = try XCTUnwrap(stock.episodes.first)
        let next = try XCTUnwrap(stock.episodes.last)
        XCTAssertEqual(first.splitParts?.count, openingSplit ? 2 : nil)
        XCTAssertEqual(next.splitParts?.count, openingSplit ? nil : 2)
        let sourceDuration = try XCTUnwrap(first.runtime)
        let oldPart = first.splitParts?.last?.part ?? first.part
        let newPart = next.splitParts?.first?.part ?? next.part
        let oldAudio = try XCTUnwrap(first.splitParts?.last?.defaultAudioID ?? first.defaultAudioID)
        let newAudio = try XCTUnwrap(next.splitParts?.first?.defaultAudioID ?? next.defaultAudioID)
        XCTAssertEqual(next.bookmark, 65_000)

        let app = openStockPlexEpisode(at: address, stock: stock, episode: first, maximumBitrate: 4_000_000,
                                       playbackArguments: ["-autoplayNextEpisode", "YES", "-playback.nextUpDisplay", "extended",
                                                           "-playback.nextUpTimeout", "7000"])
        defer { app.terminate() }
        if openingSplit {
            try await expectNativeCaption("1 file 2", capture: "Old capped final split caption")
        } else {
            try await expectNativeCaption(try XCTUnwrap(first.cue), capture: "Old capped single saved SRT")
        }
        try await captureSplitDirectPicture(channel: 2, name: "Closing capped picture")
        let opening = try await stockNextUpState(at: address) { rows in
            rows.contains { $0.event == "playing" && $0.item == first.id }
                && rows.contains { $0.event == "encoder-first-segment" && $0.item == first.id }
        }
        let previous = try XCTUnwrap(opening.first { $0.event == "playing" && $0.item == first.id })
        let encoder = try XCTUnwrap(opening.first { $0.event == "encoder-started" && $0.item == first.id })
        XCTAssertEqual(previous.time, "62000")
        XCTAssertEqual(encoder.session == previous.session, !openingSplit)
        XCTAssertTrue(opening.contains { $0.event == "encoder-selected-part" && $0.session == encoder.session && $0.time == oldPart })
        XCTAssertTrue(opening.contains { $0.event == "encoder-audio-confirmed" && $0.session == encoder.session && $0.time == String(oldAudio) })

        let play = app.buttons["playback.next-up.play"]
        try await expectToolbar("The old capped file should show its mixed Next Up card.", timeout: 80) { play.exists }
        let armed = nextUpCountdown(in: app).exists
        try await markStockNextUp(at: address, path: "fixture/next-up-preview-observed")
        XCTAssertTrue(armed, "The countdown must start while the verified old capped file is playing.")

        let waiting = try await stockNextUpState(at: address) { rows in
            rows.contains { $0.event == "stop-requested" && $0.session == previous.session }
        }
        let marker = try XCTUnwrap(waiting.first { $0.event == "preview-observed" }?.recordedAt)
        let stop = try XCTUnwrap(waiting.first { $0.event == "stop-requested" && $0.item == first.id })
        let stopAt = try XCTUnwrap(stop.recordedAt)
        XCTAssertGreaterThan(stopAt - marker, 0.30)
        XCTAssertEqual(try XCTUnwrap(stop.time.flatMap(Double.init)), Double(sourceDuration), accuracy: 2)
        XCTAssertFalse(waiting.contains { $0.item == next.id })

        if outcome == .timelineRefused {
            _ = try await stockNextUpState(at: address) { rows in
                rows.contains { $0.event == "stop-rejected" && $0.item == first.id }
                    && rows.contains { $0.event == "encoder-release-requested" && $0.session == encoder.session }
            }
            try await markStockNextUp(at: address, path: "fixture/next-up-release-encoder")
            _ = try await stockNextUpState(at: address) { rows in
                rows.contains { $0.event == "encoder-release-receipt" && $0.session == encoder.session }
            }
        } else {
            XCTAssertFalse(waiting.contains { $0.event == "encoder-release-requested" && $0.session == encoder.session })
            try await markStockNextUp(at: address, path: "fixture/next-up-release-stop")
            let released = try await stockNextUpState(at: address) { rows in
                rows.contains { $0.event == "encoder-release-requested" && $0.session == encoder.session }
            }
            let confirmed = try XCTUnwrap(released.first { $0.event == "stopped" && $0.session == previous.session })
            let release = try XCTUnwrap(released.first { $0.event == "encoder-release-requested" && $0.session == encoder.session })
            XCTAssertLessThan(try XCTUnwrap(confirmed.recordedAt), try XCTUnwrap(release.recordedAt))
            XCTAssertFalse(released.contains { $0.item == next.id })
            if outcome == .timed {
                XCTAssertFalse(released.contains { $0.event == "encoder-release-receipt" && $0.session == encoder.session })
                try await markStockNextUp(at: address, path: "fixture/next-up-release-encoder")
            } else {
                _ = try await stockNextUpState(at: address) { rows in
                    rows.contains { $0.event == "encoder-release-rejected" && $0.session == encoder.session }
                }
            }
        }

        if outcome != .timed {
            try await Task.sleep(for: .milliseconds(7_400))
            let blocked = try await stockNextUpState(at: address)
            XCTAssertEqual(blocked.filter { $0.event == "stop-requested" && $0.item == first.id }.count, 1)
            XCTAssertEqual(blocked.filter { $0.event == "encoder-release-requested" && $0.session == encoder.session }.count, 1)
            XCTAssertFalse(blocked.contains { $0.item == next.id || $0.event.contains("preference-write") || $0.event == "part" })
            return
        }
        guard armed else { return }
        let launched = try await stockNextUpState(at: address) { rows in
            rows.contains { $0.event == "encoder-first-segment" && $0.item == next.id }
                && rows.contains { $0.event == "playing" && $0.item == next.id }
        }
        let receipt = try XCTUnwrap(launched.first { $0.event == "encoder-release-receipt" && $0.session == encoder.session })
        let receiptTime = try XCTUnwrap(receipt.recordedAt)
        let absent = try XCTUnwrap(launched.first {
            $0.event == "encoder-authenticated-playlist" && $0.session == encoder.session && $0.time == "404"
                && ($0.recordedAt ?? 0) > receiptTime
        })
        let decision = try XCTUnwrap(launched.first { $0.event == "encoder-decision-requested" && $0.item == next.id })
        let decisionAt = try XCTUnwrap(decision.recordedAt)
        XCTAssertLessThan(try XCTUnwrap(absent.recordedAt), decisionAt)
        XCTAssertGreaterThan(decisionAt - marker, 5.5)
        XCTAssertLessThan(decisionAt - marker, 8.35)
        XCTAssertLessThan(decisionAt - stopAt, 6.90, "EOF must preserve the preview deadline.")
        XCTAssertEqual(decision.time, "4000")
        XCTAssertNotEqual(decision.session, encoder.session)
        let successor = try XCTUnwrap(launched.first { $0.event == "playing" && $0.item == next.id })
        XCTAssertEqual(successor.time, "0")
        XCTAssertNotEqual(successor.session, previous.session)
        XCTAssertEqual(decision.session == successor.session, openingSplit)
        XCTAssertEqual(launched.filter { $0.event == "stop-requested" && $0.item == first.id }.count, 1)
        XCTAssertEqual(launched.filter { $0.event == "encoder-release-requested" && $0.session == encoder.session }.count, 1)
        XCTAssertEqual(launched.filter { $0.event == "encoder-started" && $0.item == next.id }.count, 1)
        XCTAssertTrue(launched.contains { $0.event == "encoder-selected-part" && $0.session == decision.session && $0.time == newPart })
        XCTAssertTrue(launched.contains { $0.event == "encoder-audio-confirmed" && $0.session == decision.session && $0.time == String(newAudio) })
        XCTAssertFalse(launched.contains { $0.event.contains("preference-write") || $0.event == "part" })
        try await captureSplitDirectPicture(channel: 0, name: "Fresh capped picture")
        if openingSplit {
            try await expectNativeCaption(try XCTUnwrap(next.cue), capture: "Fresh capped single saved SRT")
        } else {
            try await expectNativeCaption("2 file 1", capture: "Fresh capped first split caption")
        }
        let watched = try await stockNextUpState(at: address)
        XCTAssertEqual(Set(watched.filter { $0.event == "caption" }.map { $0.item }),
                       [try XCTUnwrap(openingSplit ? next.caption : first.caption)])
        tap(app.revealPlayerCloseControl())
    }

    func testStockPlexCappedSplitNextUpKeepsThePreviewDeadlineAcrossVerifiedFinalChildRelease() async throws {
        try await verifyStockPlexCappedSplitNextUp(.timed)
    }

    func testStockPlexCappedSplitNextUpRejectsUnconfirmedOldTimeline() async throws {
        try await verifyStockPlexCappedSplitNextUp(.timelineRefused)
    }

    func testStockPlexCappedSplitNextUpRejectsUnconfirmedFinalChildRelease() async throws {
        try await verifyStockPlexCappedSplitNextUp(.childRefused)
    }

    func testStockPlexCappedSplitPlayNowKeepsZeroTimeoutAndConfirmsTheFinalChild() async throws {
        try await verifyStockPlexCappedSplitNextUp(.playNow)
    }

    private enum StockCappedSplitNextUp {
        case timed, timelineRefused, childRefused, playNow
    }

    private func verifyStockPlexCappedSplitNextUp(_ mode: StockCappedSplitNextUp) async throws {
        let address = try fixture("MOONFIN_STOCK_PLEX_MANUAL_CAPPED_SPLIT_URL")
        let (data, response) = try await URLSession.shared.data(from: address.appending(path: "fixture/episode-audio"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let stock = try JSONDecoder().decode(StockPlexEpisodeAudio.self, from: data)
        XCTAssertEqual(stock.episodes.count, 2)
        let first = try XCTUnwrap(stock.episodes.first)
        let next = try XCTUnwrap(stock.episodes.last)
        let initialParts = try XCTUnwrap(first.splitParts)
        let successorParts = try XCTUnwrap(next.splitParts)
        let finalChild = try XCTUnwrap(initialParts.last)
        let firstSuccessor = try XCTUnwrap(successorParts.first)
        let duration = initialParts.reduce(0) { $0 + $1.duration }
        let app = openStockPlexEpisode(at: address, stock: stock, episode: first, maximumBitrate: 4_000_000,
                                       playbackArguments: ["-autoplayNextEpisode", "YES", "-playback.nextUpDisplay", "extended",
                                                           "-playback.nextUpTimeout", mode == .playNow ? "0" : "7000"])
        defer { app.terminate() }

        try await expectNativeCaption("1 file 2", capture: "Next Up old final split file")
        let playing = try await stockNextUpState(at: address) { rows in
            rows.contains { $0.event == "playing" && $0.item == first.id }
                && rows.contains { $0.event == "encoder-first-segment" && $0.item == first.id }
        }
        let oldTimeline = try XCTUnwrap(playing.first { $0.event == "playing" && $0.item == first.id })
        let activeEncoder = try XCTUnwrap(playing.first { $0.event == "encoder-started" && $0.item == first.id })
        XCTAssertEqual(oldTimeline.time, "62000")
        XCTAssertNotEqual(oldTimeline.session, activeEncoder.session)
        XCTAssertTrue(playing.contains { $0.event == "encoder-selected-part" && $0.session == activeEncoder.session && $0.time == finalChild.part })
        XCTAssertTrue(playing.contains { $0.event == "encoder-audio-confirmed" && $0.session == activeEncoder.session && $0.time == String(finalChild.defaultAudioID) })
        XCTAssertTrue(playing.contains { $0.event == "encoder-split-caption-confirmed" && $0.session == activeEncoder.session && $0.time == String(finalChild.savedSubtitleID) })

        let button = app.buttons["playback.next-up.play"]
        let countdown = app.descendants(matching: .any)["playback.next-up.countdown"].firstMatch
        try await expectToolbar("The verified final file should show its Next Up card.", timeout: 80) {
            mode == .playNow ? button.exists : countdown.exists
        }
        try await markStockNextUp(at: address, path: "fixture/next-up-preview-observed")
        if mode == .playNow {
            XCTAssertFalse(countdown.exists, "A disabled timer must never start on the pre-end card.")
            let before = try await stockNextUpState(at: address, timeout: .seconds(6)) { events in
                events.contains { $0.event == "stop-requested" && $0.session == oldTimeline.session }
            }
            XCTAssertFalse(countdown.exists, "The zero setting must remain untimed after EOF.")
            XCTAssertFalse(before.contains { $0.item == next.id })
            tap(button)
        }

        let waiting = try await stockNextUpState(at: address) { rows in
            rows.contains { $0.event == "stop-requested" && $0.session == oldTimeline.session }
        }
        let previewAt = try XCTUnwrap(waiting.first { $0.event == "preview-observed" }?.recordedAt)
        let stop = try XCTUnwrap(waiting.first { $0.event == "stop-requested" && $0.item == first.id })
        let stopAt = try XCTUnwrap(stop.recordedAt)
        if mode != .playNow {
            XCTAssertGreaterThan(stopAt - previewAt, 0.30, "The countdown must appear while the original final file is still playing.")
        }
        XCTAssertEqual(stop.session, oldTimeline.session)
        // The stock graph and timeline receipt round the same source clock to integer milliseconds.
        XCTAssertEqual(try XCTUnwrap(stop.time.flatMap(Double.init)), Double(duration), accuracy: 2)
        XCTAssertFalse(waiting.contains { $0.item == next.id })
        if mode != .timelineRefused {
            try await markStockNextUp(at: address, path: "fixture/next-up-release-stop")
        }

        let releasing = try await stockNextUpState(at: address) { rows in
            rows.contains { $0.event == "encoder-release-requested" && $0.session == activeEncoder.session }
        }
        XCTAssertEqual(releasing.filter { $0.event == "encoder-release-requested" && $0.item == first.id }.map(\.session),
                       [activeEncoder.session])
        XCTAssertFalse(releasing.contains { $0.item == next.id })
        if mode != .childRefused {
            try await markStockNextUp(at: address, path: "fixture/next-up-release-encoder")
        }

        if mode == .timelineRefused || mode == .childRefused {
            let reason = mode == .timelineRefused ? "stop-rejected" : "encoder-release-rejected"
            _ = try await stockNextUpState(at: address) { rows in
                rows.contains { $0.event == reason && $0.item == first.id }
            }
            try await Task.sleep(for: .milliseconds(7_400))
            let blocked = try await stockNextUpState(at: address)
            XCTAssertEqual(blocked.filter { $0.event == "stop-requested" && $0.item == first.id }.count, 1)
            XCTAssertEqual(blocked.filter { $0.event == "encoder-release-requested" && $0.item == first.id }.map(\.session),
                           [activeEncoder.session])
            XCTAssertFalse(blocked.contains { $0.item == next.id || $0.event.contains("preference-write") })
            return
        }

        let launched = try await stockNextUpState(at: address) { rows in
            rows.contains { $0.event == "playing" && $0.item == next.id }
                && rows.contains { $0.event == "encoder-first-segment" && $0.item == next.id }
        }
        let stopped = try XCTUnwrap(launched.first { $0.event == "stopped" && $0.session == oldTimeline.session })
        let release = try XCTUnwrap(launched.first { $0.event == "encoder-release-receipt" && $0.session == activeEncoder.session })
        let absence = try XCTUnwrap(launched.first {
            $0.event == "encoder-authenticated-playlist" && $0.session == activeEncoder.session && $0.time == "404"
        })
        let decision = try XCTUnwrap(launched.first { $0.event == "encoder-decision-requested" && $0.item == next.id })
        XCTAssertLessThan(try XCTUnwrap(stopped.recordedAt), try XCTUnwrap(release.recordedAt))
        XCTAssertLessThan(try XCTUnwrap(release.recordedAt), try XCTUnwrap(absence.recordedAt))
        XCTAssertLessThan(try XCTUnwrap(absence.recordedAt), try XCTUnwrap(decision.recordedAt))
        let decisionAt = try XCTUnwrap(decision.recordedAt)
        if mode == .timed {
            XCTAssertGreaterThan(decisionAt - previewAt, 5.5, "The positive preview deadline should survive ordinary EOF.")
            XCTAssertLessThan(decisionAt - previewAt, 8.35, "EOF and the old receipts must not restart the deadline.")
            XCTAssertLessThan(decisionAt - stopAt, 6.90, "EOF must preserve time already elapsed on the visible countdown.")
        }

        XCTAssertEqual(launched.filter { $0.event == "stop-requested" && $0.item == first.id }.count, 1)
        XCTAssertEqual(launched.filter { $0.event == "stopped" && $0.item == first.id }.count, 1)
        let successor = try XCTUnwrap(launched.first { $0.event == "playing" && $0.item == next.id })
        XCTAssertEqual(successor.time, "0")
        XCTAssertNotEqual(successor.session, oldTimeline.session)
        XCTAssertNotEqual(decision.session, activeEncoder.session)
        XCTAssertEqual(launched.filter { $0.event == "encoder-started" && $0.item == next.id }.count, 1)
        XCTAssertTrue(launched.contains { $0.event == "encoder-selected-part" && $0.session == decision.session && $0.time == firstSuccessor.part })
        XCTAssertTrue(launched.contains { $0.event == "encoder-audio-confirmed" && $0.session == decision.session && $0.time == String(firstSuccessor.defaultAudioID) })
        XCTAssertTrue(launched.contains { $0.event == "encoder-split-caption-confirmed" && $0.session == decision.session && $0.time == String(firstSuccessor.savedSubtitleID) })
        XCTAssertFalse(launched.contains { $0.event.contains("preference-write") })
        try await expectNativeCaption("2 file 1", capture: "Next Up successor first split file")
        tap(app.revealPlayerCloseControl())
    }

    func testStockPlexCappedNextUpWaitsForTimelineStopAndExactEncoderRelease() async throws {
        let address = try fixture("MOONFIN_STOCK_PLEX_NEXT_UP_CAPPED_URL")
        let (app, first, next) = try await startStockPlexNextUp(at: address, maximumBitrate: 4_000_000)
        defer { app.terminate() }
        let waiting = try await stockNextUpState(at: address) { events in
            events.contains { $0.event == "stop-requested" && $0.item == first.id }
        }
        let prior = try XCTUnwrap(waiting.first { $0.event == "encoder-started" && $0.item == first.id })
        let preview = try XCTUnwrap(waiting.first { $0.event == "preview-observed" }?.recordedAt)
        let stopRequest = try XCTUnwrap(waiting.first { $0.event == "stop-requested" && $0.item == first.id })
        XCTAssertGreaterThan(try XCTUnwrap(stopRequest.recordedAt) - preview, 0.35)
        XCTAssertEqual(stopRequest.session, prior.session)
        XCTAssertEqual(stopRequest.time, "86000")
        try await Task.sleep(for: .milliseconds(6_200))
        let beforeStopReceipt = try await stockNextUpState(at: address)
        XCTAssertFalse(beforeStopReceipt.contains { $0.event == "stopped" && $0.item == first.id })
        XCTAssertFalse(beforeStopReceipt.contains { $0.event == "encoder-release-requested" || $0.item == next.id })
        try await markStockNextUp(at: address, path: "fixture/next-up-release-stop")

        let heldEncoder = try await stockNextUpState(at: address) { events in
            events.contains { $0.event == "encoder-release-requested" && $0.session == prior.session }
        }
        XCTAssertTrue(heldEncoder.contains { $0.event == "stopped" && $0.session == prior.session })
        try await Task.sleep(for: .milliseconds(2_000))
        let beforeReleaseReceipt = try await stockNextUpState(at: address)
        XCTAssertFalse(beforeReleaseReceipt.contains { $0.event == "encoder-release-receipt" || $0.item == next.id })
        try await markStockNextUp(at: address, path: "fixture/next-up-release-encoder")

        let started = try await stockNextUpState(at: address) { events in
            events.contains { $0.event == "playing" && $0.item == next.id }
                && events.contains { $0.event == "encoder-first-segment" && $0.item == next.id }
        }
        let release = try XCTUnwrap(started.first { $0.event == "encoder-release-receipt" && $0.session == prior.session })
        let receiptTime = try XCTUnwrap(release.recordedAt)
        let vanished = try XCTUnwrap(started.first {
            $0.event == "encoder-scoped-absence" && $0.session == prior.session && ($0.recordedAt ?? 0) > receiptTime
        })
        let expected = try XCTUnwrap(started.first { $0.event == "encoder-decision-requested" && $0.item == next.id })
        let fresh = try XCTUnwrap(started.first { $0.event == "encoder-started" && $0.item == next.id })
        XCTAssertLessThan(try XCTUnwrap(vanished.recordedAt), try XCTUnwrap(expected.recordedAt))
        XCTAssertEqual(expected.time, "4000")
        XCTAssertEqual(expected.session, fresh.session)
        XCTAssertNotEqual(fresh.session, prior.session)
        XCTAssertEqual(Set(started.filter { $0.event == "encoder-started" && $0.item == next.id }.compactMap(\.session)).count, 1)
        XCTAssertEqual(started.first { $0.event == "playing" && $0.item == next.id }?.time, "0")
        XCTAssertEqual(started.filter { $0.event == "stopped" && $0.item == first.id }.count, 1)
        XCTAssertFalse(started.contains { $0.event == "preference-write" || $0.event == "part" })
        let playing = try await stockNextUpState(at: address) { events in
            events.contains { $0.event == "playing" && $0.item == next.id && (Int($0.time ?? "") ?? 0) >= 1_000 }
        }
        let requestedCaptions = Set(playing.filter { $0.event == "caption" }.map(\.item))
        XCTAssertEqual(requestedCaptions, Set([try XCTUnwrap(first.caption), try XCTUnwrap(next.caption)]))
        let screenshot = XCUIScreen.main.screenshot()
        let rgba = try stockVideoPixel(screenshot)
        XCTAssertGreaterThan(Int(rgba[2]), max(Int(rgba[0]), Int(rgba[1])) + 40, "The successor should draw its distinct navy picture.")
        let proof = XCTAttachment(screenshot: screenshot)
        proof.name = "Actual capped successor picture"
        proof.lifetime = .keepAlways
        add(proof)
        let cue = try XCTUnwrap(next.cue)
        expectCaption(cue, in: app)
        try await expectNativeCaption(cue)
    }

    func testStockPlexCappedNextUpLeavesTheSuccessorUnopenedWhenTheEncoderReleaseIsRejected() async throws {
        let address = try fixture("MOONFIN_STOCK_PLEX_NEXT_UP_CAPPED_RELEASE_REJECTED_URL")
        let (app, first, next) = try await startStockPlexNextUp(at: address, maximumBitrate: 4_000_000)
        defer { app.terminate() }
        _ = try await stockNextUpState(at: address) { events in
            events.contains { $0.event == "encoder-release-rejected" && $0.item == first.id }
        }
        try await Task.sleep(for: .milliseconds(7_400))
        let events = try await stockNextUpState(at: address)
        XCTAssertEqual(events.filter { $0.event == "stopped" && $0.item == first.id }.count, 1)
        XCTAssertEqual(events.filter { $0.event == "encoder-release-requested" && $0.item == first.id }.count, 1)
        XCTAssertFalse(events.contains { $0.item == next.id || $0.event == "preference-write" })
    }

    func testStockPlexPlayNextConfirmsStopWithoutWaitingForTheCountdown() async throws {
        let address = try fixture("MOONFIN_STOCK_PLEX_NEXT_UP_HELD_URL")
        let (app, first, next) = try await startStockPlexNextUp(at: address)
        defer { app.terminate() }
        app.buttons["playback.next-up.play"].tap()
        let waiting = try await stockNextUpState(at: address, until: { events in
            events.contains { $0.event == "stop-requested" && $0.item == first.id }
        })
        XCTAssertFalse(waiting.contains { $0.event == "part" && $0.item == next.part })
        try await markStockNextUp(at: address, path: "fixture/next-up-release-stop")
        let finished = try await stockNextUpState(at: address, until: { events in
            events.contains { $0.event == "playing" && $0.item == next.id }
        })
        let preview = try XCTUnwrap(finished.first { $0.event == "preview-observed" }?.recordedAt)
        let successor = try XCTUnwrap(finished.first { $0.event == "part" && $0.item == next.part }?.recordedAt)
        XCTAssertLessThan(successor - preview, 6, "Play Next should act before the seven-second deadline.")
        try assertOneStockSuccessor(finished, after: first, next: next)
    }

    func testStockPlexDismissingNextUpKeepsTheCurrentEpisodeAndCancelsItsClock() async throws {
        let address = try fixture("MOONFIN_STOCK_PLEX_NEXT_UP_URL")
        let (app, first, next) = try await startStockPlexNextUp(at: address, autoplay: false)
        let card = app.buttons["playback.next-up.dismiss"]
        card.tap()
        let finished = try await stockNextUpState(at: address, until: { events in
            events.contains { $0.event == "stopped" && $0.item == first.id }
        })
        let stops = finished.filter { $0.event == "stopped" && $0.item == first.id }
        XCTAssertEqual(stops.count, 1)
        let stopTime = try XCTUnwrap(stops.first?.time.flatMap(Int.init))
        XCTAssertEqual(Double(stopTime), 86_000, accuracy: 150)
        XCTAssertFalse(finished.contains { $0.event == "part" && $0.item == next.part })
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 8))
    }

    func testStockPlexNextUpCarriesChosenAudioIntoTheReorderedDirectEpisode() async throws {
        try await verifyStockPlexNextUpAudio(fixture: "MOONFIN_STOCK_PLEX_NEXT_UP_AUDIO_URL", successorAudio: "Japanese")
    }

    func testStockPlexNextUpKeepsSavedAudioWhenTwoSuccessorTracksMatch() async throws {
        try await verifyStockPlexNextUpAudio(fixture: "MOONFIN_STOCK_PLEX_NEXT_UP_AMBIGUOUS_AUDIO_URL", successorAudio: "English")
    }

    private func verifyStockPlexNextUpAudio(fixture name: String, successorAudio: String) async throws {
        let address = try fixture(name)
        let (app, first, next) = try await startStockPlexNextUp(at: address, choosingJapanese: true)
        defer { app.terminate() }
        _ = try await stockNextUpState(at: address, until: { events in
            events.contains { $0.event == "stop-requested" && $0.item == first.id }
        })
        try await Task.sleep(for: .milliseconds(6_000))
        let waiting = try await stockNextUpState(at: address)
        XCTAssertEqual(waiting.filter { $0.event == "stop-requested" && $0.item == first.id }.count, 1)
        XCTAssertFalse(waiting.contains { $0.event == "stopped" && $0.item == first.id })
        XCTAssertFalse(waiting.contains { $0.event == "part" && $0.item == next.part })
        try await markStockNextUp(at: address, path: "fixture/next-up-release-stop")
        let finished = try await stockNextUpState(at: address, until: { events in
            events.contains { $0.event == "playing" && $0.item == next.id }
        })
        try assertOneStockSuccessor(finished, after: first, next: next, originalDuration: 96_000)
        let audio = app.buttons["playback.audioTracks"]
        expectValue(successorAudio, on: audio)
    }

    func testStockPlexNextUpKeepsExplicitPrimarySubtitlesOffAndCarriesAudio() async throws {
        try await verifyStockPlexNextUpSubtitles(.off)
    }

    func testStockPlexNextUpRendersTheSuccessorsSavedDefaultWhenSubtitlesAreUntouched() async throws {
        try await verifyStockPlexNextUpSubtitles(.untouched)
    }

    func testStockPlexNextUpRendersTheChosenSRTAndSkipsTheForcedOption() async throws {
        try await verifyStockPlexNextUpSubtitles(.named, fixture: "MOONFIN_STOCK_PLEX_NEXT_UP_SRT_URL")
    }

    func testStockPlexNextUpKeepsTheSavedSRTWhenTheFullChoiceIsAmbiguous() async throws {
        try await verifyStockPlexNextUpSubtitles(.ambiguous, fixture: "MOONFIN_STOCK_PLEX_NEXT_UP_AMBIGUOUS_SRT_URL")
    }

    private enum StockNextUpSubtitles: Equatable {
        case off, untouched, named, ambiguous

        var choosesNamedTrack: Bool { self == .named || self == .ambiguous }
    }

    private func verifyStockPlexNextUpSubtitles(_ selection: StockNextUpSubtitles,
                                                fixture name: String = "MOONFIN_STOCK_PLEX_NEXT_UP_SUBTITLE_OFF_URL") async throws {
        let address = try fixture(name)
        let (app, first, next) = try await startStockPlexNextUp(at: address, choosingJapanese: true) { app, original in
            self.expectCaption(try XCTUnwrap(original.cue), in: app)
            let subtitles = app.buttons["playback.externalSubtitles"]
            switch selection {
            case .off:
                let off = app.buttons["Off"].firstMatch
                self.openPlayerControl(subtitles, revealing: off, in: app)
                self.tap(off)
                self.expectValue("Off", on: subtitles)
                XCTAssertTrue(app.staticTexts["playback.subtitleText"].waitForNonExistence(timeout: 5))
            case .named, .ambiguous:
                let chosen = try XCTUnwrap(original.alternates?.first { !$0.forced })
                let choice = app.buttons[chosen.title].firstMatch
                self.openPlayerControl(subtitles, revealing: choice, in: app)
                self.tap(choice)
                self.expectCaption(try XCTUnwrap(chosen.cue), in: app)
            case .untouched:
                break
            }
        }
        defer { app.terminate() }
        _ = try await stockNextUpState(at: address, until: { events in
            events.contains { $0.event == "stop-requested" && $0.item == first.id }
        })
        try await Task.sleep(for: .milliseconds(6_000))
        let waiting = try await stockNextUpState(at: address)
        XCTAssertEqual(waiting.filter { $0.event == "stop-requested" && $0.item == first.id }.count, 1)
        let firstCaption = try XCTUnwrap(first.caption)
        let successorCaption = try XCTUnwrap(next.caption)
        XCTAssertNotEqual(firstCaption, successorCaption)
        var expectedCaptions = Set([firstCaption])
        if selection.choosesNamedTrack {
            let chosen = try XCTUnwrap(first.alternates?.first { !$0.forced })
            expectedCaptions.insert(chosen.route)
        }
        XCTAssertEqual(Set(waiting.filter { $0.event == "caption" }.map(\.item)), expectedCaptions)
        XCTAssertFalse(waiting.contains { $0.event == "stopped" && $0.item == first.id })
        XCTAssertFalse(waiting.contains { $0.event == "part" && $0.item == next.part })
        try await markStockNextUp(at: address, path: "fixture/next-up-release-stop")
        let started = try await stockNextUpState(at: address, until: { events in
            events.contains { $0.event == "playing" && $0.item == next.id }
        })
        try assertOneStockSuccessor(started, after: first, next: next, originalDuration: 96_000)
        expectValue("Japanese", on: app.buttons["playback.audioTracks"])
        let subtitles = app.buttons["playback.externalSubtitles"]
        let fullChoices = next.alternates?.filter { !$0.forced } ?? []
        switch selection {
        case .off:
            expectValue("Off", on: subtitles)
            XCTAssertFalse(app.staticTexts["playback.subtitleText"].exists)
        case .named:
            XCTAssertEqual(fullChoices.count, 1)
            XCTAssertEqual(next.alternates?.filter(\.forced).count, 1)
            let chosen = try XCTUnwrap(fullChoices.first)
            expectValue(chosen.title, on: subtitles)
            expectCaption(try XCTUnwrap(chosen.cue), in: app)
            expectedCaptions.insert(chosen.route)
        case .ambiguous, .untouched:
            if selection == .ambiguous {
                XCTAssertEqual(fullChoices.count, 2)
                XCTAssertEqual(Set(fullChoices.map(\.title)).count, 1)
                XCTAssertEqual(next.alternates?.filter(\.forced).count, 1)
            }
            expectValue("English", on: subtitles)
            expectCaption(try XCTUnwrap(next.cue), in: app)
            expectedCaptions.insert(successorCaption)
        }
        if selection.choosesNamedTrack {
            let proof = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            proof.name = selection == .named ? "Plex Next Up chosen full SRT" : "Plex Next Up saved SRT fallback"
            proof.lifetime = .keepAlways
            add(proof)
        }
        let completed = try await stockNextUpState(at: address)
        XCTAssertEqual(Set(completed.filter { $0.event == "caption" }.map(\.item)), expectedCaptions)
        XCTAssertFalse(completed.contains { $0.event == "preference-write" })
    }

    func testStockPlexNextUpRendersTheChosenNativeEmbeddedCaption() async throws {
        try await verifyStockPlexNextUpEmbedded(fixture: "MOONFIN_STOCK_PLEX_NEXT_UP_EMBEDDED_URL", expectsFrench: true)
    }

    func testStockPlexNextUpRendersSavedFullEnglishForAmbiguousEmbeddedCaptions() async throws {
        try await verifyStockPlexNextUpEmbedded(fixture: "MOONFIN_STOCK_PLEX_NEXT_UP_AMBIGUOUS_EMBEDDED_URL", expectsFrench: false)
    }

    private func verifyStockPlexNextUpEmbedded(fixture name: String, expectsFrench: Bool) async throws {
        let address = try fixture(name)
        let (app, first, next) = try await startStockPlexNextUp(at: address, choosingJapanese: true, previewWait: 85) { app, first in
            let subtitles = app.buttons["playback.externalSubtitles"]
            self.chooseNativeCaption("English", on: subtitles, in: app)
            _ = try await self.stockNextUpState(at: address) { events in
                events.contains { $0.event == "playing" && $0.item == first.id && (Int($0.time ?? "") ?? 0) >= 78_000 }
            }
            self.chooseNativeCaption("French", on: subtitles, in: app)
            self.chooseStockPlexSpeed("2×", in: app)
            _ = try await self.stockNextUpState(at: address, timeout: .seconds(44)) { events in
                events.contains { $0.event == "playing" && $0.item == first.id && (Int($0.time ?? "") ?? 0) >= 145_000 }
            }
            self.chooseStockPlexSpeed("0.5×", in: app)
        }
        defer { app.terminate() }
        _ = try await stockNextUpState(at: address, until: { events in
            events.contains { $0.event == "stop-requested" && $0.item == first.id }
        })
        try await Task.sleep(for: .milliseconds(6_000))
        let waiting = try await stockNextUpState(at: address)
        XCTAssertEqual(waiting.filter { $0.event == "stop-requested" && $0.item == first.id }.count, 1)
        XCTAssertEqual(waiting.first { $0.event == "playing" && $0.item == first.id }?.time, "62000")
        XCTAssertFalse(waiting.contains { $0.event == "stopped" && $0.item == first.id })
        XCTAssertFalse(waiting.contains { $0.event == "part" && $0.item == next.part })
        try await markStockNextUp(at: address, path: "fixture/next-up-release-stop")
        let started = try await stockNextUpState(at: address, until: { events in
            events.contains { $0.event == "playing" && $0.item == next.id }
        })
        try assertOneStockSuccessor(started, after: first, next: next, originalDuration: 180_000)
        expectValue("Japanese", on: app.buttons["playback.audioTracks"])
        let subtitles = app.buttons["playback.externalSubtitles"]
        let expected = expectsFrench ? "French" : "English"
        expectValue(expected, on: subtitles)
        XCTAssertEqual(subtitles.value as? String, expected)
        let captions = try XCTUnwrap(next.embedded)
        try await expectNativeCaption(expectsFrench ? captions.chosenCue : captions.defaultCue)
        let finished = try await stockNextUpState(at: address)
        XCTAssertFalse(finished.contains { $0.event == "caption" || $0.event == "preference-write" })
    }

    private func chooseStockPlexSpeed(_ label: String, in app: XCUIApplication) {
        let choice = app.buttons[label].firstMatch
        openPlayerControl(app.buttons["playback.speed"], revealing: choice, in: app)
        tap(choice)
    }

    private func startStockPlexNextUp(at address: URL, autoplay: Bool = true, choosingJapanese: Bool = false, previewWait: TimeInterval = 52,
                                     maximumBitrate: Int = 0, beforePreview: ((XCUIApplication, StockPlexEpisodeAudio.Episode) async throws -> Void)? = nil) async throws
        -> (XCUIApplication, StockPlexEpisodeAudio.Episode, StockPlexEpisodeAudio.Episode) {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let (data, response) = try await URLSession.shared.data(from: address.appending(path: "fixture/episode-audio"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let stock = try JSONDecoder().decode(StockPlexEpisodeAudio.self, from: data)
        XCTAssertEqual(stock.episodes.count, 2)
        let first = try XCTUnwrap(stock.episodes.first)
        let next = try XCTUnwrap(stock.episodes.last)
        let app = openStockPlexEpisode(at: address, stock: stock, episode: first, maximumBitrate: maximumBitrate,
                                     playbackArguments: ["-autoplayNextEpisode", autoplay ? "YES" : "NO", "-playback.nextUpTimeout", "7000",
                                                         "-playback.nextUpDisplay", "extended"])
        tap(app.buttons["playback.speed"])
        tap(app.buttons["0.5×"].firstMatch)
        if choosingJapanese {
            let audio = app.buttons["playback.audioTracks"]
            expectValue("English", on: audio)
            let japanese = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Japanese")).firstMatch
            openPlayerControl(audio, revealing: japanese, in: app)
            tap(japanese)
            expectValue("Japanese", on: audio)
        }
        try await beforePreview?(app, first)
        let countdown = app.descendants(matching: .any)["playback.next-up.countdown"].firstMatch
        try await expectToolbar("Plex should expose a Next Up countdown on the real closing pictures.", timeout: previewWait) {
            countdown.exists
        }
        try await markStockNextUp(at: address, path: "fixture/next-up-preview-observed")
        XCTAssertTrue(app.buttons["playback.next-up.play"].exists)
        return (app, first, next)
    }

    private func stockNextUpState(at address: URL, timeout: Duration = .seconds(20),
                                 until condition: ([StockPlexEpisodeAudio.Event]) -> Bool = { _ in true }) async throws
        -> [StockPlexEpisodeAudio.Event] {
        let deadline = ContinuousClock.now + timeout
        var events: [StockPlexEpisodeAudio.Event]
        repeat {
            let (data, response) = try await URLSession.shared.data(from: address.appending(path: "fixture/episode-audio"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            events = try JSONDecoder().decode(StockPlexEpisodeAudio.self, from: data).events
            if condition(events) { return events }
            try await Task.sleep(for: .milliseconds(70))
        } while ContinuousClock.now < deadline
        XCTAssertTrue(condition(events), "The exact stock episode event did not arrive.")
        return events
    }

    private func markStockNextUp(at address: URL, path: String) async throws {
        var request = URLRequest(url: address.appending(path: path))
        request.httpMethod = "POST"
        request.setValue("plex-episode-browser", forHTTPHeaderField: "X-Plex-Client-Identifier")
        request.setValue("stock-plex-synthetic-viewer", forHTTPHeaderField: "X-Plex-Token")
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
    }

    private func assertOneStockSuccessor(_ events: [StockPlexEpisodeAudio.Event],
                                         after first: StockPlexEpisodeAudio.Episode,
                                         next: StockPlexEpisodeAudio.Episode, originalDuration: Double = 86_000) throws {
        let stops = events.filter { $0.event == "stopped" && $0.item == first.id }
        XCTAssertEqual(stops.count, 1)
        let stop = try XCTUnwrap(stops.first)
        let oldClock = try XCTUnwrap(stop.time.flatMap(Int.init))
        XCTAssertEqual(Double(oldClock), originalDuration, accuracy: 150)
        let stopIndex = try XCTUnwrap(events.firstIndex { $0.event == "stopped" && $0.item == first.id })
        let fileIndex = try XCTUnwrap(events.firstIndex { $0.event == "part" && $0.item == next.part })
        XCTAssertLessThan(stopIndex, fileIndex)
        let plays = events.filter { $0.event == "playing" && $0.item == next.id }
        XCTAssertEqual(Set(plays.compactMap(\.session)).count, 1)
        XCTAssertNotEqual(plays.first?.session, stop.session)
        XCTAssertEqual(plays.first?.time.flatMap(Int.init), 0)
        XCTAssertFalse(events.contains { $0.event == "preference-write" })
    }

    private func openStockPlexToolbarEpisode(showsTimeline: Bool = false) async throws -> XCUIApplication {
        if showsTimeline, ProcessInfo.processInfo.environment["MOONFIN_STOCK_PLEX_EPISODE_TOOLBAR_TIMELINE"] != "YES" {
            throw XCTSkip("Seed the disposable stock profile with its application-owned timeline.")
        }
        let address = try fixture("MOONFIN_STOCK_PLEX_EPISODE_EMBEDDED_CARRY_URL")
        let (data, response) = try await URLSession.shared.data(from: address.appending(path: "fixture/episode-audio"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let stock = try JSONDecoder().decode(StockPlexEpisodeAudio.self, from: data)
        return try openStockPlexEpisode(at: address, stock: stock, episode: XCTUnwrap(stock.episodes.first))
    }

    private func openStockPlexEpisode(at address: URL, stock: StockPlexEpisodeAudio, episode: StockPlexEpisodeAudio.Episode,
                                      maximumBitrate: Int = 0, playbackArguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
            "-preferredStartupAccount", "plex|\(address.absoluteString)|viewer",
            "-alwaysAuthenticateSavedProfiles", "NO", "-mergeOpenServerLibraries", "NO",
            "-resumePlayback", "YES", "-maximumBitrate", String(maximumBitrate)
        ] + playbackArguments
        app.launch()
        selectAutomationTab("Libraries", in: app)
        tap(app.buttons["catalog.library.plex-section:\(stock.library)"].firstMatch)
        tap(app.buttons["catalog.item.\(stock.series)"].firstMatch)
        let originalSeason = app.buttons["catalog.item.\(episode.season)"].firstMatch
        reveal(originalSeason, in: app, attempts: 8)
        tap(originalSeason)
        let originalEpisode = app.buttons["catalog.item.\(episode.id)"].firstMatch
        reveal(originalEpisode, in: app, attempts: 8)
        tap(originalEpisode)
        tap(app.buttons["detail.play"])
        return app
    }

    private func verifyStockPlexEpisodePicker(fixture name: String, selectsPrimaryOff: Bool = false,
                                             selectsNamedCaption: Bool = false, selectsEmbeddedCaption: Bool = false) async throws {
        let address = try fixture(name)
        func stockState() async throws -> StockPlexEpisodeAudio {
            let (data, response) = try await URLSession.shared.data(from: address.appending(path: "fixture/episode-audio"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(StockPlexEpisodeAudio.self, from: data)
        }
        let stock = try await stockState()
        XCTAssertEqual(stock.episodes.count, 2)
        let first = stock.episodes[0]
        let second = stock.episodes[1]
        let app = openStockPlexEpisode(at: address, stock: stock, episode: first)

        let audio = app.buttons["playback.audioTracks"]
        expectValue("English", on: audio)
        let japanese = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Japanese")).firstMatch
        openPlayerControl(audio, revealing: japanese, in: app)
        tap(japanese)
        expectValue("Japanese", on: audio)
        let subtitles = app.buttons["playback.externalSubtitles"]
        if selectsPrimaryOff {
            let visibleCue = app.staticTexts["playback.subtitleText"]
            XCTAssertTrue(visibleCue.waitForExistence(timeout: 8), "The original Plex episode must render its saved SRT first.")
            XCTAssertEqual(visibleCue.label, try XCTUnwrap(first.cue))
            let off = app.buttons["Off"].firstMatch
            openPlayerControl(subtitles, revealing: off, in: app)
            tap(off)
            expectValue("Off", on: subtitles)
            XCTAssertTrue(visibleCue.waitForNonExistence(timeout: 5))
        } else if selectsNamedCaption {
            let visibleCue = app.staticTexts["playback.subtitleText"]
            XCTAssertTrue(visibleCue.waitForExistence(timeout: 8))
            XCTAssertEqual(visibleCue.label, try XCTUnwrap(first.cue))
            let chosen = try XCTUnwrap(first.alternates?.first { !$0.forced })
            let choice = app.buttons[chosen.title].firstMatch
            openPlayerControl(subtitles, revealing: choice, in: app)
            tap(choice)
            expectValue(chosen.title, on: subtitles)
            expectCaption(try XCTUnwrap(chosen.cue), in: app)
        } else if selectsEmbeddedCaption {
            let embedded = try XCTUnwrap(first.embedded)
            chooseNativeCaption("English", on: subtitles, in: app)
            let before = try await stockState().events.last { $0.event == "playing" && $0.item == first.id }
            let beforeTime = Int(try XCTUnwrap(before?.time)) ?? 0
            let deadline = ContinuousClock.now + .seconds(15)
            var currentTime = beforeTime
            while currentTime <= beforeTime, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
                let receipt = try await stockState()
                currentTime = Int(receipt.events.last { $0.event == "playing" && $0.item == first.id }?.time ?? "") ?? 0
            }
            XCTAssertGreaterThan(currentTime, beforeTime, "The original file should keep playing after the first local caption choice.")
            chooseNativeCaption("French", on: subtitles, in: app)
            try await expectNativeCaption(embedded.chosenCue)
        }

        openEpisodesSheet(in: app)
        tap(app.buttons["playback.episodes.season.\(second.season)"])
        let destination = app.buttons["playback.episodes.item.\(second.id)"]
        tap(destination)
        XCTAssertTrue(destination.waitForNonExistence(timeout: 8))

        let limit = ContinuousClock.now + .seconds(8)
        var current = try await stockState()
        while !current.events.contains(where: { $0.event == "playing" && $0.item == second.id }), ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(100))
            current = try await stockState()
        }
        let stopped = try XCTUnwrap(current.events.firstIndex { $0.event == "stopped" && $0.item == first.id })
        let replacement = try XCTUnwrap(current.events.firstIndex { $0.event == "part" && $0.item == second.part })
        XCTAssertLessThan(stopped, replacement)
        let originalSession = try XCTUnwrap(current.events.first { $0.event == "playing" && $0.item == first.id }?.session)
        XCTAssertEqual(current.events[stopped].session, originalSession)
        if selectsEmbeddedCaption {
            XCTAssertEqual(current.events.first { $0.event == "playing" && $0.item == first.id }?.time, "62000")
        }
        XCTAssertEqual(current.events.filter { $0.event == "stopped" && $0.item == first.id }.count, 1)
        let resumed = try XCTUnwrap(current.events.first { $0.event == "playing" && $0.item == second.id })
        XCTAssertNotEqual(resumed.session, originalSession)
        XCTAssertEqual(Double(resumed.time ?? "") ?? 0, 65_000, accuracy: 750)
        expectValue("Japanese", on: audio)
        if selectsPrimaryOff {
            expectValue("Off", on: subtitles)
            XCTAssertFalse(app.staticTexts["playback.subtitleText"].exists)
            let firstCaption = try XCTUnwrap(first.caption)
            XCTAssertEqual(Set(current.events.filter { $0.event == "caption" }.map(\.item)), [firstCaption])
        } else if selectsNamedCaption {
            let chosen = try XCTUnwrap(second.alternates?.first { !$0.forced })
            expectCaption(try XCTUnwrap(chosen.cue), in: app)
            expectValue(chosen.title, on: subtitles)
            current = try await stockState()
            XCTAssertEqual(current.events.filter { $0.event == "caption" }.map(\.item),
                           [try XCTUnwrap(first.caption), try XCTUnwrap(first.alternates?.first { !$0.forced }).route, chosen.route])
        } else if selectsEmbeddedCaption {
            let embedded = try XCTUnwrap(second.embedded)
            let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "French"), object: subtitles)
            XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 8), .completed, subtitles.debugDescription)
            try await expectNativeCaption(embedded.chosenCue)
            XCTAssertFalse(current.events.contains { $0.event == "caption" })
        }
        XCTAssertFalse(current.events.contains { $0.event == "preference-write" })
        tap(app.revealPlayerCloseControl())
    }

    private struct StockPlexEpisodeAudio: Decodable {
        struct Episode: Decodable {
            struct Caption: Decodable {
                let route: String
                let title: String
                let forced: Bool
                let cue: String?
            }

            let id: String
            let season: String
            let part: String
            let bookmark: Int?
            let runtime: Int?
            let defaultAudioID: Int?
            let alternateAudioID: Int?
            let defaultAudioTitle: String?
            let alternateAudioTitle: String?
            let caption: String?
            let cue: String?
            let alternates: [Caption]?
            let embedded: Embedded?

            let splitParts: [SplitPart]?

            struct SplitPart: Decodable {
                let part: String
                let duration: Int
                let defaultAudioID: Int
                let savedSubtitleID: Int
                let cue: String
                let caption: String?
                let embeddedCue: String?
                let alternateSubtitleID: Int?
                let alternateSubtitleTitle: String?
                let alternateCue: String?
            }

            struct Embedded: Decodable {
                let defaultCue: String
                let chosenCue: String
                let fullIDs: [Int]
                let forcedIDs: [Int]
                let fullTitle: String?
            }
        }

        struct Event: Decodable {
            let event: String
            let item: String
            let session: String?
            let time: String?
            let recordedAt: Double?
        }

        let library: String
        let series: String
        let episodes: [Episode]
        let events: [Event]
    }

    func testUnchangedTracksUseIncomingDefaultsAndExplicitOffContinues() async throws {
        let address = try fixture("MOONFIN_EPISODE_TRACK_DEFAULT_FIXTURE_URL")
        let app = openPlayer(at: address, provider: "Emby")
        let audio = app.buttons["playback.audioTracks"]
        let subtitle = app.buttons["playback.externalSubtitles"]
        expectValue("Japanese", on: audio)
        expectValue("Off", on: subtitle)

        pickSecondSeasonEpisode("episode-picked", in: app)
        _ = try await receipt(at: address) { $0.transport.last == "start/episode-picked" }
        expectValue("English", on: audio)
        expectValue("Off", on: subtitle)
        tap(subtitle)
        tap(app.buttons["French Full Captions"].firstMatch)
        expectValue("French Full Captions", on: subtitle)
        tap(subtitle)
        tap(app.buttons["Off"].firstMatch)
        expectValue("Off", on: subtitle)

        pickSecondSeasonEpisode("episode-next", in: app)
        let changed = try await receipt(at: address) { $0.transport.last == "start/episode-next" }
        expectValue("English", on: audio)
        expectValue("Off", on: subtitle)
        XCTAssertEqual(changed.events.filter { $0.event == "caption" }.map(\.item), ["episode-picked/32"])
        tap(app.revealPlayerCloseControl())
    }

    func testZeroTimeoutHoldsTheEditedEndUntilPlayNextAndWaitsForTheOldStop() async throws {
        let address = try fixture("MOONFIN_NEXT_UP_HELD_FIXTURE_URL")
        let first = "11111111111111111111111111111111"
        let next = "22222222222222222222222222222222"
        let app = openPlayer(at: address, provider: "Jellyfin", nextUpAutoplay: true)
        let play = app.buttons["playback.next-up.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 14), app.debugDescription)
        XCTAssertTrue(app.staticTexts["A Later Tide"].exists)
        let ending = try await receipt(at: address) { $0.events.contains { $0.event == "stopping" && $0.item == first } }
        XCTAssertTrue(ending.events.contains { $0.event == "edl" && $0.item == first })
        let oldStop = try XCTUnwrap(ending.events.first { $0.event == "stopping" && $0.item == first })
        XCTAssertEqual(oldStop.ticks, 1_200_000_000)
        XCTAssertEqual(ending.transport, ["negotiate/\(first)", "start/\(first)"])
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Playing in")).firstMatch.exists)

        try await Task.sleep(for: .milliseconds(7_500))
        XCTAssertTrue(play.exists, "Zero timeout leaves Play Next available for an explicit choice.")
        let withoutChoice = try await receipt(at: address)
        XCTAssertEqual(withoutChoice.transport, ending.transport)

        tap(play)
        try await Task.sleep(for: .milliseconds(450))
        let waitingForStop = try await receipt(at: address)
        XCTAssertEqual(waitingForStop.transport, ending.transport)
        try await releaseNextUpStop(at: address)
        let changed = try await receipt(at: address) { $0.transport.last == "start/\(next)" }
        XCTAssertEqual(changed.transport, ending.transport + ["stop/\(first)", "negotiate/\(next)", "start/\(next)"])
        XCTAssertEqual(changed.events.last { $0.event == "start" }?.ticks, 0)
        expectValue("A Later Tide", on: app.buttons["playback.queue"])
        tap(app.revealPlayerCloseControl())
        XCTAssertTrue(app.buttons["detail.play-container"].waitForExistence(timeout: 8))
    }

    // Flutter playback_manager_carry_tracks_test.dart distinguishes an explicit current choice from automatic selection.
    func testJellyfinIPhoneNextUpCarriesTheExactFullSubtitleAcrossTheHeldStop() async throws {
        try await verifyJellyfinIPhoneNextUpPrimarySubtitle(fixture: "MOONFIN_IPHONE_JELLYFIN_NEXT_UP_FULL_URL")
    }

    func testJellyfinIPhoneNextUpCarriesExplicitOffWithoutLoadingACaption() async throws {
        try await verifyJellyfinIPhoneNextUpPrimarySubtitle(fixture: "MOONFIN_IPHONE_JELLYFIN_NEXT_UP_OFF_URL", turnsOff: true)
    }

    func testJellyfinIPhoneNextUpRefusalNeverOpensTheSuccessor() async throws {
        try await verifyJellyfinIPhoneNextUpPrimarySubtitle(fixture: "MOONFIN_IPHONE_JELLYFIN_NEXT_UP_REFUSED_URL", refusesStop: true)
    }

    // A deliberate audio selection follows the series after the old playback accepts Stop.
    func testJellyfinIPhoneNextUpRestoresDeliberateAudioAfterTheExactHeldStop() async throws {
        try await verifyJellyfinIPhoneNextUpAudio(fixture: "MOONFIN_IPHONE_JELLYFIN_NEXT_UP_AUDIO_LIVE_URL")
    }

    func testJellyfinIPhoneNextUpKeepsDefaultAudioWhenTheMenuClosesWithoutSelection() async throws {
        try await verifyJellyfinIPhoneNextUpAudio(fixture: "MOONFIN_IPHONE_JELLYFIN_NEXT_UP_AUDIO_UNTOUCHED_URL",
                                                 selectsAudio: false)
    }

    func testJellyfinIPhoneNextUpRefusalNeverRequestsTheRememberedAudioSuccessor() async throws {
        try await verifyJellyfinIPhoneNextUpAudio(fixture: "MOONFIN_IPHONE_JELLYFIN_NEXT_UP_AUDIO_REFUSED_URL",
                                                 refusesStop: true)
    }

    private func verifyJellyfinIPhoneNextUpAudio(fixture name: String, selectsAudio: Bool = true, refusesStop: Bool = false,
                                                manual: Bool = false, usesSavedAudio: Bool = false,
                                                ambiguousAudio: Bool = false) async throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("Run the native iPhone workflow.") }
        let address = try fixture(name)
        let first = "11111111111111111111111111111111"
        let next = "22222222222222222222222222222222"
        let currentSource = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        let nextSource = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        let baseline = ["negotiate/\(first)", "start/\(first)"]
        let app: XCUIApplication
        if usesSavedAudio {
            continueAfterFailure = false
            app = XCUIApplication()
            app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                                   "-alwaysAuthenticateSavedProfiles", "NO", "-resumePlayback", "YES", "-applyEDL", "YES"]
            app.launch()
            let featured = app.buttons["catalog.featured"]
            XCTAssertTrue(featured.waitForExistence(timeout: 12))
            tap(featured)
            tap(app.buttons["detail.play-container"])
        } else {
            app = openPlayer(at: address, provider: "Jellyfin", nextUpAutoplay: !manual, nextUpTimeout: 0, nextUpDisplay: "extended")
        }
        defer { app.terminate() }
        let opened = try await receipt(at: address) { $0.transport == baseline }
        let initial = try XCTUnwrap(opened.events.last { $0.event == "start" })
        XCTAssertEqual(initial.source, currentSource)
        XCTAssertEqual(initial.ticks, 780_000_000)
        XCTAssertEqual(initial.method, "DirectPlay")
        try await setTransportPaused(true, in: app, at: address)

        let menu = app.buttons["playback.audioTracks"]
        func revealAudio() {
            for _ in 0..<3 where !menu.isHittable {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.60)).tap()
            }
        }
        revealAudio()
        expectValue("English", on: menu)
        tap(menu)
        let japanese = app.buttons.matching(NSPredicate(format: "label ==[c] %@", "Japanese")).firstMatch
        XCTAssertTrue(japanese.waitForExistence(timeout: 8))
        if selectsAudio {
            tap(japanese)
            expectValue("Japanese", on: menu)
        } else {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.45)).tap()
            XCTAssertTrue(japanese.waitForNonExistence(timeout: 5))
            expectValue("English", on: menu)
        }

        let play: XCUIElement
        if manual {
            let picker = app.navigationBars["Episodes"]
            openEpisodesSheet(in: app)
            XCTAssertTrue(picker.waitForExistence(timeout: 8))
            play = app.buttons["playback.episodes.item.\(next)"]
            XCTAssertTrue(play.waitForExistence(timeout: 8))
            tap(picker.buttons["Done"])
            XCTAssertTrue(picker.waitForNonExistence(timeout: 8))
            let dismissed = try await receipt(at: address)
            XCTAssertEqual(dismissed.transport, baseline)
            XCTAssertFalse(dismissed.events.contains { $0.event == "stopping" || $0.item == next })
            revealAudio()
            expectValue(selectsAudio ? "Japanese" : "English", on: menu)
            openEpisodesSheet(in: app)
        } else {
            jumpToPreviewChapter(1, in: app)
            play = app.buttons["playback.next-up.play"]
        }
        XCTAssertTrue(play.waitForExistence(timeout: 8))
        let preview = try await receipt(at: address)
        XCTAssertEqual(preview.transport, baseline)
        XCTAssertFalse(preview.events.contains { $0.event == "stopping" || $0.item == next })
        tap(play)
        let waiting = try await receipt(at: address) { state in
            state.events.contains { $0.item == first && $0.event == (refusesStop ? "stop-rejected" : "stopping") }
        }
        let stop = try XCTUnwrap(waiting.events.first { $0.event == "stopping" })
        XCTAssertEqual(stop.item, first)
        XCTAssertEqual(stop.source, currentSource)
        XCTAssertEqual(stop.session, "session-\(first)")
        if manual {
            let ticks = try XCTUnwrap(stop.ticks)
            XCTAssertGreaterThanOrEqual(ticks, 780_000_000)
            XCTAssertLessThan(ticks, 1_140_000_000)
            XCTAssertEqual(stop.paused, true)
        } else {
            XCTAssertEqual(stop.ticks, 1_200_000_000)
        }
        XCTAssertEqual(waiting.transport, baseline)
        XCTAssertFalse(waiting.events.contains { $0.item == next })

        if refusesStop {
            let alert = app.alerts["Playback Unavailable"]
            XCTAssertTrue(alert.waitForExistence(timeout: 8))
            if manual {
                tap(alert.buttons["OK"])
                revealAudio()
                expectValue("Japanese", on: menu)
                let retained = try await receipt(at: address)
                XCTAssertEqual(retained.transport, baseline)
                XCTAssertFalse(retained.events.contains { $0.item == next })
                app.typeKey("h", modifierFlags: [])
            } else {
                tap(alert.buttons["Close Player"])
            }
            XCTAssertTrue(app.buttons["detail.play-container"].waitForExistence(timeout: 8))
            let closed = try await receipt(at: address)
            XCTAssertFalse(closed.events.contains { $0.item == next })
            if !manual { XCTAssertEqual(closed.transport, baseline) }
            return
        }

        try await releaseNextUpStop(at: address)
        let changed = try await receipt(at: address) { $0.transport.last == "start/\(next)" }
        XCTAssertEqual(changed.transport, baseline + ["stop/\(first)", "negotiate/\(next)", "start/\(next)"])
        let playing = try XCTUnwrap(changed.events.last { $0.event == "start" })
        XCTAssertEqual(playing.source, nextSource)
        XCTAssertEqual(playing.session, "session-\(next)")
        XCTAssertEqual(playing.ticks, 90_000_000)
        XCTAssertEqual(playing.method, "DirectPlay")
        XCTAssertTrue(changed.events.contains { $0.event == "edl" && $0.item == next && $0.source == nextSource })
        let decoded = try await receipt(at: address) { receipt in
            receipt.events.contains { $0.event == "media" && $0.item == next && $0.source == nextSource
                && $0.session == "session-\(next)" }
        }
        XCTAssertTrue(decoded.events.contains { $0.event == "media" && $0.item == first && $0.source == currentSource })
        let expected = (selectsAudio || usesSavedAudio) && !ambiguousAudio ? "Japanese" : "English"
        revealAudio()
        expectValue(expected, on: menu)
        let route = manual ? "Episodes" : "Next Up"
        print("Jellyfin iPhone \(route) selected \(expected) on the exact Direct Play successor at \(playing.ticks ?? 0) source ticks.")

        if manual {
            app.typeKey("h", modifierFlags: [])
        } else {
            tap(app.revealPlayerCloseControl())
        }
        XCTAssertTrue(app.buttons["detail.play-container"].waitForExistence(timeout: 8))
        let closed = try await receipt(at: address) { $0.transport.last == "stop/\(next)" }
        XCTAssertEqual(closed.transport, changed.transport + ["stop/\(next)"])
    }

    func testJellyfinIPhoneEpisodePickerRestoresRememberedSeriesAudioAfterAnAcceptedStop() async throws {
        try await verifyJellyfinIPhoneNextUpAudio(fixture: "MOONFIN_IPHONE_JELLYFIN_MANUAL_AUDIO_SAVED_URL",
                                                 selectsAudio: false, manual: true, usesSavedAudio: true)
    }

    func testJellyfinIPhoneEpisodePickerPreservesItsDeliberateCurrentAudioChoice() async throws {
        try await verifyJellyfinIPhoneNextUpAudio(fixture: "MOONFIN_IPHONE_JELLYFIN_MANUAL_AUDIO_LIVE_URL", manual: true)
    }

    func testJellyfinIPhoneEpisodePickerKeepsTheDefaultForAmbiguousSavedAudio() async throws {
        try await verifyJellyfinIPhoneNextUpAudio(fixture: "MOONFIN_IPHONE_JELLYFIN_MANUAL_AUDIO_AMBIGUOUS_URL",
                                                 selectsAudio: false, manual: true, usesSavedAudio: true, ambiguousAudio: true)
    }

    func testJellyfinIPhoneEpisodePickerRefusedStopKeepsTheOriginalAudioAndSource() async throws {
        try await verifyJellyfinIPhoneNextUpAudio(fixture: "MOONFIN_IPHONE_JELLYFIN_MANUAL_AUDIO_REFUSED_URL",
                                                 refusesStop: true, manual: true)
    }

    // Flutter episode_browser_test.dart selects the exact listed episode, resumes it, and carries the explicit tracks.
    func testJellyfinIPhoneEpisodePickerRestoresFullSubtitleAfterAnAcceptedStop() async throws {
        try await verifyJellyfinIPhoneNextUpPrimarySubtitle(fixture: "MOONFIN_IPHONE_JELLYFIN_EPISODE_PICKER_FULL_URL",
                                                           usesEpisodePicker: true)
    }

    func testJellyfinIPhoneEpisodePickerRestoresExplicitSubtitleOff() async throws {
        try await verifyJellyfinIPhoneNextUpPrimarySubtitle(fixture: "MOONFIN_IPHONE_JELLYFIN_EPISODE_PICKER_OFF_URL",
                                                           turnsOff: true, usesEpisodePicker: true)
    }

    func testJellyfinIPhoneEpisodePickerRefusedStopKeepsTheOldPlayer() async throws {
        try await verifyJellyfinIPhoneNextUpPrimarySubtitle(fixture: "MOONFIN_IPHONE_JELLYFIN_EPISODE_PICKER_REFUSED_URL",
                                                           refusesStop: true, usesEpisodePicker: true)
    }

    func testJellyfinIPhoneEpisodePickerUsesTheDurableSeriesSubtitleWhenUntouched() async throws {
        try await verifyJellyfinIPhoneNextUpPrimarySubtitle(fixture: "MOONFIN_IPHONE_JELLYFIN_EPISODE_PICKER_SAVED_URL",
                                                           usesEpisodePicker: true, usesDurableChoice: true)
    }

    private func verifyJellyfinIPhoneNextUpPrimarySubtitle(fixture name: String, turnsOff: Bool = false,
                                                          refusesStop: Bool = false, usesEpisodePicker: Bool = false,
                                                          usesDurableChoice: Bool = false) async throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("Run the native iPhone workflow.") }
        let address = try fixture(name)
        let first = "11111111111111111111111111111111"
        let next = "22222222222222222222222222222222"
        let source = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        let nextSource = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        let playing = ["negotiate/\(first)", "start/\(first)"]
        let app: XCUIApplication
        if usesDurableChoice {
            continueAfterFailure = false
            app = XCUIApplication()
            app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                                   "-alwaysAuthenticateSavedProfiles", "NO", "-resumePlayback", "YES", "-applyEDL", "YES",
                                   "-playback.nextUpTimeout", "0"]
            app.launch()
            let featured = app.buttons["catalog.featured"]
            XCTAssertTrue(featured.waitForExistence(timeout: 12))
            tap(featured)
            tap(app.buttons["detail.play-container"])
        } else {
            app = openPlayer(at: address, provider: "Jellyfin", nextUpAutoplay: true, nextUpTimeout: 0, nextUpDisplay: "extended")
        }
        defer { app.terminate() }
        let starting = try await receipt(at: address) { $0.transport == playing }
        XCTAssertEqual(starting.events.last { $0.event == "start" }?.source, source)
        XCTAssertEqual(starting.events.last { $0.event == "start" }?.ticks, 780_000_000)
        try await setTransportPaused(true, in: app, at: address)

        let subtitles = app.buttons["playback.externalSubtitles"]
        let english = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "English Dialogue")).firstMatch
        let cue = app.staticTexts["playback.subtitleText"]
        func showCaptions() {
            for _ in 0..<3 where !subtitles.isHittable {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.60)).tap()
            }
            tap(subtitles)
            XCTAssertTrue(english.waitForExistence(timeout: 5))
        }
        if usesDurableChoice {
            XCTAssertFalse(cue.exists)
            let initial = try await receipt(at: address)
            XCTAssertFalse(initial.events.contains { $0.event == "subtitle" })
        } else {
            showCaptions()
            tap(english)
            XCTAssertTrue(cue.waitForExistence(timeout: 8))
            XCTAssertEqual(cue.label, "Current English dialogue")
            let oldCaption = try await receipt(at: address)
            XCTAssertEqual(oldCaption.events.last { $0.event == "subtitle" }?.subtitle, 23)
            if turnsOff {
                showCaptions()
                let off = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Off")).firstMatch
                if off.waitForExistence(timeout: 2) { off.tap() }
                else {
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.30, dy: 0.22)).tap()
                }
                expectValue("Off", on: subtitles)
                XCTAssertTrue(cue.waitForNonExistence(timeout: 5))
            }
        }

        let play: XCUIElement
        if usesEpisodePicker {
            openEpisodesSheet(in: app)
            let episodes = app.navigationBars["Episodes"]
            XCTAssertTrue(episodes.waitForExistence(timeout: 8))
            let candidate = app.buttons["playback.episodes.item.\(next)"]
            XCTAssertTrue(candidate.waitForExistence(timeout: 8))
            tap(episodes.buttons["Done"])
            XCTAssertTrue(episodes.waitForNonExistence(timeout: 8))
            let dismissed = try await receipt(at: address)
            XCTAssertEqual(dismissed.transport, playing)
            XCTAssertFalse(dismissed.events.contains { $0.event == "stopping" || $0.item == next })
            XCTAssertEqual(cue.exists, !turnsOff && !usesDurableChoice)
            openEpisodesSheet(in: app)
            play = candidate
        } else {
            jumpToPreviewChapter(1, in: app)
            play = app.buttons["playback.next-up.play"]
        }
        XCTAssertTrue(play.waitForExistence(timeout: 8))
        let before = try await receipt(at: address)
        XCTAssertEqual(before.transport, playing)
        XCTAssertFalse(before.events.contains { $0.event == "stopping" || $0.item == next })
        tap(play)
        let stopping = try await receipt(at: address) { state in
            state.events.contains { $0.item == first && $0.event == (refusesStop ? "stop-rejected" : "stopping") }
        }
        let oldStop = try XCTUnwrap(stopping.events.first { $0.event == "stopping" })
        XCTAssertEqual(oldStop.item, first)
        XCTAssertEqual(oldStop.source, source)
        XCTAssertEqual(oldStop.session, "session-\(first)")
        if usesEpisodePicker {
            let oldTicks = try XCTUnwrap(oldStop.ticks)
            XCTAssertGreaterThanOrEqual(oldTicks, 780_000_000)
            XCTAssertLessThan(oldTicks, 1_140_000_000)
            XCTAssertEqual(oldStop.paused, true)
        } else {
            XCTAssertEqual(oldStop.ticks, 1_200_000_000)
        }
        XCTAssertEqual(stopping.transport, playing)
        XCTAssertFalse(stopping.events.contains { $0.item == next })

        if refusesStop {
            let refusal = app.alerts["Playback Unavailable"]
            XCTAssertTrue(refusal.waitForExistence(timeout: 8), "An unaccepted Stop must never open a new Jellyfin source.")
            if usesEpisodePicker {
                tap(refusal.buttons["OK"])
                XCTAssertTrue(cue.waitForExistence(timeout: 5))
                XCTAssertEqual(cue.label, "Current English dialogue")
                let unchanged = try await receipt(at: address)
                XCTAssertEqual(unchanged.transport, playing)
                XCTAssertFalse(unchanged.events.contains { $0.item == next })
                tap(app.revealPlayerCloseControl())
            } else {
                tap(refusal.buttons["Close Player"])
            }
            XCTAssertTrue(app.buttons["detail.play-container"].waitForExistence(timeout: 8))
            let closed = try await receipt(at: address)
            XCTAssertFalse(closed.events.contains { $0.item == next })
            return
        }

        try await releaseNextUpStop(at: address)
        let changed = try await receipt(at: address) { $0.transport.last == "start/\(next)" }
        XCTAssertEqual(changed.transport, playing + ["stop/\(first)", "negotiate/\(next)", "start/\(next)"])
        let started = try XCTUnwrap(changed.events.last { $0.event == "start" })
        XCTAssertEqual(started.session, "session-\(next)")
        XCTAssertEqual(started.source, nextSource)
        XCTAssertEqual(started.ticks, 90_000_000)
        XCTAssertTrue(changed.events.contains { $0.event == "edl" && $0.item == next && $0.source == nextSource })
        if turnsOff {
            try await Task.sleep(for: .seconds(2))
            try await setTransportPaused(true, in: app, at: address)
            let moving = try await receipt(at: address) { state in
                state.events.contains { $0.event == "progress" && $0.item == next && $0.paused == true
                    && ($0.ticks ?? 0) > 100_000_000 }
            }
            XCTAssertFalse(moving.events.contains { $0.event == "subtitle" && $0.item == next })
            XCTAssertFalse(cue.exists)
        } else {
            XCTAssertTrue(cue.waitForExistence(timeout: 10), "The exact selected dialogue must appear on the negotiated successor.")
            XCTAssertEqual(cue.label, usesDurableChoice ? "Successor French dialogue" : "Successor English dialogue")
            let selected = try await receipt(at: address)
            let successorCaptions = selected.events.filter { $0.event == "subtitle" && $0.item == next }
            XCTAssertEqual(successorCaptions.map(\.source), [nextSource])
            XCTAssertEqual(successorCaptions.map(\.subtitle), [usesDurableChoice ? 81 : 37])
            let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            screenshot.name = "iPhone Jellyfin selected episode renders the exact full caption"
            screenshot.lifetime = .keepAlways
            add(screenshot)
        }
        tap(app.revealPlayerCloseControl())
        XCTAssertTrue(app.buttons["detail.play-container"].waitForExistence(timeout: 8))
        let closed = try await receipt(at: address) { $0.transport.last == "stop/\(next)" }
        XCTAssertEqual(closed.transport, changed.transport + ["stop/\(next)"])
    }

    func testDismissingZeroTimeoutWithAutoplayOffKeepsTheEditedEpisodeAndCanClose() async throws {
        let address = try fixture("MOONFIN_NEXT_UP_DISMISS_FIXTURE_URL")
        let first = "11111111111111111111111111111111"
        let app = openPlayer(at: address, provider: "Jellyfin", nextUpAutoplay: false)
        let play = app.buttons["playback.next-up.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 14), app.debugDescription)
        let ended = try await receipt(at: address) { $0.transport.last == "stop/\(first)" }
        XCTAssertEqual(ended.events.last { $0.event == "stop" }?.ticks, 1_200_000_000)
        tap(app.buttons["playback.next-up.dismiss"])
        XCTAssertTrue(play.waitForNonExistence(timeout: 8))
        let dismissed = try await receipt(at: address)
        XCTAssertEqual(dismissed.transport, ended.transport)
        tap(app.revealPlayerCloseControl())
        XCTAssertTrue(app.buttons["detail.play-container"].waitForExistence(timeout: 8))
        let closed = try await receipt(at: address)
        XCTAssertEqual(closed.transport, ended.transport)
    }

    // Translates the Flutter playback prompt controller's timeout advance,
    // autoplay-off exit, and manual dismissal cases using edited AVPlayer media.
    func testCustomTimeoutAdvancesFromTheEditedEndAfterOneOldStop() async throws {
        let address = try fixture("MOONFIN_NEXT_UP_TIMER_HELD_FIXTURE_URL")
        let first = "11111111111111111111111111111111"
        let next = "22222222222222222222222222222222"
        let app = openPlayer(at: address, provider: "Jellyfin", nextUpAutoplay: true, nextUpTimeout: 5_000)
        let play = app.buttons["playback.next-up.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 14), app.debugDescription)
        XCTAssertTrue(nextUpCountdown(in: app).waitForExistence(timeout: 4))
        let ending = try await receipt(at: address) { $0.events.contains { $0.event == "stopping" && $0.item == first } }
        XCTAssertEqual(ending.events.first { $0.event == "stopping" }?.ticks, 1_200_000_000)
        XCTAssertEqual(ending.transport, ["negotiate/\(first)", "start/\(first)"])

        let deadline = ContinuousClock.now + .seconds(7)
        while play.isEnabled && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(play.exists)
        XCTAssertFalse(play.isEnabled, "The elapsed countdown waits for the held Stop receipt.")
        let beforeRelease = try await receipt(at: address)
        XCTAssertEqual(beforeRelease.transport, ending.transport)
        try await releaseNextUpStop(at: address)

        let changed = try await receipt(at: address) { $0.transport.last == "start/\(next)" }
        XCTAssertEqual(changed.transport, ending.transport + ["stop/\(first)", "negotiate/\(next)", "start/\(next)"])
        XCTAssertEqual(changed.events.last { $0.event == "start" }?.ticks, 0)
        expectValue("A Later Tide", on: app.buttons["playback.queue"])
        tap(app.revealPlayerCloseControl())
    }

    func testCustomTimeoutWithAutoplayOffReturnsToTheTitleWithoutAnotherRequest() async throws {
        let address = try fixture("MOONFIN_NEXT_UP_TIMER_OFF_FIXTURE_URL")
        let first = "11111111111111111111111111111111"
        let app = openPlayer(at: address, provider: "Jellyfin", nextUpAutoplay: false, nextUpTimeout: 5_000)
        XCTAssertTrue(app.buttons["playback.next-up.play"].waitForExistence(timeout: 14), app.debugDescription)
        XCTAssertTrue(nextUpCountdown(in: app, autoplay: false).waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertTrue(app.playerCloseControl.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.buttons["detail.play-container"].waitForExistence(timeout: 8), app.debugDescription)

        let ended = try await receipt(at: address) { $0.transport.last == "stop/\(first)" }
        XCTAssertEqual(ended.transport, ["negotiate/\(first)", "start/\(first)", "stop/\(first)"])
        XCTAssertEqual(ended.events.last { $0.event == "stop" }?.ticks, 1_200_000_000)
    }

    func testDismissingTheCustomCountdownCancelsItWithoutAdvancing() async throws {
        let address = try fixture("MOONFIN_NEXT_UP_TIMER_DISMISS_FIXTURE_URL")
        let first = "11111111111111111111111111111111"
        let app = openPlayer(at: address, provider: "Jellyfin", nextUpAutoplay: true, nextUpTimeout: 5_000)
        let dismiss = app.buttons["playback.next-up.dismiss"]
        XCTAssertTrue(dismiss.waitForExistence(timeout: 14), app.debugDescription)
        XCTAssertTrue(nextUpCountdown(in: app).waitForExistence(timeout: 4))
        _ = try await receipt(at: address) { $0.transport.last == "stop/\(first)" }
        tap(dismiss)
        XCTAssertTrue(dismiss.waitForNonExistence(timeout: 8))
        try await Task.sleep(for: .milliseconds(7_500))
        let ended = try await receipt(at: address) { $0.transport.last == "stop/\(first)" }
        XCTAssertEqual(ended.transport, ["negotiate/\(first)", "start/\(first)", "stop/\(first)"])
        XCTAssertEqual(ended.events.last { $0.event == "stop" }?.ticks, 1_200_000_000)
        tap(app.revealPlayerCloseControl())
    }

    // next_up_overlay.dart starts the timeout when the prompt appears. A seek
    // out cancels it, and a new appearance starts a fresh timeout.
    func testPreviewCountdownRearmsAfterSeekingBackAndWaitsForTheOldStop() async throws {
        let address = try fixture("MOONFIN_NEXT_UP_PREVIEW_TIMER_FIXTURE_URL")
        let first = "11111111111111111111111111111111"
        let next = "22222222222222222222222222222222"
        let app = openPlayer(at: address, provider: "Jellyfin", nextUpAutoplay: true,
                             nextUpTimeout: 12_000, nextUpDisplay: "extended")
        try await setTransportPaused(true, in: app, at: address)
        let timer = nextUpCountdown(in: app)
        jumpToPreviewChapter(1, in: app)
        guard timer.waitForExistence(timeout: 5) else {
            XCTFail("The countdown should start in the paused EDL preview before playback reaches the end.")
            return
        }
        let preview = try await receipt(at: address)
        XCTAssertFalse(preview.events.contains { $0.event == "stopping" })
        XCTAssertEqual(preview.transport, ["negotiate/\(first)", "start/\(first)"])

        app.typeKey("j", modifierFlags: [])
        _ = try await receipt(at: address) { state in
            state.events.dropFirst(preview.events.count).contains {
                $0.event == "progress" && $0.paused == true && ($0.ticks ?? .max) < 1_160_000_000
            }
        }
        XCTAssertTrue(timer.waitForNonExistence(timeout: 3))
        try await Task.sleep(for: .seconds(12))
        let rewound = try await receipt(at: address)
        XCTAssertEqual(rewound.transport, preview.transport)
        XCTAssertFalse(rewound.events.contains { $0.event == "stopping" })

        jumpToPreviewChapter(1, in: app)
        XCTAssertTrue(timer.waitForExistence(timeout: 5))
        let rearmed = try await receipt(at: address)
        XCTAssertFalse(rearmed.events.contains { $0.event == "stopping" })
        let ending = try await receipt(at: address) {
            $0.events.contains { $0.event == "stopping" && $0.item == first }
        }
        XCTAssertEqual(ending.events.first { $0.event == "stopping" }?.ticks, 1_200_000_000)
        XCTAssertEqual(ending.transport, preview.transport)
        let play = app.buttons["playback.next-up.play"]
        XCTAssertTrue(play.exists)
        XCTAssertFalse(play.isEnabled, "The successor waits for the old session's Stop receipt.")
        try await releaseNextUpStop(at: address)

        let changed = try await receipt(at: address) { $0.transport.last == "start/\(next)" }
        XCTAssertEqual(changed.transport, preview.transport + ["stop/\(first)", "negotiate/\(next)", "start/\(next)"])
        XCTAssertEqual(changed.events.last { $0.event == "start" }?.ticks, 0)
        tap(app.revealPlayerCloseControl())
    }

    func testPreviewCountdownWithAutoplayOffCompletesThePausedEpisodeAndCloses() async throws {
        let address = try fixture("MOONFIN_NEXT_UP_PREVIEW_CLOSE_FIXTURE_URL")
        let first = "11111111111111111111111111111111"
        let app = openPlayer(at: address, provider: "Jellyfin", nextUpAutoplay: false,
                             nextUpTimeout: 5_000, nextUpDisplay: "extended")
        try await setTransportPaused(true, in: app, at: address)
        jumpToPreviewChapter(1, in: app)
        XCTAssertTrue(nextUpCountdown(in: app, autoplay: false).waitForExistence(timeout: 4))
        XCTAssertTrue(app.playerCloseControl.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.buttons["detail.play-container"].waitForExistence(timeout: 8))
        let ended = try await receipt(at: address) { $0.transport.last == "stop/\(first)" }
        XCTAssertEqual(ended.transport, ["negotiate/\(first)", "start/\(first)", "stop/\(first)"])
        XCTAssertEqual(ended.events.last { $0.event == "stop" }?.ticks, 1_200_000_000)
    }

    func testPreviewCountdownKeepsItsDeadlineAsPlaybackReachesEditedEnd() async throws {
        let address = try fixture("MOONFIN_NEXT_UP_PREVIEW_EOF_TIMER_FIXTURE_URL")
        let first = "11111111111111111111111111111111"
        let next = "22222222222222222222222222222222"
        let app = openPlayer(at: address, provider: "Jellyfin", nextUpAutoplay: true,
                             nextUpTimeout: 14_000, nextUpDisplay: "extended")
        try await setTransportPaused(true, in: app, at: address)
        jumpToPreviewChapter(1, in: app)
        XCTAssertTrue(nextUpCountdown(in: app).waitForExistence(timeout: 4))
        try await Task.sleep(for: .seconds(7))
        let preview = try await receipt(at: address)
        XCTAssertFalse(preview.events.contains { $0.event == "stopping" })
        try await setUpcomingKeyboardPaused(false, in: app, at: address)
        let ending = try await receipt(at: address) { $0.events.contains { $0.event == "stopping" } }
        XCTAssertTrue(ending.events.dropFirst(preview.events.count).contains { $0.event == "progress" && $0.paused == false })
        XCTAssertEqual(ending.events.last { $0.event == "stopping" }?.ticks, 1_200_000_000)

        let play = app.buttons["playback.next-up.play"]
        let deadline = ContinuousClock.now + .seconds(8)
        while play.isEnabled && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(play.exists)
        XCTAssertFalse(play.isEnabled, "Reaching the edited end should keep the elapsed preview countdown.")
        let beforeRelease = try await receipt(at: address)
        XCTAssertEqual(beforeRelease.transport, ["negotiate/\(first)", "start/\(first)"])
        try await releaseNextUpStop(at: address)
        let changed = try await receipt(at: address) { $0.transport.last == "start/\(next)" }
        XCTAssertEqual(changed.transport, beforeRelease.transport + ["stop/\(first)", "negotiate/\(next)", "start/\(next)"])
        if UIDevice.current.userInterfaceIdiom == .phone {
            try await revealSystemVideoControls(in: app)
        }
        tap(app.revealPlayerCloseControl())
        XCTAssertTrue(app.buttons["detail.play-container"].waitForExistence(timeout: 8))
    }

    func testPreviewCountdownDoesNotOpenASuccessorAfterTheServerRejectsStop() async throws {
        let address = try fixture("MOONFIN_NEXT_UP_PREVIEW_REJECTED_STOP_FIXTURE_URL")
        let first = "11111111111111111111111111111111"
        let app = openPlayer(at: address, provider: "Jellyfin", nextUpAutoplay: true,
                             nextUpTimeout: 5_000, nextUpDisplay: "extended")
        try await setTransportPaused(true, in: app, at: address)
        jumpToPreviewChapter(1, in: app)
        let timer = nextUpCountdown(in: app)
        XCTAssertTrue(timer.waitForExistence(timeout: 4))
        let rejected = try await receipt(at: address) { $0.events.contains { $0.event == "stop-rejected" } }
        XCTAssertTrue(timer.waitForNonExistence(timeout: 8))
        XCTAssertEqual(rejected.events.last { $0.event == "stop-rejected" }?.ticks, 1_200_000_000)
        let play = app.buttons["playback.next-up.play"]
        XCTAssertTrue(play.exists)
        XCTAssertFalse(play.isEnabled)
        XCTAssertEqual(rejected.transport, ["negotiate/\(first)", "start/\(first)"])
        try await Task.sleep(for: .seconds(5))
        let ended = try await receipt(at: address)
        XCTAssertEqual(ended.transport, rejected.transport)
        XCTAssertFalse(timer.exists)
        tap(app.revealPlayerCloseControl())
    }

    private func nextUpCountdown(in app: XCUIApplication, autoplay: Bool = true) -> XCUIElement {
        let prefix = autoplay ? "Playing in" : "Closing in"
        return app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ AND label BEGINSWITH %@", "playback.next-up.countdown", prefix
        )).firstMatch
    }

    // test/playback/appletv_prompt_controller_test.dart. Chapter jumps hold the
    // genuine player on both sides of the source-clock window without racing its clock.
    func testExtendedNextUpPreviewsAnEditedEpisodeAndOnlyStopsOnExplicitPlay() async throws {
        let address = try fixture("MOONFIN_NEXT_UP_EXTENDED_FIXTURE_URL")
        let first = "11111111111111111111111111111111"
        let next = "22222222222222222222222222222222"
        let app = openPlayer(at: address, provider: "Jellyfin", nextUpAutoplay: true,
                             nextUpTimeout: 0, nextUpDisplay: "extended")
        try await setTransportPaused(true, in: app, at: address)
        let play = app.buttons["playback.next-up.play"]
        jumpToPreviewChapter(0, in: app)
        XCTAssertFalse(play.exists)
        let credits = app.buttons["Skip Credits"]
        XCTAssertTrue(credits.waitForExistence(timeout: 8))
        jumpToPreviewChapter(1, in: app)
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(credits.exists, "Next Up owns the prompt while this window is active.")
        XCTAssertTrue(app.staticTexts["A Later Tide"].exists)
        XCTAssertEqual(app.staticTexts["playback.next-up.episode-number"].label, "Season 1, Episode 2")
        XCTAssertTrue(play.isHittable)
        XCTAssertFalse(nextUpCountdown(in: app).exists, "The countdown starts when the source finishes.")
        let preview = try await receipt(at: address) { receipt in
            receipt.events.contains { $0.event == "progress" && ($0.ticks ?? 0) >= 1_161_000_000 }
        }
        XCTAssertFalse(preview.events.contains { $0.event == "stopping" })
        jumpToPreviewChapter(0, in: app)
        XCTAssertTrue(play.waitForNonExistence(timeout: 8))
        XCTAssertTrue(credits.waitForExistence(timeout: 8))
        jumpToPreviewChapter(1, in: app)
        tap(play)
        let stopped = try await receipt(at: address) { $0.events.contains { $0.event == "stopping" } }
        XCTAssertEqual(stopped.events.first { $0.event == "stopping" }?.ticks, 1_200_000_000)
        XCTAssertEqual(stopped.transport, ["negotiate/\(first)", "start/\(first)"])
        try await releaseNextUpStop(at: address)
        let changed = try await receipt(at: address) { $0.transport.last == "start/\(next)" }
        XCTAssertEqual(changed.transport, stopped.transport + ["stop/\(first)", "negotiate/\(next)", "start/\(next)"])
        tap(app.revealPlayerCloseControl())
    }

    func testMinimalNextUpUsesTheLastHalfSecondOnAnUneditedSource() async throws {
        let address = try fixture("MOONFIN_NEXT_UP_MINIMAL_FIXTURE_URL")
        let first = "11111111111111111111111111111111"
        let app = openPlayer(at: address, provider: "Jellyfin", nextUpAutoplay: false, nextUpDisplay: "minimal")
        try await setTransportPaused(true, in: app, at: address)
        let play = app.buttons["playback.next-up.play"]
        jumpToPreviewChapter(1, in: app)
        XCTAssertFalse(play.exists)
        jumpToPreviewChapter(2, in: app)
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["A Later Tide"].exists)
        XCTAssertFalse(app.staticTexts["playback.next-up.episode-number"].exists)
        XCTAssertTrue(play.isHittable)
        XCTAssertTrue(play.label.contains("A Later Tide"), "The compact action names the episode for accessibility.")
        tap(app.buttons["playback.next-up.dismiss"])
        XCTAssertTrue(play.waitForNonExistence(timeout: 8))
        jumpToPreviewChapter(2, in: app)
        XCTAssertFalse(play.exists)
        let preview = try await receipt(at: address)
        XCTAssertEqual(preview.transport, ["negotiate/\(first)", "start/\(first)"])
        tap(app.revealPlayerCloseControl())
    }

    func testDisabledNextUpAutoplaysAfterNaturalEndWithoutShowingACard() async throws {
        let address = try fixture("MOONFIN_NEXT_UP_DISABLED_FIXTURE_URL")
        let first = "11111111111111111111111111111111"
        let next = "22222222222222222222222222222222"
        let app = openPlayer(at: address, provider: "Jellyfin", nextUpAutoplay: true, nextUpDisplay: "disabled")
        try await setTransportPaused(true, in: app, at: address)
        jumpToPreviewChapter(2, in: app)
        let play = app.buttons["playback.next-up.play"]
        XCTAssertFalse(play.exists)
        try await setTransportPaused(false, in: app, at: address)
        let stopped = try await receipt(at: address) { $0.events.contains { $0.event == "stopping" } }
        XCTAssertFalse(play.exists)
        XCTAssertEqual(stopped.events.first { $0.event == "stopping" }?.ticks, 1_200_000_000)
        XCTAssertEqual(stopped.transport, ["negotiate/\(first)", "start/\(first)"])
        try await releaseNextUpStop(at: address)
        let changed = try await receipt(at: address) { $0.transport.last == "start/\(next)" }
        XCTAssertFalse(play.exists)
        XCTAssertEqual(changed.transport, stopped.transport + ["stop/\(first)", "negotiate/\(next)", "start/\(next)"])
        tap(app.revealPlayerCloseControl())
    }

    func testDisabledNextUpWithAutoplayOffReturnsToTheTitleAtNaturalEnd() async throws {
        let address = try fixture("MOONFIN_NEXT_UP_DISABLED_OFF_FIXTURE_URL")
        let first = "11111111111111111111111111111111"
        let app = openPlayer(at: address, provider: "Jellyfin", nextUpAutoplay: false, nextUpDisplay: "disabled")
        try await setTransportPaused(true, in: app, at: address)
        jumpToPreviewChapter(2, in: app)
        XCTAssertFalse(app.buttons["playback.next-up.play"].exists)
        try await setTransportPaused(false, in: app, at: address)
        XCTAssertTrue(app.playerCloseControl.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.buttons["detail.play-container"].waitForExistence(timeout: 8))
        let ended = try await receipt(at: address) { $0.transport.last == "stop/\(first)" }
        XCTAssertEqual(ended.transport, ["negotiate/\(first)", "start/\(first)", "stop/\(first)"])
    }

    func testAnExhaustedEditedEpisodeShowsOnlyItsAuthorizedUpcomingAirDateAndClosesAtEOF() async throws {
        let address = try fixture("MOONFIN_PLAYER_UPCOMING_FIXTURE_URL")
        let first = "11111111111111111111111111111111"
        let app = openPlayer(at: address, provider: "Jellyfin", nextUpAutoplay: true, nextUpDisplay: "extended")
        try await setTransportPaused(true, in: app, at: address)
        let card = app.descendants(matching: .any)["playback.upcoming-air-date"].firstMatch
        let done = app.buttons["playback.upcoming-air-date.dismiss"]
        jumpToPreviewChapter(0, in: app)
        XCTAssertFalse(card.exists)
        jumpToPreviewChapter(1, in: app)
        XCTAssertTrue(card.waitForExistence(timeout: 10), "Upcoming needs the exact authenticated parent series and Sonarr date.")
        XCTAssertTrue(app.staticTexts["A Wednesday at Sea"].exists)
        XCTAssertEqual(app.staticTexts["playback.upcoming-air-date.episode-number"].label, "Season 1, Episode 2")
        XCTAssertTrue(app.staticTexts["playback.upcoming-air-date.date"].exists)
        XCTAssertTrue(done.isHittable)
        XCTAssertFalse(app.buttons["playback.next-up.play"].exists)
        let preview = try await receipt(at: address)
        XCTAssertEqual(preview.events.filter { $0.event.hasPrefix("upcoming-") }.map { "\($0.event)/\($0.item)" },
                       ["upcoming-parent/gallery-first", "upcoming-calendar/sonarr"])
        XCTAssertEqual(preview.transport, ["negotiate/\(first)", "start/\(first)"])
        XCTAssertFalse(preview.events.contains { $0.event == "stopping" })
        XCTAssertFalse(preview.events.contains { $0.event.hasPrefix("unexpected-upcoming") })
        try await setTransportPaused(false, in: app, at: address)
        let completed = try await receipt(at: address) { $0.transport.last == "stop/\(first)" }
        XCTAssertEqual(completed.events.first(where: { $0.event == "stop" })?.ticks, 1_200_000_000)
        XCTAssertTrue(done.waitForExistence(timeout: 8), "The Upcoming card retains the completed frame until Done.")
        tap(done)
        XCTAssertTrue(app.playerCloseControl.waitForNonExistence(timeout: 8))
        let closed = try await receipt(at: address)
        XCTAssertEqual(closed.transport, ["negotiate/\(first)", "start/\(first)", "stop/\(first)"])
        XCTAssertFalse(closed.events.contains { $0.event.hasPrefix("unexpected-upcoming") })
    }

    func testUpcomingEpisodeOffersAnExplicitServerReminderAndRemovesIt() async throws {
        let address = try fixture("MOONFIN_PLAYER_UPCOMING_REMINDERS_URL")
        try await exerciseUpcomingReminder(at: address, provider: "Jellyfin", title: "A Wednesday at Sea")
    }

    func testEmbyTMDbAiringSchedulesAReminderUsingTheAuthorizedParentTVDB() async throws {
        let address = try fixture("MOONFIN_PLAYER_UPCOMING_REMINDERS_EMBY_URL")
        try await exerciseUpcomingReminder(at: address, provider: "Emby", title: "The Harbor Returns")
    }

    func testUpcomingEpisodeHidesReminderWhenTheServerDisablesIt() async throws {
        let address = try fixture("MOONFIN_PLAYER_UPCOMING_REMINDERS_DISABLED_URL")
        let app = openPlayer(at: address, provider: "Jellyfin", nextUpAutoplay: false, nextUpDisplay: "extended")
        try await setUpcomingKeyboardPaused(true, in: app, at: address)
        jumpToPreviewChapter(1, in: app)
        XCTAssertTrue(app.staticTexts["A Wednesday at Sea"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["playback.upcoming-air-date.reminder"].exists)
        let state = try await receipt(at: address)
        XCTAssertFalse(state.events.contains { $0.event.hasPrefix("reminder-") || $0.event.hasPrefix("unexpected-upcoming") })
        tap(app.buttons["playback.upcoming-air-date.dismiss"])
    }

    func testAnOutstandingReminderReadCannotUpdateClosedPlayback() async throws {
        let address = try fixture("MOONFIN_PLAYER_UPCOMING_REMINDERS_HELD_URL")
        let app = openPlayer(at: address, provider: "Jellyfin", nextUpAutoplay: false, nextUpDisplay: "extended")
        try await setUpcomingKeyboardPaused(true, in: app, at: address)
        jumpToPreviewChapter(1, in: app)
        _ = try await receipt(at: address) { $0.events.contains { $0.event == "reminder-read" } }
        XCTAssertFalse(app.buttons["playback.upcoming-air-date.reminder"].exists)
        tap(app.buttons["playback.upcoming-air-date.dismiss"])
        XCTAssertTrue(app.playerCloseControl.waitForNonExistence(timeout: 8))
        var release = URLRequest(url: address.appending(path: "player-upcoming-fixture/release-reminders"))
        release.httpMethod = "POST"
        release.setValue("release-upcoming-reminders", forHTTPHeaderField: "X-Moonfin-Fixture")
        let (_, response) = try await URLSession.shared.data(for: release)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertFalse(app.buttons["playback.upcoming-air-date.reminder"].exists)
        let stopped = try await receipt(at: address) { $0.events.contains { $0.event == "stop" } }
        XCTAssertEqual(stopped.events.filter { $0.event.hasPrefix("reminder-") }.map(\.event), ["reminder-read"])
    }

    private func exerciseUpcomingReminder(at address: URL, provider: String, title: String) async throws {
        let app = openPlayer(at: address, provider: provider, nextUpAutoplay: false, nextUpDisplay: "extended")
        try await setUpcomingKeyboardPaused(true, in: app, at: address)
        jumpToPreviewChapter(0, in: app)
        let early = try await receipt(at: address)
        XCTAssertFalse(early.events.contains { $0.event.hasPrefix("reminder-") })
        jumpToPreviewChapter(1, in: app)
        XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 10))
        let reminder = app.buttons["playback.upcoming-air-date.reminder"]
        guard reminder.waitForExistence(timeout: 8) else {
            XCTFail("The authorized Upcoming Episode card should expose Remind Me.")
            return
        }
        XCTAssertEqual(reminder.label, "Remind Me")
        let preview = try await receipt(at: address)
        XCTAssertEqual(preview.events.filter { $0.event.hasPrefix("reminder-") }.map(\.event), ["reminder-read"])
        tap(reminder)
        _ = try await receipt(at: address) { $0.events.contains { $0.event == "reminder-created" } }
        let set = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Remove Reminder"), object: reminder)
        await fulfillment(of: [set], timeout: 8)
        tap(reminder)
        let state = try await receipt(at: address) { $0.events.contains { $0.event == "reminder-removed" } }
        let removed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Remind Me"), object: reminder)
        await fulfillment(of: [removed], timeout: 8)
        XCTAssertEqual(state.events.filter { $0.event.hasPrefix("reminder-") }.map { "\($0.event)/\($0.item)" },
                       ["reminder-read/episode:574:1:2", "reminder-created/episode:574:1:2", "reminder-removed/episode:574:1:2"])
        XCTAssertFalse(state.events.contains { $0.event.hasPrefix("unexpected-upcoming") })
        tap(app.buttons["playback.upcoming-air-date.dismiss"])
    }

    func testAPlayableQueueSuccessorPreventsAnyUpcomingMetadataRead() async throws {
        let address = try fixture("MOONFIN_PLAYER_ELIGIBLE_SUCCESSOR_FIXTURE_URL")
        let app = openPlayer(at: address, provider: "Jellyfin", nextUpAutoplay: false, nextUpDisplay: "extended")
        try await setTransportPaused(true, in: app, at: address)
        jumpToPreviewChapter(1, in: app)
        XCTAssertTrue(app.buttons["playback.next-up.play"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.descendants(matching: .any)["playback.upcoming-air-date"].firstMatch.exists)
        let state = try await receipt(at: address)
        XCTAssertFalse(state.events.contains { $0.event.contains("upcoming-") })
        tap(app.revealPlayerCloseControl())
    }

    func testDisabledNextUpPreventsAnyUpcomingMetadataRead() async throws {
        let address = try fixture("MOONFIN_PLAYER_UPCOMING_DISABLED_FIXTURE_URL")
        let app = openPlayer(at: address, provider: "Jellyfin", nextUpAutoplay: false, nextUpDisplay: "disabled")
        try await setTransportPaused(true, in: app, at: address)
        jumpToPreviewChapter(1, in: app)
        try await setTransportPaused(false, in: app, at: address)
        XCTAssertTrue(app.playerCloseControl.waitForNonExistence(timeout: 8))
        let state = try await receipt(at: address)
        XCTAssertFalse(state.events.contains { $0.event.contains("upcoming-") })
    }

    func testClosingPlaybackInvalidatesAnOutstandingUpcomingAirDate() async throws {
        let address = try fixture("MOONFIN_PLAYER_UPCOMING_HELD_FIXTURE_URL")
        let app = openPlayer(at: address, provider: "Jellyfin", nextUpAutoplay: false, nextUpDisplay: "minimal")
        _ = try await receipt(at: address) { $0.events.contains { $0.event == "upcoming-calendar" } }
        tap(app.revealPlayerCloseControl())
        XCTAssertTrue(app.playerCloseControl.waitForNonExistence(timeout: 8))
        try await releaseUpcomingCalendar(at: address)
        XCTAssertFalse(app.descendants(matching: .any)["playback.upcoming-air-date"].firstMatch.exists)
        XCTAssertTrue(app.buttons["detail.play-container"].exists)
        let state = try await receipt(at: address) { $0.events.contains { $0.event == "stop" } }
        XCTAssertEqual(state.transport.map { $0.components(separatedBy: "/").first }, ["negotiate", "start", "stop"])
        XCTAssertFalse(state.events.contains { $0.event.hasPrefix("unexpected-upcoming") })
    }

    func testEmbyMinimalUpcomingCardStartsItsCloseTimerAtNaturalEOF() async throws {
        let address = try fixture("MOONFIN_PLAYER_UPCOMING_EMBY_FIXTURE_URL")
        let first = "11111111111111111111111111111111"
        let app = openPlayer(at: address, provider: "Emby", nextUpAutoplay: true,
                             nextUpTimeout: 9_000, nextUpDisplay: "minimal")
        try await setUpcomingKeyboardPaused(true, in: app, at: address)
        let card = app.descendants(matching: .any)["playback.upcoming-air-date"].firstMatch
        let countdown = app.staticTexts["playback.upcoming-air-date.countdown"]
        jumpToPreviewChapter(1, in: app)
        XCTAssertFalse(card.exists)
        jumpToPreviewChapter(2, in: app)
        XCTAssertTrue(card.waitForExistence(timeout: 8))
        XCTAssertFalse(countdown.exists)
        try await setUpcomingKeyboardPaused(false, in: app, at: address)
        XCTAssertTrue(countdown.waitForExistence(timeout: 5), "The close timer starts after the original source ends.")
        XCTAssertTrue(app.playerCloseControl.waitForNonExistence(timeout: 12))
        let stopped = try await receipt(at: address)
        XCTAssertEqual(stopped.transport, ["negotiate/\(first)", "start/\(first)", "stop/\(first)"])
        XCTAssertEqual(stopped.events.first(where: { $0.event == "stop" })?.ticks, 1_200_000_000)
        XCTAssertFalse(stopped.events.contains { $0.event.hasPrefix("unexpected-upcoming") })
    }

    func testReplacingAnEpisodeWhileSonarrIsHeldDiscardsTheOldQueueLookup() async throws {
        let address = try fixture("MOONFIN_PLAYER_UPCOMING_HELD_SELECTION_URL")
        let first = "11111111111111111111111111111111"
        let earlier = "22222222222222222222222222222222"
        let app = openPlayer(at: address, provider: "Jellyfin", nextUpAutoplay: false, nextUpDisplay: "extended")
        _ = try await receipt(at: address) { $0.events.contains { $0.event == "upcoming-calendar" } }
        tap(app.buttons["playback.episodes.open"])
        tap(app.buttons["playback.episodes.item.\(earlier)"])
        let replacement = try await receipt(at: address) { $0.transport.last == "start/\(earlier)" }
        XCTAssertEqual(replacement.transport, ["negotiate/\(first)", "start/\(first)", "stop/\(first)",
                                               "negotiate/\(earlier)", "start/\(earlier)"])
        XCTAssertEqual(replacement.events.last(where: { $0.event == "start" })?.ticks, 80_000_000)
        try await releaseUpcomingCalendar(at: address)
        XCTAssertFalse(app.descendants(matching: .any)["playback.upcoming-air-date"].firstMatch.exists)
        let state = try await receipt(at: address)
        XCTAssertEqual(state.events.filter { $0.event == "upcoming-calendar" }.count, 1)
        XCTAssertFalse(state.events.contains { $0.event.hasPrefix("unexpected-upcoming") })
        tap(app.revealPlayerCloseControl())
    }

    func testUpcomingAirDateUsesTheAuthorizedParentTMDbWhenSonarrHasNoAiring() async throws {
        let address = try fixture("MOONFIN_PLAYER_UPCOMING_TMDB_FIXTURE_URL")
        let app = openPlayer(at: address, provider: "Jellyfin", nextUpAutoplay: true, nextUpDisplay: "extended")
        try await setUpcomingKeyboardPaused(true, in: app, at: address)
        jumpToPreviewChapter(1, in: app)
        XCTAssertTrue(app.staticTexts["The Harbor Returns"].waitForExistence(timeout: 10),
                      "The exhausted queue should get its date from the same account’s Moonbase TMDb proxy.")
        XCTAssertEqual(app.staticTexts["playback.upcoming-air-date.episode-number"].label, "Season 1, Episode 2")
        XCTAssertTrue(app.staticTexts["playback.upcoming-air-date.date"].label.contains("In 3 days"))
        XCTAssertFalse(app.buttons["playback.next-up.play"].exists)
        let open = try await receipt(at: address)
        XCTAssertEqual(open.events.filter { $0.event.hasPrefix("upcoming-") }.map { "\($0.event)/\($0.item)" },
                       ["upcoming-parent/gallery-first", "upcoming-calendar/sonarr", "upcoming-tmdb/734"])
        tap(app.revealPlayerCloseControl())
        let stopped = try await receipt(at: address) { $0.events.contains { $0.event == "stop" } }
        XCTAssertEqual(stopped.transport.map { $0.components(separatedBy: "/").first }, ["negotiate", "start", "stop"])
        XCTAssertFalse(stopped.events.contains { $0.event.hasPrefix("unexpected-upcoming") })
    }

    func testEmbyUpcomingAirDateUsesTMDbWhenSeerrIsUnavailable() async throws {
        let address = try fixture("MOONFIN_PLAYER_UPCOMING_TMDB_WITHOUT_SEERR_URL")
        let app = openPlayer(at: address, provider: "Emby", nextUpAutoplay: false, nextUpDisplay: "minimal")
        try await setUpcomingKeyboardPaused(true, in: app, at: address)
        jumpToPreviewChapter(2, in: app)
        XCTAssertTrue(app.staticTexts["The Harbor Returns"].waitForExistence(timeout: 8))
        let open = try await receipt(at: address)
        XCTAssertEqual(open.events.filter { $0.event.hasPrefix("upcoming-") }.map { "\($0.event)/\($0.item)" },
                       ["upcoming-parent/gallery-first", "upcoming-tmdb/734"])
        XCTAssertFalse(open.events.contains { $0.event.hasPrefix("unexpected-upcoming") })
        tap(app.revealPlayerCloseControl())
    }

    func testNonAdjacentEarliestSonarrAiringNeverTriggersTMDbFallback() async throws {
        let address = try fixture("MOONFIN_PLAYER_UPCOMING_NONADJACENT_SONARR_URL")
        let app = openPlayer(at: address, provider: "Jellyfin", nextUpAutoplay: true, nextUpDisplay: "extended")
        try await setUpcomingKeyboardPaused(true, in: app, at: address)
        _ = try await receipt(at: address) { $0.events.contains { $0.event == "upcoming-calendar" } }
        jumpToPreviewChapter(1, in: app)
        XCTAssertFalse(app.descendants(matching: .any)["playback.upcoming-air-date"].firstMatch.exists)
        try await setUpcomingKeyboardPaused(false, in: app, at: address)
        let ended = try await receipt(at: address) { $0.events.contains { $0.event == "stop" } }
        XCTAssertFalse(ended.events.contains { $0.event == "upcoming-tmdb" || $0.event.hasPrefix("unexpected-upcoming") })
        XCTAssertFalse(app.descendants(matching: .any)["playback.upcoming-air-date"].firstMatch.exists)
        tap(app.revealPlayerCloseControl())
    }

    private func setUpcomingKeyboardPaused(_ paused: Bool, in app: XCUIApplication, at address: URL) async throws {
        let reportsState: (Receipt) -> Bool = { state in
            state.events.last(where: { $0.event == "progress" })?.paused == paused
                || (!paused && state.events.contains { $0.event == "stopping" })
        }
        let state = try await receipt(at: address) { $0.events.contains { $0.event == "progress" } }
        if reportsState(state) { return }
        app.typeKey("k", modifierFlags: [])
        _ = try await receipt(at: address, until: reportsState)
    }

    private func releaseUpcomingCalendar(at address: URL) async throws {
        var release = URLRequest(url: address.appending(path: "player-upcoming-fixture/release"))
        release.httpMethod = "POST"
        release.setValue("release-upcoming-air-date", forHTTPHeaderField: "X-Moonfin-Fixture")
        let (_, response) = try await URLSession.shared.data(for: release)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    }

    private func jumpToPreviewChapter(_ index: Int, in app: XCUIApplication) {
        tap(app.buttons["playback.timeline.open"])
        tap(app.buttons["playback.timeline.chapter.\(index)"])
        XCTAssertTrue(app.navigationBars["Playback Timeline"].waitForNonExistence(timeout: 8))
    }

    private func setTransportPaused(_ paused: Bool, in app: XCUIApplication, at address: URL) async throws {
        let initial = try await receipt(at: address) { $0.events.contains { $0.event == "start" } }
        let isRequestedState: (Receipt) -> Bool = { receipt in
            receipt.events.last(where: { $0.event == "progress" })?.paused == paused
                || (!paused && receipt.events.contains { $0.event == "stopping" })
        }
        if isRequestedState(initial) { return }
        let action = app.buttons[paused ? "Pause" : "Play"].firstMatch
        if !action.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)).tap()
            try await Task.sleep(for: .milliseconds(300))
            let revealed = try await receipt(at: address)
            if isRequestedState(revealed) { return }
        }
        if action.isHittable {
            action.tap()
        } else {
            app.typeKey("k", modifierFlags: [])
        }
        _ = try await receipt(at: address, until: isRequestedState)
    }

    private func releaseNextUpStop(at address: URL) async throws {
        var request = URLRequest(url: address.appending(path: "next-up-fixture/release"))
        request.httpMethod = "POST"
        request.setValue("release-next-up", forHTTPHeaderField: "X-Moonfin-Fixture")
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    }

    private func pickSecondSeasonEpisode(_ id: String, in app: XCUIApplication) {
        openEpisodesSheet(in: app)
        let row = app.buttons["playback.episodes.item.\(id)"]
        if !row.waitForExistence(timeout: 2) {
            tap(app.buttons["playback.episodes.season.season-2"])
        }
        tap(row)
    }

    private func openEpisodesSheet(in app: XCUIApplication) {
        openPlayerControl(app.buttons["playback.episodes.open"], revealing: app.navigationBars["Episodes"], in: app)
    }

    private func openPlayerControl(_ control: XCUIElement, revealing destination: XCUIElement, in app: XCUIApplication) {
        let picture = app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.60))
        for _ in 0..<3 where !destination.exists {
            if !control.isHittable { picture.tap() }
            XCTAssertTrue(control.waitForExistence(timeout: 4))
            control.coordinate(withNormalizedOffset: CGVector(dx: 0.62, dy: 0.5)).tap()
            if destination.waitForExistence(timeout: 2) { break }
        }
        XCTAssertTrue(destination.exists, app.debugDescription)
    }

    private func chooseNativeCaption(_ label: String, on control: XCUIElement, in app: XCUIApplication) {
        let choice = app.buttons[label].firstMatch
        for x in [0.28, 0.73, 0.50] {
            openPlayerControl(control, revealing: choice, in: app)
            choice.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5)).tap()
            let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", label), object: control)
            if XCTWaiter.wait(for: [selected], timeout: 2) == .completed, !choice.exists { return }
        }
        XCTAssertEqual(control.value as? String, label)
        XCTAssertFalse(choice.exists, "The native caption menu did not commit the selected row.")
    }

    private func expectNativeCaption(_ cue: String, capture: String? = nil) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        var lastText: [String] = []
        var lastScreenshot: XCUIScreenshot?
        func attach(_ screenshot: XCUIScreenshot, name: String) {
            let proof = XCTAttachment(screenshot: screenshot)
            proof.name = name
            proof.lifetime = .keepAlways
            add(proof)
        }
        repeat {
            let screenshot = XCUIScreen.main.screenshot()
            lastScreenshot = screenshot
            lastText = try recognizeNativeCaption(in: screenshot)
            if lastText.joined(separator: " ").localizedCaseInsensitiveContains(cue) {
                attach(screenshot, name: capture ?? cue)
                return
            }
            try await Task.sleep(for: .milliseconds(200))
        } while ContinuousClock.now < deadline
        if let capture, let lastScreenshot { attach(lastScreenshot, name: capture) }
        XCTFail("Missing rendered native caption \(cue). Visible text: \(lastText)")
    }

    private func recognizeNativeCaption(in screenshot: XCUIScreenshot) throws -> [String] {
        let image = try XCTUnwrap(screenshot.image.cgImage)
        let recognition = VNRecognizeTextRequest()
        recognition.recognitionLanguages = ["en-US", "fr-FR"]
        try VNImageRequestHandler(cgImage: image).perform([recognition])
        return (recognition.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    }

    private func expectCaption(_ cue: String, in app: XCUIApplication) {
        let caption = app.staticTexts["playback.subtitleText"]
        let rendered = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", cue), object: caption)
        XCTAssertEqual(XCTWaiter.wait(for: [rendered], timeout: 8), .completed, caption.debugDescription)
    }

    private func expectValue(_ value: String, on button: XCUIElement) {
        XCTAssertTrue(button.waitForExistence(timeout: 12), button.debugDescription)
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS[c] %@", value), object: button)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 12), .completed, button.debugDescription)
    }

    private func fixture(_ name: String) throws -> URL {
        guard let value = ProcessInfo.processInfo.environment[name], let url = URL(string: value), url.host == "127.0.0.1" else {
            throw XCTSkip("Run the local authenticated Episodes fixture.")
        }
        return url
    }

    private func openPlayer(at address: URL, provider: String, nextUpAutoplay: Bool? = nil,
                            nextUpTimeout: Int = 0, nextUpDisplay: String? = nil) -> XCUIApplication {
        var args = nextUpAutoplay.map {
            ["-autoplayNextEpisode", $0 ? "YES" : "NO", "-playback.nextUpTimeout", "\(nextUpTimeout)", "-applyEDL", "YES"]
        } ?? ["-autoplayNextEpisode", "NO"]
        if let nextUpDisplay {
            args += ["-playback.nextUpDisplay", nextUpDisplay, "-siloMediaSegmentActions", "outro:askToSkip"]
        }
        let app = signIn(at: address.appendingPathComponent("scope"), provider: provider, username: "fixture-viewer", playbackArguments: args)
        let featured = app.buttons["catalog.featured"]
        XCTAssertTrue(featured.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertEqual(featured.label, "Tide Lines")
        tap(featured)
        tap(app.buttons["detail.play-container"])
        XCTAssertTrue(app.descendants(matching: .any)["playback-screen"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        return app
    }

    private func signIn(at address: URL, provider: String, username: String, password: String? = nil,
                        playbackArguments: [String] = ["-autoplayNextEpisode", "NO"]) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-resumePlayback", "YES"] + playbackArguments
        app.launch()
        authenticate(in: app, at: address, provider: provider, username: username, password: password)
        return app
    }

    private func authenticate(in app: XCUIApplication, at address: URL, provider: String, username: String,
                              password: String? = nil) {
        let server = app.textFields["login.address"]
        reveal(server, in: app, attempts: 22)
        if provider == "Emby" {
            let picker = app.descendants(matching: .any)["login.type"].firstMatch
            reveal(picker, in: app)
            tap(picker)
            tap(app.buttons["Emby"].firstMatch)
        }
        tap(server)
        server.typeText(address.absoluteString)
        let user = app.textFields["login.username"]
        reveal(user, in: app)
        tap(user)
        user.typeText(username)
        if let password {
            let field = app.secureTextFields["login.password"]
            reveal(field, in: app)
            tap(field)
            field.typeText(password)
        }
        let signIn = app.buttons["login.signIn"]
        reveal(signIn, in: app)
        tap(signIn)
        if password != nil {
            let decline = app.sheets["Save Password?"].buttons["Not Now"]
            if decline.waitForExistence(timeout: 6) { decline.tap() }
        }
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication, attempts: Int = 6) {
        for _ in 0..<attempts where !element.exists || !element.isHittable { app.swipeUp(velocity: .fast) }
    }

    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), element.debugDescription)
        element.tap()
    }

    private func receipt(at address: URL, until condition: (Receipt) -> Bool = { _ in true }) async throws -> Receipt {
        let deadline = ContinuousClock.now + .seconds(10)
        var result: Receipt
        repeat {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("episode-browser-state"))
            result = try JSONDecoder().decode(Receipt.self, from: data)
            if condition(result) { return result }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        XCTFail("The fixture did not reach the requested playback state.")
        return result
    }
}
#elseif os(tvOS)
import Vision
import XCTest

@MainActor
final class PlaybackEpisodeBrowserUITests: XCTestCase {
    private struct Receipt: Decodable {
        struct Event: Decodable {
            let event: String
            let item: String
            let ticks: Int64?
            let paused: Bool?
            let source: String?
            let subtitle: Int?
            let viewer: String?
            let session: String?
            let method: String?
        }

        let events: [Event]

        var transport: [String] {
            events.filter { ["negotiate", "start", "stop"].contains($0.event) }.map { "\($0.event)/\($0.item)" }
        }
    }

    private struct StockIntro: Decodable {
        let version: String
        let season: String
        let episode: String
        let source: String
        let introStart: Int64
        let introEnd: Int64
        let edlStart: Int64
        let markerType: String
        let runtime: Int64
        let next: String?
        let nextSource: String?
        let watchedViewer: String?
        let watchedThreshold: Int64?
        let countdownCutStart: Int64?
        let countdownCutEnd: Int64?
        let replacementCutEnd: Int64?
        let replacementMarkerEnd: Int64?
    }

    private struct CreditsWatchedState: Decodable, Equatable {
        let current: Bool
        let successor: Bool
        let otherViewerCurrent: Bool
    }

    private struct IntroReceipt: Decodable {
        struct Event: Decodable {
            let kind: String
            let item: String
            let source: String
            let session: String?
            let ticks: Int64?
            let paused: Bool?
            let status: Int?
            let method: String?
            let viewer: String?
            let verb: String?
        }

        let transport: [Event]
    }

    func testStockJellyfinIntroCountdownUsesTheDefaultSourceClockOnAppleTV() async throws {
        let (address, stock) = try await stockIntro(scenario: "countdown-default")
        let app = launchStockIntro()
        defer { app.terminate() }
        try await verifyStockMarkerCountdown(stock, at: address, in: app, display: .both, selectsSkip: false)
    }

    func testStockJellyfinCreditsCanShowOnlyCountdownProgressOnAppleTV() async throws {
        let (address, stock) = try await stockIntro(scenario: "credits-countdown-progress")
        let app = launchStockIntro(preferences: ["-playback.mediaSegmentCountdown", "progressBar"])
        defer { app.terminate() }
        try await verifyStockMarkerCountdown(stock, at: address, in: app, display: .progress, selectsSkip: true)
    }

    func testStockJellyfinCreditsCanHideTheCountdownOnAppleTV() async throws {
        let (address, stock) = try await stockIntro(scenario: "credits-countdown-none")
        let app = launchStockIntro(preferences: ["-playback.mediaSegmentCountdown", "none"])
        defer { app.terminate() }
        try await verifyStockMarkerCountdown(stock, at: address, in: app, display: .none, selectsSkip: false)
    }

    func testStockJellyfinIntroCountdownJumpsAcrossAnEditOnAppleTV() async throws {
        let (address, stock) = try await stockIntro(scenario: "countdown-edit")
        let cutStart = try XCTUnwrap(stock.countdownCutStart)
        let cutEnd = try XCTUnwrap(stock.countdownCutEnd)
        let app = launchStockIntro(preferences: ["-playback.mediaSegmentCountdown", "both"])
        defer { app.terminate() }
        let session = try await openStockIntro(stock, at: address, in: app)
        let skip = stockMarkerOffer(stock, in: app)
        XCTAssertTrue(skip.wait(for: \.hasFocus, toEqual: true, timeout: 6), app.debugDescription)
        remote.press(.playPause)
        let paused = try await introReceipt(at: address) {
            $0.transport.contains { $0.kind == "progress" && $0.session == session && $0.paused == true }
        }
        let pause = try XCTUnwrap(paused.transport.last { $0.kind == "progress" && $0.session == session && $0.paused == true })
        XCTAssertLessThan(try XCTUnwrap(pause.ticks), cutStart)
        let before = try XCTUnwrap(stockTimerSeconds(in: skip))
        remote.press(.playPause)
        func atEditEnd(_ event: IntroReceipt.Event) -> Bool {
            guard event.kind == "progress", event.session == session, event.source == stock.source,
                  let ticks = event.ticks else { return false }
            return (cutEnd..<(cutEnd + 10_000_000)).contains(ticks)
        }
        let afterEdit = try await introReceipt(at: address, timeout: .seconds(18)) {
            $0.transport.dropFirst(paused.transport.count).contains(where: atEditEnd)
        }
        let edit = try XCTUnwrap(afterEdit.transport.dropFirst(paused.transport.count).first(where: atEditEnd))
        let editTicks = try XCTUnwrap(edit.ticks)
        let remainingAtEdit = Int((stock.introEnd - editTicks) / 10_000_000)
        for _ in 0..<15 where (stockTimerSeconds(in: skip) ?? before) > remainingAtEdit + 1 {
            try await Task.sleep(for: .milliseconds(100))
        }
        let after = try XCTUnwrap(stockTimerSeconds(in: skip))
        XCTAssertLessThanOrEqual(after, remainingAtEdit + 1)
        XCTAssertGreaterThanOrEqual(before - after, Int((cutEnd - cutStart) / 10_000_000))
        XCTAssertTrue(skip.hasFocus, app.debugDescription)
        XCTAssertEqual(afterEdit.transport.filter { $0.kind == "start" }.map(\.session), [session])
        XCTAssertFalse(afterEdit.transport.contains { $0.kind == "stop" })
        remote.press(.menu)
        XCTAssertTrue(skip.waitForNonExistence(timeout: 5), app.debugDescription)
        try await exitStockIntro(stock, session: session, at: address, in: app, before: stock.introEnd)
    }

    private func stockTimerSeconds(in skip: XCUIElement) -> Int? {
        guard let value = skip.value as? String, value.hasPrefix("Ends in "),
              let seconds = value.split(separator: ":").last else { return nil }
        return Int(seconds)
    }

    func testStockJellyfinCountdownChoicesPersistThroughAppleTVSettings() async throws {
        let (address, stock) = try await stockIntro(scenario: "countdown-settings")
        let app = launchStockIntro()
        defer { app.terminate() }
        func openCountdown() -> XCUIElement {
            openStockPlaybackSetting("Skip Segments", result: "skip-segments", in: app)
            let setting = element("playback.marker-settings.countdown", in: app)
            XCTAssertTrue(setting.waitForExistence(timeout: 8), "Skip Segments should expose Media Segment Countdown.")
            return setting
        }
        let setting = openCountdown()
        XCTAssertEqual(setting.value as? String, "Both")
        for (key, label) in [("progressBar", "Progress Bar"), ("none", "None"), ("both", "Both"), ("timer", "Timer")] {
            selectCaptionControl(setting, in: app)
            let choice = element("playback.marker-settings.countdown." + key, in: app)
            XCTAssertTrue(choice.waitForExistence(timeout: 8), app.debugDescription)
            for direction in [XCUIRemote.Button.up, .up, .up, .down, .down, .down, .down]
            where !hasRemoteFocus(choice, in: app) { remote.press(direction) }
            XCTAssertTrue(hasRemoteFocus(choice, in: app), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(choice.isSelected, app.debugDescription)
            remote.press(.menu)
            XCTAssertTrue(setting.waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertEqual(setting.value as? String, label)
        }
        app.terminate()
        app.launch()
        XCTAssertEqual(openCountdown().value as? String, "Timer")
        app.terminate()
        app.launch()
        try await verifyStockMarkerCountdown(stock, at: address, in: app, display: .timer, selectsSkip: true)
    }

    private enum StockCountdownDisplay { case both, progress, timer, none }

    private func verifyStockMarkerCountdown(_ stock: StockIntro, at address: URL, in app: XCUIApplication,
                                            display: StockCountdownDisplay, selectsSkip: Bool) async throws {
        let session = try await openStockIntro(stock, at: address, in: app)
        let skip = stockMarkerOffer(stock, in: app)
        XCTAssertTrue(skip.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(skip.wait(for: \.hasFocus, toEqual: true, timeout: 4), app.debugDescription)
        XCTAssertEqual(skip.label, stock.markerType == "Intro" ? "Skip Intro" : "Skip Credits")

        func reading() -> Int? {
            guard let value = skip.value as? String else { return nil }
            switch display {
            case .both, .timer:
                return stockTimerSeconds(in: skip)
            case .progress:
                guard value.hasSuffix("%") else { return nil }
                return Int(value.dropLast())
            case .none:
                return nil
            }
        }

        remote.press(.playPause)
        let paused = try await introReceipt(at: address) {
            $0.transport.contains { $0.kind == "progress" && $0.session == session && $0.paused == true }
        }
        let pause = try XCTUnwrap(paused.transport.last { $0.kind == "progress" && $0.session == session && $0.paused == true })
        let ticks = try XCTUnwrap(pause.ticks)
        XCTAssertEqual(pause.source, stock.source)
        XCTAssertGreaterThanOrEqual(ticks, stock.edlStart)
        XCTAssertLessThan(ticks, stock.introEnd)
        let pausedControl = skip.screenshot()
        if display == .timer {
            let image = try XCTUnwrap(pausedControl.image.cgImage)
            let recognition = VNRecognizeTextRequest()
            recognition.recognitionLanguages = ["en-US"]
            try VNImageRequestHandler(cgImage: image).perform([recognition])
            let text = (recognition.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            XCTAssertTrue(text.contains(skip.label), "The countdown must leave the entire Skip label visible. Found: \(text)")
            XCTAssertTrue(text.contains("Ends in"), "Timer must display the remaining time beside the label. Found: \(text)")
        }
        let screenshot = XCTAttachment(screenshot: pausedControl)
        screenshot.name = "Paused stock \(stock.markerType), \(display) countdown"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        if display == .none {
            XCTAssertTrue((skip.value as? String ?? "").isEmpty, app.debugDescription)
        } else {
            let initial = try XCTUnwrap(reading(), "The focused marker must expose the chosen countdown.")
            if display == .progress {
                let percent = Double(stock.introEnd - ticks) / Double(stock.introEnd - stock.introStart) * 100
                XCTAssertEqual(Double(initial), percent, accuracy: 3)
            } else {
                XCTAssertLessThanOrEqual(abs(initial - Int((stock.introEnd - ticks) / 10_000_000)), 1)
            }
            try await Task.sleep(for: .milliseconds(1300))
            XCTAssertEqual(reading(), initial, "A paused countdown must keep the original source position.")
            remote.press(.playPause)
            for _ in 0..<24 where (reading() ?? initial) >= initial { try await Task.sleep(for: .milliseconds(150)) }
            XCTAssertLessThan(try XCTUnwrap(reading()), initial, "The same countdown must advance with playback.")
            XCTAssertTrue(skip.hasFocus, app.debugDescription)
            remote.press(.playPause)
        }
        let beforeAction = try await introReceipt(at: address) { receipt in
            guard let last = receipt.transport.last(where: { $0.kind == "progress" && $0.session == session }) else { return false }
            return last.paused == true
        }
        if selectsSkip {
            remote.press(.select)
            XCTAssertTrue(skip.waitForNonExistence(timeout: 5), app.debugDescription)
            let selected = try await introReceipt(at: address) {
                $0.transport.dropFirst(beforeAction.transport.count).contains {
                    $0.kind == "progress" && $0.session == session && $0.source == stock.source
                        && $0.ticks == stock.introEnd && $0.paused == true
                }
            }
            XCTAssertTrue(selected.transport.dropFirst(beforeAction.transport.count).contains {
                $0.kind == "progress" && $0.session == session && $0.source == stock.source
                    && $0.ticks == stock.introEnd && $0.paused == true
            })
        } else {
            remote.press(.menu)
            XCTAssertTrue(skip.waitForNonExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(element("playback-screen", in: app).exists, app.debugDescription)
            let dismissed = try await introReceipt(at: address)
            XCTAssertFalse(dismissed.transport.contains { $0.kind == "stop" || ($0.session == session && ($0.ticks ?? 0) >= stock.introEnd) })
        }
        remote.press(.playPause)
        let resumed = try await introReceipt(at: address) { receipt in
            receipt.transport.dropFirst(beforeAction.transport.count).contains {
                $0.kind == "progress" && $0.session == session && $0.source == stock.source && $0.paused == false
            }
        }
        XCTAssertTrue(resumed.transport.dropFirst(beforeAction.transport.count).contains {
            $0.kind == "progress" && $0.session == session && $0.source == stock.source && $0.paused == false
        })
        XCTAssertEqual(resumed.transport.filter { $0.kind == "start" }.map(\.session), [session])
        XCTAssertEqual(resumed.transport.filter { $0.kind == "negotiate" }.count, 1)
        try await exitStockIntro(stock, session: session, at: address, in: app, before: selectsSkip ? nil : stock.introEnd)
    }

    func testStockJellyfinSkipAutoHideOffKeepsThePausedIntroOnAppleTV() async throws {
        let (address, stock) = try await stockIntro(scenario: "autohide-default")
        let app = launchStockIntro()
        defer { app.terminate() }
        try await verifyStockSkipAutoHide(stock, at: address, in: app, seconds: nil)
    }

    func testStockJellyfinCreditsAutoHideAtFiveSecondsOnAppleTV() async throws {
        let (address, stock) = try await stockIntro(scenario: "credits-autohide-five")
        let app = launchStockIntro(preferences: ["-playback.mediaSegmentAutoHide", "s5"])
        defer { app.terminate() }
        try await verifyStockSkipAutoHide(stock, at: address, in: app, seconds: 5)
    }

    func testStockJellyfinSkipAutoHideSavesTenSecondsInAppleTVSettings() async throws {
        let (address, stock) = try await stockIntro(scenario: "autohide-settings")
        let app = launchStockIntro()
        defer { app.terminate() }
        func openSetting() -> XCUIElement {
            openStockPlaybackSetting("Skip Segments", result: "skip-segments", in: app)
            let setting = element("playback.marker-settings.autoHide", in: app)
            XCTAssertTrue(setting.waitForExistence(timeout: 8), "Skip Segments should show Auto Hide Skip Button.")
            return setting
        }
        let setting = openSetting()
        XCTAssertEqual(setting.value as? String, "Off")
        for (mode, label) in [("s5", "5s"), ("off", "Off"), ("s10", "10s")] {
            selectCaptionControl(setting, in: app)
            let choice = element("playback.marker-settings.autoHide." + mode, in: app)
            XCTAssertTrue(choice.waitForExistence(timeout: 6), app.debugDescription)
            for move in [XCUIRemote.Button.up, .up, .down, .down, .down]
            where !hasRemoteFocus(choice, in: app) { remote.press(move) }
            XCTAssertTrue(hasRemoteFocus(choice, in: app), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(choice.isSelected, app.debugDescription)
            remote.press(.menu)
            XCTAssertTrue(setting.waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertEqual(setting.value as? String, label)
        }
        app.terminate()
        app.launch()
        XCTAssertEqual(openSetting().value as? String, "10s")
        app.terminate()
        app.launch()
        try await verifyStockSkipAutoHide(stock, at: address, in: app, seconds: 10)
    }

    func testStockJellyfinSkipAutoHideSearchOpensTheAppleTVPicker() async throws {
        _ = try await stockIntro(scenario: "autohide-search")
        let app = launchStockIntro()
        defer { app.terminate() }
        openStockPlaybackSetting("Auto Hide Skip Button", result: "skip-auto-hide", in: app)
        let current = element("playback.marker-settings.autoHide.off", in: app)
        XCTAssertTrue(current.waitForExistence(timeout: 6), "Search should open the saved Auto Hide Skip Button choices.")
        XCTAssertTrue(current.isSelected)
        let fiveSeconds = element("playback.marker-settings.autoHide.s5", in: app)
        let tenSeconds = element("playback.marker-settings.autoHide.s10", in: app)
        XCTAssertTrue(fiveSeconds.exists)
        XCTAssertTrue(tenSeconds.exists)
    }

    func testStockJellyfinSkipAutoHideFollowsTheReplacementOfferOnAppleTV() async throws {
        try await verifyStockReplacementAutoHide(scenario: "autohide-replacement", cancelsIntro: false)
    }

    func testStockJellyfinCanceledAutoHideCannotDismissTheNextOfferOnAppleTV() async throws {
        try await verifyStockReplacementAutoHide(scenario: "autohide-canceled", cancelsIntro: true)
    }

    func testStockJellyfinSelectsTheExactCreditsBeforeAutoHideOnAppleTV() async throws {
        try await verifyStockMarkerSelect(scenario: "credits-autohide-select",
                                          preferences: ["-playback.mediaSegmentAutoHide", "s10"])
    }

    func testStockJellyfinEarlyNextUpOutlivesTheSkipAutoHideChoiceOnAppleTV() async throws {
        let (address, stock) = try await stockIntro(scenario: "early-autohide-next-up")
        let app = launchStockIntro(preferences: ["-playback.mediaSegmentAutoHide", "s5",
                                                 "-replace_skip_outro_with_next_up", "YES"])
        defer { app.terminate() }
        let session = try await openStockIntro(stock, at: address, in: app)
        let next = expectStockEarlyNextUp(stock, in: app)
        remote.press(.playPause)
        let pause = try await stockAutoHidePaused(at: address, session: session)
        try await Task.sleep(for: .milliseconds(6200))
        XCTAssertTrue(hasRemoteFocus(next, in: app), app.debugDescription)
        XCTAssertFalse(stockMarkerOffer(stock, in: app).exists)
        let unchanged = try await introReceipt(at: address)
        assertStockAutoHideMadeNoPlaybackChange(unchanged, after: pause, stock: stock, session: session)
        remote.press(.menu)
        XCTAssertTrue(next.waitForNonExistence(timeout: 4), app.debugDescription)
        XCTAssertFalse(stockMarkerOffer(stock, in: app).exists)
        try await exitStockIntro(stock, session: session, at: address, in: app, before: stock.introEnd)
    }

    private func verifyStockSkipAutoHide(_ stock: StockIntro, at address: URL, in app: XCUIApplication,
                                        seconds: Int?) async throws {
        let session = try await openStockIntro(stock, at: address, in: app)
        let offer = stockMarkerOffer(stock, in: app)
        XCTAssertTrue(offer.wait(for: \.hasFocus, toEqual: true, timeout: 6), app.debugDescription)
        let shown = ContinuousClock.now
        remote.press(.playPause)
        let pause = try await stockAutoHidePaused(at: address, session: session)
        if let seconds {
            try await waitForStockAutoHide(offer, since: shown, seconds: seconds)
        } else {
            try await Task.sleep(for: .milliseconds(11200))
            XCTAssertTrue(offer.exists && offer.hasFocus, "Off keeps the same paused offer beyond both timeout choices.")
            remote.press(.menu)
            XCTAssertTrue(offer.waitForNonExistence(timeout: 4), app.debugDescription)
        }
        XCTAssertTrue(element("playback-screen", in: app).exists, app.debugDescription)
        let unchanged = try await introReceipt(at: address)
        assertStockAutoHideMadeNoPlaybackChange(unchanged, after: pause, stock: stock, session: session)
        try await verifyStockRemoteAfterAutoHide(stock, session: session, at: address, in: app, after: unchanged)
        XCTAssertFalse(offer.exists, "The same marker must stay dismissed while its source range is active.")
        try await exitStockIntro(stock, session: session, at: address, in: app, before: stock.introEnd)
    }

    private func verifyStockReplacementAutoHide(scenario: String, cancelsIntro: Bool) async throws {
        let (address, stock) = try await stockIntro(scenario: scenario)
        let cutEnd = try XCTUnwrap(stock.replacementCutEnd)
        let creditsEnd = try XCTUnwrap(stock.replacementMarkerEnd)
        let app = launchStockIntro(preferences: ["-playback.mediaSegmentAutoHide", "s10"])
        defer { app.terminate() }
        let session = try await openStockIntro(stock, at: address, in: app)
        let intro = stockMarkerOffer(stock, in: app)
        XCTAssertTrue(intro.wait(for: \.hasFocus, toEqual: true, timeout: 5), app.debugDescription)
        let introShown = ContinuousClock.now
        if cancelsIntro {
            remote.press(.menu)
            XCTAssertTrue(intro.waitForNonExistence(timeout: 4), app.debugDescription)
            XCTAssertTrue(element("playback-screen", in: app).exists, app.debugDescription)
        }
        let credits = app.buttons["playback.marker.outro"].firstMatch
        XCTAssertTrue(credits.wait(for: \.hasFocus, toEqual: true, timeout: 10), app.debugDescription)
        let creditsShown = ContinuousClock.now
        XCTAssertLessThan(introShown.duration(to: creditsShown), .seconds(10), "The new offer should replace a pending Intro timer.")
        XCTAssertFalse(intro.exists)
        remote.press(.playPause)
        let pause = try await stockAutoHidePaused(at: address, session: session)
        XCTAssertTrue(pause.transport.contains {
            $0.kind == "progress" && $0.session == session && $0.source == stock.source && $0.ticks == cutEnd
        }, "The real EDL cut should move the original from Intro into Credits.")
        try await Task.sleep(until: introShown + .seconds(11), clock: .continuous)
        XCTAssertTrue(credits.exists && credits.hasFocus, "The old Intro timer must leave the replacement Credits visible.")
        try await waitForStockAutoHide(credits, since: creditsShown, seconds: 10)
        let unchanged = try await introReceipt(at: address)
        assertStockAutoHideMadeNoPlaybackChange(unchanged, after: pause, stock: stock, session: session)
        try await verifyStockRemoteAfterAutoHide(stock, session: session, at: address, in: app, after: unchanged)
        XCTAssertFalse(credits.exists)
        try await exitStockIntro(stock, session: session, at: address, in: app, before: creditsEnd)
    }

    private func stockAutoHidePaused(at address: URL, session: String) async throws -> IntroReceipt {
        let paused = try await introReceipt(at: address, timeout: .seconds(6)) {
            $0.transport.contains { $0.kind == "progress" && $0.session == session && $0.paused == true }
        }
        XCTAssertTrue(paused.transport.contains { $0.kind == "progress" && $0.session == session && $0.paused == true })
        return paused
    }

    private func waitForStockAutoHide(_ offer: XCUIElement, since shown: ContinuousClock.Instant, seconds: Int) async throws {
        let earliest = shown + .seconds(seconds - 3)
        try await Task.sleep(until: earliest, clock: .continuous)
        XCTAssertTrue(offer.exists, "The \(seconds)-second option must keep the paused offer until its own deadline.")
        let latest = shown + .seconds(seconds + 2)
        while offer.exists, ContinuousClock.now < latest { try await Task.sleep(for: .milliseconds(125)) }
        let elapsed = shown.duration(to: .now)
        XCTAssertFalse(offer.exists, "The paused offer should auto-hide without further input.")
        XCTAssertGreaterThanOrEqual(elapsed, .seconds(seconds - 3))
        XCTAssertLessThan(elapsed, .seconds(seconds + 3))
        let timing = XCTAttachment(string: "Configured \(seconds)s; elapsed after the offer was observed: \(elapsed)")
        timing.name = "Stock Skip Auto-Hide timing"
        timing.lifetime = .keepAlways
        add(timing)
    }

    private func assertStockAutoHideMadeNoPlaybackChange(_ receipt: IntroReceipt, after pause: IntroReceipt,
                                                          stock: StockIntro, session: String) {
        XCTAssertEqual(receipt.transport.filter { $0.kind == "start" }.map(\.session), [session])
        XCTAssertEqual(receipt.transport.filter { $0.kind == "negotiate" }.count, 1)
        XCTAssertFalse(receipt.transport.contains { $0.kind == "watched" || $0.kind.hasPrefix("stop") })
        let position = pause.transport.last { $0.kind == "progress" && $0.paused == true }?.ticks
        XCTAssertNotNil(position)
        XCTAssertTrue(receipt.transport.dropFirst(pause.transport.count).allSatisfy { event in
            event.kind != "progress" || (event.session == session && event.source == stock.source
                && event.paused == true && event.ticks == position)
        }, "Hiding an offer while paused must leave the original source and session at the same position.")
    }

    private func verifyStockRemoteAfterAutoHide(_ stock: StockIntro, session: String, at address: URL, in app: XCUIApplication,
                                               after hidden: IntroReceipt) async throws {
        remote.press(.playPause)
        let resumed = try await introReceipt(at: address, timeout: .seconds(6)) { receipt in
            receipt.transport.dropFirst(hidden.transport.count).contains {
                $0.kind == "progress" && $0.session == session && $0.source == stock.source && $0.paused == false
            }
        }
        XCTAssertTrue(resumed.transport.dropFirst(hidden.transport.count).contains {
            $0.kind == "progress" && $0.session == session && $0.source == stock.source && $0.paused == false
        }, app.debugDescription)
        remote.press(.playPause)
        let paused = try await introReceipt(at: address, timeout: .seconds(6)) { receipt in
            receipt.transport.dropFirst(resumed.transport.count).contains {
                $0.kind == "progress" && $0.session == session && $0.source == stock.source && $0.paused == true
            }
        }
        XCTAssertTrue(paused.transport.dropFirst(resumed.transport.count).contains {
            $0.kind == "progress" && $0.session == session && $0.source == stock.source && $0.paused == true
        }, app.debugDescription)
    }

    // Nouveau gives an offered Intro the Select action while the original episode plays.
    func testStockJellyfinIntroSelectSeeksToItsOriginalEndOnAppleTV() async throws {
        try await verifyStockMarkerSelect(scenario: "activate")
    }

    func testStockJellyfinCreditsSelectSeeksToThePostCreditsSceneOnAppleTV() async throws {
        try await verifyStockMarkerSelect(scenario: "credits-activate")
    }

    private func verifyStockMarkerSelect(scenario: String, preferences: [String] = []) async throws {
        let (address, stock) = try await stockIntro(scenario: scenario)
        let app = launchStockIntro(preferences: preferences)
        defer { app.terminate() }
        let session = try await openStockIntro(stock, at: address, in: app)
        let skip = stockMarkerOffer(stock, in: app)
        XCTAssertTrue(skip.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(element("playback.next-up.play", in: app).exists)

        remote.press(.playPause)
        let paused = try await introReceipt(at: address) {
            $0.transport.contains { $0.kind == "progress" && $0.session == session && $0.paused == true }
        }
        let pause = try XCTUnwrap(paused.transport.last { $0.kind == "progress" && $0.paused == true })
        XCTAssertLessThan(try XCTUnwrap(pause.ticks), stock.introEnd, "Pause must leave the current marker unskipped.")
        XCTAssertTrue(skip.exists)
        remote.press(.select)

        let sought = try await introReceipt(at: address) {
            $0.transport.dropFirst(paused.transport.count).contains {
                $0.kind == "progress" && $0.session == session && $0.ticks == stock.introEnd && $0.paused == true
            }
        }
        XCTAssertTrue(sought.transport.dropFirst(paused.transport.count).contains {
            $0.kind == "progress" && $0.ticks == stock.introEnd && $0.source == stock.source && $0.paused == true
        }, "Select must seek the paused original to the exact marker end.")
        XCTAssertTrue(skip.waitForNonExistence(timeout: 3))
        XCTAssertEqual(sought.transport.filter { $0.kind == "negotiate" }.count, 1)
        XCTAssertEqual(sought.transport.filter { $0.kind == "start" }.map(\.session), [session])
        XCTAssertFalse(sought.transport.contains { $0.kind == "stop" })
        remote.press(.playPause)
        let resumed = try await introReceipt(at: address) {
            $0.transport.dropFirst(sought.transport.count).contains {
                $0.kind == "progress" && $0.session == session && $0.paused == false
            }
        }
        XCTAssertTrue(resumed.transport.dropFirst(sought.transport.count).contains {
            $0.kind == "progress" && $0.session == session && $0.paused == false
        }, app.debugDescription)
        let availableMenus = ["Episodes", "Playback Options", "Playback Speed", "Playback Info",
                              "AVAudibleSettings", "AVLegibleSettings", "Quality"]
            .map { app.cells[$0].firstMatch }
        for _ in 0..<4 where !availableMenus.contains(where: { $0.exists && $0.hasFocus }) {
            remote.press(.up)
        }
        XCTAssertTrue(availableMenus.contains { $0.exists && $0.hasFocus }, app.debugDescription)
        let speedMenu = app.cells["Playback Speed"].firstMatch
        XCTAssertTrue(speedMenu.waitForExistence(timeout: 5), app.debugDescription)
        for direction in [XCUIRemote.Button.right, .right, .right, .right, .left, .left, .left, .left]
        where !(speedMenu.exists && speedMenu.hasFocus) {
            remote.press(direction)
        }
        XCTAssertTrue(speedMenu.exists && speedMenu.hasFocus, app.debugDescription)
        remote.press(.select)
        let speedOptions = app.cells["0.5×"].firstMatch
        XCTAssertTrue(speedOptions.waitForExistence(timeout: 5), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(speedOptions.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(element("playback-screen", in: app).exists)

        remote.press(.playPause)
        let pausedAgain = try await introReceipt(at: address) {
            $0.transport.dropFirst(resumed.transport.count).contains {
                $0.kind == "progress" && $0.session == session && $0.paused == true
            }
        }
        XCTAssertTrue(pausedAgain.transport.dropFirst(resumed.transport.count).contains {
            $0.kind == "progress" && $0.session == session && $0.paused == true
        }, "After reopening the AVKit transport, Play/Pause must still pause the same episode.")
        remote.press(.playPause)
        let resumedAgain = try await introReceipt(at: address) {
            $0.transport.dropFirst(pausedAgain.transport.count).contains {
                $0.kind == "progress" && $0.session == session && $0.paused == false
            }
        }
        XCTAssertTrue(resumedAgain.transport.dropFirst(pausedAgain.transport.count).contains {
            $0.kind == "progress" && $0.session == session && $0.paused == false
        })
        try await exitStockIntro(stock, session: session, at: address, in: app)
        if scenario == "activate" {
            let intro = try await introReceipt(at: address)
            XCTAssertFalse(intro.transport.contains { $0.kind == "watched" })
        }
    }

    // Nouveau's first Back hides the visible offer for that Intro without a seek or Stop.
    func testStockJellyfinIntroBackHidesTheExactOfferWithoutSeekingOnAppleTV() async throws {
        try await verifyStockMarkerBack(scenario: "cancel")
    }

    func testStockJellyfinCreditsBackDismissesOnlyTheOfferOnAppleTV() async throws {
        try await verifyStockMarkerBack(scenario: "credits-cancel")
    }

    private func verifyStockMarkerBack(scenario: String) async throws {
        let (address, stock) = try await stockIntro(scenario: scenario)
        let app = launchStockIntro()
        defer { app.terminate() }
        let session = try await openStockIntro(stock, at: address, in: app)
        let skip = stockMarkerOffer(stock, in: app)
        XCTAssertTrue(skip.waitForExistence(timeout: 8), app.debugDescription)

        remote.press(.playPause)
        let paused = try await introReceipt(at: address) {
            $0.transport.contains { $0.kind == "progress" && $0.session == session && $0.paused == true }
        }
        let pause = try XCTUnwrap(paused.transport.last { $0.kind == "progress" && $0.paused == true }?.ticks)
        XCTAssertGreaterThanOrEqual(pause, stock.edlStart)
        XCTAssertLessThan(pause, stock.introEnd)
        remote.press(.menu)
        XCTAssertTrue(skip.waitForNonExistence(timeout: 3))
        XCTAssertTrue(element("playback-screen", in: app).exists, app.debugDescription)
        XCTAssertFalse(app.buttons["detail.play"].firstMatch.isEnabled, app.debugDescription)
        let dismissed = try await introReceipt(at: address)
        XCTAssertFalse(dismissed.transport.contains { $0.kind == "stop" || ($0.session == session && ($0.ticks ?? 0) >= stock.introEnd) })

        remote.press(.playPause)
        let resumed = try await introReceipt(at: address) {
            $0.transport.dropFirst(dismissed.transport.count).contains {
                $0.kind == "progress" && $0.session == session && $0.paused == false
            }
        }
        XCTAssertTrue(resumed.transport.dropFirst(dismissed.transport.count).contains {
            $0.kind == "progress" && $0.session == session && $0.paused == false
                && ($0.ticks ?? stock.introEnd) < stock.introEnd
        }, app.debugDescription)
        XCTAssertFalse(skip.exists, "The dismissed offer must stay hidden while the original remains inside the same marker.")
        try await exitStockIntro(stock, session: session, at: address, in: app, before: stock.introEnd)
    }

    func testStockJellyfinCreditsYieldToNextUpAfterTheExactAcceptedStopOnAppleTV() async throws {
        try await verifyStockCreditsNextUp(scenario: "credits-next", refusesStop: false)
    }

    func testStockJellyfinCreditsNextUpBlocksAfterStockRefusesStopOnAppleTV() async throws {
        try await verifyStockCreditsNextUp(scenario: "credits-refuse", refusesStop: true)
    }

    private func verifyStockCreditsNextUp(scenario: String, refusesStop: Bool) async throws {
        let (address, stock) = try await stockIntro(scenario: scenario)
        let successor = try XCTUnwrap(stock.next)
        let successorSource = try XCTUnwrap(stock.nextSource)
        let app = launchStockIntro()
        defer { app.terminate() }
        let session = try await openStockIntro(stock, at: address, in: app)
        let skip = stockMarkerOffer(stock, in: app)
        XCTAssertTrue(skip.waitForExistence(timeout: 5), app.debugDescription)
        let next = element("playback.next-up.play", in: app)
        XCTAssertFalse(next.exists, "Credits keep the offer before the final Next Up window.")
        if refusesStop {
            remote.press(.playPause)
            let paused = try await introReceipt(at: address) {
                $0.transport.contains { $0.kind == "progress" && $0.session == session && $0.paused == true }
            }
            let position = try XCTUnwrap(paused.transport.last { $0.kind == "progress" && $0.paused == true }?.ticks)
            XCTAssertLessThan(position, stock.runtime - 40_000_000)
            remote.press(.select)
            let finishing = try await introReceipt(at: address, timeout: .seconds(3)) {
                $0.transport.contains { $0.kind == "stop-request" && $0.session == session }
            }
            XCTAssertEqual(finishing.transport.first { $0.kind == "stop-request" }?.ticks, stock.runtime,
                           "Selecting terminal Credits must deliberately finish the paused original.")
        }

        let deadline = ContinuousClock.now + .seconds(15)
        while !next.exists, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(60))
        }
        XCTAssertTrue(next.exists, app.debugDescription)
        XCTAssertTrue(next.hasFocus, app.debugDescription)
        XCTAssertTrue(next.label.contains("Evening Watch"), next.label)
        XCTAssertFalse(skip.exists, "Next Up takes priority when the ending Credits remain active.")
        let before = try await introReceipt(at: address)
        XCTAssertFalse(before.transport.contains { $0.kind == "stop" || $0.item == successor })
        if !refusesStop {
            XCTAssertFalse(before.transport.contains { $0.kind == "stop-request" },
                           "Next Up must own Select in the terminal Credits before the original finishes.")
        }
        remote.press(.select)

        let waiting = try await introReceipt(at: address) {
            $0.transport.contains { $0.kind == "stop-request" }
        }
        let pending = waiting.transport.filter { $0.kind == "stop-request" }
        XCTAssertEqual(pending.map(\.item), [stock.episode])
        XCTAssertEqual(pending.map(\.session), [session])
        XCTAssertEqual(pending.map(\.source), [stock.source])
        XCTAssertEqual(pending.first?.ticks, stock.runtime)
        XCTAssertFalse(waiting.transport.contains { $0.item == successor })
        try await Task.sleep(for: .milliseconds(350))
        let stillHeld = try await introReceipt(at: address)
        XCTAssertFalse(stillHeld.transport.contains { $0.item == successor })

        var release = URLRequest(url: address.appending(path: "fixture/release-marker-stop"))
        release.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: release)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)

        if refusesStop {
            XCTAssertTrue(app.alerts["Playback Unavailable"].waitForExistence(timeout: 8), app.debugDescription)
            let refused = try await introReceipt(at: address) {
                $0.transport.contains { $0.kind == "stop" && $0.session == session }
            }
            let stop = try XCTUnwrap(refused.transport.first { $0.kind == "stop" && $0.session == session })
            XCTAssertTrue((400..<500).contains(try XCTUnwrap(stop.status)))
            XCTAssertFalse(refused.transport.contains { $0.item == successor })
            return
        }

        let opened = try await introReceipt(at: address) {
            $0.transport.contains { $0.kind == "start" && $0.item == successor }
        }
        let transitions = opened.transport.filter { ["stop", "negotiate", "start"].contains($0.kind) }
        XCTAssertEqual(transitions.map(\.item), [stock.episode, stock.episode, stock.episode, successor, successor])
        let accepted = try XCTUnwrap(transitions.first { $0.kind == "stop" })
        XCTAssertEqual(accepted.status, 204)
        XCTAssertEqual(accepted.session, session)
        let started = try XCTUnwrap(transitions.last)
        XCTAssertEqual(started.source, successorSource)
        XCTAssertEqual(started.ticks, 0)
        XCTAssertNotEqual(started.session, session)
        XCTAssertEqual(started.method, "DirectPlay")
        XCTAssertTrue(opened.transport.contains { $0.kind == "media" && $0.item == successor && $0.source == successorSource })
    }

    func testStockJellyfinNextUpDefaultCountdownKeepsItsDeadlineWhilePausedOnAppleTV() async throws {
        let (address, stock) = try await stockIntro(scenario: "early-style-default")
        let app = launchStockNextUp(timeout: 24, autoplay: true)
        defer { app.terminate() }
        let session = try await openStockIntro(stock, at: address, in: app)
        let next = expectStockEarlyNextUp(stock, in: app)
        XCTAssertTrue(element("playback.next-up.episode-number", in: app).exists)
        let sampledAt = ContinuousClock.now
        let initial = try XCTUnwrap(stockNextUpTimerSeconds(in: app), "Both shows the remaining time on the existing offer.")
        XCTAssertGreaterThanOrEqual(initial, 6)
        XCTAssertLessThanOrEqual(initial, 24)
        XCTAssertNotNil(stockNextUpProgress(in: next), "Both includes progress on Play Next.")
        try addStockNextUpScreenshot(in: app, name: "Default Both Next Up")
        remote.press(.playPause)
        let paused = try await introReceipt(at: address) {
            $0.transport.contains { $0.kind == "progress" && $0.session == session && $0.paused == true }
        }
        XCTAssertTrue(paused.transport.contains {
            $0.kind == "progress" && $0.session == session && $0.source == stock.source && $0.paused == true
                && ($0.ticks ?? 0) >= stock.edlStart && ($0.ticks ?? 0) < stock.introEnd
        })
        for _ in 0..<30 where (stockNextUpTimerSeconds(in: app) ?? initial) >= initial {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertLessThan(try XCTUnwrap(stockNextUpTimerSeconds(in: app)), initial, "Next Up follows the offer's deadline even while video is paused.")
        XCTAssertTrue(hasRemoteFocus(next, in: app), app.debugDescription)
        let cutEnd = try XCTUnwrap(stock.countdownCutEnd)
        let beforeCut = try XCTUnwrap(stockNextUpTimerSeconds(in: app))
        remote.press(.playPause)
        let crossed = try await introReceipt(at: address, timeout: .seconds(18)) {
            $0.transport.dropFirst(paused.transport.count).contains {
                $0.kind == "progress" && $0.session == session && $0.source == stock.source && $0.ticks == cutEnd
            }
        }
        XCTAssertTrue(crossed.transport.dropFirst(paused.transport.count).contains {
            $0.kind == "progress" && $0.session == session && $0.source == stock.source && $0.ticks == cutEnd
        }, "The original must cross the genuine mid-Credits EDL cut during the same card's active deadline.")
        XCTAssertLessThan(try XCTUnwrap(stockNextUpTimerSeconds(in: app)), beforeCut)
        XCTAssertTrue(hasRemoteFocus(next, in: app), app.debugDescription)
        XCTAssertFalse(crossed.transport.contains { $0.kind.hasPrefix("stop") || $0.item == stock.next })
        let held = try await holdStockNextUp(stock, session: session, at: address)
        let elapsed = sampledAt.duration(to: .now)
        XCTAssertGreaterThanOrEqual(elapsed, .seconds(initial - 2))
        XCTAssertLessThanOrEqual(elapsed, .seconds(initial + 2))
        try await settleStockNextUp(stock, session: session, at: address, in: app, held: held)
    }

    func testStockJellyfinNextUpUsesTheSavedTimerInMinimalViewAndRefusesStopOnAppleTV() async throws {
        let (address, stock) = try await stockIntro(scenario: "early-style-timer")
        let settingsApp = launchStockNextUp(timeout: 24, display: "minimal", markerActions: "intro:doNothing,outro:doNothing")
        defer { settingsApp.terminate() }
        openStockPlaybackSetting("Skip Segments", result: "skip-segments", in: settingsApp)
        let setting = element("playback.marker-settings.countdown", in: settingsApp)
        XCTAssertTrue(setting.waitForExistence(timeout: 8), "The style remains available when only Next Up uses it.")
        selectCaptionControl(setting, in: settingsApp)
        let timerChoice = element("playback.marker-settings.countdown.timer", in: settingsApp)
        XCTAssertTrue(timerChoice.waitForExistence(timeout: 8), settingsApp.debugDescription)
        for move in [XCUIRemote.Button.up, .up, .up, .down, .down, .down]
        where !hasRemoteFocus(timerChoice, in: settingsApp) { remote.press(move) }
        XCTAssertTrue(hasRemoteFocus(timerChoice, in: settingsApp), settingsApp.debugDescription)
        remote.press(.select)
        XCTAssertTrue(timerChoice.isSelected, settingsApp.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(setting.waitForExistence(timeout: 6), settingsApp.debugDescription)
        XCTAssertEqual(setting.value as? String, "Timer")
        settingsApp.terminate()
        let app = launchStockNextUp(timeout: 24, display: "minimal")
        defer { app.terminate() }
        let session = try await openStockIntro(stock, at: address, in: app)
        let next = expectStockEarlyNextUp(stock, in: app)
        XCTAssertFalse(element("playback.next-up.episode-number", in: app).exists)
        XCTAssertNotNil(stockNextUpTimerSeconds(in: app))
        XCTAssertNil(stockNextUpProgress(in: next))
        XCTAssertTrue(hasRemoteFocus(next, in: app), app.debugDescription)
        try addStockNextUpScreenshot(in: app, name: "Saved Timer in Minimal Next Up")
        remote.press(.select)
        let held = try await holdStockNextUp(stock, session: session, at: address)
        try await settleStockNextUp(stock, session: session, at: address, in: app, held: held, refusesStop: true)
    }

    func testStockJellyfinNextUpProgressOnlyCanBeDismissedOnAppleTV() async throws {
        let (address, stock) = try await stockIntro(scenario: "early-style-progress")
        let app = launchStockNextUp(timeout: 12, style: "progressBar")
        defer { app.terminate() }
        let session = try await openStockIntro(stock, at: address, in: app)
        let next = expectStockEarlyNextUp(stock, in: app)
        XCTAssertFalse(element("playback.next-up.countdown", in: app).exists)
        let initial = try XCTUnwrap(stockNextUpProgress(in: next))
        for _ in 0..<30 where (stockNextUpProgress(in: next) ?? initial) >= initial {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertLessThan(try XCTUnwrap(stockNextUpProgress(in: next)), initial)
        XCTAssertTrue(hasRemoteFocus(next, in: app), app.debugDescription)
        try addStockNextUpScreenshot(in: app, name: "Progress Only Next Up")
        remote.press(.menu)
        XCTAssertTrue(next.waitForNonExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(element("playback-screen", in: app).exists)
        remote.press(.playPause)
        let paused = try await introReceipt(at: address) {
            $0.transport.contains { $0.kind == "progress" && $0.session == session && $0.paused == true }
        }
        XCTAssertTrue(paused.transport.contains { $0.kind == "progress" && $0.session == session && $0.paused == true })
        try await Task.sleep(for: .seconds(12))
        let dismissed = try await introReceipt(at: address)
        XCTAssertFalse(dismissed.transport.contains { $0.kind.hasPrefix("stop") || $0.item == stock.next })
        XCTAssertFalse(next.exists)
        remote.press(.playPause)
        let resumed = try await introReceipt(at: address) {
            $0.transport.dropFirst(dismissed.transport.count).contains {
                $0.kind == "progress" && $0.session == session && $0.source == stock.source && $0.paused == false
            }
        }
        XCTAssertTrue(resumed.transport.dropFirst(dismissed.transport.count).contains {
            $0.kind == "progress" && $0.session == session && $0.source == stock.source && $0.paused == false
        })
        try await exitStockIntro(stock, session: session, at: address, in: app, before: stock.introEnd)
    }

    func testStockJellyfinNextUpStyleNoneLeavesAutoplayTimingOnAppleTV() async throws {
        let (address, stock) = try await stockIntro(scenario: "early-style-none")
        let app = launchStockNextUp(timeout: 10, autoplay: true, style: "none")
        defer { app.terminate() }
        let session = try await openStockIntro(stock, at: address, in: app)
        let next = expectStockEarlyNextUp(stock, in: app)
        XCTAssertFalse(element("playback.next-up.countdown", in: app).exists)
        XCTAssertNil(stockNextUpProgress(in: next))
        try addStockNextUpScreenshot(in: app, name: "Next Up with Style None")
        let held = try await holdStockNextUp(stock, session: session, at: address)
        try await settleStockNextUp(stock, session: session, at: address, in: app, held: held)
    }

    func testStockJellyfinNextUpTimeoutOffKeepsTheManualCardOnAppleTV() async throws {
        let (address, stock) = try await stockIntro(scenario: "early-style-off")
        let app = launchStockNextUp(timeout: 0, autoplay: true, style: "both")
        defer { app.terminate() }
        let session = try await openStockIntro(stock, at: address, in: app)
        let next = expectStockEarlyNextUp(stock, in: app)
        XCTAssertFalse(element("playback.next-up.countdown", in: app).exists)
        XCTAssertNil(stockNextUpProgress(in: next))
        remote.press(.playPause)
        let paused = try await introReceipt(at: address) {
            $0.transport.contains { $0.kind == "progress" && $0.session == session && $0.paused == true }
        }
        XCTAssertTrue(paused.transport.contains { $0.kind == "progress" && $0.session == session && $0.paused == true })
        try await Task.sleep(for: .seconds(8))
        XCTAssertTrue(hasRemoteFocus(next, in: app), app.debugDescription)
        XCTAssertFalse(element("playback.next-up.countdown", in: app).exists)
        let unchanged = try await introReceipt(at: address)
        XCTAssertFalse(unchanged.transport.contains { $0.kind.hasPrefix("stop") || $0.item == stock.next })
        remote.press(.select)
        let held = try await holdStockNextUp(stock, session: session, at: address)
        try await settleStockNextUp(stock, session: session, at: address, in: app, held: held)
    }

    func testStockJellyfinNextUpDisabledLeavesTheCreditsOfferOnAppleTV() async throws {
        let (address, stock) = try await stockIntro(scenario: "early-style-disabled")
        let app = launchStockNextUp(timeout: 10, style: "both", display: "disabled")
        defer { app.terminate() }
        let session = try await openStockIntro(stock, at: address, in: app)
        let credits = stockMarkerOffer(stock, in: app)
        XCTAssertTrue(credits.wait(for: \.hasFocus, toEqual: true, timeout: 5), app.debugDescription)
        XCTAssertNotNil(stockTimerSeconds(in: credits))
        XCTAssertFalse(element("playback.next-up.play", in: app).exists)
        XCTAssertFalse(element("playback.next-up.countdown", in: app).exists)
        remote.press(.menu)
        XCTAssertTrue(credits.waitForNonExistence(timeout: 5), app.debugDescription)
        try await exitStockIntro(stock, session: session, at: address, in: app, before: stock.introEnd)
    }

    private func launchStockNextUp(timeout: Int, autoplay: Bool = false, style: String? = nil,
                                   display: String = "extended", markerActions: String = "intro:askToSkip,outro:askToSkip") -> XCUIApplication {
        var preferences = ["-replace_skip_outro_with_next_up", "YES", "-playback.nextUpTimeout", String(timeout * 1000),
                           "-autoplayNextEpisode", autoplay ? "YES" : "NO", "-playback.nextUpDisplay", display]
        if let style { preferences += ["-playback.mediaSegmentCountdown", style] }
        return launchStockIntro(preferences: preferences, markerActions: markerActions)
    }

    private func stockNextUpTimerSeconds(in app: XCUIApplication) -> Int? {
        let label = element("playback.next-up.countdown", in: app)
        guard label.exists, label.label.hasPrefix("Ends in "), let seconds = label.label.split(separator: ":").last else { return nil }
        return Int(seconds)
    }

    private func stockNextUpProgress(in next: XCUIElement) -> Int? {
        guard let value = next.value as? String, value.hasSuffix("%") else { return nil }
        return Int(value.dropLast())
    }

    private func addStockNextUpScreenshot(in app: XCUIApplication, name: String) throws {
        let screenshot = app.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let image = try XCTUnwrap(screenshot.image.cgImage)
        let recognition = VNRecognizeTextRequest()
        recognition.recognitionLanguages = ["en-US"]
        recognition.regionOfInterest = CGRect(x: 0.62, y: 0, width: 0.38, height: 0.53)
        try VNImageRequestHandler(cgImage: image).perform([recognition])
        let text = (recognition.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
        XCTAssertTrue(text.contains("Evening Watch"), "The full episode name should be readable on the Next Up card. Found: \(text)")
    }

    private func holdStockNextUp(_ stock: StockIntro, session: String, at address: URL) async throws -> IntroReceipt {
        let held = try await introReceipt(at: address, timeout: .seconds(15)) {
            $0.transport.contains { $0.kind == "stop-request" }
        }
        let request = try XCTUnwrap(held.transport.first { $0.kind == "stop-request" })
        XCTAssertEqual(request.item, stock.episode)
        XCTAssertEqual(request.session, session)
        XCTAssertEqual(request.source, stock.source)
        XCTAssertEqual(request.ticks, stock.runtime)
        XCTAssertEqual(held.transport.filter { $0.kind == "stop-request" }.count, 1)
        XCTAssertFalse(held.transport.contains { $0.kind == "stop" || $0.item == stock.next })
        return held
    }

    private func settleStockNextUp(_ stock: StockIntro, session: String, at address: URL, in app: XCUIApplication,
                                   held: IntroReceipt, refusesStop: Bool = false) async throws {
        let successor = try XCTUnwrap(stock.next)
        try await Task.sleep(for: .milliseconds(350))
        let waiting = try await introReceipt(at: address)
        XCTAssertFalse(waiting.transport.dropFirst(held.transport.count).contains { $0.item == successor || $0.kind == "stop" })
        var release = URLRequest(url: address.appending(path: "fixture/release-marker-stop"))
        release.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: release)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        if refusesStop {
            XCTAssertTrue(app.alerts["Playback Unavailable"].waitForExistence(timeout: 8), app.debugDescription)
            let refused = try await introReceipt(at: address) { $0.transport.contains { $0.kind == "stop" } }
            XCTAssertEqual(refused.transport.first { $0.kind == "stop" }?.status, 401)
            XCTAssertFalse(refused.transport.contains { $0.item == successor })
            return
        }
        let accepted = try await introReceipt(at: address) {
            $0.transport.contains { $0.kind == "start" && $0.item == successor }
        }
        let transitions = accepted.transport.filter { ["negotiate", "start", "stop"].contains($0.kind) }
        XCTAssertEqual(transitions.map(\.kind), ["negotiate", "start", "stop", "negotiate", "start"])
        XCTAssertEqual(transitions.map(\.item), [stock.episode, stock.episode, stock.episode, successor, successor])
        let originalStop = try XCTUnwrap(transitions.first { $0.kind == "stop" })
        XCTAssertEqual(originalStop.status, 204)
        XCTAssertEqual(originalStop.session, session)
        XCTAssertEqual(originalStop.source, stock.source)
        let opened = try XCTUnwrap(transitions.last)
        XCTAssertNotEqual(opened.session, session)
        XCTAssertEqual(opened.source, stock.nextSource)
        XCTAssertEqual(opened.ticks, 0)
    }

    func testStockJellyfinEarlyNextUpWaitsForAcceptedStopOnAppleTV() async throws {
        try await verifyStockEarlyNextUp(refusesStop: false)
    }

    func testStockJellyfinEarlyNextUpWaitsForRefusedStopOnAppleTV() async throws {
        try await verifyStockEarlyNextUp(refusesStop: true)
    }

    private func verifyStockEarlyNextUp(refusesStop: Bool) async throws {
        let (address, stock) = try await stockIntro(scenario: refusesStop ? "early-refuse" : "early-next")
        let successor = try XCTUnwrap(stock.next)
        let source = try XCTUnwrap(stock.nextSource)
        let app = launchStockIntro(preferences: ["-replace_skip_outro_with_next_up", "YES"])
        defer { app.terminate() }
        let session = try await openStockIntro(stock, at: address, in: app)
        let next = expectStockEarlyNextUp(stock, in: app)
        remote.press(.playPause)
        let paused = try await introReceipt(at: address, timeout: .seconds(6)) {
            $0.transport.contains { $0.kind == "progress" && $0.session == session && $0.paused == true }
        }
        let pause = try XCTUnwrap(paused.transport.last {
            $0.kind == "progress" && $0.session == session && $0.paused == true
        })
        let position = try XCTUnwrap(pause.ticks)
        XCTAssertEqual(pause.source, stock.source)
        XCTAssertGreaterThanOrEqual(position, stock.edlStart)
        XCTAssertLessThan(position, stock.introEnd)
        XCTAssertFalse(paused.transport.contains { $0.kind == "watched" || $0.kind.hasPrefix("stop") || $0.item == successor })
        XCTAssertTrue(hasRemoteFocus(next, in: app), app.debugDescription)
        remote.press(.select)
        let waiting = try await introReceipt(at: address) {
            $0.transport.contains { $0.kind == "stop-request" }
        }
        let pending = waiting.transport.filter { $0.kind == "stop-request" }
        XCTAssertEqual(pending.map(\.item), [stock.episode])
        XCTAssertEqual(pending.map(\.session), [session])
        XCTAssertEqual(pending.map(\.source), [stock.source])
        XCTAssertEqual(pending.first?.ticks, stock.runtime, "Deliberate Next Up records the original as finished.")
        try await Task.sleep(for: .milliseconds(350))
        let held = try await introReceipt(at: address)
        XCTAssertFalse(held.transport.contains { $0.kind == "watched" || $0.kind == "stop" || $0.item == successor })

        var release = URLRequest(url: address.appending(path: "fixture/release-marker-stop"))
        release.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: release)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        if refusesStop {
            XCTAssertTrue(app.alerts["Playback Unavailable"].waitForExistence(timeout: 8), app.debugDescription)
            let refused = try await introReceipt(at: address) {
                $0.transport.contains { $0.kind == "stop" && $0.session == session }
            }
            XCTAssertEqual(refused.transport.first { $0.kind == "stop" }?.status, 401)
            XCTAssertFalse(refused.transport.contains { $0.item == successor })
            return
        }
        let opened = try await introReceipt(at: address) {
            $0.transport.contains { $0.kind == "start" && $0.item == successor }
        }
        let transitions = opened.transport.filter { ["stop", "negotiate", "start"].contains($0.kind) }
        XCTAssertEqual(transitions.map(\.kind), ["negotiate", "start", "stop", "negotiate", "start"])
        XCTAssertEqual(transitions.map(\.item), [stock.episode, stock.episode, stock.episode, successor, successor])
        XCTAssertEqual(transitions.first { $0.kind == "stop" }?.status, 204)
        let started = try XCTUnwrap(transitions.last)
        XCTAssertEqual(started.source, source)
        XCTAssertEqual(started.ticks, 0)
        XCTAssertNotEqual(started.session, session)
        XCTAssertEqual(started.method, "DirectPlay")
        XCTAssertTrue(opened.transport.contains { $0.kind == "media" && $0.item == successor && $0.source == source })
    }

    func testStockJellyfinEarlyNextUpBackKeepsTheOriginalSourceOnAppleTV() async throws {
        let (address, stock) = try await stockIntro(scenario: "early-back")
        let successor = try XCTUnwrap(stock.next)
        let app = launchStockIntro(preferences: ["-replace_skip_outro_with_next_up", "YES"])
        defer { app.terminate() }
        let session = try await openStockIntro(stock, at: address, in: app)
        let next = expectStockEarlyNextUp(stock, in: app)
        remote.press(.menu)
        XCTAssertTrue(next.wait(for: \.exists, toEqual: false, timeout: 4), app.debugDescription)
        XCTAssertFalse(stockMarkerOffer(stock, in: app).exists)
        let dismissed = try await introReceipt(at: address)
        XCTAssertFalse(dismissed.transport.contains { $0.kind.hasPrefix("stop") || $0.item == successor })
        remote.press(.playPause)
        let paused = try await introReceipt(at: address, timeout: .seconds(6)) {
            $0.transport.dropFirst(dismissed.transport.count).contains {
                $0.kind == "progress" && $0.session == session && $0.paused == true
            }
        }
        let pause = try XCTUnwrap(paused.transport.dropFirst(dismissed.transport.count).last {
            $0.kind == "progress" && $0.session == session && $0.paused == true
        })
        XCTAssertEqual(pause.source, stock.source)
        let timeAtPause = try XCTUnwrap(pause.ticks)
        XCTAssertGreaterThanOrEqual(timeAtPause, stock.edlStart)
        XCTAssertLessThan(timeAtPause, stock.edlStart + 150_000_000)
        remote.press(.playPause)
        let resumed = try await introReceipt(at: address, timeout: .seconds(6)) {
            $0.transport.dropFirst(paused.transport.count).contains {
                $0.kind == "progress" && $0.session == session && $0.source == stock.source && $0.paused == false
            }
        }
        XCTAssertTrue(resumed.transport.dropFirst(paused.transport.count).contains {
            $0.kind == "progress" && $0.session == session && $0.paused == false
                && ($0.ticks ?? stock.introEnd) < stock.introEnd
        }, app.debugDescription)
        XCTAssertFalse(next.exists)
        XCTAssertFalse(stockMarkerOffer(stock, in: app).exists)
        try await exitStockIntro(stock, session: session, at: address, in: app, before: stock.introEnd)
    }

    func testStockJellyfinCreditsRemainWhenEarlyNextUpHasNoSuccessorOnAppleTV() async throws {
        let (address, stock) = try await stockIntro(scenario: "early-no-next")
        XCTAssertNil(stock.next)
        let app = launchStockIntro(preferences: ["-replace_skip_outro_with_next_up", "YES"])
        defer { app.terminate() }
        let session = try await openStockIntro(stock, at: address, in: app)
        XCTAssertTrue(stockMarkerOffer(stock, in: app).waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(element("playback.next-up.play", in: app).exists)
        try await exitStockIntro(stock, session: session, at: address, in: app, before: stock.introEnd)
    }

    func testStockJellyfinEarlyNextUpPersistsThroughAppleTVSettings() async throws {
        let (address, stock) = try await stockIntro(scenario: "early-settings")
        let app = launchStockIntro()
        defer { app.terminate() }
        openStockEarlyNextUpSettings(in: app)
        let toggle = element("settings.playback.replaceCreditsWithNextUp", in: app)
        XCTAssertTrue(toggle.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(toggle.value as? String, "0")
        selectCaptionControl(toggle, in: app)
        XCTAssertEqual(toggle.value as? String, "1")
        app.terminate()
        app.launch()
        _ = try await openStockIntro(stock, at: address, in: app)
        _ = expectStockEarlyNextUp(stock, in: app)
        app.terminate()
        app.launch()
        openStockEarlyNextUpSettings(in: app)
        XCTAssertEqual(toggle.value as? String, "1")
        selectCaptionControl(toggle, in: app)
        XCTAssertEqual(toggle.value as? String, "0")
    }

    private func openStockEarlyNextUpSettings(in app: XCUIApplication) {
        openStockPlaybackSetting("Replace Skip Credits", result: "replace-credits-with-next-up", in: app)
    }

    private func openStockPlaybackSetting(_ query: String, result: String, in app: XCUIApplication) {
        let home = element("Home", in: app)
        let settings = element("Settings", in: app)
        for _ in 0..<5 where !home.hasFocus { remote.press(.up) }
        XCTAssertTrue(home.hasFocus, app.debugDescription)
        focus(settings, in: app, direction: .right)
        if !app.navigationBars["Settings"].exists { remote.press(.select) }
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.down)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        search.typeText(query)
        selectCaptionControl(element("settings.search.result." + result, in: app), in: app)
    }

    private func expectStockEarlyNextUp(_ stock: StockIntro, in app: XCUIApplication) -> XCUIElement {
        let next = element("playback.next-up.play", in: app)
        XCTAssertTrue(next.waitForExistence(timeout: 5), "Next Up should replace this early Outro offer.")
        XCTAssertTrue(next.wait(for: \.hasFocus, toEqual: true, timeout: 4) || hasRemoteFocus(next, in: app), app.debugDescription)
        XCTAssertTrue(next.label.contains("Evening Watch"), next.label)
        XCTAssertFalse(stockMarkerOffer(stock, in: app).exists)
        return next
    }

    // AppleTvPlaybackPromptController marks the current title even when an Outro lands below the server threshold.
    func testStockJellyfinExplicitCreditsMarkOnlyTheCurrentViewerEpisodeWatchedOnAppleTV() async throws {
        try await verifyStockCreditsWatched(scenario: "watched-activate")
    }

    func testStockJellyfinCreditsBackLeavesBothViewersUnwatchedOnAppleTV() async throws {
        try await verifyStockCreditsWatched(scenario: "watched-cancel")
    }

    func testStockJellyfinRefusedWatchedUpdateDoesNotBlockExplicitCreditsSeekOnAppleTV() async throws {
        try await verifyStockCreditsWatched(scenario: "watched-refuse")
    }

    private func verifyStockCreditsWatched(scenario: String) async throws {
        let activatesCredits = scenario != "watched-cancel"
        let refusesWatched = scenario == "watched-refuse"
        let expectsWatched = activatesCredits && !refusesWatched
        let (address, stock) = try await stockIntro(scenario: scenario)
        let viewer = try XCTUnwrap(stock.watchedViewer)
        let successor = try XCTUnwrap(stock.next)
        let threshold = stock.runtime * (try XCTUnwrap(stock.watchedThreshold)) / 100
        XCTAssertLessThan(stock.introEnd, threshold)
        let initial = try await stockCreditsWatchedState(at: address)
        XCTAssertEqual(initial, CreditsWatchedState(current: false, successor: false, otherViewerCurrent: false))
        let app = launchStockIntro()
        defer { app.terminate() }
        let session = try await openStockIntro(stock, at: address, in: app)
        let skip = stockMarkerOffer(stock, in: app)
        XCTAssertTrue(skip.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(element("playback.next-up.play", in: app).exists)
        remote.press(.playPause)
        let paused = try await introReceipt(at: address) {
            $0.transport.contains { $0.kind == "progress" && $0.session == session && $0.paused == true }
        }
        let pause = try XCTUnwrap(paused.transport.last { $0.kind == "progress" && $0.session == session && $0.paused == true })
        let pausedAt = try XCTUnwrap(pause.ticks)
        XCTAssertGreaterThanOrEqual(pausedAt, stock.edlStart)
        XCTAssertLessThan(pausedAt, stock.introEnd)
        XCTAssertFalse(paused.transport.contains { $0.kind == "watched" })

        remote.press(activatesCredits ? .select : .menu)
        XCTAssertTrue(skip.waitForNonExistence(timeout: 5), app.debugDescription)
        if activatesCredits {
            let sought = try await introReceipt(at: address) {
                $0.transport.contains { $0.kind == "progress" && $0.session == session && $0.ticks == stock.introEnd && $0.paused == true }
                    && $0.transport.contains { $0.kind == (refusesWatched ? "watched-request" : "watched") }
            }
            let seek = try XCTUnwrap(sought.transport.dropFirst(paused.transport.count).first {
                $0.kind == "progress" && $0.session == session && $0.ticks == stock.introEnd
            })
            XCTAssertEqual(seek.source, stock.source)
            XCTAssertEqual(seek.paused, true)
            XCTAssertFalse(sought.transport.contains { $0.kind == "stop" || $0.item == successor })
            let whilePaused = try await stockCreditsWatchedState(at: address)
            XCTAssertEqual(whilePaused, CreditsWatchedState(current: expectsWatched, successor: false, otherViewerCurrent: false))
            if refusesWatched {
                let pending = sought.transport.filter { $0.kind == "watched-request" }
                XCTAssertEqual(pending.map(\.item), [stock.episode])
                XCTAssertEqual(pending.compactMap(\.viewer), [viewer])
                XCTAssertFalse(sought.transport.contains { $0.kind == "watched" })
                var release = URLRequest(url: address.appending(path: "fixture/release-credits-watched"))
                release.httpMethod = "POST"
                let (_, response) = try await URLSession.shared.data(for: release)
                XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
                let refused = try await introReceipt(at: address) { $0.transport.contains { $0.kind == "watched" } }
                XCTAssertEqual(refused.transport.first { $0.kind == "watched" }?.status, 401)
            }
        } else {
            XCTAssertTrue(element("playback-screen", in: app).exists)
            let dismissed = try await introReceipt(at: address)
            XCTAssertFalse(dismissed.transport.contains { $0.kind == "watched" || $0.kind == "stop" || $0.item == successor })
        }
        try await exitStockIntro(stock, session: session, at: address, in: app, before: activatesCredits ? threshold : stock.introEnd)
        let final = try await introReceipt(at: address)
        let acceptedStop = try XCTUnwrap(final.transport.first { $0.kind == "stop" && $0.session == session })
        XCTAssertEqual(acceptedStop.ticks, activatesCredits ? stock.introEnd : pausedAt)
        XCTAssertEqual(acceptedStop.source, stock.source)
        XCTAssertEqual(final.transport.filter { $0.kind == "start" }.map(\.session), [session])
        XCTAssertFalse(final.transport.contains { $0.item == successor })
        let mutations = final.transport.filter { $0.kind == "watched" }
        XCTAssertEqual(mutations.map(\.item), activatesCredits ? [stock.episode] : [])
        XCTAssertEqual(mutations.compactMap(\.viewer), activatesCredits ? [viewer] : [])
        XCTAssertEqual(mutations.compactMap(\.verb), activatesCredits ? ["POST"] : [])
        if expectsWatched { XCTAssertTrue((200..<300).contains(try XCTUnwrap(mutations.first?.status))) }
        let readback = try await stockCreditsWatchedState(at: address)
        XCTAssertEqual(readback, CreditsWatchedState(current: expectsWatched, successor: false, otherViewerCurrent: false))
    }

    func testStockJellyfinAutomaticCreditsMarkOnlyTheExactEpisodeWatchedOnAppleTV() async throws {
        try await verifyStockAutomaticCredits(scenario: "watched-auto")
    }

    func testStockJellyfinAutomaticCreditsSeekWhileWatchedUpdateIsHeldOnAppleTV() async throws {
        try await verifyStockAutomaticCredits(scenario: "watched-auto-refuse")
    }

    func testStockJellyfinDisabledCreditsLeaveTheOriginalUnplayedOnAppleTV() async throws {
        try await verifyStockAutomaticCredits(scenario: "watched-auto-off")
    }

    func testStockJellyfinDelayedAutomaticCreditsCannotMarkOrSeekAnotherEpisodeOnAppleTV() async throws {
        let (address, stock) = try await stockIntro(scenario: "watched-auto-stale")
        let successor = try XCTUnwrap(stock.next)
        let successorSource = try XCTUnwrap(stock.nextSource)
        let app = launchStockIntro(markerActions: "intro:askToSkip,outro:skip")
        defer { app.terminate() }
        let session = try await openStockIntro(stock, at: address, in: app, waitsForSegments: false)
        let held = try await introReceipt(at: address) {
            $0.transport.contains { $0.kind == "segments-held" && $0.item == stock.episode }
        }
        XCTAssertTrue(held.transport.contains { $0.kind == "segments-held" && $0.item == stock.episode })
        XCTAssertFalse(held.transport.contains { $0.kind == "segments" || $0.kind == "watched" })
        remote.press(.playPause)
        focusTransportEpisodes(in: app)
        remote.press(.select)
        let next = element("playback.episodes.item." + successor, in: app)
        selectCaptionControl(next, in: app)
        let switched = try await introReceipt(at: address) {
            $0.transport.contains { $0.kind == "start" && $0.item == successor }
        }
        let oldStop = try XCTUnwrap(switched.transport.first { $0.kind == "stop" && $0.session == session })
        XCTAssertEqual(oldStop.source, stock.source)
        XCTAssertEqual(oldStop.status, 204)
        XCTAssertLessThan(try XCTUnwrap(oldStop.ticks), stock.introEnd)
        let started = try XCTUnwrap(switched.transport.first { $0.kind == "start" && $0.item == successor })
        XCTAssertEqual(started.source, successorSource)
        XCTAssertEqual(started.ticks, 0)
        XCTAssertNotEqual(started.session, session)
        XCTAssertFalse(switched.transport.contains { $0.kind == "segments" && $0.item == stock.episode })

        var release = URLRequest(url: address.appending(path: "fixture/release-auto-marker"))
        release.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: release)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        let settled = try await introReceipt(at: address) {
            $0.transport.contains { $0.kind == "segments" && $0.item == stock.episode && $0.status == 200 }
                && $0.transport.contains { $0.kind == "progress" && $0.session == started.session && ($0.ticks ?? 0) > 0 }
        }
        XCTAssertTrue(settled.transport.contains { $0.kind == "segments" && $0.item == stock.episode && $0.status == 200 })
        let nextProgress = try XCTUnwrap(settled.transport.last { $0.kind == "progress" && $0.session == started.session })
        XCTAssertEqual(nextProgress.source, successorSource)
        XCTAssertLessThan(try XCTUnwrap(nextProgress.ticks), stock.introEnd)
        XCTAssertFalse(settled.transport.contains { $0.kind == "watched" || ($0.session == session && $0.ticks == stock.introEnd) })
        let readback = try await stockCreditsWatchedState(at: address)
        XCTAssertEqual(readback, CreditsWatchedState(current: false, successor: false, otherViewerCurrent: false))
    }

    private func verifyStockAutomaticCredits(scenario: String) async throws {
        let automatic = scenario != "watched-auto-off"
        let refusesWatched = scenario == "watched-auto-refuse"
        let expectsWatched = automatic && !refusesWatched
        let (address, stock) = try await stockIntro(scenario: scenario)
        let viewer = try XCTUnwrap(stock.watchedViewer)
        let successor = try XCTUnwrap(stock.next)
        let threshold = stock.runtime * (try XCTUnwrap(stock.watchedThreshold)) / 100
        XCTAssertLessThan(stock.introEnd, threshold)
        let initial = try await stockCreditsWatchedState(at: address)
        XCTAssertEqual(initial, CreditsWatchedState(current: false, successor: false, otherViewerCurrent: false))

        let markerAction = automatic ? "skip" : "doNothing"
        let app = launchStockIntro(markerActions: "intro:askToSkip,outro:\(markerAction)")
        defer { app.terminate() }
        let session = try await openStockIntro(stock, at: address, in: app)
        let transport = try await introReceipt(at: address) { receipt in
            let progress = receipt.transport.contains {
                $0.kind == "progress" && $0.session == session && $0.source == stock.source && $0.paused == false
                    && (automatic ? $0.ticks == stock.introEnd : ($0.ticks ?? 0) > stock.edlStart + 10_000_000)
            }
            let watchedKind = refusesWatched ? "watched-request" : "watched"
            return progress && (!automatic || receipt.transport.contains { $0.kind == watchedKind })
        }
        XCTAssertFalse(stockMarkerOffer(stock, in: app).exists)
        XCTAssertFalse(element("playback.next-up.play", in: app).exists)
        if automatic {
            let seek = try XCTUnwrap(transport.transport.first {
                $0.kind == "progress" && $0.session == session && $0.ticks == stock.introEnd
            })
            XCTAssertEqual(seek.status, 204)
            XCTAssertEqual(seek.item, stock.episode)
            XCTAssertEqual(seek.source, stock.source)
            XCTAssertEqual(seek.paused, false)
        }
        XCTAssertFalse(transport.transport.contains { $0.kind == "stop" || $0.item == successor })
        remote.press(.playPause)
        let paused = try await introReceipt(at: address) {
            $0.transport.dropFirst(transport.transport.count).contains {
                $0.kind == "progress" && $0.session == session && $0.paused == true
            }
        }
        let pause = try XCTUnwrap(paused.transport.last { $0.kind == "progress" && $0.session == session && $0.paused == true })
        let pausedAt = try XCTUnwrap(pause.ticks)
        XCTAssertEqual(pause.source, stock.source)
        XCTAssertGreaterThanOrEqual(pausedAt, automatic ? stock.introEnd : stock.edlStart)
        XCTAssertLessThan(pausedAt, automatic ? threshold : stock.introEnd)
        let beforeExit = try await stockCreditsWatchedState(at: address)
        XCTAssertEqual(beforeExit, CreditsWatchedState(current: expectsWatched, successor: false, otherViewerCurrent: false))
        if refusesWatched {
            let pending = paused.transport.filter { $0.kind == "watched-request" }
            XCTAssertEqual(pending.map(\.item), [stock.episode])
            XCTAssertEqual(pending.compactMap(\.viewer), [viewer])
            XCTAssertFalse(paused.transport.contains { $0.kind == "watched" })
            var release = URLRequest(url: address.appending(path: "fixture/release-credits-watched"))
            release.httpMethod = "POST"
            let (_, response) = try await URLSession.shared.data(for: release)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
            let refused = try await introReceipt(at: address) { $0.transport.contains { $0.kind == "watched" } }
            XCTAssertEqual(refused.transport.first { $0.kind == "watched" }?.status, 401)
        }
        try await exitStockIntro(stock, session: session, at: address, in: app, before: automatic ? threshold : stock.introEnd)
        let final = try await introReceipt(at: address)
        let stop = try XCTUnwrap(final.transport.first { $0.kind == "stop" && $0.session == session })
        XCTAssertEqual(stop.source, stock.source)
        XCTAssertEqual(stop.ticks, pausedAt)
        XCTAssertEqual(final.transport.filter { $0.kind == "negotiate" }.map(\.item), [stock.episode])
        XCTAssertEqual(final.transport.filter { $0.kind == "start" }.map(\.session), [session])
        XCTAssertFalse(final.transport.contains { $0.item == successor })
        let mutations = final.transport.filter { $0.kind == "watched" }
        XCTAssertEqual(mutations.map(\.item), automatic ? [stock.episode] : [])
        XCTAssertEqual(mutations.compactMap(\.viewer), automatic ? [viewer] : [])
        XCTAssertEqual(mutations.compactMap(\.verb), automatic ? ["POST"] : [])
        if expectsWatched { XCTAssertTrue((200..<300).contains(try XCTUnwrap(mutations.first?.status))) }
        let readback = try await stockCreditsWatchedState(at: address)
        XCTAssertEqual(readback, CreditsWatchedState(current: expectsWatched, successor: false, otherViewerCurrent: false))
    }

    private func stockCreditsWatchedState(at address: URL) async throws -> CreditsWatchedState {
        let (data, response) = try await URLSession.shared.data(from: address.appending(path: "fixture/credits-watched"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        return try JSONDecoder().decode(CreditsWatchedState.self, from: data)
    }

    private func stockIntro(scenario: String) async throws -> (URL, StockIntro) {
        let address = try fixture("MOONFIN_TV_INTRO_URL")
        if let configured = ProcessInfo.processInfo.environment["MOONFIN_TV_INTRO_CASE"], configured != scenario {
            throw XCTSkip("Use a fresh fixture configured for this stock marker scenario.")
        }
        let (data, response) = try await URLSession.shared.data(from: address.appending(path: "fixture/intro-episode"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let stock = try JSONDecoder().decode(StockIntro.self, from: data)
        XCTAssertTrue(stock.version.hasPrefix("12.4"))
        let credits = ["credits-", "early-", "watched-"].contains { scenario.hasPrefix($0) }
        XCTAssertEqual(stock.markerType, credits ? "Outro" : "Intro")
        XCTAssertLessThan(stock.introStart, stock.edlStart)
        XCTAssertLessThan(stock.edlStart, stock.introEnd)
        return (address, stock)
    }

    private func launchStockIntro(preferences: [String] = [],
                                  markerActions: String = "intro:askToSkip,outro:askToSkip") -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-alwaysAuthenticateSavedProfiles", "NO",
                               "-resumePlayback", "YES", "-applyEDL", "YES",
                               "-siloMediaSegmentActions", markerActions,
                               "-autoplayNextEpisode", "NO", "-playback.nextUpDisplay", "extended",
                               "-playback.nextUpTimeout", "0"] + preferences
        app.launch()
        return app
    }

    private func openStockIntro(_ stock: StockIntro, at address: URL, in app: XCUIApplication,
                                waitsForSegments: Bool = true) async throws -> String {
        let featured = element("catalog.featured", in: app)
        XCTAssertTrue(featured.waitForExistence(timeout: 12), app.debugDescription)
        focus(featured, in: app, direction: .down)
        remote.press(.select)
        let episode = app.buttons["catalog.item." + stock.episode].firstMatch
        if !episode.waitForExistence(timeout: 2) {
            let season = app.buttons["catalog.item." + stock.season].firstMatch
            XCTAssertTrue(season.waitForExistence(timeout: 8), app.debugDescription)
            focus(season, in: app, direction: .down)
            remote.press(.select)
        }
        XCTAssertTrue(episode.waitForExistence(timeout: 8), app.debugDescription)
        focus(episode, in: app, direction: .down)
        remote.press(.select)
        let play = app.buttons["detail.play"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        if !play.hasFocus { remote.press(.down) }
        focus(play, in: app, direction: .left)
        remote.press(.select)
        let current = try await introReceipt(at: address) {
            $0.transport.contains { $0.kind == "start" }
                && (!waitsForSegments || $0.transport.contains { $0.kind == "segments" })
        }
        let start = try XCTUnwrap(current.transport.first { $0.kind == "start" })
        XCTAssertEqual(start.item, stock.episode)
        XCTAssertEqual(start.source, stock.source)
        XCTAssertEqual(start.ticks, stock.edlStart)
        XCTAssertEqual(start.method, "DirectPlay")
        XCTAssertEqual(start.status, 204)
        if waitsForSegments {
            XCTAssertTrue(current.transport.contains { $0.kind == "segments" && $0.item == stock.episode && $0.status == 200 })
        }
        XCTAssertTrue(current.transport.contains { $0.kind == "edl" && $0.source == stock.source && $0.status == 200 })
        XCTAssertTrue(current.transport.contains { $0.kind == "media" && $0.source == stock.source && $0.status == 206 })
        return try XCTUnwrap(start.session)
    }

    private func stockMarkerOffer(_ stock: StockIntro, in app: XCUIApplication) -> XCUIElement {
        let intro = stock.markerType == "Intro"
        return app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@",
                                               intro ? "playback.marker.intro" : "playback.marker.outro",
                                               intro ? "Skip Intro" : "Skip Credits")).firstMatch
    }

    private func introReceipt(at address: URL, timeout: Duration = .seconds(10),
                              until predicate: (IntroReceipt) -> Bool = { _ in true }) async throws -> IntroReceipt {
        let deadline = ContinuousClock.now + timeout
        var receipt: IntroReceipt
        repeat {
            let (data, response) = try await URLSession.shared.data(from: address.appending(path: "fixture/intro-transport"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            receipt = try JSONDecoder().decode(IntroReceipt.self, from: data)
            if predicate(receipt) { return receipt }
            try await Task.sleep(for: .milliseconds(125))
        } while ContinuousClock.now < deadline
        return receipt
    }

    private func exitStockIntro(_ stock: StockIntro, session: String, at address: URL, in app: XCUIApplication,
                                before cutoff: Int64? = nil) async throws {
        let play = app.buttons["detail.play"].firstMatch
        remote.press(.menu)
        if !play.wait(for: \.isEnabled, toEqual: true, timeout: 2) { remote.press(.menu) }
        XCTAssertTrue(play.wait(for: \.isEnabled, toEqual: true, timeout: 6), app.debugDescription)
        let exited = try await introReceipt(at: address) { $0.transport.contains { $0.kind == "stop" } }
        let stops = exited.transport.filter { $0.kind == "stop" }
        XCTAssertEqual(stops.map(\.session), [session])
        let stop = try XCTUnwrap(stops.first)
        XCTAssertEqual(stop.item, stock.episode)
        XCTAssertEqual(stop.source, stock.source)
        XCTAssertEqual(stop.status, 204)
        if let cutoff { XCTAssertLessThan(try XCTUnwrap(stop.ticks), cutoff) }
    }

    private let firstID = "11111111111111111111111111111111"
    private let nextID = "22222222222222222222222222222222"
    private let remote = XCUIRemote.shared
    private let captionSource = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    private let alternateCaptionSource = "dddddddddddddddddddddddddddddddd"

    private func focusSeasonTwoOuterHarbor(in app: XCUIApplication) -> XCUIElement {
        let featured = element("catalog.featured", in: app)
        focus(featured, in: app, direction: .down)
        remote.press(.select)

        let seriesPlay = app.buttons["detail.play-container"].firstMatch
        XCTAssertTrue(seriesPlay.waitForExistence(timeout: 8), app.debugDescription)
        let firstSeason = app.buttons["catalog.item.season-1"].firstMatch
        let secondSeason = app.buttons["catalog.item.season-2"].firstMatch
        for _ in 0..<10 where !(firstSeason.exists && firstSeason.hasFocus) && !(secondSeason.exists && secondSeason.hasFocus) {
            remote.press(.down)
        }
        if !(secondSeason.exists && secondSeason.hasFocus) { remote.press(.right) }
        XCTAssertTrue(secondSeason.exists && secondSeason.hasFocus, app.debugDescription)
        remote.press(.select)

        let firstEpisode = app.buttons["catalog.item.episode-picked"].firstMatch
        let selectedID = "episode-next"
        let selectedEpisode = app.buttons["catalog.item." + selectedID].firstMatch
        for _ in 0..<10 where !(firstEpisode.exists && firstEpisode.hasFocus) && !(selectedEpisode.exists && selectedEpisode.hasFocus) {
            remote.press(.down)
        }
        if !(selectedEpisode.exists && selectedEpisode.hasFocus) { remote.press(.right) }
        XCTAssertTrue(selectedEpisode.exists && selectedEpisode.hasFocus, app.debugDescription)
        XCTAssertEqual(selectedEpisode.label, "Outer Harbor")
        return selectedEpisode
    }

    // Nouveau retains the selected season and exact episode when returning from playback.
    func testJellyfinSeriesEpisodePlaybackBackRestoresExactDetailsAndSeason() async throws {
        let address = try fixture("MOONFIN_JELLYFIN_TV_SERIES_DETAILS_URL")
        let app = launchPlaybackAccount(at: address, fixtureName: "Jellyfin Series Details Fixture")
        defer { app.terminate() }
        let selectedID = "episode-next"
        let selectedEpisode = focusSeasonTwoOuterHarbor(in: app)
        let secondSeason = app.buttons["catalog.item.season-2"].firstMatch
        remote.press(.select)

        let synopsis = app.staticTexts["What happens in Outer Harbor."].firstMatch
        XCTAssertTrue(synopsis.waitForExistence(timeout: 8), app.debugDescription)
        let play = app.buttons["detail.play"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        if !play.hasFocus { remote.press(.down) }
        focus(play, in: app, direction: .left)
        let before = try await receipt(at: address)
        XCTAssertTrue(before.transport.isEmpty)
        XCTAssertEqual(Set(before.events.filter { $0.event == "details" }.map(\.item)), ["gallery-first", "season-2", selectedID])
        XCTAssertTrue(before.events.contains { $0.event == "episodes" && $0.item == "season-2" })
        remote.press(.select)

        let close = app.playerCloseControl
        XCTAssertTrue(close.waitForExistence(timeout: 10), app.debugDescription)
        let active = try await receipt(at: address) {
            $0.transport == ["negotiate/\(selectedID)", "start/\(selectedID)"]
        }
        XCTAssertEqual(active.events.first { $0.event == "start" }?.ticks, 180_000_000)
        XCTAssertTrue(active.events.contains { $0.event == "stream" && $0.item == selectedID
            && $0.source == "source-\(selectedID)" && $0.session == "session-\(selectedID)" })
        remote.press(.menu)
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(synopsis.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(play.wait(for: \.hasFocus, toEqual: true, timeout: 8),
                      "Back from an ordinary episode player must restore the exact Episode Details Play focus.")
        let stopped = try await receipt(at: address) {
            $0.transport == ["negotiate/\(selectedID)", "start/\(selectedID)", "stop/\(selectedID)"]
        }
        XCTAssertEqual(stopped.events.filter { $0.event == "stop" }.map(\.item), [selectedID])

        remote.press(.menu)
        XCTAssertTrue(selectedEpisode.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(selectedEpisode.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(secondSeason.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(secondSeason.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        let returned = try await receipt(at: address)
        XCTAssertEqual(returned.transport, stopped.transport)
        XCTAssertEqual(Set(returned.events.filter { $0.event == "details" }.map(\.item)), ["gallery-first", "season-2", selectedID])
    }

    // Nouveau's exact item-keyed episode rail supports intentional playback directly from the card.
    func testJellyfinSeasonEpisodeCardPlayPauseStartsExactResumeAndBackRestoresCard() async throws {
        let address = try fixture("MOONFIN_JELLYFIN_TV_SERIES_DETAILS_URL")
        let app = launchPlaybackAccount(at: address, fixtureName: "Jellyfin Series Details Fixture")
        defer { app.terminate() }
        let selectedID = "episode-next"
        let card = focusSeasonTwoOuterHarbor(in: app)
        let focused = try await receipt(at: address)
        XCTAssertTrue(focused.transport.isEmpty)
        XCTAssertEqual(Set(focused.events.filter { $0.event == "details" }.map(\.item)), ["gallery-first", "season-2"])

        remote.press(.playPause)
        let close = app.playerCloseControl
        XCTAssertTrue(close.waitForExistence(timeout: 8), "Play/Pause on the focused Jellyfin episode card should start its playback.")
        let started = try await receipt(at: address) {
            $0.transport == ["negotiate/\(selectedID)", "start/\(selectedID)"]
        }
        XCTAssertEqual(started.events.first { $0.event == "start" }?.ticks, 180_000_000)
        XCTAssertTrue(started.events.contains { $0.event == "stream" && $0.item == selectedID
            && $0.source == "source-\(selectedID)" && $0.session == "session-\(selectedID)" })

        remote.press(.menu)
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(card.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        let play = app.buttons["detail.play"].firstMatch
        XCTAssertFalse(play.exists)
        let stopped = try await receipt(at: address) {
            $0.transport == ["negotiate/\(selectedID)", "start/\(selectedID)", "stop/\(selectedID)"]
        }
        XCTAssertGreaterThanOrEqual(stopped.events.last { $0.event == "stop" }?.ticks ?? 0, 180_000_000)

        let priorDetailsCount = stopped.events.filter { $0.event == "details" && $0.item == selectedID }.count
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["What happens in Outer Harbor."].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(close.exists)
        let selected = try await receipt(at: address) {
            $0.events.filter { $0.event == "details" && $0.item == selectedID }.count > priorDetailsCount
        }
        XCTAssertEqual(selected.transport, stopped.transport)
        remote.press(.menu)
        XCTAssertTrue(card.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
    }

    // test/playback/appletv_prompt_controller_test.dart — a visible preview owns remote input.
    func testJellyfinNextUpBackDismissesThePreviewAndRetainsTheCurrentPlayer() async throws {
        let (app, address) = try await openNextUpPreview()
        defer { app.terminate() }
        let play = element("playback.next-up.play", in: app)
        XCTAssertTrue(play.hasFocus, app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(play.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(element("playback-close", in: app).exists, "Back must dismiss Next Up before leaving playback.")
        let dismissed = try await receipt(at: address)
        XCTAssertEqual(dismissed.transport, ["negotiate/\(firstID)", "start/\(firstID)"])
        XCTAssertFalse(dismissed.events.contains { $0.event == "stopping" })
        XCTAssertEqual(dismissed.events.last(where: { $0.event == "progress" })?.paused, false)
    }

    func testJellyfinNextUpSiriRemoteSelectWaitsForTheExactOldStop() async throws {
        let (app, address) = try await openNextUpPreview()
        defer { app.terminate() }
        let play = element("playback.next-up.play", in: app)
        XCTAssertTrue(play.hasFocus, app.debugDescription)
        XCTAssertTrue(play.label.contains("A Later Tide"))
        let beforeSelection = try await receipt(at: address)
        XCTAssertFalse(beforeSelection.events.contains { $0.event == "stopping" })
        remote.press(.select)
        let waiting = try await receipt(at: address) { $0.events.contains { $0.event == "stopping" } }
        XCTAssertEqual(waiting.events.filter { $0.event == "stopping" }.count, 1)
        XCTAssertEqual(waiting.events.first { $0.event == "stopping" }?.item, firstID)
        XCTAssertEqual(waiting.events.first { $0.event == "stopping" }?.ticks, 1_200_000_000)
        XCTAssertEqual(waiting.transport, ["negotiate/\(firstID)", "start/\(firstID)"])
        var release = URLRequest(url: address.appending(path: "next-up-fixture/release"))
        release.httpMethod = "POST"
        release.setValue("release-next-up", forHTTPHeaderField: "X-Moonfin-Fixture")
        let (_, response) = try await URLSession.shared.data(for: release)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let changed = try await receipt(at: address) { $0.transport.last == "start/\(self.nextID)" }
        XCTAssertEqual(changed.transport, waiting.transport + ["stop/\(firstID)", "negotiate/\(nextID)", "start/\(nextID)"])
        XCTAssertTrue(element("playback-close", in: app).exists)
        remote.press(.menu)
        XCTAssertTrue(element("playback-close", in: app).waitForNonExistence(timeout: 8), app.debugDescription)
    }

    // The pinned queue selector resolves a current explicit choice before the saved series preference.
    func testJellyfinNextUpRestoresPrimarySubtitleOnItsExactEditedSourceAfterStop() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let mode = environment["MOONFIN_JELLYFIN_TV_NEXT_UP_PRIMARY_CAPTIONS_MODE"] else {
            throw XCTSkip("Use edited Next Up with the authorized two-episode caption fixture.")
        }
        let (app, address) = if mode == "off" || mode == "session" {
            try await openNextUpAfterChoosingPrimarySubtitle(turnsOff: mode == "off")
        } else {
            try await openNextUpPreview()
        }
        defer { app.terminate() }
        let play = element("playback.next-up.play", in: app)
        XCTAssertTrue(play.hasFocus, app.debugDescription)
        XCTAssertTrue(play.label.contains("A Later Tide"))
        let before = try await receipt(at: address)
        XCTAssertFalse(before.events.contains { $0.event == "stopping" || $0.item == nextID })

        remote.press(.select)
        let waiting = try await receipt(at: address) { $0.events.contains { $0.event == "stopping" } }
        let stop = try XCTUnwrap(waiting.events.last { $0.event == "stopping" })
        XCTAssertEqual(stop.item, firstID)
        XCTAssertEqual(stop.source, captionSource)
        XCTAssertEqual(stop.session, "session-\(firstID)")
        XCTAssertEqual(stop.ticks, 1_200_000_000)
        XCTAssertEqual(stop.paused, true)
        XCTAssertEqual(waiting.transport, ["negotiate/\(firstID)", "start/\(firstID)"])
        XCTAssertFalse(waiting.events.contains { $0.item == nextID }, "A pending Stop must not touch the successor source.")

        var release = URLRequest(url: address.appending(path: "next-up-fixture/release"))
        release.httpMethod = "POST"
        release.setValue("release-next-up", forHTTPHeaderField: "X-Moonfin-Fixture")
        let (_, response) = try await URLSession.shared.data(for: release)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let successorSource = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        let started = try await receipt(at: address) { $0.transport.last == "start/\(self.nextID)" }
        XCTAssertEqual(started.transport, waiting.transport + ["stop/\(firstID)", "negotiate/\(nextID)", "start/\(nextID)"])
        let start = try XCTUnwrap(started.events.last { $0.event == "start" })
        XCTAssertEqual(start.item, nextID)
        XCTAssertEqual(start.source, successorSource)
        XCTAssertEqual(start.session, "session-\(nextID)")
        XCTAssertEqual(start.ticks, 90_000_000)
        XCTAssertTrue(started.events.contains { $0.event == "edl" && $0.item == nextID && $0.source == successorSource })

        let cue = app.staticTexts["playback.subtitleText"]
        if mode == "off" {
            try await Task.sleep(for: .seconds(2))
            let moving = try await receipt(at: address) {
                $0.events.contains { $0.item == self.nextID && $0.event == "progress" && ($0.ticks ?? 0) > 100_000_000 }
            }
            XCTAssertFalse(cue.exists)
            XCTAssertFalse(moving.events.contains { $0.event == "subtitle" && $0.item == nextID })
        } else {
            XCTAssertTrue(cue.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertEqual(cue.label, "Successor English dialogue")
            let loaded = try await receipt(at: address)
            let successorCaptions = loaded.events.filter { $0.event == "subtitle" && $0.item == nextID }
            XCTAssertEqual(successorCaptions.map(\.subtitle), [37])
            XCTAssertEqual(successorCaptions.map(\.source), [successorSource])
            let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            attachment.name = "Jellyfin Next Up full caption on nine-second source"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        remote.press(.menu)
        XCTAssertTrue(element("playback-close", in: app).waitForNonExistence(timeout: 8), app.debugDescription)
    }

    func testJellyfinNextUpRefusedStopLeavesTheSuccessorUnopened() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_JELLYFIN_TV_NEXT_UP_REJECT_STOP"] == "1" else {
            throw XCTSkip("Use the fixture with --reject-stop for the refusal control.")
        }
        let (app, address) = try await openNextUpPreview()
        defer { app.terminate() }
        XCTAssertTrue(element("playback.next-up.play", in: app).hasFocus, app.debugDescription)
        remote.press(.select)
        let rejected = try await receipt(at: address) { $0.events.contains { $0.event == "stop-rejected" } }
        XCTAssertEqual(rejected.events.filter { $0.event == "stopping" }.map(\.item), [firstID])
        let error = app.alerts["Playback Unavailable"]
        XCTAssertTrue(error.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(error.staticTexts["Jellyfin couldn’t confirm that the previous episode stopped."].exists)
        let final = try await receipt(at: address)
        XCTAssertEqual(final.transport, ["negotiate/\(firstID)", "start/\(firstID)"])
        XCTAssertFalse(final.events.contains { $0.item == nextID })
    }

    func testJellyfinNextUpRestoresSeriesAudioOnTheAcceptedExactEditedSource() async throws {
        guard let mode = ProcessInfo.processInfo.environment["MOONFIN_JELLYFIN_TV_NEXT_UP_AUDIO_MODE"] else {
            throw XCTSkip("Use the exact two-episode Jellyfin Next Up audio fixture.")
        }
        let app: XCUIApplication
        let address: URL
        let play: XCUIElement
        if mode == "live" {
            address = try fixture("MOONFIN_JELLYFIN_TV_NEXT_UP_URL")
            app = launchEpisode(at: address, fixtureName: "Jellyfin Next Up Fixture")
            let opened = try await receipt(at: address) { $0.transport.last == "start/\(self.firstID)" }
            XCTAssertEqual(opened.events.last(where: { $0.event == "start" })?.ticks, 780_000_000)
            openNativeAudioMenu(in: app)
            XCTAssertTrue(nativeAudioSelected("English", in: app), app.debugDescription)
            let japanese = nativeAudioOptions("Japanese", in: app)
            for _ in 0..<6 where !japanese.allElementsBoundByIndex.contains(where: \.hasFocus) { remote.press(.down) }
            XCTAssertTrue(japanese.allElementsBoundByIndex.contains(where: \.hasFocus), app.debugDescription)
            remote.press(.select)
            if !japanese.firstMatch.exists { openNativeAudioMenu(in: app) }
            XCTAssertTrue(nativeAudioSelected("Japanese", in: app), app.debugDescription)
            for _ in 0..<2 where japanese.firstMatch.exists { remote.press(.menu) }
            XCTAssertTrue(element("playback-close", in: app).exists, app.debugDescription)
            play = element("playback.next-up.play", in: app)
            XCTAssertTrue(play.waitForExistence(timeout: 45), app.debugDescription)
        } else {
            (app, address) = try await openNextUpPreview()
            play = element("playback.next-up.play", in: app)
        }
        defer { app.terminate() }
        XCTAssertTrue(play.hasFocus && play.label.contains("A Later Tide"), app.debugDescription)
        let before = try await receipt(at: address)
        XCTAssertFalse(before.events.contains { $0.event == "stopping" || $0.item == nextID })

        remote.press(.select)
        let waiting = try await receipt(at: address) { $0.events.contains { $0.event == "stopping" } }
        let stop = try XCTUnwrap(waiting.events.last { $0.event == "stopping" })
        XCTAssertEqual(stop.item, firstID)
        XCTAssertEqual(stop.source, captionSource)
        XCTAssertEqual(stop.session, "session-\(firstID)")
        XCTAssertEqual(stop.ticks, 1_200_000_000)
        XCTAssertEqual(stop.paused, true)
        XCTAssertEqual(waiting.transport, ["negotiate/\(firstID)", "start/\(firstID)"])
        XCTAssertFalse(waiting.events.contains { $0.item == nextID })

        var release = URLRequest(url: address.appending(path: "next-up-fixture/release"))
        release.httpMethod = "POST"
        release.setValue("release-next-up", forHTTPHeaderField: "X-Moonfin-Fixture")
        let (_, response) = try await URLSession.shared.data(for: release)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let started = try await receipt(at: address) { $0.transport.last == "start/\(self.nextID)" }
        XCTAssertEqual(started.transport, waiting.transport + ["stop/\(firstID)", "negotiate/\(nextID)", "start/\(nextID)"])
        let start = try XCTUnwrap(started.events.last { $0.event == "start" })
        XCTAssertEqual(start.item, nextID)
        XCTAssertEqual(start.source, "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
        XCTAssertEqual(start.session, "session-\(nextID)")
        XCTAssertEqual(start.ticks, 90_000_000)
        XCTAssertEqual(start.method, "DirectPlay")
        XCTAssertTrue(started.events.contains { $0.event == "edl" && $0.item == nextID && $0.source == start.source })

        _ = try await receipt(at: address, timeout: .seconds(15)) {
            $0.events.contains { $0.event == "progress" && $0.session == start.session
                && $0.paused == false && ($0.ticks ?? 0) > 100_000_000 }
        }
        await assertPlayingAudio("Japanese", in: app)
        let close = element("playback-close", in: app)
        XCTAssertTrue(close.exists, app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
    }

    private func nativeAudioOptions(_ name: String, in app: XCUIApplication) -> XCUIElementQuery {
        app.cells.matching(NSPredicate(format: "label CONTAINS[c] %@", name))
    }

    private func nativeAudioSelected(_ name: String, in app: XCUIApplication) -> Bool {
        nativeAudioOptions(name, in: app).allElementsBoundByIndex.contains { $0.isSelected || $0.label.hasPrefix("selected") }
    }

    private func assertPlayingAudio(_ expected: String, in app: XCUIApplication) async {
        let audio = app.buttons["playback.audioTracks"].firstMatch
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS[c] %@", expected), object: audio)
        let outcome = await XCTWaiter().fulfillment(of: [selected], timeout: 8)
        XCTAssertEqual(outcome, .completed, app.debugDescription)
        let actualAudio = audio.value as? String ?? "no audio track"
        let attachment = XCTAttachment(string: "The exact successor selected \(actualAudio).")
        attachment.name = "Successor native audio selection"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func openNativeAudioMenu(in app: XCUIApplication) {
        let audible = app.cells["AVAudibleSettings"].firstMatch
        let transport = ["Episodes", "Playback Options", "Playback Timeline", "Playback Speed", "Speed", "Quality",
                         "AVAudibleSettings", "AVLegibleSettings", "Playback Info"].map { app.cells[$0].firstMatch }
        if !audible.exists { remote.press(.up) }
        XCTAssertTrue(audible.waitForExistence(timeout: 8), app.debugDescription)
        if !transport.contains(where: { $0.exists && $0.hasFocus }) { remote.press(.up) }
        if !transport.contains(where: { $0.exists && $0.hasFocus }) { remote.press(.down) }
        for _ in 0..<9 where !audible.hasFocus {
            guard let current = transport.first(where: { $0.exists && $0.hasFocus }) else { break }
            remote.press(current.frame.midX < audible.frame.midX ? .right : .left)
        }
        XCTAssertTrue(audible.hasFocus, app.debugDescription)
        remote.press(.select)
        let japanese = nativeAudioOptions("Japanese", in: app)
        let languages = app.cells.matching(identifier: "AVLanguagesMenu")
        if !japanese.firstMatch.waitForExistence(timeout: 2), languages.firstMatch.exists {
            for _ in 0..<5 where !languages.allElementsBoundByIndex.contains(where: \.hasFocus) { remote.press(.down) }
            XCTAssertTrue(languages.allElementsBoundByIndex.contains(where: \.hasFocus), app.debugDescription)
            remote.press(.select)
        }
        XCTAssertTrue(japanese.firstMatch.waitForExistence(timeout: 6), app.debugDescription)
    }

    // The pinned Episodes action keeps the selected season and resolves captions on the chosen item's own source.
    func testJellyfinManualEpisodesUsesSavedPrimarySubtitleAfterAnAcceptedStop() async throws {
        guard let mode = ProcessInfo.processInfo.environment["MOONFIN_JELLYFIN_TV_MANUAL_EPISODE_CAPTIONS_MODE"] else {
            throw XCTSkip("Run the authorized edited manual Episodes caption fixture.")
        }
        try await verifyJellyfinManualEpisodes(mode: mode, checksAudio: false)
    }

    func testJellyfinManualEpisodesRestoresSeriesAudioAfterAnAcceptedStop() async throws {
        guard let mode = ProcessInfo.processInfo.environment["MOONFIN_JELLYFIN_TV_MANUAL_EPISODE_AUDIO_MODE"] else {
            throw XCTSkip("Run the authorized edited manual Episodes audio fixture.")
        }
        try await verifyJellyfinManualEpisodes(mode: mode, checksAudio: true)
    }

    func testJellyfinManualEpisodesRestoresNativeTransportFocusOnTheChosenSource() async throws {
        guard let mode = ProcessInfo.processInfo.environment["MOONFIN_JELLYFIN_TV_MANUAL_EPISODE_AUDIO_MODE"] else {
            throw XCTSkip("Run the authorized edited manual Episodes audio fixture.")
        }
        try await verifyJellyfinManualEpisodes(mode: mode, checksAudio: true, checksNativeTransport: true)
    }

    private func verifyJellyfinManualEpisodes(mode: String, checksAudio: Bool, checksNativeTransport: Bool = false) async throws {
        let address = try fixture("MOONFIN_JELLYFIN_TV_NEXT_UP_URL")
        let app = launchEpisode(at: address, fixtureName: "Jellyfin Next Up Fixture")
        defer { app.terminate() }
        let started = try await receipt(at: address) { $0.transport.last == "start/\(self.firstID)" }
        let initial = try XCTUnwrap(started.events.last { $0.event == "start" })
        XCTAssertEqual(initial.source, captionSource)
        XCTAssertEqual(initial.ticks, 780_000_000)
        let current = element("playback.episodes.item.\(firstID)", in: app)
        let next = element("playback.episodes.item.\(nextID)", in: app)
        func openEpisodes() {
            focusTransportEpisodes(in: app)
            remote.press(.select)
            XCTAssertTrue(current.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(hasRemoteFocus(current, in: app), app.debugDescription)
        }

        openEpisodes()
        remote.press(.menu)
        XCTAssertTrue(current.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(element("playback-close", in: app).exists)
        let dismissed = try await receipt(at: address)
        XCTAssertEqual(dismissed.transport, started.transport)
        XCTAssertFalse(dismissed.events.contains { $0.event == "stopping" || $0.item == nextID })

        openEpisodes()
        selectCaptionControl(next, in: app)
        let waiting = try await receipt(at: address) { $0.events.contains { $0.event == "stopping" } }
        let stop = try XCTUnwrap(waiting.events.first { $0.event == "stopping" })
        XCTAssertEqual(stop.item, firstID)
        XCTAssertEqual(stop.source, initial.source)
        XCTAssertEqual(stop.session, initial.session)

        if mode == "refused" {
            _ = try await receipt(at: address) { $0.events.contains { $0.event == "stop-rejected" } }
            let error = app.alerts["Playback Unavailable"]
            XCTAssertTrue(error.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(error.staticTexts["Jellyfin couldn’t confirm that the current title stopped."].exists)
            let acknowledge = error.buttons.matching(identifier: "OK").firstMatch
            XCTAssertTrue(acknowledge.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(error.waitForNonExistence(timeout: 8), app.debugDescription)
            let retained = try await receipt(at: address) {
                $0.events.contains { $0.event == "progress" && $0.session == initial.session && $0.paused == false
                    && ($0.ticks ?? 0) > (stop.ticks ?? .max) }
            }
            XCTAssertEqual(retained.transport, started.transport)
            XCTAssertFalse(retained.events.contains { $0.item == nextID })
            XCTAssertTrue(element("playback-close", in: app).exists)
            return
        }

        if mode != "focus-fast" {
            XCTAssertEqual(waiting.transport, started.transport)
            XCTAssertFalse(waiting.events.contains { $0.item == nextID })
            var release = URLRequest(url: address.appending(path: "next-up-fixture/release"))
            release.httpMethod = "POST"
            release.setValue("release-next-up", forHTTPHeaderField: "X-Moonfin-Fixture")
            let (_, response) = try await URLSession.shared.data(for: release)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        }
        let opened = try await receipt(at: address) { $0.transport.last == "start/\(self.nextID)" }
        let nextSource = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        let switched = try XCTUnwrap(opened.events.last { $0.event == "start" })
        XCTAssertEqual(opened.transport, started.transport + ["stop/\(firstID)", "negotiate/\(nextID)", "start/\(nextID)"])
        XCTAssertEqual(switched.item, nextID)
        XCTAssertEqual(switched.source, nextSource)
        XCTAssertEqual(switched.session, "session-\(nextID)")
        XCTAssertEqual(switched.ticks, 90_000_000)
        XCTAssertTrue(opened.events.contains { $0.event == "edl" && $0.item == nextID && $0.source == nextSource })
        if checksAudio {
            XCTAssertEqual(initial.method, "DirectPlay")
            XCTAssertEqual(switched.method, "DirectPlay")
            XCTAssertTrue(next.waitForNonExistence(timeout: 8), app.debugDescription)
            _ = try await receipt(at: address, timeout: .seconds(15)) {
                $0.events.contains { $0.event == "progress" && $0.session == switched.session
                    && $0.paused == false && ($0.ticks ?? 0) > 100_000_000 }
            }
            let expected = mode == "ambiguous" ? "English" : "Japanese"
            await assertPlayingAudio(expected, in: app)
            let close = element("playback-close", in: app)
            XCTAssertTrue(close.exists, app.debugDescription)
            if checksNativeTransport {
                openNativeAudioMenu(in: app)
                XCTAssertTrue(nativeAudioSelected("Japanese", in: app), app.debugDescription)
                let japanese = nativeAudioOptions("Japanese", in: app)
                let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                attachment.name = "Native Audio reached on the chosen manual episode"
                attachment.lifetime = .keepAlways
                add(attachment)
                remote.press(.menu)
                XCTAssertTrue(japanese.firstMatch.waitForNonExistence(timeout: 8), app.debugDescription)
                XCTAssertTrue(close.exists, app.debugDescription)

                remote.press(.playPause)
                let paused = try await receipt(at: address, timeout: .seconds(15)) {
                    $0.events.last { $0.event == "progress" && $0.session == switched.session }?.paused == true
                }
                let pause = try XCTUnwrap(paused.events.last { $0.event == "progress" && $0.session == switched.session })
                let pausedAt = try XCTUnwrap(pause.ticks)
                XCTAssertEqual(pause.source, nextSource)
                remote.press(.playPause)
                let resumed = try await receipt(at: address, timeout: .seconds(15)) {
                    $0.events.contains { $0.event == "progress" && $0.session == switched.session
                        && $0.paused == false && ($0.ticks ?? 0) > pausedAt }
                }
                XCTAssertEqual(resumed.transport, opened.transport)
            }
            remote.press(.menu)
            XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
            return
        }

        let cue = app.staticTexts["playback.subtitleText"]
        if mode == "off" || mode == "ambiguous" {
            try await Task.sleep(for: .seconds(2))
            let moving = try await receipt(at: address) {
                $0.events.contains { $0.event == "progress" && $0.item == self.nextID && ($0.ticks ?? 0) > 100_000_000 }
            }
            XCTAssertFalse(cue.exists)
            XCTAssertFalse(moving.events.contains { $0.event == "subtitle" && $0.item == nextID })
        } else {
            XCTAssertTrue(cue.waitForExistence(timeout: 9), app.debugDescription)
            XCTAssertEqual(cue.label, "Successor English dialogue")
            let loaded = try await receipt(at: address)
            let captions = loaded.events.filter { $0.event == "subtitle" && $0.item == nextID }
            XCTAssertEqual(captions.map(\.subtitle), [37])
            XCTAssertEqual(captions.map(\.source), [nextSource])
            let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            attachment.name = "Jellyfin Episodes restores full caption on the chosen source"
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        remote.press(.menu)
        XCTAssertTrue(element("playback-close", in: app).waitForNonExistence(timeout: 8), app.debugDescription)
    }

    // The pinned Aether wrapper supplies the exact title and reports current media time.
    func testJellyfinAVKitShowsExactTitleAndPreservesSiriRemoteTransport() async throws {
        let address = try fixture("MOONFIN_JELLYFIN_TV_TIMELINE_URL")
        let app = launchEpisode(at: address, fixtureName: "Jellyfin Timeline Fixture")
        defer { app.terminate() }
        let activeTransport = ["negotiate/\(firstID)", "start/\(firstID)"]
        let started = try await receipt(at: address) { $0.transport == activeTransport }
        XCTAssertEqual(started.events.last(where: { $0.event == "start" })?.ticks, 120_000_000)

        remote.press(.playPause)
        let paused = try await receipt(at: address) {
            $0.events.last(where: { $0.event == "progress" })?.paused == true
        }
        let pausedTime = try XCTUnwrap(paused.events.last(where: { $0.event == "progress" })?.ticks)
        XCTAssertGreaterThanOrEqual(pausedTime, 120_000_000)
        XCTAssertLessThan(pausedTime, 320_000_000)
        remote.press(.up)

        let player = app.otherElements["playback-screen"].firstMatch
        let elapsed = player.staticTexts["Elapsed Time Scrubbing Marker"]
        XCTAssertTrue(elapsed.waitForExistence(timeout: 5), player.debugDescription)
        let seconds = Int(pausedTime / 10_000_000)
        XCTAssertEqual(elapsed.label, String(format: "%02d:%02d", seconds / 60, seconds % 60))
        let hasExactTitle = player.staticTexts["The First Light"].exists
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "Paused Jellyfin episode in the native AVKit transport"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        remote.press(.playPause)
        let resumed = try await receipt(at: address) {
            $0.events.last(where: { $0.event == "progress" })?.paused == false
        }
        let resumedTime = try XCTUnwrap(resumed.events.last(where: { $0.event == "progress" })?.ticks)
        XCTAssertEqual(resumed.transport, activeTransport)
        XCTAssertGreaterThanOrEqual(resumedTime, pausedTime)
        XCTAssertLessThan(resumedTime, pausedTime + 10_000_000)

        for _ in 0..<3 where player.exists { remote.press(.menu) }
        XCTAssertTrue(player.waitForNonExistence(timeout: 5), app.debugDescription)
        let closed = try await receipt(at: address) { $0.transport.last == "stop/\(self.firstID)" }
        XCTAssertEqual(closed.transport, activeTransport + ["stop/\(firstID)"])
        XCTAssertTrue(element("detail.play-container", in: app).isEnabled, app.debugDescription)
        XCTAssertTrue(hasExactTitle, "AVKit must display the exact authorized Jellyfin episode title.")
    }

    // The Flutter Apple TV host reads the saved skipBackLength for its playback transport.
    func testJellyfinTimelineSelectsSavedBackwardInterval() async throws {
        let address = try fixture("MOONFIN_JELLYFIN_TV_CLICKPAD_URL")
        let eventsBeforeLaunch = try await receipt(at: address).events.count
        let app = launchPlaybackAccount(at: address, fixtureName: "Jellyfin Clickpad Fixture")
        defer { app.terminate() }
        saveFifteenSecondBackwardInterval(in: app)
        openFeaturedEpisode(in: app)
        let expectedTransport = ["negotiate/\(firstID)", "start/\(firstID)"]
        let started = try await receipt(at: address, after: eventsBeforeLaunch) { $0.transport == expectedTransport }
        XCTAssertEqual(started.events.last(where: { $0.event == "start" })?.ticks, 500_000_000)
        remote.press(.playPause)
        let paused = try await receipt(at: address, after: eventsBeforeLaunch) {
            $0.events.last(where: { $0.event == "progress" })?.paused == true
        }
        let anchor = try XCTUnwrap(paused.events.last(where: { $0.event == "progress" })?.ticks)
        XCTAssertGreaterThanOrEqual(anchor, 500_000_000)
        XCTAssertLessThan(anchor, 525_000_000)
        let skipBack = element("playback.timeline.skipBack", in: app)
        let timeline = app.cells["Playback Timeline"].firstMatch

        func openTimeline() {
            focusTransportEpisodes(in: app)
            remote.press(.right)
            XCTAssertTrue(timeline.hasFocus, app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(skipBack.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(skipBack.label, "Back 15 seconds")
        }

        openTimeline()
        for _ in 0..<8 where !hasRemoteFocus(skipBack, in: app) { remote.press(.down) }
        XCTAssertTrue(hasRemoteFocus(skipBack, in: app), app.debugDescription)
        let revealed = try await receipt(at: address, after: eventsBeforeLaunch)
        XCTAssertEqual(revealed.events.last(where: { $0.event == "progress" })?.ticks, anchor)
        remote.press(.menu)
        XCTAssertTrue(skipBack.waitForNonExistence(timeout: 8), app.debugDescription)
        let cancelled = try await receipt(at: address, after: eventsBeforeLaunch)
        XCTAssertEqual(cancelled.transport, expectedTransport)
        XCTAssertEqual(cancelled.events.last(where: { $0.event == "progress" })?.ticks, anchor)
        XCTAssertEqual(cancelled.events.last(where: { $0.event == "progress" })?.paused, true)

        openTimeline()
        for _ in 0..<8 where !hasRemoteFocus(skipBack, in: app) { remote.press(.down) }
        XCTAssertTrue(hasRemoteFocus(skipBack, in: app), app.debugDescription)
        let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        capture.name = "Jellyfin Timeline with the saved 15-second Back action focused"
        capture.lifetime = .keepAlways
        add(capture)
        remote.press(.select)
        XCTAssertTrue(skipBack.waitForNonExistence(timeout: 8), app.debugDescription)
        let target = anchor - 150_000_000
        let landed = try await receipt(at: address, after: eventsBeforeLaunch) {
            $0.events.dropFirst(cancelled.events.count).contains {
                $0.event == "progress" && $0.item == self.firstID && $0.ticks == target && $0.paused == true
            }
        }
        XCTAssertEqual(landed.transport, expectedTransport)
    }

    func testJellyfinNativeClickpadStillUsesTenSecondsWithASavedCustomInterval() async throws {
        let address = try fixture("MOONFIN_JELLYFIN_TV_CLICKPAD_URL")
        let eventsBeforeLaunch = try await receipt(at: address).events.count
        let app = launchPlaybackAccount(at: address, fixtureName: "Jellyfin Clickpad Fixture")
        defer { app.terminate() }
        saveFifteenSecondBackwardInterval(in: app)
        openFeaturedEpisode(in: app)
        let expectedTransport = ["negotiate/\(firstID)", "start/\(firstID)"]
        let started = try await receipt(at: address, after: eventsBeforeLaunch) { $0.transport == expectedTransport }
        XCTAssertEqual(started.events.last(where: { $0.event == "start" })?.ticks, 500_000_000)
        remote.press(.playPause)
        let paused = try await receipt(at: address, after: eventsBeforeLaunch) {
            $0.events.last(where: { $0.event == "progress" })?.paused == true
        }
        let anchor = try XCTUnwrap(paused.events.last(where: { $0.event == "progress" })?.ticks)
        XCTAssertGreaterThanOrEqual(anchor, 500_000_000)
        XCTAssertLessThan(anchor, 525_000_000)

        remote.press(.playPause)
        let playing = try await receipt(at: address, after: eventsBeforeLaunch) {
            $0.events.dropFirst(paused.events.count).contains { $0.event == "progress" && $0.paused == false }
        }
        let resume = try XCTUnwrap(playing.events.dropFirst(paused.events.count)
            .first(where: { $0.event == "progress" && $0.paused == false })?.ticks)
        XCTAssertLessThanOrEqual(abs(resume - anchor), 3_000_000)
        remote.press(.left)
        let skipped = try await receipt(at: address, after: eventsBeforeLaunch) {
            $0.events.dropFirst(playing.events.count).contains { $0.item == self.firstID && $0.event == "progress"
                && ($0.ticks ?? Int64.max) < resume - 50_000_000 }
        }
        let destination = try XCTUnwrap(skipped.events.dropFirst(playing.events.count)
            .first(where: { $0.event == "progress" && ($0.ticks ?? Int64.max) < resume - 50_000_000 })?.ticks)
        XCTAssertEqual(Double(resume - destination) / 10_000_000, 10, accuracy: 0.75)
        XCTAssertEqual(skipped.transport, expectedTransport)
        let player = element("playback-screen", in: app)
        for _ in 0..<3 where player.exists { remote.press(.menu) }
        XCTAssertTrue(player.waitForNonExistence(timeout: 8), app.debugDescription)
        let closed = try await receipt(at: address, after: eventsBeforeLaunch) {
            $0.transport == expectedTransport + ["stop/\(self.firstID)"]
        }
        XCTAssertEqual(closed.transport, expectedTransport + ["stop/\(firstID)"])
    }

    // The pinned Flutter TV chapter picker opens from the directionally focused transport.
    func testJellyfinTimelineSiriRemoteCoversCancelAndExactChapterSeek() async throws {
        let address = try fixture("MOONFIN_JELLYFIN_TV_TIMELINE_URL")
        let app = launchEpisode(at: address, fixtureName: "Jellyfin Timeline Fixture")
        defer { app.terminate() }
        let started = try await receipt(at: address) { $0.transport.last == "start/\(self.firstID)" }
        XCTAssertEqual(started.events.last(where: { $0.event == "start" })?.ticks, 120_000_000)
        XCTAssertTrue(started.events.contains { $0.event == "edl" && $0.item == firstID })
        remote.press(.playPause)
        let paused = try await receipt(at: address) {
            $0.events.last(where: { $0.event == "progress" })?.paused == true
        }
        let parked = try XCTUnwrap(paused.events.last(where: { $0.event == "progress" })?.ticks)
        XCTAssertLessThan(parked, 425_000_000)
        let expectedTransport = ["negotiate/\(firstID)", "start/\(firstID)"]
        XCTAssertEqual(paused.transport, expectedTransport)

        let episodes = app.cells["Episodes"].firstMatch
        let speed = app.cells["Playback Speed"].firstMatch
        let timeline = app.cells["Playback Timeline"].firstMatch
        let target = element("playback.timeline.chapter.1", in: app)
        focusTransportEpisodes(in: app)
        XCTAssertTrue(speed.exists, app.debugDescription)
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "External Subtitles")).firstMatch.exists,
                       app.debugDescription)
        XCTAssertFalse(app.cells["Playback Options"].exists, app.debugDescription)
        remote.press(.right)
        XCTAssertTrue(timeline.exists && timeline.hasFocus, app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(target.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(target.label.contains("Harbor Turn"), target.debugDescription)
        let opened = try await receipt(at: address)
        XCTAssertEqual(opened.transport, expectedTransport)
        XCTAssertEqual(opened.events.last(where: { $0.event == "progress" })?.ticks, parked)
        XCTAssertFalse(opened.events.contains { $0.event == "stopping" })
        remote.press(.menu)
        XCTAssertTrue(target.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(element("playback-close", in: app).exists)
        let cancelled = try await receipt(at: address)
        XCTAssertEqual(cancelled.transport, expectedTransport)
        XCTAssertEqual(cancelled.events.last(where: { $0.event == "progress" })?.ticks, parked)
        XCTAssertEqual(cancelled.events.last(where: { $0.event == "progress" })?.paused, true)
        XCTAssertFalse(cancelled.events.contains { $0.event == "stopping" })

        focusTransportEpisodes(in: app)
        remote.press(.select)
        let current = element("playback.episodes.item.\(firstID)", in: app)
        XCTAssertTrue(current.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(hasRemoteFocus(current, in: app), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(current.waitForNonExistence(timeout: 8), app.debugDescription)

        focusTransportEpisodes(in: app)
        remote.press(.right)
        XCTAssertTrue(timeline.hasFocus, app.debugDescription)
        remote.press(.right)
        XCTAssertTrue(speed.hasFocus, app.debugDescription)
        remote.press(.left)
        XCTAssertTrue(timeline.hasFocus, app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(target.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<12 {
            if hasRemoteFocus(target, in: app) { break }
            remote.press(.down)
        }
        XCTAssertTrue(hasRemoteFocus(target, in: app), app.debugDescription)
        let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        capture.name = "Apple TV Timeline with Harbor Turn focused"
        capture.lifetime = .keepAlways
        add(capture)
        remote.press(.select)
        XCTAssertTrue(target.waitForNonExistence(timeout: 8), app.debugDescription)
        let landed = try await receipt(at: address) { result in
            result.events.contains { $0.event == "progress" && $0.item == self.firstID
                && $0.ticks == 425_000_000 && $0.paused == true }
        }
        XCTAssertEqual(landed.transport, expectedTransport)
        remote.press(.playPause)
        let resumed = try await receipt(at: address) { result in
            result.events.contains { $0.event == "progress" && $0.item == self.firstID
                && ($0.ticks ?? 0) >= 425_000_000 && $0.paused == false }
        }
        XCTAssertEqual(resumed.transport, expectedTransport)
        XCTAssertFalse(resumed.events.contains { $0.event == "stopping" })
    }

    // test/playback/appletv_secondary_subtitle_controls_test.dart covers stream identity,
    // primary exclusion, turning the secondary track off, and the spacing limits.
    func testJellyfinSiriRemoteSelectsSecondarySubtitleWithoutChangingPrimaryOrSourceTime() async throws {
        continueAfterFailure = false
        let address = try fixture("MOONFIN_JELLYFIN_TV_CAPTIONS_URL")
        let app = launchEpisode(at: address, fixtureName: "Jellyfin Captions Fixture",
                                preferences: ["-tvJellyfinSecondarySubtitlesEnabled", "YES"])
        defer { app.terminate() }
        let expectedTransport = ["negotiate/\(firstID)", "start/\(firstID)"]
        let started = try await receipt(at: address) { $0.transport == expectedTransport }
        XCTAssertEqual(started.events.last(where: { $0.event == "start" })?.ticks, 120_000_000)
        XCTAssertTrue(started.events.contains { $0.event == "edl" && $0.item == firstID })
        remote.press(.playPause)
        let paused = try await receipt(at: address) { $0.events.last(where: { $0.event == "progress" })?.paused == true }
        let sourceTime = try XCTUnwrap(paused.events.last(where: { $0.event == "progress" })?.ticks)
        XCTAssertGreaterThanOrEqual(sourceTime, 115_000_000)
        XCTAssertLessThan(sourceTime, 300_000_000, "The paused source frame must fall inside both captions.")

        let primary = element("playback.captions.primary", in: app)
        let secondary = element("playback.captions.secondary", in: app)
        let settings = element("playback.captions.secondary.settings", in: app)
        let primaryText = app.staticTexts["playback.subtitleText"]
        let secondaryText = app.staticTexts["playback.secondarySubtitleText"]
        openExternalSubtitles(in: app)
        XCTAssertTrue(primary.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(primary.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(element("playback-close", in: app).exists)
        let cancelled = try await receipt(at: address)
        XCTAssertEqual(cancelled.transport, expectedTransport)
        XCTAssertEqual(cancelled.events.last(where: { $0.event == "progress" })?.ticks, sourceTime)

        openExternalSubtitles(in: app)
        selectCaptionControl(primary, in: app)
        selectCaptionControl(element("playback.captions.primary.external.23", in: app), in: app)
        leaveCaptionPicker(returningTo: secondary, in: app)
        selectCaptionControl(secondary, in: app, direction: .down)
        let french = element("playback.captions.secondary.71", in: app)
        XCTAssertTrue(french.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertFalse(element("playback.captions.secondary.23", in: app).exists, "The selected primary is excluded.")
        XCTAssertFalse(element("playback.captions.secondary.93", in: app).exists, "ASS is ineligible as the secondary track.")
        selectCaptionControl(french, in: app)
        leaveCaptionPicker(returningTo: settings, in: app)
        XCTAssertTrue(primaryText.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(secondaryText.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(primaryText.label, "Source clock English")
        XCTAssertEqual(secondaryText.label, "Source clock French")

        selectCaptionControl(settings, in: app, direction: .down)
        selectCaptionControl(element("playback.captions.secondary.appearance.reset", in: app), in: app)
        let initialGap = primaryText.frame.minY - secondaryText.frame.minY
        let offset = element("playback.captions.secondary.offset", in: app)
        selectCaptionControl(offset, in: app, direction: .up)
        let offsetChoices = "playback.captions.secondary.offset."
        let sixPercent = element(offsetChoices + "6", in: app)
        XCTAssertTrue(sixPercent.waitForExistence(timeout: 6), app.debugDescription)
        for step in ["default", "2", "4"] { XCTAssertTrue(element(offsetChoices + step, in: app).exists, app.debugDescription) }
        XCTAssertFalse(element(offsetChoices + "8", in: app).exists)
        selectCaptionControl(sixPercent, in: app)
        leaveCaptionPicker(returningTo: offset, in: app)
        remote.press(.menu)
        XCTAssertTrue(settings.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(primaryText.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(secondaryText.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertGreaterThan(primaryText.frame.minY - secondaryText.frame.minY, initialGap + 15)
        let previewedPrimary = primaryText.frame
        XCTAssertLessThan(previewedPrimary.maxY, primary.frame.minY, "Caption previews should stay above the native tab rows.")
        XCTAssertLessThan(secondaryText.frame.maxY, previewedPrimary.minY, "Both preview cues should remain readable.")
        let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        capture.name = "Apple TV with primary and spaced secondary subtitles"
        capture.lifetime = .keepAlways
        add(capture)

        selectCaptionControl(secondary, in: app, direction: .up)
        selectCaptionControl(element("playback.captions.secondary.off", in: app), in: app, direction: .up)
        leaveCaptionPicker(returningTo: settings, in: app)
        remote.press(.menu)
        XCTAssertTrue(settings.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(secondaryText.waitForNonExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(primaryText.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(primaryText.label, "Source clock English")
        XCTAssertGreaterThan(primaryText.frame.minY, previewedPrimary.minY,
                             "Back should restore the regular playback caption position.")
        let after = try await receipt(at: address)
        XCTAssertEqual(after.transport, expectedTransport)
        XCTAssertFalse(after.events.contains { $0.event == "stopping" })
        let downloads = after.events.filter { $0.event == "subtitle" }
        XCTAssertEqual(downloads.map(\.subtitle), [23, 71])
        XCTAssertEqual(downloads.map(\.item), [firstID, firstID])
        XCTAssertEqual(downloads.map(\.source), Array(repeating: String(repeating: "a", count: 32), count: 2))
        XCTAssertEqual(after.events.last(where: { $0.event == "progress" })?.ticks, sourceTime)
        XCTAssertEqual(after.events.last(where: { $0.event == "progress" })?.paused, true)
    }

    // The pinned Flutter TV Subtitle Stream settings gate the secondary menu
    // and prefer matching source language codes without changing their indexes.
    func testJellyfinSiriRemoteUsesCaptionPreferencesWithoutChangingPrimaryOrPlayback() async throws {
        let address = try fixture("MOONFIN_JELLYFIN_TV_CAPTION_PREFERENCES_URL")
        let app = launchPlaybackAccount(at: address, fixtureName: "Jellyfin Caption Preferences Fixture")
        defer { app.terminate() }
        let home = element("Home", in: app)
        let settings = element("Settings", in: app)
        for _ in 0..<5 where !home.hasFocus { remote.press(.up) }
        XCTAssertTrue(home.hasFocus, app.debugDescription)
        focus(settings, in: app, direction: .right)
        if !app.navigationBars["Settings"].exists { remote.press(.select) }

        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10), app.debugDescription)
        remote.press(.down)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        search.typeText("Secondary Subtitles")
        let result = element("settings.search.result.secondary-subtitles", in: app)
        selectCaptionControl(result, in: app)
        let toggle = element("settings.playback.secondarySubtitles.enabled", in: app)
        let preferredLanguage = element("settings.playback.secondarySubtitles.language", in: app)
        XCTAssertTrue(toggle.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(toggle.value as? String, "0")
        XCTAssertFalse(preferredLanguage.exists)
        selectCaptionControl(toggle, in: app)
        XCTAssertEqual(toggle.value as? String, "1")
        selectCaptionControl(preferredLanguage, in: app)
        let japanese = element("settings.playback.secondarySubtitles.language.jpn", in: app)
        selectCaptionControl(japanese, in: app)
        leaveCaptionPicker(returningTo: preferredLanguage, in: app)
        XCTAssertTrue(preferredLanguage.label.contains("Japanese") || (preferredLanguage.value as? String) == "Japanese",
                      preferredLanguage.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(search.waitForExistence(timeout: 8), app.debugDescription)
        app.terminate()
        app.launch()
        openFeaturedEpisode(in: app)

        let expectedTransport = ["negotiate/\(firstID)", "start/\(firstID)"]
        _ = try await receipt(at: address) { $0.transport == expectedTransport }
        remote.press(.playPause)
        let parked = try await receipt(at: address) {
            $0.events.last(where: { $0.event == "progress" })?.paused == true
        }
        let mediaTime = try XCTUnwrap(parked.events.last(where: { $0.event == "progress" })?.ticks)
        let primary = element("playback.captions.primary", in: app)
        let secondary = element("playback.captions.secondary", in: app)
        let secondarySettings = element("playback.captions.secondary.settings", in: app)
        let primaryCue = app.staticTexts["playback.subtitleText"]
        let secondaryCue = app.staticTexts["playback.secondarySubtitleText"]
        openExternalSubtitles(in: app)
        selectCaptionControl(primary, in: app)
        selectCaptionControl(element("playback.captions.primary.external.23", in: app), in: app)
        leaveCaptionPicker(returningTo: secondary, in: app)
        selectCaptionControl(secondary, in: app)
        let regional = element("playback.captions.secondary.104", in: app)
        let dialogue = element("playback.captions.secondary.79", in: app)
        let french = element("playback.captions.secondary.71", in: app)
        XCTAssertTrue(regional.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertLessThan(regional.frame.minY, dialogue.frame.minY)
        XCTAssertLessThan(dialogue.frame.minY, french.frame.minY)
        XCTAssertFalse(element("playback.captions.secondary.23", in: app).exists)
        XCTAssertFalse(element("playback.captions.secondary.93", in: app).exists)
        selectCaptionControl(dialogue, in: app)
        leaveCaptionPicker(returningTo: secondarySettings, in: app)
        XCTAssertTrue(primaryCue.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(secondaryCue.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(primaryCue.label, "Source clock English")
        XCTAssertEqual(secondaryCue.label, "Source clock Japanese")

        selectCaptionControl(secondarySettings, in: app)
        let playerToggle = element("playback.captions.secondary.enabled", in: app)
        XCTAssertTrue(playerToggle.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(playerToggle.value as? String, "1")
        selectCaptionControl(playerToggle, in: app)
        XCTAssertEqual(playerToggle.value as? String, "0")
        XCTAssertTrue(secondaryCue.exists, app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(secondary.waitForExistence(timeout: 8), app.debugDescription)
        selectCaptionControl(secondary, in: app, direction: .up)
        selectCaptionControl(element("playback.captions.secondary.off", in: app), in: app, direction: .up)
        let inactive = try await receipt(at: address)
        XCTAssertTrue(secondaryCue.waitForNonExistence(timeout: 8), app.debugDescription)
        if !primary.exists { remote.press(.menu) }
        XCTAssertTrue(primary.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(secondary.exists, app.debugDescription)
        XCTAssertFalse(secondarySettings.exists, app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(primary.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(primaryCue.exists, app.debugDescription)
        XCTAssertEqual(primaryCue.label, "Source clock English")
        XCTAssertEqual(inactive.transport, expectedTransport)
        XCTAssertFalse(inactive.events.contains { $0.event == "stopping" })
        XCTAssertEqual(inactive.events.filter { $0.event == "subtitle" }.map(\.subtitle), [23, 79])
        XCTAssertEqual(inactive.events.last(where: { $0.event == "progress" })?.ticks, mediaTime)
        XCTAssertEqual(inactive.events.last(where: { $0.event == "progress" })?.paused, true)
    }

    // test/util/secondary_subtitle_track_selection_test.dart — fresh playback restores matching metadata,
    // and explicit Off persists independently of the track or language preference.
    func testJellyfinSecondarySubtitleReopensTheSameSourceAndRemembersExplicitOff() async throws {
        let address = try fixture("MOONFIN_JELLYFIN_TV_CAPTION_RESTORE_URL")
        let first = try await openCaptionRestoreEpisode(at: address, startCount: 1)
        defer { first.app.terminate() }
        XCTAssertEqual(first.start.source, captionSource)
        chooseOriginalSecondary(in: first.app)
        try await closeCaptionRestoreEpisode(first.app, at: address, session: first.start.session)

        try await selectCaptionFixtureEdition("reindexed", at: address)
        let reopened = try await openCaptionRestoreEpisode(at: address, startCount: 2)
        defer { reopened.app.terminate() }
        XCTAssertEqual(reopened.start.source, captionSource)
        let primaryCue = reopened.app.staticTexts["playback.subtitleText"]
        let secondaryCue = reopened.app.staticTexts["playback.secondarySubtitleText"]
        XCTAssertTrue(secondaryCue.waitForExistence(timeout: 8), reopened.app.debugDescription)
        XCTAssertEqual(secondaryCue.label, "Reindexed source French")
        XCTAssertFalse(primaryCue.exists, "Reopening the secondary choice must leave primary selection independent.")
        let restored = try await receipt(at: address)
        XCTAssertEqual(restored.events.filter { $0.event == "subtitle" && $0.session == reopened.start.session }.map(\.subtitle), [97])

        openExternalSubtitles(in: reopened.app)
        let primary = element("playback.captions.primary", in: reopened.app)
        let secondary = element("playback.captions.secondary", in: reopened.app)
        selectCaptionControl(primary, in: reopened.app)
        selectCaptionControl(element("playback.captions.primary.external.23", in: reopened.app), in: reopened.app)
        leaveCaptionPicker(returningTo: secondary, in: reopened.app)
        selectCaptionControl(secondary, in: reopened.app)
        selectCaptionControl(element("playback.captions.secondary.off", in: reopened.app), in: reopened.app, direction: .up)
        leaveCaptionPicker(returningTo: primary, in: reopened.app)
        remote.press(.menu)
        XCTAssertTrue(primary.waitForNonExistence(timeout: 8), reopened.app.debugDescription)
        XCTAssertTrue(secondaryCue.waitForNonExistence(timeout: 8), reopened.app.debugDescription)
        XCTAssertTrue(primaryCue.exists, reopened.app.debugDescription)
        XCTAssertEqual(primaryCue.label, "Source clock English")
        try await closeCaptionRestoreEpisode(reopened.app, at: address, session: reopened.start.session)

        let off = try await openCaptionRestoreEpisode(at: address, startCount: 3)
        defer { off.app.terminate() }
        XCTAssertEqual(off.start.source, captionSource)
        try await assertSecondaryCaptionsStayOff(in: off.app, at: address, session: off.start.session)
        try await closeCaptionRestoreEpisode(off.app, at: address, session: off.start.session)
    }

    func testJellyfinSecondarySubtitleRestoreStaysWithinItsSourceEpisodeAndViewer() async throws {
        let address = try fixture("MOONFIN_JELLYFIN_TV_CAPTION_RESTORE_URL")
        let first = try await openCaptionRestoreEpisode(at: address, startCount: 1)
        defer { first.app.terminate() }
        chooseOriginalSecondary(in: first.app)
        try await closeCaptionRestoreEpisode(first.app, at: address, session: first.start.session)

        try await selectCaptionFixtureEdition("alternate", at: address)
        let otherSource = try await openCaptionRestoreEpisode(at: address, startCount: 2)
        defer { otherSource.app.terminate() }
        XCTAssertEqual(otherSource.start.item, firstID)
        XCTAssertEqual(otherSource.start.source, alternateCaptionSource)
        try await assertSecondaryCaptionsStayOff(in: otherSource.app, at: address, session: otherSource.start.session)

        focusCaptionTransportEpisodes(in: otherSource.app)
        remote.press(.select)
        let next = element("playback.episodes.item.\(nextID)", in: otherSource.app)
        selectCaptionControl(next, in: otherSource.app)
        let advanced = try await receipt(at: address) { result in
            result.events.contains { $0.event == "start" && $0.item == self.nextID }
        }
        let nextStart = try XCTUnwrap(advanced.events.first { $0.event == "start" && $0.item == nextID })
        let nextPrimary = otherSource.app.staticTexts["playback.subtitleText"]
        XCTAssertTrue(nextPrimary.waitForExistence(timeout: 6), otherSource.app.debugDescription)
        XCTAssertEqual(nextPrimary.label, "Next episode English")
        try await assertSecondaryCaptionsStayOff(in: otherSource.app, at: address, session: nextStart.session, expectedPrimaryIndex: 23)
        try await closeCaptionRestoreEpisode(otherSource.app, at: address, session: nextStart.session)

        try await selectCaptionFixtureEdition("reindexed", at: address)
        let otherViewer = try await openCaptionRestoreEpisode(at: address, startCount: 4, otherViewer: true)
        defer { otherViewer.app.terminate() }
        XCTAssertEqual(otherViewer.start.item, firstID)
        XCTAssertEqual(otherViewer.start.source, captionSource)
        XCTAssertEqual(otherViewer.start.viewer, "other-viewer")
        try await assertSecondaryCaptionsStayOff(in: otherViewer.app, at: address, session: otherViewer.start.session)
        try await closeCaptionRestoreEpisode(otherViewer.app, at: address, session: otherViewer.start.session)
    }

    private func openCaptionRestoreEpisode(at address: URL, startCount: Int,
                                           otherViewer: Bool = false) async throws -> (app: XCUIApplication, start: Receipt.Event) {
        let app = launchPlaybackAccount(at: address, fixtureName: "Jellyfin Caption Restore Fixture",
                                        preferences: ["-tvJellyfinSecondarySubtitlesEnabled", "YES"],
                                        viewerID: otherViewer ? "other-viewer" : "fixture",
                                        viewerName: otherViewer ? "Other Viewer" : "Viewer")
        openFeaturedEpisode(in: app)
        let started = try await receipt(at: address) { $0.events.filter { $0.event == "start" }.count == startCount }
        let start = try XCTUnwrap(started.events.last { $0.event == "start" })
        XCTAssertEqual(start.ticks, 120_000_000)
        remote.press(.playPause)
        _ = try await receipt(at: address) { result in
            result.events.last { $0.event == "progress" && $0.session == start.session }?.paused == true
        }
        return (app, start)
    }

    private func chooseOriginalSecondary(in app: XCUIApplication) {
        let primary = element("playback.captions.primary", in: app)
        let secondary = element("playback.captions.secondary", in: app)
        openExternalSubtitles(in: app)
        selectCaptionControl(primary, in: app)
        selectCaptionControl(element("playback.captions.primary.external.23", in: app), in: app)
        leaveCaptionPicker(returningTo: secondary, in: app)
        selectCaptionControl(secondary, in: app)
        selectCaptionControl(element("playback.captions.secondary.71", in: app), in: app)
        leaveCaptionPicker(returningTo: primary, in: app)
        remote.press(.menu)
        XCTAssertTrue(primary.waitForNonExistence(timeout: 8), app.debugDescription)
        let primaryCue = app.staticTexts["playback.subtitleText"]
        let secondaryCue = app.staticTexts["playback.secondarySubtitleText"]
        XCTAssertTrue(primaryCue.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(secondaryCue.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(primaryCue.label, "Source clock English")
        XCTAssertEqual(secondaryCue.label, "Original source French")
    }

    private func assertSecondaryCaptionsStayOff(in app: XCUIApplication, at address: URL, session: String?,
                                        expectedPrimaryIndex: Int? = nil) async throws {
        let secondaryCue = app.staticTexts["playback.secondarySubtitleText"]
        XCTAssertFalse(secondaryCue.waitForExistence(timeout: 2), app.debugDescription)
        let current = try await receipt(at: address)
        let requested = current.events.filter { $0.session == session && $0.event == "subtitle" }.compactMap(\.subtitle)
        if let expectedPrimaryIndex {
            XCTAssertEqual(requested, [expectedPrimaryIndex])
        } else {
            XCTAssertTrue(requested.isEmpty)
        }
    }

    private func closeCaptionRestoreEpisode(_ app: XCUIApplication, at address: URL, session: String?) async throws {
        let player = element("playback-close", in: app)
        for _ in 0..<3 where player.exists { remote.press(.menu) }
        XCTAssertTrue(player.waitForNonExistence(timeout: 8), app.debugDescription)
        let closed = try await receipt(at: address) { $0.events.contains { $0.event == "stop" && $0.session == session } }
        XCTAssertEqual(closed.events.filter { $0.event == "stop" && $0.session == session }.count, 1)
        app.terminate()
    }

    private func selectCaptionFixtureEdition(_ edition: String, at address: URL) async throws {
        var request = URLRequest(url: address.appending(path: "caption-fixture/edition/\(edition)"))
        request.httpMethod = "POST"
        request.setValue("caption-restore", forHTTPHeaderField: "X-Moonfin-Fixture")
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    }

    private func openExternalSubtitles(in app: XCUIApplication) {
        app.openTVExternalSubtitles(with: remote)
    }

    private func focusCaptionTransportEpisodes(in app: XCUIApplication) {
        let episodes = app.cells["Episodes"].firstMatch
        if !episodes.exists { remote.press(.up) }
        XCTAssertTrue(episodes.waitForExistence(timeout: 8), app.debugDescription)
        let transport = ["Episodes", "Playback Timeline", "Playback Options", "Playback Speed",
                         "AVAudibleSettings", "AVLegibleSettings"].map { app.cells[$0].firstMatch }
        if !transport.contains(where: { $0.exists && $0.hasFocus }) { remote.press(.up) }
        if !transport.contains(where: { $0.exists && $0.hasFocus }) { remote.press(.down) }
        XCTAssertTrue(transport.contains { $0.exists && $0.hasFocus }, app.debugDescription)
        focus(episodes, in: app, direction: .left)
    }

    private func selectCaptionControl(_ target: XCUIElement, in app: XCUIApplication, direction: XCUIRemote.Button = .down,
                                      attempts: Int = 12) {
        XCTAssertTrue(target.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<attempts {
            if hasRemoteFocus(target, in: app) { break }
            remote.press(direction)
        }
        XCTAssertTrue(hasRemoteFocus(target, in: app), app.debugDescription)
        remote.press(.select)
    }

    private func leaveCaptionPicker(returningTo target: XCUIElement, in app: XCUIApplication) {
        if !target.waitForExistence(timeout: 2) { remote.press(.menu) }
        XCTAssertTrue(target.waitForExistence(timeout: 6), app.debugDescription)
    }

    private func focusTransportEpisodes(in app: XCUIApplication) {
        let episodes = app.cells["Episodes"].firstMatch
        if !episodes.exists { remote.press(.up) }
        XCTAssertTrue(episodes.waitForExistence(timeout: 8), app.debugDescription)
        if !episodes.hasFocus { remote.press(.up) }
        focus(episodes, in: app, direction: .left)
    }

    private func hasRemoteFocus(_ target: XCUIElement, in app: XCUIApplication) -> Bool {
        if target.hasFocus { return true }
        let identifier = target.identifier
        return !identifier.isEmpty && app.cells.containing(target.elementType, identifier: identifier)
            .allElementsBoundByIndex.contains(where: \.hasFocus)
    }

    private func openNextUpAfterChoosingPrimarySubtitle(turnsOff: Bool) async throws -> (XCUIApplication, URL) {
        let address = try fixture("MOONFIN_JELLYFIN_TV_NEXT_UP_URL")
        let app = launchEpisode(at: address, fixtureName: "Jellyfin Next Up Fixture")
        let started = try await receipt(at: address) { $0.transport.last == "start/\(self.firstID)" }
        XCTAssertEqual(started.events.last(where: { $0.event == "start" })?.ticks, 780_000_000)
        let primary = element("playback.captions.primary", in: app)
        let english = element("playback.captions.primary.external.23", in: app)
        openExternalSubtitles(in: app)
        selectCaptionControl(primary, in: app)
        selectCaptionControl(english, in: app)
        leaveCaptionPicker(returningTo: primary, in: app)
        let selected = try await receipt(at: address) {
            $0.events.contains { $0.event == "subtitle" && $0.item == self.firstID && $0.subtitle == 23 }
        }
        XCTAssertEqual(selected.transport, started.transport)
        if turnsOff {
            let off = element("playback.captions.primary.off", in: app)
            selectCaptionControl(off, in: app)
            XCTAssertTrue(off.waitForNonExistence(timeout: 8), app.debugDescription)
        }
        remote.press(.menu)
        XCTAssertTrue(primary.waitForNonExistence(timeout: 8), app.debugDescription)
        let caption = app.staticTexts["playback.subtitleText"]
        if turnsOff {
            XCTAssertTrue(caption.waitForNonExistence(timeout: 8), app.debugDescription)
        } else {
            XCTAssertTrue(caption.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(caption.label, "Current English dialogue")
        }
        let play = element("playback.next-up.play", in: app)
        XCTAssertTrue(play.waitForExistence(timeout: 45), app.debugDescription)
        return (app, address)
    }

    private func openNextUpPreview() async throws -> (XCUIApplication, URL) {
        let address = try fixture("MOONFIN_JELLYFIN_TV_NEXT_UP_URL")
        let app = launchEpisode(at: address, fixtureName: "Jellyfin Next Up Fixture")
        let started = try await receipt(at: address) { $0.transport.last == "start/\(self.firstID)" }
        remote.press(.playPause)
        XCTAssertEqual(started.events.last(where: { $0.event == "start" })?.ticks, 1_120_000_000)
        _ = try await receipt(at: address) { result in
            result.events.last(where: { $0.event == "progress" })?.paused == true
        }
        setSlowPlaybackSpeed(in: app)
        remote.press(.playPause)
        let play = element("playback.next-up.play", in: app)
        let deadline = ContinuousClock.now + .seconds(14)
        while !play.exists, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(60)) }
        XCTAssertTrue(play.exists, app.debugDescription)
        return (app, address)
    }

    private func fixture(_ name: String) throws -> URL {
        guard let value = ProcessInfo.processInfo.environment[name], let address = URL(string: value),
              address.host == "127.0.0.1", address.port != nil else {
            throw XCTSkip("Run the authorized Jellyfin playback fixture and seed the Apple TV profile.")
        }
        return address
    }

    private func launchEpisode(at address: URL, fixtureName: String, preferences: [String] = []) -> XCUIApplication {
        let app = launchPlaybackAccount(at: address, fixtureName: fixtureName, preferences: preferences)
        openFeaturedEpisode(in: app)
        return app
    }

    private func launchPlaybackAccount(at address: URL, fixtureName: String, preferences: [String] = [],
                                       viewerID: String = "fixture", viewerName: String = "Viewer") -> XCUIApplication {
        let port = address.port ?? 0
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", "jellyfin|\(address.appending(path: "scope").absoluteString)|\(viewerID)",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-resumePlayback", "YES", "-autoplayNextEpisode", "NO",
                               "-playback.nextUpTimeout", "0", "-playback.nextUpDisplay", "extended", "-applyEDL", "YES"] + preferences
        app.launch()
        let featured = element("catalog.featured", in: app)
        if !featured.waitForExistence(timeout: 4) {
            let account = app.cells["\(viewerName), \(fixtureName) \(port)"].firstMatch
            XCTAssertTrue(account.waitForExistence(timeout: 8), app.debugDescription)
            focus(account, in: app, direction: .down)
            remote.press(.select)
        }
        XCTAssertTrue(featured.waitForExistence(timeout: 12), app.debugDescription)
        return app
    }

    private func openFeaturedEpisode(in app: XCUIApplication) {
        let featured = element("catalog.featured", in: app)
        XCTAssertTrue(featured.waitForExistence(timeout: 12), app.debugDescription)
        focus(featured, in: app, direction: .down)
        remote.press(.select)
        let detailPlay = element("detail.play-container", in: app)
        XCTAssertTrue(detailPlay.waitForExistence(timeout: 8), app.debugDescription)
        if !detailPlay.hasFocus { remote.press(.down) }
        focus(detailPlay, in: app, direction: .left)
        remote.press(.select)
    }

    private func saveFifteenSecondBackwardInterval(in app: XCUIApplication) {
        let home = element("Home", in: app)
        for _ in 0..<5 where !home.hasFocus { remote.press(.up) }
        XCTAssertTrue(home.hasFocus, app.debugDescription)
        let settings = element("Settings", in: app)
        for _ in 0..<6 where !settings.hasFocus { remote.press(.right) }
        XCTAssertTrue(settings.hasFocus, app.debugDescription)
        if !app.navigationBars["Settings"].exists { remote.press(.select) }

        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.down)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        search.typeText("Skip Back Length")
        let result = element("settings.search.result.skip-back", in: app)
        XCTAssertTrue(result.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<6 where !hasRemoteFocus(result, in: app) { remote.press(.down) }
        XCTAssertTrue(hasRemoteFocus(result, in: app), app.debugDescription)
        remote.press(.select)

        let fifteen = app.buttons["settings.playback.skipBack.15"].firstMatch
        XCTAssertTrue(fifteen.waitForExistence(timeout: 8), app.debugDescription)
        if !fifteen.isSelected {
            for _ in 0..<8 where !hasRemoteFocus(fifteen, in: app) { remote.press(.down) }
            XCTAssertTrue(hasRemoteFocus(fifteen, in: app), app.debugDescription)
            remote.press(.select)
        }
        XCTAssertTrue(fifteen.isSelected, app.debugDescription)
        app.terminate()
        app.launch()
    }

    private func setSlowPlaybackSpeed(in app: XCUIApplication) {
        let speed = app.cells["Playback Speed"].firstMatch
        if !speed.exists { remote.press(.up) }
        XCTAssertTrue(speed.waitForExistence(timeout: 6), app.debugDescription)
        if !speed.hasFocus { remote.press(.up) }
        focus(speed, in: app, direction: .right)
        remote.press(.select)
        let slower = app.cells["0.5×"].firstMatch
        XCTAssertTrue(slower.waitForExistence(timeout: 6), app.debugDescription)
        for _ in 0..<3 where !slower.hasFocus { remote.press(.up) }
        focus(slower, in: app, direction: .down)
        remote.press(.select)
        if !slower.waitForNonExistence(timeout: 2) {
            remote.press(.menu)
            XCTAssertTrue(slower.waitForNonExistence(timeout: 6), app.debugDescription)
        }
    }

    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    private func focus(_ target: XCUIElement, in app: XCUIApplication, direction: XCUIRemote.Button) {
        for _ in 0..<8 where !target.hasFocus { remote.press(direction) }
        XCTAssertTrue(target.hasFocus, app.debugDescription)
    }

    private func receipt(at address: URL, after previousEvents: Int = 0, timeout: Duration = .seconds(10),
                         until condition: (Receipt) -> Bool = { _ in true }) async throws -> Receipt {
        let deadline = ContinuousClock.now + timeout
        var latest: Receipt
        repeat {
            let (data, response) = try await URLSession.shared.data(from: address.appending(path: "episode-browser-state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let decoded = try JSONDecoder().decode(Receipt.self, from: data)
            latest = previousEvents == 0 ? decoded : Receipt(events: Array(decoded.events.dropFirst(previousEvents)))
            if condition(latest) { return latest }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        XCTFail("Jellyfin did not report the expected playback state. \(latest.events)")
        return latest
    }
}
#endif
